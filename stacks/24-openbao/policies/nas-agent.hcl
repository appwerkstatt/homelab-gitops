# AppRole nas-agent: bao-agent liest alle Werte der NAS-Dienste und schreibt sie als Dateien.
path "nas/data/*"     { capabilities = ["read"] }
path "nas/metadata"   { capabilities = ["list"] }
path "nas/metadata/*" { capabilities = ["read", "list"] }
