-- Fahrtenbuch der Kinder (n8n-Workflow fahrtenbuch.json): Tabellen und Logik im Schema "fahrtenbuch" der n8n-DB.
-- Idempotent: läuft beim Einrichten (Node "Schema anlegen") und nach jedem Update erneut, Daten bleiben erhalten.
-- Die Rechenlogik steht hier und nicht in n8n, damit scripts/tests/fahrtenbuch.sh sie gegen ein echtes Postgres prüft.
-- Diese Datei ist die Quelle; build-workflow.py kopiert sie in den Workflow.

create schema if not exists fahrtenbuch;

create table if not exists fahrtenbuch.fahrten (
  id        bigserial primary key,
  person    text not null,
  auto      text not null,
  start_at  timestamptz,                 -- Bluetooth verbunden (fehlt, wenn der Start nicht gemeldet wurde)
  end_at    timestamptz,                 -- Bluetooth getrennt
  km_start  numeric(9,1),
  km_end    numeric(9,1),
  km        numeric(8,1),                -- gefahrene km (erst bei Status fertig/pruefen gesetzt)
  status    text not null default 'offen'
            check (status in ('offen', 'warte_km', 'fertig', 'pruefen', 'storniert')),
  hinweis   text,
  erstellt  timestamptz not null default now()
);
-- Position vom iPhone beim Verbinden/Trennen (Kurzbefehl "Aktuellen Standort abrufen"), optional
alter table fahrtenbuch.fahrten add column if not exists start_lat numeric(9,6);
alter table fahrtenbuch.fahrten add column if not exists start_lon numeric(9,6);
alter table fahrtenbuch.fahrten add column if not exists end_lat numeric(9,6);
alter table fahrtenbuch.fahrten add column if not exists end_lon numeric(9,6);
create index if not exists fahrten_auto_end on fahrtenbuch.fahrten (auto, end_at);

create table if not exists fahrtenbuch.kosten (
  id        bigserial primary key,
  datum     timestamptz not null default now(),
  person    text not null,               -- wer bezahlt hat
  auto      text not null,
  art       text not null,               -- Tanken, Laden, Reparatur, Wartung, Reifen, Versicherung, Steuer, Sonstiges
  betrag    numeric(10,2) not null check (betrag >= 0),
  liter     numeric(7,2),
  km_stand  numeric(9,1),
  notiz     text,
  beleg     text,                        -- Paperless-Task-ID, wenn ein Foto mitkam
  erstellt  timestamptz not null default now()
);
create index if not exists kosten_datum on fahrtenbuch.kosten (datum);

-- Letzter bekannter Kilometerstand eines Autos vor einem Zeitpunkt (aus Start- und Endständen aller Fahrten).
create or replace function fahrtenbuch.letzter_stand(p_auto text, p_vor timestamptz, p_ohne bigint default null)
returns numeric language sql stable as $$
  select max(v) from (
    select km_start as v from fahrtenbuch.fahrten
     where auto = p_auto and status <> 'storniert' and km_start is not null
       and coalesce(start_at, end_at, erstellt) <= p_vor and id is distinct from p_ohne
    union all
    select km_end from fahrtenbuch.fahrten
     where auto = p_auto and status <> 'storniert' and km_end is not null
       and coalesce(end_at, erstellt) <= p_vor and id is distinct from p_ohne
  ) s
$$;

-- km einer Person in einem Monat (für die Rückmeldung nach der Fahrt)
create or replace function fahrtenbuch.km_im_monat(p_person text, p_zeit timestamptz, p_tz text)
returns numeric language sql stable as $$
  select coalesce(sum(km), 0) from fahrtenbuch.fahrten
   where person = p_person and status in ('fertig', 'pruefen')
     and date_trunc('month', end_at at time zone p_tz) = date_trunc('month', p_zeit at time zone p_tz)
$$;

