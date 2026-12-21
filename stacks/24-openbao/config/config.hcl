# OpenBao: Server-Konfiguration und Self-Init (einmal beim ersten Start; Spec Secrets-E1, Abschnitt 6).
# Werte kommen als Compose-Secrets aus der Arcane-Env (/run/secrets/...), nie aus dieser Datei.
ui = true
api_addr     = "https://bao.lab.appsfab.org"
cluster_addr = "http://127.0.0.1:8201"
disable_mlock = true

# TLS endet an Traefik; der Port ist nur im Netz edge-openbao erreichbar.
listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

storage "raft" {
  path    = "/openbao/file"
  node_id = "nas"
}

# Schlüssel = 32 Byte als 64 Hex-Zeichen (openssl rand -hex 32), als Datei aus dem Compose-Secret.
# Beim Wechsel des Schlüssels current_key_id ändern (Format <YYYYMMDD>-<n>) und den alten als previous_key eintragen.
seal "static" {
  current_key_id = "20261221-1"
  current_key    = "file:///run/secrets/unseal-key"
}

# Audit-Device: file nach stdout, Loki sammelt es mit den anderen Container-Logs.
# Als Konfigurations-Stanza: OpenBao >= 2.3.2 lehnt das Anlegen per API (auch per Self-Init) ab
# (unsafe_allow_api_audit_creation = false, bleibt so).
audit "file" "stdout" {
  description = "Audit-Log nach stdout (Loki)"
  options {
    file_path = "stdout"
  }
}

initialize "labor" {
  # KV v2 für die Labor-Secrets.
  request "kv" {
    operation = "update"
    path      = "sys/mounts/labor"
    data      = { type = "kv", options = { version = "2" } }
  }

  request "policy-lesen" {
    operation = "update"
    path      = "sys/policies/acl/labor-lesen"
    data      = { policy = "path \"labor/data/*\" { capabilities = [\"read\"] }\npath \"labor/metadata/*\" { capabilities = [\"read\", \"list\"] }\n" }
  }
  request "policy-admin" {
    operation = "update"
    path      = "sys/policies/acl/labor-admin"
    data      = { policy = "path \"*\" { capabilities = [\"create\", \"read\", \"update\", \"delete\", \"list\", \"sudo\"] }\n" }
  }
  request "policy-raft-snapshot" {
    operation = "update"
    path      = "sys/policies/acl/raft-snapshot"
    data      = { policy = "path \"sys/storage/raft/snapshot\" { capabilities = [\"read\"] }\n" }
  }

  # AppRole: labor-cluster (ESO in den Labor-Clustern) und backup (nächtlicher Snapshot).
  request "approle" {
    operation = "update"
    path      = "sys/auth/approle"
    data      = { type = "approle" }
  }
  request "role" {
    operation = "update"
    path      = "auth/approle/role/labor-cluster"
    data      = { token_policies = ["labor-lesen"], token_ttl = "1h", secret_id_ttl = "0" }
  }
  request "role-id" {
    operation = "update"
    path      = "auth/approle/role/labor-cluster/role-id"
    data      = { role_id = "labor-cluster" }
  }
  request "secret-id" {
    operation = "update"
    path      = "auth/approle/role/labor-cluster/custom-secret-id"
    data      = { secret_id = { eval_type = "string", eval_source = "file", path = "/run/secrets/labor-secret-id" } }
  }
  request "backup-role" {
    operation = "update"
    path      = "auth/approle/role/backup"
    data      = { token_policies = ["raft-snapshot"], token_ttl = "5m", secret_id_ttl = "0" }
  }
  request "backup-role-id" {
    operation = "update"
    path      = "auth/approle/role/backup/role-id"
    data      = { role_id = "backup" }
  }
  request "backup-secret-id" {
    operation = "update"
    path      = "auth/approle/role/backup/custom-secret-id"
    data      = { secret_id = { eval_type = "string", eval_source = "file", path = "/run/secrets/backup-secret-id" } }
  }

  # Login für Christian: OIDC gegen Keycloak (Client openbao, Realm wie Grafana), nur preferred_username = christian.
  request "oidc" {
    operation = "update"
    path      = "sys/auth/oidc"
    data      = { type = "oidc" }
  }
  request "oidc-config" {
    operation = "update"
    path      = "auth/oidc/config"
    data = {
      oidc_discovery_url = "https://auth.appsfab.org/realms/AppsFab"
      oidc_client_id     = "openbao"
      oidc_client_secret = { eval_type = "string", eval_source = "file", path = "/run/secrets/oidc-client-secret" }
      default_role       = "admin"
    }
  }
  request "oidc-role-admin" {
    operation = "update"
    path      = "auth/oidc/role/admin"
    data = {
      role_type             = "oidc"
      user_claim            = "preferred_username"
      bound_claims          = { preferred_username = "christian" }
      allowed_redirect_uris = ["https://bao.lab.appsfab.org/ui/vault/auth/oidc/oidc/callback"]
      token_policies        = ["labor-admin"]
    }
  }
  # Kein Probe-Eintrag: labor/labor-probe legt Christian im Gate an.
}
