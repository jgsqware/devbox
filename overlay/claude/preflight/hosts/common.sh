# devbox — claude-preflight: checks shared by every box.
# Each check: check <name> <fix hint> <timeout s> <bash code>; exit 0 OK, 1 problem, 2 warning.

checks_common() {
  check "Tailscale" "sudo tailscale up" 4 '
    s=$(tailscale status --json 2>/dev/null | jq -r .BackendState)
    echo "$s"; [[ $s == Running ]]'

  check "DNS" "vérifier /etc/resolv.conf (nameserver)" 4 '
    getent hosts github.com >/dev/null && echo "github.com résolu" || { echo "github.com ne se résout pas"; exit 1; }'

  check "Disque /" "devbox-cleanup, ou supprimer les core dumps et les gros caches" 3 '
    p=$(df --output=pcent / | tail -1 | tr -dc 0-9); echo "${p} % utilisé"
    ((p >= 95)) && exit 1; ((p >= 85)) && exit 2; exit 0'

  check "Mémoire" "fermer les sessions ou processus lourds (Whisper, scans git)" 3 '
    a=$(awk "/MemAvailable/ {printf \"%.1f\", \$2/1048576}" /proc/meminfo); echo "${a} Go disponibles"
    awk -v a="$a" "BEGIN { exit (a < 0.8) ? 1 : (a < 1.5) ? 2 : 0 }"'

  check "Core dumps" "les supprimer : rm ~/core.* (et les retirer de git s'\''ils sont commités)" 3 '
    n=$(find "$HOME" -maxdepth 3 -type f -name "core.[0-9]*" -size +50M 2>/dev/null | wc -l)
    ((n == 0)) && { echo "aucun"; exit 0; }
    echo "$n fichier(s) core de plus de 50 Mo dans ~"; exit 2'

  check "GitHub (gh)" "gh auth login" 5 '
    gh auth status >/dev/null 2>&1 && echo "connecté" || { echo "non connecté"; exit 2; }'
}