-- Eine Meldung aus dem Kurzbefehl (Bluetooth verbunden/getrennt).
-- p: {person, auto, ereignis: start|ende, km?, lat?, lon?, zeit?, modus: eingabe|automatisch, max_km, tz, familie}
--   person = familie ("Familie"): Familienfahrt, im Bericht gleichmäßig auf alle Kinder verteilt. Sitzen mehrere
--   Kinder im Auto, melden mehrere iPhones: Mitfahrer-Starts werden storniert, doppelte Enden nicht gespeichert.
--   modus eingabe     = km-Stand wird beim Aussteigen eingetippt (Polo); fehlt der Start-Stand, gilt der letzte bekannte
--   modus automatisch = km kommen aus Home Assistant (Mini); Fahrt wartet auf km_setzen()
-- Antwort: {ok, text, id}; text zeigt der Kurzbefehl als Mitteilung an.
create or replace function fahrtenbuch.melden(p jsonb)
returns jsonb language plpgsql as $$
declare
  v_person text := p->>'person';
  v_auto   text := p->>'auto';
  v_ev     text := p->>'ereignis';
  v_km     numeric := nullif(p->>'km', '')::numeric;
  v_zeit   timestamptz := coalesce(nullif(p->>'zeit', '')::timestamptz, now());
  v_modus  text := coalesce(p->>'modus', 'eingabe');
  v_max    numeric := coalesce(nullif(p->>'max_km', '')::numeric, 800);
  v_tz     text := coalesce(p->>'tz', 'Europe/Berlin');
  v_lat    numeric := nullif(p->>'lat', '')::numeric;
  v_lon    numeric := nullif(p->>'lon', '')::numeric;
  v_letzt  numeric;
  v_f      fahrtenbuch.fahrten;
  v_id     bigint;
  v_hinw   text[] := '{}';
  v_status text := 'fertig';
  v_km_f   numeric;
  v_andere text;
  v_fam    text := coalesce(nullif(p->>'familie', ''), 'Familie');
