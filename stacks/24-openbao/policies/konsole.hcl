# AppRole konsole: Zugänge je Aufbau anlegen, erneuern und widerrufen. Kein Recht auf nas/, Policies und andere Rollen.
path "sys/mounts"            { capabilities = ["read"] }
path "sys/mounts/clusters/*" {
  capabilities       = ["create", "read", "update", "delete"]
  allowed_parameters = { "type" = ["kv"], "options" = [] }
}
path "clusters/*"            { capabilities = ["create", "read", "update", "delete", "list"] }
path "auth/approle/role"     { capabilities = ["list"] }
path "auth/approle/role/build-*" {
  capabilities       = ["create", "read", "update", "delete", "list"]
  # Nur diese Felder: das alte Feld "policies" käme sonst an der Sperre vorbei.
  # token_max_ttl muss dabei sein: ohne sie ließe sich ein altes Token nach dem Erneuern immer weiter verlängern.
  allowed_parameters = { "token_policies" = ["build", ["build"]], "token_ttl" = [], "token_max_ttl" = [], "secret_id_ttl" = [], "role_id" = [], "secret_id_accessor" = [] }
}
path "obs/data/*"      { capabilities = ["create", "read", "update"] }
path "obs/metadata"    { capabilities = ["list"] }
path "obs/metadata/*"  { capabilities = ["read", "list", "delete"] }
path "konsole/data/*"  { capabilities = ["create", "read", "update"] }
path "labor/data/*"    { capabilities = ["read"] }
