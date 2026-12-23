# bao-agent: schreibt jeden Wert aus nas/<gruppe> als Datei nach /mnt/fast/secrets/<gruppe>/<name>.
# Ein Template für alle Gruppen: ein neuer Wert in secrets.yaml braucht hier keine Änderung.
# Dazu die Benutzerdatei von vmauth (vmauth/auth) aus nas/vmauth und obs/ und die Middleware von Traefik (traefik-dynamic/n8n-sso.yml).
# Die Dateien bleiben liegen, wenn OpenBao oder der Agent fehlt. Gelöscht wird nie eine.

log_level = "warn"   # sonst zwei Zeilen je Minute für verteilen.sh

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "/config/agent-role-id"
      secret_id_file_path                 = "/secrets/_bootstrap/nas-agent-secret-id"
      remove_secret_id_file_after_reading = false
    }
  }
}

template_config {
  static_secret_render_interval = "1m"
}

template {
  # Alle Werte in eine Zwischendatei im RAM (/render ist tmpfs): je Zeile "<gruppe> <name> <base64>". verteilen.sh schreibt
  # daraus die einzelnen Dateien und löscht sie wieder. Die Zeit in der ersten Zeile sorgt dafür, dass exec bei jedem
  # Rendern läuft, auch wenn eine Zwischendatei liegen blieb. So werden auch gelöschte Dateien wiederhergestellt. Nicht writeToFile nehmen: das leert jede Datei bei jedem Lauf und schreibt sie neu,
  # ein Dienst könnte sie leer lesen, und bei vollem Dataset bliebe sie leer.
  destination = "/render/werte"
  perms       = "0600"
  contents    = <<-EOT
    # {{ timestamp "unix" }}
    {{- range $g := secrets "nas/metadata/" }}
    {{- with secret (printf "nas/data/%s" $g) }}
    {{- range $k, $v := .Data.data }}
    {{ $g }} {{ $k }} {{ printf "%v" $v | base64Encode }}
    {{- end }}
    {{- end }}
    {{- end }}
  EOT
  exec {
    command = ["sh", "/config/verteilen.sh", "/render/werte", "/secrets"]
    timeout = "30s"
  }
}

template {
  # Benutzerdatei von vmauth (20-observability): Lese-Token von n8n aus nas/vmauth und die Tokens der Aufbauten aus obs/<entwurf>-<aufbau>
  # (Felder cluster, token, optional previous; beide Tokens gelten). Eigenes Template: Fehlt das Recht auf obs/ (403), rendert
  # OpenBao das ganze Template nicht. So bleibt nur diese Datei stehen, alle anderen kommen weiter an.
  # Ohne Mount obs/, ohne Einträge oder ohne nas/vmauth geht es mit dem, was da ist; ganz ohne Benutzer bleibt die alte Datei.
  # vmauth lehnt die ganze Datei ab, wenn ein Benutzer ungültig ist oder ein Token doppelt vorkommt. Deshalb wird nur gelesen,
  # was es laut Liste gibt, ein unvollständiger Eintrag übersprungen und jedes Token nur einmal geschrieben, das von n8n zuerst.
  destination = "/render/vmauth"
  perms       = "0600"
  contents    = <<-EOT
    {{- define "users" }}
    {{- $token := "^[A-Za-z0-9._~+/=-]+$" }}{{ $seen := sprig_dict }}
    {{- range $g := secrets "nas/metadata/" }}{{ if eq $g "vmauth" }}{{ with secret "nas/data/vmauth" }}{{ with .Data.data }}
    {{- $n8n := printf "%v" (index . "n8n-read-token") }}
    {{- if regexMatch $token $n8n }}{{ $_ := sprig_set $seen $n8n true }}
      # n8n: nur lesen
      - bearer_token: {{ $n8n | toJSON }}
        url_map:
          - src_paths: ["/api/v1/query", "/api/v1/query_range", "/api/v1/series", "/api/v1/labels", "/api/v1/label/[^/]+/values"]
            url_prefix: http://victoriametrics:8428
          - src_paths: ["/loki/api/v1/query", "/loki/api/v1/query_range", "/loki/api/v1/labels", "/loki/api/v1/label/[^/]+/values"]
            url_prefix: http://loki:3100
    {{- end }}
    {{- end }}{{ end }}{{ end }}{{ end }}
    {{- range $a := secrets "obs/metadata/" }}{{ if regexMatch "^[A-Za-z0-9._-]+$" $a }}
    {{- /* Eine gelöschte Version hielte das ganze Template an: erst in den Metadaten nachsehen. */}}
    {{- with secret (printf "obs/metadata/%s" $a) }}{{ with index .Data.versions (printf "%v" .Data.current_version) }}{{ if and (not .destroyed) (not .deletion_time) }}
    {{- with secret (printf "obs/data/%s" $a) }}{{ $data := .Data.data }}{{ if $data.cluster }}
    {{- range $field := sprig_list "token" "previous" }}{{ $t := printf "%v" (index $data $field) }}
    {{- if and (index $data $field) (regexMatch $token $t) (not (sprig_hasKey $seen $t)) }}{{ $_ := sprig_set $seen $t true }}
      # {{ $a }}: nur schreiben, das Label cluster setzt vmauth
      - bearer_token: {{ $t | toJSON }}
        max_concurrent_requests: 8
        url_map:
          - src_paths: ["/api/v1/write"]
            url_prefix: {{ printf "http://vm-labor:8428/?extra_label=cluster=%s" (urlquery $data.cluster) | toJSON }}
          - src_paths: ["/loki/api/v1/push"]
            url_prefix: http://loki:3100
    {{- end }}{{ end }}
    {{- end }}{{ end }}
    {{- end }}{{ end }}{{ end }}
    {{- end }}{{ end }}
    {{- end }}# {{ timestamp "unix" }}
    {{- with executeTemplate "users" }}
    vmauth auth {{ printf "users:%s\n" . | base64Encode }}
    {{- end }}
  EOT
  exec {
    command = ["sh", "/config/verteilen.sh", "/render/vmauth", "/secrets"]
    timeout = "30s"
  }
}

template {
  # Datei für den File-Provider von Traefik (00-traefik): die Middleware mit dem geheimen Header vor n8n (13-n8n). Als Label stünde
  # der Wert in `docker inspect`. `with .Data.data` ist nötig: Bei einer zerstörten Version ist es leer, und ein Fehler hier hielte alle Templates an. Eigener Ordner, damit Traefik nichts anderes als Konfiguration liest.
  destination = "/render/traefik"
  perms       = "0600"
  contents    = <<-EOT
    # {{ timestamp "unix" }}
    {{- range $g := secrets "nas/metadata/" }}{{ if eq $g "traefik" }}{{ with secret "nas/data/traefik" }}{{ with .Data.data }}{{ with index . "n8n-sso-secret" }}
    traefik-dynamic n8n-sso.yml {{ printf "http:\n  middlewares:\n    n8n-sso-secret:\n      headers:\n        customRequestHeaders:\n          X-N8n-Sso-Secret: %s\n" (. | toJSON) | base64Encode }}
    {{- end }}{{ end }}{{ end }}{{ end }}{{ end }}
  EOT
  exec {
    command = ["sh", "/config/verteilen.sh", "/render/traefik", "/secrets"]
    timeout = "30s"
  }
}
