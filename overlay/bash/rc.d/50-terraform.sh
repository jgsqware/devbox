# devbox — tf : terraform, avec plan/apply/destroy affichés en direct par planwalk.
# Les options globales avant la sous-commande (ex. -chdir=infra) sont conservées.
# Sans planwalk installé, tf se comporte comme terraform.
tf() {
  local pre=()
  while [[ $# -gt 0 && $1 == -* ]]; do pre+=("$1"); shift; done
  case "$1" in
    plan|apply|destroy)
      if command -v planwalk >/dev/null 2>&1; then
        terraform "${pre[@]}" "$1" -json "${@:2}" | planwalk --live
        return "${PIPESTATUS[0]}"
      fi
      terraform "${pre[@]}" "$@" ;;
    *) terraform "${pre[@]}" "$@" ;;
  esac
}