begin
  if v_person is null or v_auto is null or v_ev not in ('start', 'ende') then
    return jsonb_build_object('ok', false, 'text', 'Unvollständige Meldung (person, auto, ereignis start/ende).');
  end if;

  if v_ev = 'start' then
    -- Familienfahrt läuft schon (das zweite iPhone im Auto meldet sie auch)
    if v_person = v_fam and exists (select 1 from fahrtenbuch.fahrten where person = v_fam and auto = v_auto
        and status = 'offen' and start_at > v_zeit - interval '12 hours') then
      return jsonb_build_object('ok', true, 'text', format('🚗 Familienfahrt im %s läuft schon. Gute Fahrt!', v_auto));
    end if;
    -- Ein noch offener Start derselben Person mit demselben Auto hatte kein Ende
    update fahrtenbuch.fahrten set status = 'pruefen', hinweis = 'kein Ende gemeldet'
     where person = v_person and auto = v_auto and status = 'offen';
    if v_km is not null and v_modus = 'eingabe' then
      v_letzt := fahrtenbuch.letzter_stand(v_auto, v_zeit);
      if v_letzt is not null and v_km < v_letzt then
        return jsonb_build_object('ok', false, 'text', format(
          'Der Kilometerstand %s ist kleiner als der letzte (%s). Tippfehler? Bitte nochmal.', v_km, v_letzt));
      end if;
    end if;
    insert into fahrtenbuch.fahrten (person, auto, start_at, km_start, status, start_lat, start_lon)
    values (v_person, v_auto, v_zeit, v_km, 'offen', v_lat, v_lon) returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id, 'text', format('🚗 Gute Fahrt, %s! (%s)', v_person, v_auto));
  end if;

  -- ereignis = ende: passenden offenen Start suchen (höchstens 24 h alt)
  select * into v_f from fahrtenbuch.fahrten
   where person = v_person and auto = v_auto and status = 'offen'
     and start_at between v_zeit - interval '24 hours' and v_zeit
   order by start_at desc limit 1;
  -- sonst eine offene Familienfahrt mit diesem Auto (Start vom anderen iPhone)
  if v_f.id is null then
    select * into v_f from fahrtenbuch.fahrten
     where person = v_fam and auto = v_auto and status = 'offen'
       and start_at between v_zeit - interval '24 hours' and v_zeit
     order by start_at desc limit 1;
  end if;
  -- Familienfahrt beim Aussteigen gewählt: den frühesten offenen Start mit diesem Auto übernehmen (egal wessen)
  if v_f.id is null and v_person = v_fam then
    select * into v_f from fahrtenbuch.fahrten
     where auto = v_auto and status = 'offen' and start_at between v_zeit - interval '24 hours' and v_zeit
     order by start_at limit 1;
  end if;
  -- Starts anderer iPhones während dieser Fahrt waren Mitfahrer
  if v_f.start_at is not null then
    update fahrtenbuch.fahrten set status = 'storniert', hinweis = 'mitgefahren'
     where auto = v_auto and status = 'offen' and id <> v_f.id
       and start_at between v_f.start_at - interval '15 minutes' and v_zeit;
  end if;

  if v_modus = 'eingabe' then
    if v_km is null then
      return jsonb_build_object('ok', false, 'text', format('Bitte den Kilometerstand vom %s eingeben.', v_auto));
    end if;
    v_letzt := coalesce(v_f.km_start, fahrtenbuch.letzter_stand(v_auto, v_zeit, v_f.id));
    -- gleicher Stand wie eben schon gemeldet (zweites iPhone im Auto): nichts doppelt speichern
    if v_f.id is null and v_km = v_letzt and exists (select 1 from fahrtenbuch.fahrten where auto = v_auto
        and status <> 'storniert' and km_end = v_km and end_at > v_zeit - interval '30 minutes') then
      return jsonb_build_object('ok', true, 'text', format('ℹ️ Diese %s-Fahrt ist schon gespeichert.', v_auto));
    end if;
    if v_letzt is not null and v_km < v_letzt then
      return jsonb_build_object('ok', false, 'text', format(
        'Der Kilometerstand %s ist kleiner als der letzte (%s). Tippfehler? Bitte nochmal.', v_km, v_letzt));
    end if;
    if v_letzt is null then
      v_km_f := 0;
      v_hinw := v_hinw || 'erster Kilometerstand (Startwert)'::text;
    else
      v_km_f := v_km - v_letzt;
      if v_km_f > v_max then
        v_status := 'pruefen';
        v_hinw := v_hinw || format('ungewöhnlich viele km (%s)', v_km_f);
      end if;
      -- Ist seit dem letzten Stand jemand anderes losgefahren, ohne das Ende zu melden, stecken dessen km mit drin
      if v_f.km_start is null then
        select string_agg(distinct person, ', ') into v_andere from fahrtenbuch.fahrten
         where auto = v_auto and person <> v_person and status in ('offen', 'pruefen') and km_end is null
           and id is distinct from v_f.id and start_at <= v_zeit and start_at >= coalesce(
             (select max(coalesce(end_at, erstellt)) from fahrtenbuch.fahrten
               where auto = v_auto and km_end is not null and status <> 'storniert' and coalesce(end_at, erstellt) <= v_zeit),
             '-infinity');
        if v_andere is not null then
          v_status := 'pruefen';
          v_hinw := v_hinw || format('dazwischen ist %s ohne Kilometerstand gefahren, km evtl. gemischt', v_andere);
          update fahrtenbuch.fahrten set status = 'pruefen', hinweis = 'kein Ende gemeldet'
           where auto = v_auto and person <> v_person and status = 'offen' and start_at <= v_zeit
             and id is distinct from v_f.id;
        end if;
      end if;
    end if;
    if v_f.id is null then
      insert into fahrtenbuch.fahrten (person, auto, end_at, km_start, km_end, km, status, hinweis, end_lat, end_lon)
      values (v_person, v_auto, v_zeit, v_letzt, v_km, v_km_f, v_status, nullif(array_to_string(v_hinw, '; '), ''),
              v_lat, v_lon)
      returning id into v_id;
    else
      update fahrtenbuch.fahrten set end_at = v_zeit, km_start = v_letzt, km_end = v_km, km = v_km_f,
             person = case when v_person = v_fam then v_fam else person end,
             end_lat = v_lat, end_lon = v_lon,
             status = v_status, hinweis = nullif(array_to_string(v_hinw, '; '), '')
       where id = v_f.id returning id into v_id;
    end if;
    return jsonb_build_object('ok', true, 'id', v_id, 'text', format(
      '%s %s: %s km gespeichert. Diesen Monat: %s km.%s',
      case when v_status = 'fertig' then '✅' else '⚠️' end, v_auto, v_km_f,
      fahrtenbuch.km_im_monat(v_person, v_zeit, v_tz),
      case when v_status = 'pruefen' then ' Papa schaut sich die Fahrt nochmal an.' else '' end));
  end if;

  -- modus automatisch (Mini): km kommen später über km_setzen() aus Home Assistant
  if v_f.id is null then
    -- Kein Start: meist nur mitgefahren (beim Start "nur mitgefahren" gewählt) oder die Familienfahrt hat schon
    -- das andere iPhone beendet: nichts speichern
    if exists (select 1 from fahrtenbuch.fahrten where person = v_fam and auto = v_auto
        and end_at > v_zeit - interval '30 minutes') then
      return jsonb_build_object('ok', true, 'text', format('ℹ️ Die Familienfahrt im %s ist schon gespeichert.', v_auto));
    end if;
    return jsonb_build_object('ok', true, 'text', format(
      'ℹ️ Keine offene %s-Fahrt, nichts gespeichert. Selbst gefahren? Dann Papa Bescheid sagen.', v_auto));
  end if;
  update fahrtenbuch.fahrten set end_at = v_zeit, km_end = coalesce(v_km, km_end), status = 'warte_km',
         end_lat = v_lat, end_lon = v_lon
   where id = v_f.id;
  if v_f.km_start is not null and v_km is not null then
    -- beide Stände eingetippt (z. B. Home Assistant aus): sofort fertig
    perform fahrtenbuch.km_setzen(v_f.id, v_f.km_start, v_km, v_max);
    select * into v_f from fahrtenbuch.fahrten where id = v_f.id;
    return jsonb_build_object('ok', true, 'id', v_f.id, 'text', format('✅ %s: %s km gespeichert.', v_auto, v_f.km));
  end if;
  return jsonb_build_object('ok', true, 'id', v_f.id, 'text', format(
    '✅ %s-Fahrt beendet. Die km kommen automatisch, sobald das Auto sie meldet.', v_auto));
