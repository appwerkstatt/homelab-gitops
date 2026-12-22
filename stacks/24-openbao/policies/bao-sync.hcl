# AppRole bao-sync: schreibt 1Password -> OpenBao. Kein delete: der Sync löscht nie.
path "nas/data/*"   { capabilities = ["create", "read", "update"] }
path "labor/data/*" { capabilities = ["create", "read", "update"] }
