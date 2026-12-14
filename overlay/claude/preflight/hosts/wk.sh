# devbox — claude-preflight: wk (AWS platform mission).

checks_wk() {
  # The SSO token of the wkmastersso session: every AWS profile depends on it.
  check "AWS SSO (wkmastersso)" "aws sso login --sso-session wkmastersso --use-device-code" 4 '
    exp=$(for f in ~/.aws/sso/cache/*.json; do
            jq -r "select(.accessToken != null and (.startUrl // \"\" | test(\"wkmastersso\"))) | .expiresAt" "$f" 2>/dev/null
          done | sort | tail -1)
    [[ -z $exp ]] && { echo "aucune session SSO"; exit 1; }
    left=$(( $(date -d "$exp" +%s) - $(date +%s) ))
    ((left <= 0)) && { echo "expirée le $(date -d "$exp" "+%d/%m %H:%M")"; exit 1; }
    echo "valide encore $((left / 3600)) h $(((left % 3600) / 60)) min"
    ((left < 3600)) && exit 2; exit 0'

  check "GitLab gitlab.com (glab)" "glab auth login --hostname gitlab.com" 6 '
    out=$(glab auth status --hostname gitlab.com 2>&1)
    grep -q "Logged in to gitlab.com" <<< "$out" && { echo "connecté"; exit 0; }
    grep -q 401 <<< "$out" && echo "jeton refusé (401)" || echo "non connecté"; exit 1'

  check "1Password (op)" "op signin" 6 '
    op whoami >/dev/null 2>&1 && echo "connecté" || { echo "non connecté"; exit 2; }'

  # Commits are signed: a locked or absent key fails at the first commit.
  check "Signature GPG" "gpg --card-status, ou débloquer l'agent : echo test | gpg --clearsign" 4 '
    [[ $(git config --get commit.gpgsign) == true ]] || { echo "signature non exigée"; exit 0; }
    key=$(git config --get user.signingkey)
    gpg --list-secret-keys ${key:+"$key"} >/dev/null 2>&1 && echo "clé présente" || { echo "clé de signature introuvable"; exit 1; }'
}