end
$$;

-- km einer wartenden Fahrt setzen (Stände aus Home Assistant). Ohne Stände bleibt sie warten, nach 24 h pruefen.
create or replace function fahrtenbuch.km_setzen(p_id bigint, p_start numeric, p_end numeric, p_max numeric default 800)
returns jsonb language plpgsql as $$
declare
  v_f fahrtenbuch.fahrten;
  v_km numeric;
begin
  select * into v_f from fahrtenbuch.fahrten where id = p_id;
  if v_f.id is null or v_f.status <> 'warte_km' then
    return jsonb_build_object('id', p_id, 'status', coalesce(v_f.status, 'fehlt'));
  end if;
  if p_start is null or p_end is null then
    if v_f.end_at < now() - interval '24 hours' then
      update fahrtenbuch.fahrten set status = 'pruefen', hinweis = 'keine km vom Auto (Home Assistant)' where id = p_id;
      return jsonb_build_object('id', p_id, 'status', 'pruefen');
    end if;
    return jsonb_build_object('id', p_id, 'status', 'warte_km');
  end if;
  v_km := p_end - p_start;
  update fahrtenbuch.fahrten
     set km_start = p_start, km_end = p_end, km = greatest(v_km, 0),
         status = case when v_km < 0 or v_km > p_max then 'pruefen' else 'fertig' end,
         hinweis = case when v_km < 0 then 'km-Stand rückwärts' when v_km > p_max then format('ungewöhnlich viele km (%s)', v_km) end
   where id = p_id;
  return jsonb_build_object('id', p_id, 'status', case when v_km < 0 or v_km > p_max then 'pruefen' else 'fertig' end, 'km', v_km);
end
$$;

-- Kosten aus dem Kurzbefehl "Kosten erfassen".
-- p: {person, auto, art, betrag, liter?, km_stand?, notiz?, beleg?, zeit?}
create or replace function fahrtenbuch.kosten_melden(p jsonb)
returns jsonb language plpgsql as $$
declare
  v_id bigint;
