# bao-agent: schreibt jeden Wert aus nas/<gruppe> als Datei nach /mnt/fast/secrets/<gruppe>/<name>.
# Ein Template für alle Gruppen: ein neuer Wert in secrets.yaml braucht hier keine Änderung.
# Die Dateien bleiben liegen, wenn OpenBao oder der Agent fehlt. Gelöscht wird nie etwas.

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
  # Übersicht aller geschriebenen Dateien (nur Namen); die Werte schreibt writeToFile (0444, ohne Zeilenumbruch am Ende).
  # Erreichbar sind sie trotzdem nur für root und die eingebundenen Container: /mnt/fast/secrets selbst ist 0700.
  destination = "/secrets/_agent/dateien.txt"
  perms       = "0600"
  contents    = <<-EOT
    {{- range $g := secrets "nas/metadata/" }}
    {{- with secret (printf "nas/data/%s" $g) }}
    {{- range $k, $v := .Data.data }}
    {{- $v | writeToFile (printf "/secrets/%s/%s" $g $k) "" "" "0444" }}
    {{ $g }}/{{ $k }}
    {{- end }}
    {{- end }}
    {{- end }}
  EOT
}
