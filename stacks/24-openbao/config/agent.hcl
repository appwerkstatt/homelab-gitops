# bao-agent: schreibt jeden Wert aus nas/<gruppe> als Datei nach /mnt/fast/secrets/<gruppe>/<name>.
# Ein Template für alle Gruppen: ein neuer Wert in secrets.yaml braucht hier keine Änderung.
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
  # Alle Werte in eine Zwischendatei: je Zeile "<gruppe> <name> <base64>". verteilen.sh schreibt daraus die einzelnen
  # Dateien und löscht sie wieder. Nicht writeToFile nehmen: das leert jede Datei bei jedem Lauf und schreibt sie neu,
  # ein Dienst könnte sie leer lesen, und bei vollem Dataset bliebe sie leer.
  destination = "/secrets/_agent/werte"
  perms       = "0600"
  contents    = <<-EOT
    {{- range $g := secrets "nas/metadata/" }}
    {{- with secret (printf "nas/data/%s" $g) }}
    {{- range $k, $v := .Data.data }}
    {{ $g }} {{ $k }} {{ printf "%v" $v | base64Encode }}
    {{- end }}
    {{- end }}
    {{- end }}
  EOT
  exec {
    command = ["sh", "/config/verteilen.sh", "/secrets"]
    timeout = "30s"
  }
}
