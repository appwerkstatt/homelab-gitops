# AppRole nas-agent: bao-agent liest alle Werte der NAS-Dienste und schreibt sie als Dateien.
path "nas/data/*"     { capabilities = ["read"] }
path "nas/metadata"   { capabilities = ["list"] }
path "nas/metadata/*" { capabilities = ["read", "list"] }
# Monitoring-Token je Aufbau, für die Benutzerdatei von vmauth
path "obs/data/*"     { capabilities = ["read"] }
path "obs/metadata"   { capabilities = ["list"] }
path "obs/metadata/*" { capabilities = ["read", "list"] }