begin
  if coalesce(p->>'person', '') = '' or coalesce(p->>'auto', '') = '' or coalesce(p->>'art', '') = ''
     or nullif(p->>'betrag', '') is null then
    return jsonb_build_object('ok', false, 'text', 'Unvollständig: Person, Auto, Art und Betrag angeben.');
  end if;
  insert into fahrtenbuch.kosten (datum, person, auto, art, betrag, liter, km_stand, notiz, beleg)
  values (coalesce(nullif(p->>'zeit', '')::timestamptz, now()), p->>'person', p->>'auto', p->>'art',
          (p->>'betrag')::numeric, nullif(p->>'liter', '')::numeric, nullif(p->>'km_stand', '')::numeric,
          nullif(p->>'notiz', ''), nullif(p->>'beleg', ''))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'text', format('✅ %s %s: %s € gespeichert.',
    p->>'art', p->>'auto', replace(to_char((p->>'betrag')::numeric, 'FM999990.00'), '.', ',')));
end
$$;

-- Zahlen für den Monatsbericht. c: {monat: 'YYYY-MM-01', tz, umlage_auto, umlage_arten[], fix_arten[],
--   satz_monate, mindest_km, ersatz_satz, papa, familie, kinder[]}
-- Satz = Umlage-Kosten des Umlage-Autos (Polo: Tanken, Reparatur …) der letzten satz_monate Monate / dessen km.
-- Jede Person zahlt Satz × ALLE ihre km (Polo und Mini), damit der Mini nie günstiger ist; bezahlte Umlage-Kosten
-- und Ausgaben für die anderen Autos (die Papa trägt) werden gutgeschrieben. Saldo > 0: bekommt Geld von Papa.
create or replace function fahrtenbuch.bericht(c jsonb)
returns jsonb language plpgsql stable as $$
declare
  v_tz     text := coalesce(c->>'tz', 'Europe/Berlin');
  v_monat  date := (c->>'monat')::date;
  v_von    timestamptz;
  v_bis    timestamptz;
  v_svon   timestamptz;
  v_uauto  text := coalesce(c->>'umlage_auto', 'Polo');
  v_uarten text[] := case when jsonb_typeof(c->'umlage_arten') = 'array'
                       then array(select jsonb_array_elements_text(c->'umlage_arten')) else '{Tanken,Reparatur}' end;
  v_farten text[] := case when jsonb_typeof(c->'fix_arten') = 'array'
                       then array(select jsonb_array_elements_text(c->'fix_arten'))
                       else '{Versicherung,Steuer,Wartung,TÜV}' end;
  v_papa   text := coalesce(c->>'papa', 'Papa');
  v_fam    text := coalesce(nullif(c->>'familie', ''), 'Familie');
  v_kinder text[] := case when jsonb_typeof(c->'kinder') = 'array'
                       then array(select jsonb_array_elements_text(c->'kinder')) else '{}' end;
  v_kosten numeric;
  v_km     numeric;
  v_satz   numeric;
  v_quelle text;
  r        jsonb;
