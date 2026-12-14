# devbox — claude-preflight: iba (CI, GitLab and observability mission).

checks_iba() {
  check "GitLab gitee.sw.goiba.net (glab)" "glab auth login --hostname gitee.sw.goiba.net" 6 '
    out=$(glab auth status --hostname gitee.sw.goiba.net 2>&1)
    grep -q "Logged in to gitee.sw.goiba.net" <<< "$out" && { echo "connecté"; exit 0; }
    grep -q 401 <<< "$out" && echo "jeton refusé ou révoqué (401)" || echo "non connecté"; exit 1'

  check "Réseau IBA" "vérifier le VPN ou le réseau de l'entreprise" 5 '
    code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 4 https://gitee.sw.goiba.net/users/sign_in)
    [[ $code =~ ^[23] ]] && echo "gitee joignable" || { echo "gitee injoignable (HTTP $code)"; exit 1; }'

  check "Jeton Jira" "remettre le jeton dans ~/.config/jira-token" 2 '
    [[ -s ~/.config/jira-token ]] && echo "présent" || { echo "absent ou vide"; exit 1; }'

  # Tokens for TeamCity, SonarQube and Jira come from 1Password: without it,
  # API calls fail with 401 later in the session.
  check "1Password (op)" "recharger le shell (rc.d 95-local-sa.sh), puis relancer claude" 6 '
    op whoami >/dev/null 2>&1 && echo "connecté" || { echo "non connecté dans ce shell"; exit 1; }'

  check "SSH TeamCity et SonarQube" "vérifier ~/.ssh/config (hôtes teamcity, sonar) et la clé" 8 '
    bad=""
    for h in teamcity sonar; do ssh -o BatchMode=yes -o ConnectTimeout=4 "$h" true 2>/dev/null || bad="$bad $h"; done
    [[ -z $bad ]] && echo "teamcity et sonar accessibles" || { echo "injoignable :$bad"; exit 2; }'
}
