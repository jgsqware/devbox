# devbox — claude-preflight: dev (personal products, fleet operations).

checks_dev() {
  check "GitLab gitlab.com (glab)" "glab auth login --hostname gitlab.com" 6 '
    out=$(glab auth status --hostname gitlab.com 2>&1)
    grep -q "Logged in to gitlab.com" <<< "$out" && { echo "connecté"; exit 0; }
    grep -q 401 <<< "$out" && echo "jeton refusé (401)" || echo "non connecté"; exit 1'

  check "1Password (op)" "op signin, ou recharger le shell (OP_SERVICE_ACCOUNT_TOKEN)" 6 '
    op whoami >/dev/null 2>&1 && echo "connecté" || { echo "non connecté"; exit 1; }'

  # Peers that deploys and backups need: an offline one blocks a deploy later.
  check "Machines du tailnet" "allumer la machine ou vérifier sa connexion Tailscale" 4 '
    off=$(tailscale status --json 2>/dev/null | jq -r "[.Peer[] | select(.HostName | test(\"^(node2|jgsquare-nas|juliens-mac-mini)$\")) | select(.Online | not) | .HostName] | join(\", \")")
    [[ -z $off ]] && echo "node2, NAS et Mac mini en ligne" || { echo "hors ligne : $off"; exit 1; }'

  check "SSH node2" "tailscale ssh node2, ou vérifier la règle ACL dans rack/tailscale/policy.hujson" 6 '
    ssh -o BatchMode=yes -o ConnectTimeout=4 node2 true 2>/dev/null && echo "accessible" || { echo "SSH refusé ou injoignable"; exit 1; }'
}