begin
  v_von  := v_monat::timestamp at time zone v_tz;
  v_bis  := (v_monat + interval '1 month')::timestamp at time zone v_tz;
  v_svon := (v_monat + interval '1 month' - make_interval(months => coalesce((c->>'satz_monate')::int, 12)))::timestamp
            at time zone v_tz;

  select coalesce(sum(betrag), 0) into v_kosten from fahrtenbuch.kosten
   where auto = v_uauto and art = any(v_uarten) and datum >= v_svon and datum < v_bis;
  select coalesce(sum(km), 0) into v_km from fahrtenbuch.fahrten
   where auto = v_uauto and status in ('fertig', 'pruefen') and end_at >= v_svon and end_at < v_bis;
  if v_km >= coalesce((c->>'mindest_km')::numeric, 300) and v_kosten > 0 then
    v_satz := round(v_kosten / v_km, 4);
    v_quelle := 'berechnet';
  else
    v_satz := coalesce((c->>'ersatz_satz')::numeric, 0.15);
    v_quelle := 'ersatz';
  end if;

  with roh as (
    select person, auto, km from fahrtenbuch.fahrten
     where status in ('fertig', 'pruefen') and end_at >= v_von and end_at < v_bis and km is not null
  ), f as (
    -- Familienfahrten gleichmäßig auf die Kinder verteilen
    select person, auto, km, false as familie from roh where person <> v_fam or cardinality(v_kinder) = 0
    union all
    select k, auto, round(km / cardinality(v_kinder), 1), true from roh, unnest(v_kinder) k
     where person = v_fam and cardinality(v_kinder) > 0
  ), k as (
    select * from fahrtenbuch.kosten where datum >= v_von and datum < v_bis
  ), leute as (
    select person from f union select person from k where person <> v_papa
  ), p as (
    select l.person,
      coalesce((select sum(km) from f where f.person = l.person and f.auto = v_uauto), 0) as km_umlage,
      coalesce((select sum(km) from f where f.person = l.person and f.auto <> v_uauto), 0) as km_andere,
      coalesce((select count(*) from f where f.person = l.person), 0) as fahrten,
      coalesce((select sum(km) from f where f.person = l.person and f.familie), 0) as km_familie,
      coalesce((select sum(betrag) from k where k.person = l.person and k.auto = v_uauto and k.art = any(v_uarten)), 0)
        as bezahlt_umlage,
      -- Ausgaben der Kinder für andere Autos (z. B. Mini laden unterwegs) und für Fixkosten trägt Papa: Gutschrift
      coalesce((select sum(betrag) from k where k.person = l.person
                  and not (k.auto = v_uauto and k.art = any(v_uarten))), 0) as bezahlt_papa_kosten
    from leute l where l.person <> v_papa
  ), p2 as (
    select *, round(v_satz * (km_umlage + km_andere), 2) as anteil from p
  )
  select jsonb_build_object(
    'monat', to_char(v_monat, 'YYYY-MM'),
    'satz', v_satz, 'satz_quelle', v_quelle, 'satz_kosten', v_kosten, 'satz_km', v_km,
    'satz_von', to_char(v_svon at time zone v_tz, 'YYYY-MM-DD'),
    'personen', coalesce((select jsonb_agg(jsonb_build_object(
        'person', person, 'km_umlage', km_umlage, 'km_andere', km_andere, 'fahrten', fahrten, 'anteil', anteil,
        'km_familie', km_familie,
        'bezahlt_umlage', bezahlt_umlage, 'bezahlt_papa_kosten', bezahlt_papa_kosten,
        'saldo', bezahlt_umlage + bezahlt_papa_kosten - anteil) order by person) from p2), '[]'),
    'papa_anteil_andere', coalesce((select round(v_satz * sum(km_andere), 2) from p2), 0),
    'km_andere_kinder', coalesce((select sum(km_andere) from p2), 0),
    'kosten_monat', coalesce((select jsonb_agg(jsonb_build_object('auto', auto, 'art', art, 'betrag', s, 'anzahl', n,
        'person', personen, 'fix', art = any(v_farten), 'umlage', auto = v_uauto and art = any(v_uarten))
        order by auto, art) from (select auto, art, sum(betrag) s, count(*) n, string_agg(distinct person, ', ') personen
        from k group by auto, art) x), '[]'),
    'kosten_12m', coalesce((select jsonb_agg(jsonb_build_object('auto', auto, 'art', art, 'betrag', s,
        'fix', art = any(v_farten)) order by auto, art)
        from (select auto, art, sum(betrag) s from fahrtenbuch.kosten
               where datum >= v_svon and datum < v_bis group by 1, 2) x), '[]'),
    'satz_monate', coalesce((c->>'satz_monate')::int, 12),
    'km_monat', coalesce((select jsonb_object_agg(auto, s) from (select auto, sum(km) s from f group by auto) x), '{}'),
    'pruefen', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'person', person, 'auto', auto,
        'zeit', to_char(coalesce(end_at, start_at) at time zone v_tz, 'DD.MM. HH24:MI'), 'km', km, 'status', status,
        'hinweis', hinweis) order by coalesce(end_at, start_at))
        from fahrtenbuch.fahrten
       where coalesce(end_at, start_at) < v_bis and (
             (status = 'pruefen' and coalesce(end_at, start_at) >= v_von)
          or (status in ('offen', 'warte_km') and coalesce(end_at, start_at) < now() - interval '24 hours'))), '[]')
  ) into r;
  return r;
end
$$;
