# Realm Reconcile (keycloak-config-cli)

`AppsFab-realm.json` is applied to the **running** Keycloak by the one-shot
`keycloak-config-cli` (kcc) service in `compose.yaml`, on every Arcane (re)deploy of this
stack. This is what makes the realm genuine config-as-code. `--import-realm` on the `keycloak`
service still seeds an **empty** DB (disaster recovery); kcc owns every change after that.

## kcc service account (one-time, before the first deploy)

kcc authenticates to Keycloak as a dedicated **master-realm service account** (client-credentials
grant) — not a human login, not the bootstrap admin (the `KC_BOOTSTRAP_ADMIN_*` vars name a user
that doesn't exist in the migrated DB). Create it once, logged into the admin console as the
master admin (`christian`):

1. Realm **master** → **Clients → Create client**: Client ID `keycloak-config-cli`, type OpenID
   Connect; **Client authentication ON**, **Service account roles ON** (Standard flow / Direct
   access grants can be OFF).
2. The new client → **Service account roles → Assign role** → "Filter by realm roles" → assign
   **`admin`** (master super-admin role; lets kcc manage the AppsFab realm).
3. **Client scopes** tab → **Add client scope** → `kc-admin-api` as **Default**. Since Keycloak 26.8.2 the admin API
   answers a token without this scope with 401, and kcc fails with `HTTP 401 Unauthorized`.
4. **Credentials** tab → copy the **Client secret**.
5. Put that value into 1Password, item `homelab-keycloak`, field `kcc-client-secret`. `bao-sync` copies it to OpenBao within
   15 minutes, `bao-agent` writes it to `/mnt/fast/secrets/keycloak-config/kcc-client-secret`, kcc reads it from there.

Compose wires this via `KEYCLOAK_GRANTTYPE=client_credentials`,
`KEYCLOAK_CLIENTID=keycloak-config-cli`, `KEYCLOAK_LOGINREALM=master`; the start command sets `KEYCLOAK_CLIENTSECRET`.

## Client secrets

**1Password is the source of truth** (vault `AppsFab`). `bao-sync` copies the values to OpenBao, `bao-agent` writes one file per
value to `/mnt/fast/secrets/keycloak-config/` (`stacks/24-openbao/config/secrets.yaml`, group `keycloak-config`; see
`docs/dienste/openbao.md`). The start command of kcc in `compose.yaml` turns them into the variables that `$(env:VAR)` in the
realm JSON refers to. A missing or empty file aborts kcc before it touches the realm.

> **Every client the realm gains needs three lines:** the value in `secrets.yaml`, the variable in the start command of kcc,
> and `$(env:VAR)` in the realm JSON. A variable that the start command does not set makes kcc abort with
> `Cannot resolve variable`. The value has to be on the NAS **before** kcc runs: merge `secrets.yaml` first, or
> restart kcc after the next `bao-sync` run.

> **Forgejo wrinkle:** Forgejo's OIDC secret is **not** read from env at runtime — it was applied
> once via `forgejo admin auth add-oauth ... --secret '<value>'` and lives in `gitea.db`. Use the
> **same** value as 1Password `homelab-forgejo/oidc-client-secret` there. To rotate it later, change it in 1Password
> (kcc → realm, on its next run) **and** re-run Forgejo's `update-oauth` with the new value.

## How a change reconciles

**Every realm change is two edits in one commit:** the `realm/AppsFab-realm.json` change itself,
**and** a bump of `KCC_REALM_REV` in `compose.yaml` (`"1"` → `"2"` → …). Then commit → push →
Arcane redeploys → the `keycloak-config-cli` container re-runs, waits for Keycloak, applies the
realm, exits `0`.

> **Why the rev bump is required.** A realm-only file edit may not reconcile on its own: Compose
> does not recreate an unchanged exited one-shot, and does not hash bind-mounted file contents,
> so kcc would not re-run; and depending on Arcane's watch scope, a `realm/`-only change might not
> even trigger a redeploy. Bumping `KCC_REALM_REV` solves both — it changes the kcc container
> config (Compose recreates → kcc re-runs) and changes `compose.yaml` (Arcane definitely
> redeploys). kcc itself ignores the variable.

## Managed mode (what kcc will and won't delete)

Defaults are `import.managed.client=full` **with** `import.remote-state.enabled=true`. kcc
deletes only resources **it previously created** that are now absent from the realm JSON. It
does **not** touch the `master` realm, the bootstrap admin, or clients created outside kcc
(e.g. by `--import-realm` or by hand). Net effect for us: the realm JSON is authoritative for
clients kcc manages; a client you add by hand and never commit is left alone, but should be
committed to avoid drift.

## Gate tests (run on the NAS after deploy)

```bash
# kcadm login as the kcc service account (reused below); secret = /mnt/fast/secrets/keycloak-config/kcc-client-secret
docker exec keycloak-keycloak-1 /opt/keycloak/bin/kcadm.sh config credentials \
  --server http://localhost:8080 --realm master \
  --client keycloak-config-cli --secret "$(cat /mnt/fast/secrets/keycloak-config/kcc-client-secret)"

# G1 reconcile: change displayName in the JSON + bump KCC_REALM_REV, redeploy, then:
docker exec keycloak-keycloak-1 /opt/keycloak/bin/kcadm.sh get realms/AppsFab --fields displayName

# G2 no placeholders: each client's live secret equals the file (spot-check grafana)
gid=$(docker exec keycloak-keycloak-1 /opt/keycloak/bin/kcadm.sh get clients -r AppsFab \
        -q clientId=grafana --fields id --format csv --noquotes)
docker exec keycloak-keycloak-1 /opt/keycloak/bin/kcadm.sh get clients/$gid/client-secret \
  -r AppsFab --fields value --format csv --noquotes   # must equal /mnt/fast/secrets/keycloak-config/grafana-client-secret

# G4 idempotency: inspect the one-shot container's logs/exit on two consecutive redeploys
docker logs keycloak-keycloak-config-cli-1 2>&1 | tail -20   # expect "updated"/"unchanged", no "created", exit 0
```

`G3 reconstitution` (destructive): `kcadm.sh delete realms/AppsFab` → redeploy stack → realm
returns complete; one OIDC login (e.g. Grafana) succeeds.

## Rollback

Comment out the `keycloak-config-cli` service in `compose.yaml` and redeploy. The realm in the
DB is untouched; you simply stop reconciling. (The literal `$(env:...)` placeholders only ever
exist in git, never in the DB, so there is nothing to clean up.)
