#!/usr/bin/env bash
# devbox/bootstrap.sh — provisionne un poste headless « omarchy-flavored »
# sur un Arch NU (WSL, Incus, VM, conteneur). N'installe JAMAIS la distro
# Omarchy : on ajoute son dépôt pacman public et on picore.
#
# Réf. : meta/analyses/analyse-forge-par-client-et-baux.md §10 et §11
#
# Se lance indifféremment :
#   · en ROOT   → crée l'utilisateur, prépare WSL, puis se relance en son nom
#   · en USER   → enchaîne directement l'installation
#
# Idempotent : rejouable autant de fois que voulu.

set -euo pipefail

# Hôte macOS (MacBook Air, Mac mini) : même shell, autre script.
[[ "$(uname -s)" == Darwin ]] && exec "$(dirname "${BASH_SOURCE[0]}")/macos/bootstrap.sh" "$@"

VERSION="0.3.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"

# ---------------------------------------------------------------- réglages --
DEVBOX_USER="${DEVBOX_USER:-jgsqware}"
OMARCHY_CHANNEL="${OMARCHY_CHANNEL:-stable}"          # stable | rc | edge
OMARCHY_REPO_URL="https://pkgs.omarchy.org/${OMARCHY_CHANNEL}/\$arch"
OMARCHY_GIT="${OMARCHY_GIT:-https://github.com/omacom/omarchy.git}"
OMARCHY_HOME="${OMARCHY_PATH:-$HOME/.local/share/omarchy}"
THEME="${DEVBOX_THEME:-tokyo-night}"
LOCALES="${DEVBOX_LOCALES:-en_US.UTF-8 fr_BE.UTF-8}"   # 1re = LANG par défaut
CLAUDE_EMAIL="${CLAUDE_EMAIL:-kdhckrvddf@privaterelay.appleid.com}"   # étape cli-auth
START_DIR="${DEVBOX_START_DIR:-}"                      # vide = $HOME ; "keep" = off
TS_HOSTNAME="${DEVBOX_HOSTNAME:-$(hostname -s 2>/dev/null || echo devbox)}"
HOSTNAME_SET=0                                         # 1 = hostname demandé explicitement
[[ -n "${DEVBOX_HOSTNAME:-}" ]] && HOSTNAME_SET=1
ARCH="$(uname -m)"                                     # [omarchy] ne publie omarchy-keyring/
                                                        # omarchy-nvim/yay qu'en x86_64

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/devbox"
BACKUP_DIR="$STATE_DIR/backup/$(date +%Y%m%d-%H%M%S)"
PKG_FILE="$SCRIPT_DIR/packages.txt"
# Unique exception au "zéro AUR" de packages.txt (voir do_packages) — jamais
# dans packages.txt lui-même, qui reste strictement pacman officiel (sur quoi
# repose le check verify "paquets manquants").
AUR_PACKAGES=(worktrunk-bin tuios-bin chrome-remote-desktop ccusage gcx-bin aws-session-manager-plugin ttyms)
OVERLAY_DIR="$SCRIPT_DIR/overlay"
RC_D="${XDG_CONFIG_HOME:-$HOME/.config}/devbox/rc.d"
# couche privée (hôtes internes…) : dépôt git séparé, jamais publié — voir sync_private
PRIVATE_REPO="${DEVBOX_PRIVATE_REPO:-node2:git/devbox-private.git}"
PRIVATE_DIR="${DEVBOX_PRIVATE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/devbox/private}"

# ~/.local/bin n'est ajouté au PATH que par rc.d (shells interactifs) : lancé
# en non interactif (sync-fleet, `bash -lc`), le script ne verrait pas ce
# qu'il y installe lui-même (wt en fallback GitHub) et le signalerait absent.
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac

STEPS=(user prereq repo packages locale hostname skel vendor shell theme tailscale cli-auth claude-plugins moshi cleanup memcaps hooks verify)
DRY_RUN=0
FORCE_SKEL=0
FORCE_FULL=0
IS_OMARCHY=0                                           # posé par detect_omarchy
OMARCHY_WHY=""
# étapes qui ÉCRASENT ce qu'un vrai Omarchy gère lui-même (locale, /etc/skel,
# moteur ~/.local/share/omarchy, bashrc/starship/lazygit/btop/git, thème actif)
OMARCHY_PROTECTED=(locale skel vendor shell theme)
# rc.d déposés MÊME sur un vrai Omarchy (do_shell_light) : ne touchent à rien d'Omarchy
OMARCHY_SAFE_RC=(30-atuin.sh 30-remote.sh 50-aliases.sh 50-clip.sh 50-git.sh 50-worktrunk.sh 90-private.sh)
WITH_TAILSCALE=1                                      # actif par défaut — --no-tailscale pour désactiver
WITH_SOCKS5=0                                         # opt-in — --with-socks5 pour exposer un proxy SOCKS5 sur la tailnet
SOCKS5_PORT="${DEVBOX_SOCKS5_PORT:-1080}"
WITH_SOCKS5_LOCAL=0                                   # opt-in — --with-socks5-local : proxy SOCKS5 sur 127.0.0.1 → tailnet (Mac sous OrbStack)
SOCKS5_LOCAL_PORT="${DEVBOX_SOCKS5_LOCAL_PORT:-1080}"
SOCKS5_RELAY_UPSTREAM=""                              # opt-in — --with-socks5-relay <hôte:port> : relais TCP 127.0.0.1 → SOCKS5 distant (Mac sous OrbStack)
SOCKS5_RELAY_PORT="${DEVBOX_SOCKS5_RELAY_PORT:-1081}"
LIVESYNC_URL=""                                       # opt-in — --with-livesync-relay <https://…> (relais Obsidian LiveSync)
LIVESYNC_PORT="${DEVBOX_LIVESYNC_PORT:-5984}"
WITH_REX=1                                            # actif par défaut — --no-rex : pas de serveur Rex joignable sur la tailnet
REX_PORT="${DEVBOX_REX_PORT:-7297}"
MEMCAPS_HOSTS=(dev devmac)                            # étape memcaps : SEULEMENT ces hôtes (hostname -s), plan #fvr63b
SUDO_NOPASSWD=0
NO_REEXEC=0
ROOT_MODE=0
SKIP_LIST=""
FROM_STEP=""
ONLY_STEP=""

# ------------------------------------------------------------------- sortie --
if [[ -t 1 ]]; then
  B=$'\033[1m'; R=$'\033[0m'; DIM=$'\033[2m'
  RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; BLU=$'\033[34m'
else
  B=""; R=""; DIM=""; RED=""; GRN=""; YEL=""; BLU=""
fi

step() { printf '\n%s┌─ %s %s%s\n' "$B$BLU" "$1" "$2" "$R"; }
ok()   { printf '  %s✅%s %s\n' "$GRN" "$R" "$*"; }
warn() { printf '  %s⚠️ %s %s\n' "$YEL" "$R" "$*"; }
die()  { printf '\n  %s🔴 %s%s\n\n' "$RED$B" "$*" "$R" >&2; exit 1; }
skip() { printf '  %s🅿️  %s%s\n' "$DIM" "$*" "$R"; }
info() { printf '  %s·%s %s\n' "$DIM" "$R" "$*"; }

run() {
  if (( DRY_RUN )); then printf '  %s$ %s%s\n' "$DIM" "$*" "$R"; return 0; fi
  "$@"
}
# idem mais pour une ligne shell complète (pipes, redirections, heredocs)
runsh() {
  if (( DRY_RUN )); then printf '  %s$ %s%s\n' "$DIM" "$1" "$R"; return 0; fi
  bash -c "$1"
}
# exécute en root : direct si on EST root, via sudo sinon
asroot() {
  if (( ROOT_MODE )); then run "$@"; else run sudo "$@"; fi
}
asrootsh() {
  if (( DRY_RUN )); then printf '  %s$ %s%s\n' "$DIM" "$1" "$R"; return 0; fi
  if (( ROOT_MODE )); then bash -c "$1"; else sudo bash -c "$1"; fi
}

has()      { command -v "$1" >/dev/null 2>&1; }
# 0 = fichiers identiques. cmp (diffutils) n'existe pas sur une Arch nue :
# on retombe sur une somme de contrôle, puis sur "toujours différents".
same_file() {
  [[ -e "$1" && -e "$2" ]] || return 1
  if has cmp;      then cmp -s "$1" "$2"
  elif has diff;   then diff -q "$1" "$2" >/dev/null 2>&1
  elif has sha256sum; then [[ "$(sha256sum <"$1")" == "$(sha256sum <"$2")" ]]
  elif has md5sum;    then [[ "$(md5sum    <"$1")" == "$(md5sum    <"$2")" ]]
  else return 1
  fi
}
is_wsl()   { grep -qiE '(microsoft|wsl)' /proc/version 2>/dev/null; }

# Vrai Omarchy (distro installée) vs Arch nu que devbox habille : sur le
# premier, le moteur, /etc/skel, bashrc, thème et locale sont déjà gérés par
# Omarchy et par omarchy-update — les écraser casse la machine. Signaux :
# kernel *-omarchy, paquet `omarchy` (jamais installé par devbox, cf. README),
# /usr/share/omarchy, ou un checkout complet (install/ est exclu du
# sparse-checkout de devbox, donc absent d'un moteur vendoré).
detect_omarchy() {
  local why=""
  if [[ "$(uname -r)" == *omarchy* ]]; then why="kernel $(uname -r)"
  elif pacman -Qq omarchy >/dev/null 2>&1; then why="paquet omarchy installé"
  elif [[ -d /usr/share/omarchy ]]; then why="/usr/share/omarchy présent"
  elif [[ -d "$OMARCHY_HOME/install" ]]; then why="checkout complet dans $OMARCHY_HOME"
  fi
  if [[ -n "$why" ]]; then IS_OMARCHY=1; OMARCHY_WHY="$why"; fi
}
# 0 = cette étape est à sauter (ou à réduire) sur un vrai Omarchy
omarchy_guarded() {
  (( IS_OMARCHY )) && ! (( FORCE_FULL )) || return 1
  local x
  for x in "${OMARCHY_PROTECTED[@]}"; do [[ "$x" == "$1" ]] && return 0; done
  return 1
}
stamped()  { [[ -f "$STATE_DIR/stamp.$1" ]]; }
stamp()    { (( DRY_RUN )) || { mkdir -p "$STATE_DIR"; date -Iseconds > "$STATE_DIR/stamp.$1"; }; }

# pacman construit toujours <server>/<nom-de-section>.db : impossible de faire
# pointer un dépôt nommé "omarchy-any" sur le omarchy.db distant (404 garanti).
# Pour un paquet [omarchy] ARCH=any absent de l'arbre local (Omarchy ne les
# mirrore que sous x86_64 — trou de publication, zéro binaire dedans), on va
# donc chercher l'entrée exacte dans la base x86_64 et on récupère le fichier
# directement par URL. Écrit le chemin local sur stdout, ou renvoie 1 :
# refuse tout paquet dont %ARCH% n'est pas "any" (protège des vrais binaires
# x86_64 comme yay/1password-cli, qui ne doivent jamais atterrir sur ARM).
fetch_any_pkg() {
  local pkg="$1" cache="$STATE_DIR/cache"
  mkdir -p "$cache" 2>/dev/null
  local db="$cache/omarchy-x86_64.db"
  [[ -f "$db" ]] || curl -fsSL --max-time 30 \
    "https://pkgs.omarchy.org/${OMARCHY_CHANNEL}/x86_64/omarchy.db" -o "$db" 2>/dev/null || return 1
  local dirent desc arch_val fname
  dirent="$(tar --zstd -tf "$db" 2>/dev/null | grep -E "^${pkg}-[^/]+/\$" | head -1)"
  [[ -n "$dirent" ]] || return 1
  desc="$(tar --zstd -xOf "$db" "${dirent}desc" 2>/dev/null)"
  arch_val="$(printf '%s\n' "$desc" | awk '/^%ARCH%$/{getline; print; exit}')"
  [[ "$arch_val" == "any" ]] || return 1
  fname="$(printf '%s\n' "$desc" | awk '/^%FILENAME%$/{getline; print; exit}')"
  [[ -n "$fname" ]] || return 1
  local dest="$cache/$fname"
  [[ -f "$dest" ]] || curl -fsSL --max-time 60 \
    "https://pkgs.omarchy.org/${OMARCHY_CHANNEL}/x86_64/$fname" -o "$dest" 2>/dev/null || return 1
  printf '%s\n' "$dest"
}
# extrait un .pkg.tar.zst directement sur / (pas de .INSTALL, pas d'entrée
# dans la db pacman — vérifié sans script post-install pour omarchy-nvim ;
# pour omarchy-keyring le seul rôle du .INSTALL est le populate qu'on fait
# déjà nous-mêmes juste après).
extract_any_pkg() {
  asrootsh "tar --zstd -xf '$1' -C / --exclude='.BUILDINFO' --exclude='.INSTALL' --exclude='.MTREE' --exclude='.PKGINFO'"
}

usage() {
  cat <<'USAGE'
devbox/bootstrap.sh — Arch nu ──▶ poste headless omarchy-flavored

  --user <nom>          utilisateur cible (défaut: jgsqware, ou $DEVBOX_USER)
  --sudo-nopasswd       drop-in sudoers NOPASSWD pour wheel (confort, moins sûr)
  --from <étape>        démarre à cette étape (et continue)
  --only <étape>        n'exécute que celle-là
  --skip <a,b>          saute ces étapes
  --with-tailscale      rejoint la tailnet (`tailscale up`, interactif) — actif par défaut
  --no-tailscale        désactive l'étape tailscale (ni join, ni operator/ssh/tag)
  --with-socks5 [port]  proxy SOCKS5 (microsocks) écoutant UNIQUEMENT sur l'IP
                        tailnet, port 1080 par défaut — désactivé par défaut
  --with-socks5-local [port]
                        proxy SOCKS5 sur 127.0.0.1:<port> (1080 par défaut) pour
                        joindre la tailnet depuis un hôte hors tailnet (navigateur
                        du Mac sous OrbStack) — désactivé par défaut
  --with-socks5-relay <hôte:port> [port]
                        relais TCP 127.0.0.1:<port> (1081 par défaut) ──▶ un proxy
                        SOCKS5 d'un autre nœud tailnet (ex. iba…ts.net:1080), pour
                        le navigateur du Mac sous OrbStack — désactivé par défaut
  --with-livesync-relay <url> [port]
                        relais Obsidian LiveSync : http://127.0.0.1:<port> (5984
                        par défaut) ──TLS──▶ <url> (https://…ts.net) — pour un
                        hôte hors tailnet (Mac sous OrbStack) — désactivé par défaut
  --no-rex              pas de serveur Rex (multiplexeur) sur la tailnet — actif
                        par défaut : http://<nœud>.<tailnet>.ts.net:7297
  --theme <nom>         thème omarchy (défaut: tokyo-night)
  --locales "<a b>"     locales à générer (défaut: "en_US.UTF-8 fr_BE.UTF-8")
  --start-dir <chemin>  répertoire de démarrage sous WSL (défaut: $HOME, 'keep' = off)
  --hostname <nom>      change le hostname du poste (étape hostname) et celui
                        annoncé à la tailnet ; sans cette option, rien n'est modifié
  --channel <c>         stable (défaut) | rc | edge
  --force-skel          rejoue la copie de /etc/skel même si déjà faite
  --force-full          ignore la détection d'un vrai Omarchy et rejoue TOUTES les
                        étapes (écrase skel/moteur/bashrc/thème/locale d'Omarchy)
  --no-reexec           en root : ne pas se relancer en utilisateur (debug)
  -n, --dry-run         affiche les commandes sans rien exécuter
  -h, --help            cette aide

Étapes : user prereq repo packages locale hostname skel vendor shell theme tailscale cli-auth claude-plugins moshi cleanup memcaps hooks verify

  user      sudo + utilisateur + groupe wheel + sudoers   (ROOT uniquement)
  prereq    WSL: systemd=true, generateResolvConf=false, [user] default
  repo      pacman-key + dépôt [omarchy] + omarchy-keyring (danse œuf/poule)
  packages  installe packages.txt (ufw auto-skippé sur WSL)
  locale    génère les locales + /etc/locale.conf (Arch nu n'en a aucune)
  hostname  hostnamectl + /etc/hosts (+ wsl.conf, + tailscale si connecté)
            — seulement si --hostname / $DEVBOX_HOSTNAME est fourni
  skel      cp -af /etc/skel/. ~/   (sauvegarde préalable)
  vendor    sparse-checkout du moteur omarchy (~5 Mo) + export OMARCHY_PATH
  shell     ~/.bashrc + rc.d (+ couche privée) + prompt starship & configs du dépôt omarchy + identité git
            + presse-papier lazygit (pbcopy / OSC 52) + retrait des restes tmux
  theme     omarchy-theme-set en headless + câblage nvim/zellij
  tailscale tailscaled + tailscale up + accès SSH via la tailnet   (par défaut, --no-tailscale pour désactiver)
            (+ proxy SOCKS5 sur l'IP tailnet avec --with-socks5)
            (+ proxy SOCKS5 sur 127.0.0.1 avec --with-socks5-local)
            (+ relais SOCKS5 sur 127.0.0.1 avec --with-socks5-relay)
            (+ relais LiveSync sur 127.0.0.1 avec --with-livesync-relay)
            (+ serveur Rex sur l'IP tailnet, port 7297 — --no-rex pour désactiver)
  cli-auth  gh auth login + claude auth login --claudeai — interactif, sauté si déjà authentifié
  claude-plugins  plugins Claude Code en scope user (adhd, brag, egm, cc-plugin-you-should-know) + skills perso (overlay/claude/skills) + bloc géré dans ~/.claude/CLAUDE.md
  moshi     moshi-hook (getmoshi.app) : binaire, pairing (token de la couche privée), hooks agents, service systemd user
  cleanup   timer quotidien devbox-cleanup : VMs Incus *-sim arrêtées depuis 2 j, images Docker
            inutilisées, cache pacman, dumps Sonar non lus depuis 2 j
  memcaps   SEULEMENT dev et devmac (MEMCAPS_HOSTS) : moteurs de build plafonnés à 30 % (timer 5 min)
            + chaque session Rex dans son scope systemd (40 % / 50 % de la mémoire)
  hooks     core.hooksPath=hooks (commit → push → sync flotte) + gh comme helper git
  verify    la table de vérification de fin

Lancé en ROOT, le script s'arrête après `prereq` : il crée l'utilisateur puis
se relance en son nom (ou demande un `wsl --shutdown` d'abord, sous WSL).
USAGE
}

# ------------------------------------------------------------------- args ---
ARGV=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)           DEVBOX_USER="$2"; shift 2 ;;
    --sudo-nopasswd)  SUDO_NOPASSWD=1; shift ;;
    --from)           FROM_STEP="$2"; shift 2 ;;
    --only)           ONLY_STEP="$2"; shift 2 ;;
    --skip)           SKIP_LIST="$2"; shift 2 ;;
    --with-tailscale) WITH_TAILSCALE=1; shift ;;
    --no-tailscale)   WITH_TAILSCALE=0; shift ;;
    --with-socks5)    WITH_SOCKS5=1
                      if [[ "${2:-}" =~ ^[0-9]+$ ]]; then SOCKS5_PORT="$2"; shift 2; else shift; fi ;;
    --with-socks5-local) WITH_SOCKS5_LOCAL=1
                      if [[ "${2:-}" =~ ^[0-9]+$ ]]; then SOCKS5_LOCAL_PORT="$2"; shift 2; else shift; fi ;;
    --with-socks5-relay) SOCKS5_RELAY_UPSTREAM="${2:-}"
                      if [[ "${3:-}" =~ ^[0-9]+$ ]]; then SOCKS5_RELAY_PORT="$3"; shift 3; else shift 2; fi ;;
    --with-livesync-relay) LIVESYNC_URL="${2:-}"
                      if [[ "${3:-}" =~ ^[0-9]+$ ]]; then LIVESYNC_PORT="$3"; shift 3; else shift 2; fi ;;
    --no-rex)         WITH_REX=0; shift ;;
    --theme)          THEME="$2"; shift 2 ;;
    --locales)        LOCALES="$2"; shift 2 ;;
    --start-dir)      START_DIR="$2"; shift 2 ;;
    --hostname)       TS_HOSTNAME="$2"; HOSTNAME_SET=1; shift 2 ;;
    --channel)        OMARCHY_CHANNEL="$2"; OMARCHY_REPO_URL="https://pkgs.omarchy.org/${2}/\$arch"; shift 2 ;;
    --force-skel)     FORCE_SKEL=1; shift ;;
    --force-full)     FORCE_FULL=1; shift ;;
    --no-reexec)      NO_REEXEC=1; shift ;;
    -n|--dry-run)     DRY_RUN=1; shift ;;
    -h|--help)        usage; exit 0 ;;
    *) die "option inconnue : $1  (--help)" ;;
  esac
done

# arguments à repasser au script quand il se relance en utilisateur
passthru() {
  local a=(--from repo --user "$DEVBOX_USER" --theme "$THEME" --channel "$OMARCHY_CHANNEL" --hostname "$TS_HOSTNAME" --locales "$LOCALES")
  [[ -n "$START_DIR" ]] && a+=(--start-dir "$START_DIR")
  (( DRY_RUN ))        && a+=(--dry-run)
  (( FORCE_SKEL ))     && a+=(--force-skel)
  (( FORCE_FULL ))     && a+=(--force-full)
  (( WITH_TAILSCALE )) || a+=(--no-tailscale)
  (( WITH_SOCKS5 ))    && a+=(--with-socks5 "$SOCKS5_PORT")
  (( WITH_REX ))       || a+=(--no-rex)
  (( WITH_SOCKS5_LOCAL )) && a+=(--with-socks5-local "$SOCKS5_LOCAL_PORT")
  [[ -n "$SOCKS5_RELAY_UPSTREAM" ]] && a+=(--with-socks5-relay "$SOCKS5_RELAY_UPSTREAM" "$SOCKS5_RELAY_PORT")
  [[ -n "$LIVESYNC_URL" ]] && a+=(--with-livesync-relay "$LIVESYNC_URL" "$LIVESYNC_PORT")
  [[ -n "$SKIP_LIST" ]] && a+=(--skip "$SKIP_LIST")
  printf '%q ' "${a[@]}"
}

wanted() {
  local s="$1"
  [[ -n "$ONLY_STEP" ]] && { [[ "$s" == "$ONLY_STEP" ]]; return; }
  [[ ",$SKIP_LIST," == *",$s,"* ]] && return 1
  if [[ -n "$FROM_STEP" ]]; then
    local seen=0 x
    for x in "${STEPS[@]}"; do
      [[ "$x" == "$FROM_STEP" ]] && seen=1
      [[ "$x" == "$s" ]] && { (( seen )); return; }
    done
  fi
  return 0
}

# ------------------------------------------------------------- garde-fous ---
preflight() {
  [[ "$(uname -s)" == "Linux" ]] || die "Linux uniquement (détecté: $(uname -s))."
  has pacman || die "pacman introuvable — ce script cible Arch (ou dérivé)."
  [[ -r "$PKG_FILE" ]] || die "packages.txt introuvable à côté du script ($PKG_FILE)."

  if [[ $EUID -eq 0 ]]; then
    ROOT_MODE=1
    if [[ -n "$ONLY_STEP" && "$ONLY_STEP" != "user" && "$ONLY_STEP" != "prereq" ]]; then
      die "En root, seules les étapes 'user' et 'prereq' sont permises.
  Les étapes suivantes écrivent dans \$HOME : elles doivent tourner en $DEVBOX_USER."
    fi
  else
    has sudo || die "sudo requis (ou relance ce script en root pour l'installer)."
    # sudo -n d'abord : avec NOPASSWD, `sudo -v` peut QUAND MÊME exiger un mot
    # de passe (verifypw=all : toutes les entrées de l'user doivent être
    # NOPASSWD) — et sans terminal (sync-fleet), il n'y a personne pour le taper.
    sudo -n true 2>/dev/null || sudo -v || die "sudo refusé."
    if [[ "$(id -un)" != "$DEVBOX_USER" ]]; then
      warn "tu es '$(id -un)', pas '$DEVBOX_USER' — l'install ira dans $HOME"
    fi
  fi
  # un run précédent a pu créer ces dossiers en root (sudo garde $HOME) :
  # on répare plutôt que d'échouer sur un "Permission denied".
  if (( ! ROOT_MODE )); then
    local d
    for d in "$STATE_DIR" "$STATE_DIR/backup"; do
      if [[ -e "$d" && ! -w "$d" ]]; then
        warn "$d appartient à root (run précédent en sudo) — correction"
        sudo chown -R "$(id -un):$(id -gn)" "$STATE_DIR"
        break
      fi
    done
  fi
  mkdir -p "$STATE_DIR" 2>/dev/null || die "impossible d'écrire dans $STATE_DIR
  Vérifie les droits : ls -ld $STATE_DIR
  Réparation : sudo chown -R $(id -un):$(id -gn) \"$HOME/.local\""
}

# ======================================================== ⓪ utilisateur =====
do_user() {
  step "⓪" "Utilisateur $DEVBOX_USER"
  if (( ! ROOT_MODE )); then
    skip "déjà en utilisateur non-root ($(id -un))"
    return 0
  fi

  has sudo || { info "sudo absent — installation"; run pacman -Sy --noconfirm sudo; }

  if id -u "$DEVBOX_USER" >/dev/null 2>&1; then
    ok "l'utilisateur existe déjà"
  else
    run useradd -m -G wheel -s /bin/bash "$DEVBOX_USER"
    ok "utilisateur créé (home + bash + groupe wheel)"
    if (( DRY_RUN )); then
      info "mot de passe : passwd $DEVBOX_USER"
    elif [[ -t 0 ]]; then
      printf '\n  %sMot de passe pour %s :%s\n' "$B" "$DEVBOX_USER" "$R"
      until passwd "$DEVBOX_USER"; do warn "recommence"; done
    else
      warn "pas de TTY : mot de passe NON défini → compte verrouillé.
     Défini-le ensuite avec : passwd $DEVBOX_USER"
    fi
  fi

  # appartenance à wheel même si le compte préexistait
  id -nG "$DEVBOX_USER" | tr ' ' '\n' | grep -qx wheel \
    && ok "membre de wheel" \
    || { run usermod -aG wheel "$DEVBOX_USER"; ok "ajouté à wheel"; }

  # wheel → sudo
  if grep -qE '^[[:space:]]*%wheel[[:space:]]+ALL=\(ALL(:ALL)?\)[[:space:]]+ALL' /etc/sudoers; then
    ok "wheel déjà autorisé dans /etc/sudoers"
  else
    run cp -a /etc/sudoers "/etc/sudoers.devbox.bak"
    runsh "sed -i 's/^# *%wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers"
    if ! (( DRY_RUN )) && ! visudo -c >/dev/null 2>&1; then
      cp -a /etc/sudoers.devbox.bak /etc/sudoers
      die "/etc/sudoers invalide après édition — restauré depuis la sauvegarde."
    fi
    ok "wheel autorisé dans /etc/sudoers (validé par visudo -c)"
  fi

  if (( SUDO_NOPASSWD )); then
    runsh "printf '%%wheel ALL=(ALL:ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/99-devbox-wheel-nopasswd"
    run chmod 440 /etc/sudoers.d/99-devbox-wheel-nopasswd
    warn "NOPASSWD actif pour wheel (/etc/sudoers.d/99-devbox-wheel-nopasswd)"
  else
    [[ -f /etc/sudoers.d/99-devbox-wheel-nopasswd ]] \
      && info "NOPASSWD déjà en place (posé par un run précédent)"
  fi
}

# ============================================================ ① prereq WSL ==
do_prereq() {
  step "①" "Prérequis WSL"
  if ! is_wsl; then
    skip "pas sous WSL — rien à faire"
    return 0
  fi

  local need_write=0
  if [[ ! -f /etc/wsl.conf ]]; then
    need_write=1
  else
    grep -qE '^[[:space:]]*systemd[[:space:]]*=[[:space:]]*true' /etc/wsl.conf || need_write=1
    grep -qE '^[[:space:]]*generateResolvConf[[:space:]]*=[[:space:]]*false' /etc/wsl.conf || need_write=1
    grep -qE "^[[:space:]]*default[[:space:]]*=[[:space:]]*$DEVBOX_USER" /etc/wsl.conf || need_write=1
  fi

  if (( need_write )); then
    if (( ! ROOT_MODE )) && ! sudo -n true 2>/dev/null; then :; fi
    if [[ -f /etc/wsl.conf ]]; then
      run mkdir -p "$BACKUP_DIR"
      asroot cp -a /etc/wsl.conf "$BACKUP_DIR/wsl.conf"
      info "sauvegarde: $BACKUP_DIR/wsl.conf"
    fi
    local conf="[boot]
systemd=true

[network]
generateResolvConf=false

[user]
default=$DEVBOX_USER"
    asrootsh "cat > /etc/wsl.conf <<'WSLCONF'
$conf
WSLCONF"
    ok "/etc/wsl.conf écrit (systemd=true, generateResolvConf=false, default=$DEVBOX_USER)"
  else
    ok "/etc/wsl.conf déjà conforme"
  fi

  if [[ ! -d /run/systemd/system ]]; then
    local distro="${WSL_DISTRO_NAME:-<Distro>}"
    printf '
  %s%s⏸  REDÉMARRAGE WSL REQUIS%s

  systemd n%st pas actif. Depuis %sPowerShell (côté Windows)%s :

      %swsl --manage %s --set-default-user %s%s
      %swsl --shutdown%s

  %s⚠️  La 1re ligne n%st PAS optionnelle :%s le %sDefaultUid%s du registre est
  prioritaire sur le %s[user] default%s de /etc/wsl.conf. Sans elle, la WSL
  rouvre en root. (WSL trop ancien pour --manage : %s%s.exe config --default-user %s%s)

  Rouvre ensuite la WSL — tu y seras %s%s%s — puis :

      %scd %s && ./%s --from repo%s

  %sDébloquage sans redémarrer :%s  %ssu - %s%s

' "$YEL" "$B" "$R" "'es" "$B" "$R" \
  "$B" "$distro" "$DEVBOX_USER" "$R" "$B" "$R" \
  "$YEL" "'es" "$R" "$B" "$R" "$B" "$R" "$B" "${distro,,}" "$DEVBOX_USER" "$R" \
  "$B" "$DEVBOX_USER" "$R" "$B" "$SCRIPT_DIR" "$SCRIPT_NAME" "$R" \
  "$DIM" "$R" "$B" "$DEVBOX_USER" "$R"
    exit 10
  fi
  ok "systemd actif ($(systemctl is-system-running 2>/dev/null || echo '?'))"

  [[ -e /dev/net/tun ]] \
    && ok "/dev/net/tun présent (tailscale en mode TUN)" \
    || warn "/dev/net/tun absent → tailscale tombera en userspace-networking"
}

# ------------------------------------- bascule root ──▶ utilisateur --------
reexec_as_user() {
  local target="$SCRIPT_DIR"
  # le script doit être lisible par l'utilisateur : /root ne l'est pas
  if [[ "$SCRIPT_DIR" == /root/* || "$SCRIPT_DIR" == /root ]]; then
    local home; home="$(getent passwd "$DEVBOX_USER" | cut -d: -f6)"
    target="$home/devbox"
    run mkdir -p "$target"
    run cp -a "$SCRIPT_DIR/." "$target/"
    run chown -R "$DEVBOX_USER:$DEVBOX_USER" "$target"
    info "script recopié dans $target (illisible depuis /root)"
  fi

  printf '\n  %s↪ bascule en %s%s\n' "$B$BLU" "$DEVBOX_USER" "$R"
  local cmd="cd $(printf '%q' "$target") && ./$(printf '%q' "$SCRIPT_NAME") $(passthru)"
  if (( DRY_RUN )); then
    printf '  %s$ su - %s -c "%s"%s\n\n' "$DIM" "$DEVBOX_USER" "$cmd" "$R"
    exit 0
  fi
  exec su - "$DEVBOX_USER" -c "$cmd"
}

# ====================================================== ② dépôt + keyring ===
do_repo() {
  step "②" "Keyring pacman + dépôt [omarchy] ($OMARCHY_CHANNEL)"

  # egress : le bootstrap vient d'internet direct, PAS de la tailnet
  local probe="https://pkgs.omarchy.org/${OMARCHY_CHANNEL}/x86_64/omarchy.db"
  if has curl; then
    if curl -fsI --max-time 15 "$probe" >/dev/null 2>&1; then
      ok "pkgs.omarchy.org joignable"
    else
      die "pkgs.omarchy.org injoignable ($probe).
  L'egress est probablement filtré. Deux issues :
    · faire de ce poste un client tailscale AVANT, avec un exit node :
        sudo pacman -S tailscale && sudo systemctl enable --now tailscaled
        sudo tailscale up --exit-node=<node> --hostname=$TS_HOSTNAME
    · ou passer par un proxy (XferCommand dans /etc/pacman.conf)"
    fi
  fi

  if [[ ! -d /etc/pacman.d/gnupg ]]; then
    asroot pacman-key --init
    asroot pacman-key --populate archlinux
    ok "keyring Arch initialisé"
  else
    ok "keyring Arch déjà initialisé"
  fi

  # nettoyage d'un run précédent : [omarchy-any] (repli par second dépôt,
  # abandonné car pacman réclame toujours <section>.db — jamais synchronisable)
  # a pu être écrit par une version antérieure de ce script.
  if grep -q '^\[omarchy-any\]' /etc/pacman.conf 2>/dev/null; then
    asrootsh "awk '
      /^# devbox \(repli/ {skip=1}
      /^\[omarchy-any\]/  {skip=1}
      skip && /^\[/ && \$0 !~ /^\[omarchy-any\]/ {skip=0}
      !skip
    ' /etc/pacman.conf > /etc/pacman.conf.devbox-tmp && mv /etc/pacman.conf.devbox-tmp /etc/pacman.conf"
    warn "[omarchy-any] (résidu d'un run précédent, jamais synchronisable) retiré de /etc/pacman.conf"
  fi

  local need_sync=0
  if grep -q '^\[omarchy\]' /etc/pacman.conf 2>/dev/null; then
    ok "dépôt [omarchy] déjà déclaré"
  else
    run mkdir -p "$BACKUP_DIR"
    asroot cp -a /etc/pacman.conf "$BACKUP_DIR/pacman.conf"
    info "sauvegarde: $BACKUP_DIR/pacman.conf"

    # ŒUF/POULE : le dépôt est signé mais son keyring est DANS le dépôt.
    # SigLevel = Never le temps d'un -Sy, puis on referme.
    asrootsh "printf '\n# devbox\n[omarchy]\nSigLevel = Never\nServer = $OMARCHY_REPO_URL\n' >> /etc/pacman.conf"
    need_sync=1
  fi

  (( need_sync )) && asroot pacman -Sy

  if grep -A3 '^\[omarchy\]' /etc/pacman.conf | grep -q 'SigLevel = Required'; then
    ok "dépôt [omarchy] déjà signé"
  elif pacman -Si omarchy-keyring >/dev/null 2>&1; then
    # x86_64 : omarchy-keyring est dans l'arbre local, chemin normal.
    asroot pacman -S --noconfirm --needed omarchy-keyring
    asroot pacman-key --populate omarchy
    asrootsh "sed -i '/^\[omarchy\]/,\$ s/^SigLevel = Never\$/SigLevel = Required DatabaseOptional/' /etc/pacman.conf"
    asroot pacman -Sy
    ok "dépôt [omarchy] ajouté et refermé (SigLevel = Required DatabaseOptional)"
  else
    # $ARCH != x86_64 : omarchy-keyring (ARCH=any) manque de l'arbre local —
    # trou de publication chez Omarchy, pas une contrainte technique (voir
    # fetch_any_pkg). On extrait le paquet directement plutôt que de rester
    # en SigLevel = Never indéfiniment.
    local pkgfile
    if pkgfile="$(fetch_any_pkg omarchy-keyring)"; then
      extract_any_pkg "$pkgfile"
      asroot pacman-key --populate omarchy
      asrootsh "sed -i '/^\[omarchy\]/,\$ s/^SigLevel = Never\$/SigLevel = Required DatabaseOptional/' /etc/pacman.conf"
      asroot pacman -Sy
      ok "omarchy-keyring récupéré depuis l'arbre x86_64 (ARCH=any) — dépôt [omarchy] refermé"
      info "installé hors pacman (fichiers seulement, pas de suivi par la db — 'pacman -Q omarchy-keyring' restera vide)"
    else
      warn "omarchy-keyring introuvable (ni $ARCH ni x86_64) — dépôt [omarchy] gardé en SigLevel = Never."
    fi
  fi
}

# ============================================================= ③ paquets ====
pkg_list() {
  # retire commentaires (pleine ligne ET de fin de ligne), espaces, lignes vides
  sed -e 's/#.*$//' -e 's/[[:space:]]//g' "$PKG_FILE" | grep -v '^$'
}

# yay n'a de binaire prébuilt que pour x86_64 (dépôt [omarchy]) — sur les
# autres ARCH (aarch64 notamment), aucun chemin pacman/fetch_any_pkg ne
# l'installe. yay est en Go, il compile sans souci sur ARM : dernier recours,
# build depuis l'AUR (git + makepkg -si). Appelée seulement si AUR_PACKAGES
# a besoin de yay et qu'il est encore absent après la boucle pacman normale.
bootstrap_yay_from_source() {
  has yay && return 0
  if (( DRY_RUN )); then
    info "yay absent — aurait construit depuis les sources (AUR : base-devel+git, makepkg -si)"
    return 0
  fi
  info "yay absent (aucun binaire pour $ARCH) — build depuis les sources (AUR)"
  asroot pacman -S --needed --noconfirm base-devel git \
    || { warn "base-devel/git indisponibles — build de yay impossible"; return 1; }
  local build_dir="$STATE_DIR/build/yay"
  rm -rf "$build_dir"
  mkdir -p "$(dirname "$build_dir")"
  git clone --depth 1 https://aur.archlinux.org/yay.git "$build_dir" \
    || { warn "git clone AUR/yay.git a échoué"; return 1; }
  ( cd "$build_dir" && makepkg -si --needed --noconfirm ) \
    || { warn "makepkg de yay a échoué — relance à la main : cd $build_dir && makepkg -si"; return 1; }
  has yay && ok "yay construit depuis les sources (AUR)"
}

# Fallback TEMPORAIRE pour worktrunk-bin : le PKGBUILD AUR a
# sha256sums_x86_64 == sha256sums_aarch64 alors que ce sont deux archives
# GitHub différentes — bug upstream (à retirer dès qu'il est corrigé côté
# AUR ; réf. commit 6518ea6). yay/makepkg refuse à raison d'installer un
# fichier dont le hash ne correspond pas au PKGBUILD. En attendant, on
# récupère le binaire `wt` directement depuis les releases GitHub du projet,
# vérifié contre le .sha256 publié par le projet pour cet asset précis (pas
# le PKGBUILD cassé) — donc pas d'install à l'aveugle malgré le contournement.
install_worktrunk_fallback() {
  has wt && return 0
  if (( DRY_RUN )); then
    info "worktrunk (wt) — aurait installé depuis les releases GitHub (dry-run)"
    return 0
  fi

  local gh_arch asset url tmp
  case "$ARCH" in
    x86_64|aarch64) gh_arch="$ARCH" ;;
    *) warn "worktrunk : pas de release GitHub connue pour $ARCH — sauté"; return 1 ;;
  esac
  asset="worktrunk-${gh_arch}-unknown-linux-musl.tar.xz"

  url="$(curl -fsSL https://api.github.com/repos/max-sixty/worktrunk/releases/latest \
    | grep -o "\"browser_download_url\": *\"[^\"]*${asset}\"" | grep -o 'https://[^"]*' | head -1)"
  [[ -n "$url" ]] || { warn "worktrunk : asset $asset introuvable dans la dernière release GitHub"; return 1; }

  tmp="$STATE_DIR/dl/worktrunk"
  rm -rf "$tmp"; mkdir -p "$tmp"
  curl -fsSL "$url" -o "$tmp/$asset" || { warn "worktrunk : téléchargement échoué ($url)"; return 1; }
  # le projet publie un .sha256 par asset (contrairement au PKGBUILD AUR,
  # qui lui est cassé) : vérification réelle, pas d'install à l'aveugle.
  curl -fsSL "${url}.sha256" -o "$tmp/$asset.sha256" \
    || { warn "worktrunk : téléchargement du .sha256 échoué — installation refusée sans vérification"; return 1; }
  ( cd "$tmp" && sha256sum -c "$asset.sha256" >/dev/null ) \
    || { warn "worktrunk : sha256 invalide — installation refusée"; return 1; }

  tar -xJf "$tmp/$asset" -C "$tmp" || { warn "worktrunk : extraction échouée"; return 1; }
  mkdir -p "$HOME/.local/bin"
  install -Dm755 "$tmp/worktrunk-${gh_arch}-unknown-linux-musl/wt" "$HOME/.local/bin/wt" \
    || { warn "worktrunk : installation du binaire échouée"; return 1; }
  rm -rf "$tmp"
  ok "worktrunk (wt) installé depuis les releases GitHub (sha256 vérifié) — fallback temporaire, PKGBUILD AUR cassé. ~/.local/bin/wt"
}

# Teamwork Graph CLI (Atlassian) : ni pacman ni AUR. On ne passe PAS par
# l'installeur officiel (curl … | bash) : il enchaîne `twg setup finalize`
# (consentement CGU, login navigateur, skills d'agents, ligne PATH dans le
# profil shell, télémétrie). Ici : binaire seul dans ~/.local/bin, sha256
# vérifié contre le SHA256SUMS publié — aucune config. Consentement, login et
# skills restent à faire à la main (twg consent / login / skills install).
# La version suit DEFAULT_VERSION de l'installeur : réinstalle si elle change.
install_twg() {
  local base="https://teamwork-graph.atlassian.com/cli" tw_arch ver cur asset tmp exp
  case "$ARCH" in
    x86_64) tw_arch=x64 ;;
    aarch64) tw_arch=arm64 ;;
    *) warn "twg : pas de binaire publié pour $ARCH — sauté"; return 1 ;;
  esac
  ver="$(curl -fsSL --max-time 30 "$base/install" | sed -n 's/^DEFAULT_VERSION="\([0-9.]*\)"$/\1/p')"
  [[ -n "$ver" ]] || { warn "twg : version introuvable dans $base/install — sauté"; return 1; }
  cur=""; has twg && cur="$(twg -v 2>/dev/null | head -1)"
  [[ "$cur" == "$ver" ]] && { ok "twg $ver déjà installé"; return 0; }
  if (( DRY_RUN )); then
    info "twg ${cur:+$cur → }$ver — aurait installé dans ~/.local/bin (dry-run)"
    return 0
  fi

  asset="twg-linux-${tw_arch}-v${ver}"
  tmp="$STATE_DIR/dl/twg"
  rm -rf "${tmp:?}"; mkdir -p "$tmp"
  curl -fsSL --retry 2 "$base/$asset" -o "$tmp/$asset" || { warn "twg : téléchargement échoué ($asset)"; return 1; }
  curl -fsSL --retry 2 "$base/SHA256SUMS-v$ver" -o "$tmp/SHA256SUMS" \
    || { warn "twg : téléchargement de SHA256SUMS échoué — installation refusée sans vérification"; return 1; }
  exp="$(awk -v f="$asset" '{n=$2; sub(/^\*/,"",n)} n==f{print $1}' "$tmp/SHA256SUMS")"
  [[ -n "$exp" && "$(sha256sum "$tmp/$asset" | awk '{print $1}')" == "$exp" ]] \
    || { warn "twg : sha256 invalide — installation refusée"; return 1; }
  install -Dm755 "$tmp/$asset" "$HOME/.local/bin/twg" || { warn "twg : installation du binaire échouée"; return 1; }
  rm -rf "${tmp:?}"
  ok "twg ${cur:+$cur → }$ver installé (sha256 vérifié) — ~/.local/bin/twg, sans config : twg consent / login / skills install à la main"
}

# Incus (packages.txt) : rien ne marche tant que le démon n'a ni plages
# subuid/subgid pour root, ni stockage, ni réseau — tout est posé ici,
# idempotent. Démon activé par socket (lancé au premier appel `incus`).
setup_incus() {
  has incus || return 0
  local me changed=0 f
  me="$(id -un)"
  # conteneurs non privilégiés : Arch ne crée pas d'entrée root, et le
  # démon lit ces fichiers au démarrage (d'où le restart s'il tournait).
  for f in /etc/subuid /etc/subgid; do
    grep -q '^root:' "$f" 2>/dev/null && continue
    asrootsh "echo 'root:1000000:1000000000' >> $f" && changed=1
  done
  (( changed )) && info "plages subuid/subgid de root posées (root:1000000:1000000000)"
  asroot systemctl enable --now incus.socket || { warn "incus.socket non activé"; return 0; }
  if (( changed )) && systemctl is-active -q incus.service; then
    asroot systemctl restart incus.service
  fi
  if ! getent group incus-admin | grep -qw "$me"; then
    asroot usermod -aG incus-admin "$me" && info "groupe incus-admin ajouté"
  fi
  # même logique que docker : la session garde ses anciens groupes → ACL
  # sur le socket pour que `incus` marche sans sudo tout de suite.
  local sock=/var/lib/incus/unix.socket
  if ! id -nG | tr ' ' '\n' | grep -qx incus-admin; then
    asroot incus info >/dev/null 2>&1 || true   # réveille le démon → crée le socket
    if [[ -S "$sock" ]] && has setfacl && asroot setfacl -m "u:$me:rw" "$sock"; then
      info "session sans le groupe incus-admin — ACL posée sur le socket"
    else
      warn "groupe incus-admin effectif seulement après déconnexion/reconnexion (ou : newgrp incus-admin)"
    fi
  fi
  # init minimale (pool « default » en dir + pont incusbr0 NATé) une seule
  # fois : un pool déjà présent = init faite (à la main ou par un run passé).
  if (( DRY_RUN )); then
    info "incus admin init --minimal si aucun pool de stockage (dry-run)"
  elif [[ -z "$(asroot incus storage list -f csv 2>/dev/null)" ]]; then
    asroot incus admin init --minimal && ok "incus initialisé (pool default, pont incusbr0)" \
      || warn "incus admin init --minimal a échoué — à faire à la main"
  fi
  # Réseau des conteneurs : la politique FORWARD est DROP dès que ufw est
  # actif (et docker la met aussi à DROP). Avec ufw, des règles route sur
  # incusbr0 passent avant la politique ; sans ufw (WSL), seul docker
  # bloque → ip-forward-no-drop (Docker ≥ 28), effectif au prochain
  # redémarrage de docker — pas de restart ici, il couperait les conteneurs.
  if has ufw && asroot ufw status 2>/dev/null | grep -q '^Status: active'; then
    asroot ufw allow in on incusbr0 comment 'incus dhcp/dns' >/dev/null \
      && asroot ufw route allow in on incusbr0 comment 'incus sortant' >/dev/null \
      && asroot ufw route allow out on incusbr0 comment 'incus retour' >/dev/null \
      && ok "ufw : incusbr0 autorisé (DHCP/DNS + routage)" \
      || warn "ufw : règles incusbr0 non posées — les conteneurs n'auront pas de réseau"
  elif has docker && has jq; then
    local dj=/etc/docker/daemon.json
    if ! jq -e '."ip-forward-no-drop" == true' "$dj" >/dev/null 2>&1; then
      asrootsh "tmp=\$(mktemp) && { [ -s $dj ] && cat $dj || echo '{}'; } | jq '. + {\"ip-forward-no-drop\": true}' > \$tmp && install -Dm644 \$tmp $dj && rm -f \$tmp" \
        && info "docker : ip-forward-no-drop posé (réseau incus OK après redémarrage de docker ou reboot)" \
        || warn "docker : ip-forward-no-drop non posé — réseau incus coupé tant que docker tourne"
    fi
  fi
}

do_packages() {
  step "③" "Paquets"
  local pkgs=() dropped=() unavailable=() rescued=() provided=() p
  while read -r p; do
    if [[ "$p" == "ufw" ]] && is_wsl; then dropped+=("$p"); continue; fi
    # déjà satisfait par un AUTRE paquet installé qui le `provides` (ex :
    # glab-git pour glab) : l'installer déclencherait "are in conflict" et
    # `--noconfirm` refuse le remplacement — ce qui fait échouer tout le lot.
    if ! pacman -Qq "$p" >/dev/null 2>&1 && pacman -T "$p" >/dev/null 2>&1; then
      provided+=("$p"); continue
    fi
    # certains paquets (surtout ceux de [omarchy]) n'existent qu'en x86_64 —
    # on vérifie contre les dépôts synchronisés plutôt que de figer une liste.
    if pacman -Si "$p" >/dev/null 2>&1; then pkgs+=("$p"); continue; fi
    # absent de l'arbre local : peut-être un ARCH=any publié seulement en
    # x86_64 (cf. fetch_any_pkg) — sinon vrai binaire indispo pour $ARCH.
    local pkgfile
    if pkgfile="$(fetch_any_pkg "$p")"; then rescued+=("$p:$pkgfile"); else unavailable+=("$p"); fi
  done < <(pkg_list)

  (( ${#provided[@]} )) && info "déjà fournis par un autre paquet installé (conflit évité) : ${provided[*]}"
  (( ${#dropped[@]} )) && info "skippés sur WSL : ${dropped[*]} (pas de netfilter persistant)"
  (( ${#unavailable[@]} )) && warn "indisponibles pour $ARCH (absents de core/extra/[omarchy], même en ARCH=any) : ${unavailable[*]}
  → à installer/remplacer à la main si besoin (AUR proscrit ici)."
  info "${#pkgs[@]} paquets demandés"

  # Un seul paquet en conflit (ex : glab vs glab-git de l'AUR, que `pacman
  # --noconfirm` refuse de remplacer) fait échouer TOUT le lot : on tente
  # d'abord en groupe (rapide), puis paquet par paquet, et on continue en
  # signalant ceux qui restent — au lieu de mourir. La liste est gardée dans
  # packages.skipped pour que `verify` ne les compte pas comme manquants.
  # Base locale périmée (miroir qui a déjà purgé les versions qu'elle
  # annonce → 404 au téléchargement, fréquent sur Arch Linux ARM) : on
  # retente une fois avec -Syu (rafraîchit + met à niveau, jamais de mise à
  # jour partielle -Sy seule) avant le repli paquet par paquet.
  local failed=()
  if ! asroot pacman -S --needed --noconfirm "${pkgs[@]}" \
     && ! { warn "installation groupée échouée — base pacman rafraîchie (-Syu) puis nouvel essai"
            asroot pacman -Syu --needed --noconfirm "${pkgs[@]}"; }; then
    warn "installation groupée échouée (souvent un conflit avec un paquet déjà installé) — repli paquet par paquet"
    for p in "${pkgs[@]}"; do
      asroot pacman -S --needed --noconfirm "$p" || failed+=("$p")
    done
    (( ${#failed[@]} < ${#pkgs[@]} )) \
      || die "aucun paquet n'a pu être installé. Relance à la main : sudo pacman -S --needed ${pkgs[*]}"
  fi
  if ! (( DRY_RUN )); then
    mkdir -p "$STATE_DIR"
    if (( ${#failed[@]} )); then printf '%s\n' "${failed[@]}" > "$STATE_DIR/packages.skipped"
    else : > "$STATE_DIR/packages.skipped"
    fi
  fi
  if (( ${#failed[@]} )); then
    warn "non installés : ${failed[*]}
  → conflit avec un paquet déjà installé (version AUR -git ?) ou erreur pacman ci-dessus — gardés tels quels ;
    remplace-les à la main si tu veux la version des dépôts."
    ok "$(( ${#pkgs[@]} - ${#failed[@]} )) / ${#pkgs[@]} paquets installés / à jour"
  else
    ok "${#pkgs[@]} paquets installés / à jour"
  fi

  if (( ${#rescued[@]} )); then
    local names=("${rescued[@]%%:*}")
    for r in "${rescued[@]}"; do extract_any_pkg "${r#*:}"; done
    info "ARCH=any récupérés depuis l'arbre x86_64 : ${names[*]}
  (hors pacman — fichiers seulement, pas de suivi par la db)"
  fi

  if has docker; then
    asroot systemctl enable --now docker.socket || warn "docker.socket non activé"
    if ! id -nG "$(id -un)" | tr ' ' '\n' | grep -qx docker; then
      asroot usermod -aG docker "$(id -un)"
      info "groupe docker ajouté"
    fi
    # Les groupes d'un processus sont figés à la connexion : membre dans
    # /etc/group ne suffit pas tant que la session (graphique, souvent
    # ouverte depuis des jours) n'a pas été rouverte. ACL sur le socket en
    # attendant — `docker ps` marche tout de suite ; elle disparaît avec le
    # socket (reboot, redémarrage docker), et le groupe prend alors le relais.
    if ! id -nG | tr ' ' '\n' | grep -qx docker && [[ -S /var/run/docker.sock ]]; then
      if has setfacl && asroot setfacl -m "u:$(id -un):rw" /var/run/docker.sock; then
        info "session sans le groupe docker — ACL posée sur le socket (docker utilisable sans sudo dès maintenant)"
      else
        warn "groupe docker effectif seulement après déconnexion/reconnexion (ou : newgrp docker)"
      fi
    fi
  fi

  setup_incus

  # AUR_PACKAGES : exception délibérée au "zéro AUR", jamais via `asroot` —
  # makepkg (derrière yay) refuse de tourner en root, sudo n'est appelé par
  # yay lui-même que pour le `pacman -U` final.
  if (( ${#AUR_PACKAGES[@]} )); then
    has yay || bootstrap_yay_from_source
    # base-devel (make, debugedit…) : yay binaire (dépôt omarchy) ne le tire
    # pas, et makepkg échoue sans lui (« Cannot find the debugedit binary »).
    asroot pacman -S --needed --noconfirm base-devel || warn "base-devel indisponible — builds AUR compromis"
    local a
    for a in "${AUR_PACKAGES[@]}"; do
      if pacman -Qq "$a" >/dev/null 2>&1; then
        ok "$a déjà installé (AUR)"
      elif ! has yay; then
        warn "$a (AUR) sauté — yay indisponible même après tentative de build depuis les sources"
      elif ! run yay -S --needed --noconfirm "$a"; then
        warn "$a (AUR) a échoué"
        [[ "$a" == worktrunk-bin ]] && install_worktrunk_fallback
      fi
    done
  fi

  install_twg || true
}

# ============================================================= ④ locales ====
do_locale() {
  step "④" "Locales"
  # Une Arch nue (image WSL, conteneur) ne génère AUCUNE locale : le .bashrc
  # livré par omarchy exporte LANG=en_US.UTF-8 → avalanche de warnings bash.
  local want first missing=()
  first="${LOCALES%% *}"
  for want in $LOCALES; do
    if locale -a 2>/dev/null | tr 'A-Z' 'a-z' | tr -d '-' | grep -qx "$(echo "$want" | tr 'A-Z' 'a-z' | tr -d '-')"; then
      info "$want déjà générée"
    else
      missing+=("$want")
    fi
  done

  if (( ${#missing[@]} )); then
    for want in "${missing[@]}"; do
      asrootsh "sed -i 's/^#\s*${want} \(UTF-8\)\?$/${want} UTF-8/' /etc/locale.gen"
      grep -qE "^${want}" /etc/locale.gen 2>/dev/null \
        || asrootsh "printf '%s UTF-8\n' '${want}' >> /etc/locale.gen"
    done
    asroot locale-gen
    ok "générées : ${missing[*]}"
  else
    ok "toutes les locales demandées sont présentes"
  fi

  if grep -qE "^LANG=${first}" /etc/locale.conf 2>/dev/null; then
    ok "/etc/locale.conf → LANG=$first"
  else
    asrootsh "printf 'LANG=%s\n' '${first}' > /etc/locale.conf"
    ok "/etc/locale.conf écrit (LANG=$first)"
  fi
}

# ============================================================ ④b hostname ====
do_hostname() {
  step "④b" "Hostname"
  if (( ! HOSTNAME_SET )); then
    skip "non demandé — relance avec --hostname <nom> (ou --only hostname --hostname <nom>)"
    return 0
  fi
  local new="$TS_HOSTNAME" cur
  cur="$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo '?')"

  # RFC 1123 : 1-63 car., alphanumérique + '-', ni début ni fin par '-'
  [[ "$new" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] \
    || die "hostname invalide : '$new' (a-z 0-9 et '-', 63 car. max, pas de '-' en bord)"

  if [[ "$cur" == "$new" ]]; then
    ok "hostname déjà '$new'"
  else
    if [[ -d /run/systemd/system ]] && has hostnamectl; then
      asroot hostnamectl set-hostname "$new"
    else
      asrootsh "printf '%s\n' '$new' > /etc/hostname"
      asroot hostname "$new"
    fi

    # /etc/hosts : 127.0.1.1 → nouveau nom (sudo résout le hostname via ce fichier)
    if grep -qE '^127\.0\.1\.1[[:space:]]' /etc/hosts 2>/dev/null; then
      asrootsh "sed -i -E 's/^(127\.0\.1\.1[[:space:]]+).*/\1$new/' /etc/hosts"
    else
      asrootsh "printf '127.0.1.1\t%s\n' '$new' >> /etc/hosts"
    fi
    ok "hostname : $cur ──▶ $new"
  fi

  # WSL réécrit /etc/hostname (et /etc/hosts) à chaque démarrage depuis wsl.conf
  if is_wsl && [[ -f /etc/wsl.conf ]]; then
    if grep -qE "^[[:space:]]*hostname[[:space:]]*=[[:space:]]*$new[[:space:]]*$" /etc/wsl.conf; then
      ok "wsl.conf [network] hostname=$new déjà en place"
    else
      run mkdir -p "$BACKUP_DIR"
      asroot cp -a /etc/wsl.conf "$BACKUP_DIR/wsl.conf.hostname"
      if grep -qE '^[[:space:]]*hostname[[:space:]]*=' /etc/wsl.conf; then
        asrootsh "sed -i -E 's/^([[:space:]]*hostname[[:space:]]*=).*/\1$new/' /etc/wsl.conf"
      elif grep -qE '^\[network\]' /etc/wsl.conf; then
        asrootsh "sed -i '/^\[network\]/a hostname=$new' /etc/wsl.conf"
      else
        asrootsh "printf '\n[network]\nhostname=%s\n' '$new' >> /etc/wsl.conf"
      fi
      ok "wsl.conf : hostname=$new (persistant au prochain wsl --shutdown)"
    fi
  fi

  # tailnet : le nom de la machine suit, sans repasser par l'auth interactive
  if ! (( DRY_RUN )) && has tailscale && tailscale status >/dev/null 2>&1; then
    asroot tailscale set --hostname="$new" && ok "tailscale : hostname=$new"
  fi
}

# ========================================================= ⑤ /etc/skel =====
do_skel() {
  step "⑤" "Configs livrées par les paquets (/etc/skel)"
  if stamped skel && ! (( FORCE_SKEL )); then
    skip "déjà fait le $(cat "$STATE_DIR/stamp.skel" 2>/dev/null) — --force-skel pour rejouer"
    return 0
  fi
  [[ -d /etc/skel ]] || die "/etc/skel absent — l'étape ③ a-t-elle réussi ?"

  # cp -af ÉCRASE : on sauvegarde ce qui existe déjà et qui serait touché.
  # Fichier par fichier, PAS les dossiers de 1er niveau : sauvegarder tout
  # ~/.local recopiait $STATE_DIR/backup dans lui-même (backup imbriqué).
  local touched=() src rel
  while IFS= read -r -d '' src; do
    rel="${src#/etc/skel/}"
    [[ -e "$HOME/$rel" || -L "$HOME/$rel" ]] && touched+=("$rel")
  done < <(find /etc/skel -mindepth 1 \( -type f -o -type l \) -print0)

  if (( ${#touched[@]} )); then
    run mkdir -p "$BACKUP_DIR"
    for rel in "${touched[@]}"; do
      (cd "$HOME" && run cp -a --parents "$rel" "$BACKUP_DIR/") 2>/dev/null || true
    done
    warn "${#touched[@]} entrées existantes écrasées → sauvegardées dans $BACKUP_DIR"
  fi

  run cp -af /etc/skel/. "$HOME/"
  stamp skel
  ok "/etc/skel appliqué ($(du -sh /etc/skel 2>/dev/null | cut -f1))"
}

# ====================================================== ⑥ moteur omarchy ====
do_vendor() {
  step "⑥" "Moteur omarchy vendoré (~5 Mo)"
  # ⛔ surtout PAS `pacman -S omarchy` : 22 deps / 121 Mo (hyprland, sddm…)
  # Patterns no-cone : on prend bin/, default/ et themes/ SAUF les images
  # (fonds d'écran + previews = l'essentiel des 64 Mo de themes/).
  local sparse=(
    '/bin/**' '/default/**' '/config/**' '/themes/**'
    '!/themes/*/backgrounds/**' '!/themes/**/*.png'
    '!/themes/**/*.jpg' '!/themes/**/*.jpeg'
  )

  if [[ -d "$OMARCHY_HOME/.git" ]]; then
    run git -C "$OMARCHY_HOME" fetch --depth=1 origin HEAD
    run git -C "$OMARCHY_HOME" reset --hard FETCH_HEAD
    ok "moteur mis à jour"
  else
    run git clone --depth=1 --filter=blob:none --sparse "$OMARCHY_GIT" "$OMARCHY_HOME"
    ok "moteur cloné → $OMARCHY_HOME"
  fi

  # toujours ré-appliqué : rattrape un sparse-checkout trop étroit d'un run précédent
  run git -C "$OMARCHY_HOME" sparse-checkout set --no-cone "${sparse[@]}"

  if ! (( DRY_RUN )); then
    local n; n=$(ls "$OMARCHY_HOME/themes" 2>/dev/null | wc -l | tr -d ' ')
    (( n > 0 )) || die "aucun thème matérialisé dans $OMARCHY_HOME/themes — sparse-checkout ko."
    ok "$n thèmes disponibles"
  fi

  info "taille : $(du -sh "$OMARCHY_HOME" 2>/dev/null | cut -f1 || echo '?')"
}

# =============================================================== ⑦ shell ====
# Sur un vrai poste Omarchy, le prompt (starship), les alias, les fonctions et
# la chaîne bash viennent du paquet `omarchy` (/usr/share/omarchy + /etc/skel).
# On ne l'installe pas → on rétablit la même chaîne depuis le dépôt vendoré.
DOTCONFIGS=(
  config/starship.toml:.config/starship.toml
  config/lazygit/config.yml:.config/lazygit/config.yml
  config/btop/btop.conf:.config/btop/btop.conf
  config/git/config:.config/git/config
)

# module [hostname] du prompt : repère visuel rapide entre machines. starship
# affiche déjà $hostname si on l'active ; ici on lui donne en plus une
# couleur stable dérivée du hostname (mêmes 10 nœuds ──▶ mêmes 10 couleurs,
# jamais deux runs différents sur la même machine). DOTCONFIGS écrase
# starship.toml à chaque run (cp -af) : repartir d'une table [hostname]
# propre à chaque fois suffit, pas besoin de marqueurs pour dédupliquer.
configure_starship_hostname() {
  local toml="$HOME/.config/starship.toml"
  [[ -f "$toml" ]] || { warn "starship.toml absent — hostname du prompt non configuré"; return 0; }

  local host palette color h
  host="$(hostname -s 2>/dev/null || echo "$TS_HOSTNAME")"
  palette=(
    "#f38ba8" "#fab387" "#f9e2af" "#a6e3a1" "#94e2d5"
    "#89dceb" "#89b4fa" "#74c7ec" "#cba6f7" "#f5c2e7"
  )
  h="$(printf '%s' "$host" | cksum | cut -d' ' -f1)"
  color="${palette[$(( h % ${#palette[@]} ))]}"

  if (( DRY_RUN )); then
    info "hostname du prompt : $host → $color (dry-run, non écrit)"
    return 0
  fi

  # retire une éventuelle table [hostname] existante (vendorée ou d'un run précédent)
  # + injecte $hostname dans le `format` top-level : le vendoré omarchy a un
  # format personnalisé ("[$directory$git_branch$git_status]($style)$character",
  # sans $all) — activer [hostname] ne suffit pas, starship n'affiche QUE ce
  # que `format` référence explicitement.
  awk '
    /^\[hostname\]/ { skip=1; next }
    /^\[/ && skip   { skip=0 }
    !skip
  ' "$toml" | awk '
    !done && /^\[/ { done=1 }
    !done && /^format[[:space:]]*=/ && $0 !~ /\$hostname/ {
      sub(/= *"/, "&$hostname ")
    }
    { print }
  ' > "$toml.tmp" && mv "$toml.tmp" "$toml"

  cat >> "$toml" <<EOF

[hostname]
ssh_only = false
disabled = false
style = "bold $color"
format = "[\$hostname](\$style) "
EOF
  ok "hostname du prompt : $host ($color)"
}

# Identité git (perso par défaut, IBA sur les remotes gitee/gitlab.sw.iba.net) :
# fichiers de overlay/git/ déposés dans ~/.config/devbox/git/, inclus depuis
# ~/.gitconfig. Jamais dans ~/.config/git/config : Omarchy le possède et
# DOTCONFIGS le réécrit. --file explicite : sans lui, `git config --global`
# écrit dans ~/.config/git/config quand ~/.gitconfig n'existe pas encore.
# Tâches mise GLOBALES (appelables de n'importe où) : drop-in conf.d plutôt
# que ~/.config/mise/config.toml, qui peut appartenir à l'utilisateur/Omarchy.
# Pointe sur le script du dépôt : un git pull suffit à le mettre à jour.
# Déclare aussi node (LTS) globalement : sans version globale, le shim mise
# `node` échoue hors projet (« No version is set for shim: node ») et casse
# les hooks Claude Code qui l'appellent.
# Et hush (github.com/jgsqware/hush, sortie Ansible lisible) via le backend
# go: de mise — pas encore de release GitHub — d'où go déclaré aussi ;
# `mise up` (upgrade.sh) le suit sur le dernier commit de main.
# flw (github.com/jgsqware/flw, TUI GitLab sur glab) vient de ses releases
# GitHub (backend github:, binaire linux/darwin amd64/arm64, pas de go
# install) ; `mise up` prend la dernière release, et `:update` dans flw
# aussi. L'ancienne install go:github.com/jgsqware/flw est désinstallée.
# minimum_release_age = "0" : c'est notre propre outil, pas de quarantaine
# de 24 h (défaut mise) — sinon latest est introuvable juste après une
# release et TOUTE commande mise (mise run…) échoue sur l'auto-install.
install_mise_global_tasks() {
  local f="${XDG_CONFIG_HOME:-$HOME/.config}/mise/conf.d/devbox.toml" want
  want="# devbox — posé par bootstrap.sh (install_mise_global_tasks), ne pas éditer
[tools]
node = \"lts\"
go = \"latest\"
\"go:github.com/jgsqware/hush/cmd/hush\" = \"latest\"
\"github:jgsqware/flw\" = { version = \"latest\", minimum_release_age = \"0\" }

[tasks.pkg-add]
description = \"devbox : cherche, installe, ajoute à packages.txt, commite, pousse, resync la flotte\"
file = \"$SCRIPT_DIR/pkg-add.sh\"

[tasks.deck]
description = \"ov deck dans ce pane Rex : les agents de toutes les machines (app Rex détectée, ou [app])\"
file = \"$SCRIPT_DIR/deck.sh\""
  if [[ -f "$f" && "$(cat "$f")" == "$want" ]]; then
    ok "tâches mise globales pkg-add et deck déjà en place"
    return 0
  fi
  run mkdir -p "$(dirname "$f")"
  if (( DRY_RUN )); then info "écrirait $f (tâche globale pkg-add)"; return 0; fi
  printf '%s\n' "$want" > "$f"
  ok "tâche mise globale : mise run pkg-add <paquet> (de n'importe où) — $f"
  if has mise; then
    run mise install node@lts && ok "node LTS global (mise)" || warn "mise install node@lts a échoué"
    run mise install go@latest && run mise install go:github.com/jgsqware/hush/cmd/hush@latest \
      && ok "hush global (mise, go install)" || warn "installation de hush (mise) échouée"
    # L'ancien flw (go:) n'est retiré qu'une fois la release installée.
    local flw_ok=0
    run mise install github:jgsqware/flw@latest \
      && { flw_ok=1; ok "flw global (mise, release GitHub)"; } \
      || warn "installation de flw (mise) échouée — l'ancien flw reste"
    if (( flw_ok )) && mise ls --installed go:github.com/jgsqware/flw 2>/dev/null | grep -q .; then
      run mise uninstall --all go:github.com/jgsqware/flw \
        && ok "ancien flw (go install) retiré" || warn "désinstallation de l'ancien flw (go:) échouée"
    fi
  fi
}

# lazygit : presse-papier sans xclip/xsel/wl-clipboard (poste headless, SSH).
# Le config.yml vient d'Omarchy (DOTCONFIGS, réécrit à chaque passage) : notre
# surcouche vit à part, ~/.config/devbox/lazygit.yml, empilée via
# LG_CONFIG_FILE (rc.d/50-clip.sh).
install_lazygit_overlay() {
  local src="$OVERLAY_DIR/lazygit/devbox.yml" dst="${XDG_CONFIG_HOME:-$HOME/.config}/devbox/lazygit.yml"
  [[ -r "$src" ]] || return 0
  run mkdir -p "${dst%/*}"
  run cp -af "$src" "$dst"
  ok "lazygit : presse-papier pbcopy / OSC 52 → $dst"
}

# tmux n'est plus utilisé : retire ce que les anciennes versions avaient posé
# (rc.d, plugin tmux-agent-sidebar, overlay devbox.conf). Le paquet tmux,
# lui, n'est pas désinstallé (pacman -Rns tmux à la main si voulu).
remove_tmux_leftovers() {
  local p gone=()
  for p in "$RC_D/50-tmux.sh" "$HOME/.tmux/plugins/tmux-agent-sidebar" "$HOME/.config/tmux/devbox.conf"; do
    [[ -e "$p" || -L "$p" ]] || continue
    run rm -rf "$p"; gone+=("${p/#$HOME/\~}")
  done
  (( DRY_RUN )) || rmdir "$HOME/.tmux/plugins" "$HOME/.tmux" 2>/dev/null || true
  local conf="$HOME/.config/tmux/tmux.conf"
  if grep -q 'devbox.conf' "$conf" 2>/dev/null; then
    run sed -i '/^# devbox (géré par bootstrap.sh)$/d; /^source-file -q ~\/.config\/tmux\/devbox.conf$/d' "$conf"
    gone+=("ligne devbox de tmux.conf")
  fi
  (( ${#gone[@]} )) && ok "restes tmux retirés : ${gone[*]}"
  return 0
}

install_git_identity() {
  [[ -r "$OVERLAY_DIR/git/identity" ]] || return 0
  local dir="${XDG_CONFIG_HOME:-$HOME/.config}/devbox/git" inc
  run mkdir -p "$dir"
  run cp -af "$OVERLAY_DIR/git/." "$dir/"
  inc="$dir/identity"
  if git config --file "$HOME/.gitconfig" --get-all include.path 2>/dev/null | grep -qxF "$inc"; then
    ok "identité git déjà incluse dans ~/.gitconfig"
  else
    run git config --file "$HOME/.gitconfig" --add include.path "$inc"
    ok "identité git incluse dans ~/.gitconfig (perso ; IBA sur gitee/gitlab.sw.iba.net)"
  fi
}

# Couche privée : clone ou met à jour $PRIVATE_REPO dans $PRIVATE_DIR, chargé
# ensuite par rc.d/90-private.sh. JAMAIS bloquant : machine sans accès, node2
# éteint, hors ligne → avertissement, et la dernière copie (s'il y en a une)
# reste en place. BatchMode : pas de prompt ssh pendant un sync de la flotte.
sync_private() {
  local ssh_cmd="ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new"
  if [[ -d "$PRIVATE_DIR/.git" ]]; then
    if run env GIT_SSH_COMMAND="$ssh_cmd" git -C "$PRIVATE_DIR" pull -q --ff-only; then
      ok "couche privée à jour → $PRIVATE_DIR"
    else
      warn "couche privée : pull impossible ($PRIVATE_REPO) — dernière copie conservée"
    fi
  elif run env GIT_SSH_COMMAND="$ssh_cmd" git clone -q "$PRIVATE_REPO" "$PRIVATE_DIR" 2>/dev/null; then
    ok "couche privée clonée → $PRIVATE_DIR"
  else
    warn "couche privée : $PRIVATE_REPO injoignable — ignorée (DEVBOX_PRIVATE_REPO pour changer)"
  fi
}

# Sur un vrai Omarchy : ni ~/.bashrc, ni tmux/btop/git, ni le moteur — on ne
# touche qu'au hostname coloré du prompt, en place et avec sauvegarde de
# starship.toml avant la toute première modification.
do_shell_light() {
  step "⑦" "Prompt hostname + identité git + rc.d atuin/s/c/git (Omarchy détecté — reste de l'étape sauté)"
  local toml="$HOME/.config/starship.toml"
  if [[ -f "$toml" ]] && ! grep -q '^format.*\$hostname' "$toml"; then
    run mkdir -p "$BACKUP_DIR/.config"
    run cp -a "$toml" "$BACKUP_DIR/.config/starship.toml"
    info "sauvegarde: $BACKUP_DIR/.config/starship.toml"
  fi
  configure_starship_hostname
  install_git_identity
  install_mise_global_tasks
  install_lazygit_overlay

  # rc.d « sûrs » sur un vrai Omarchy : SEULS ceux-là sont posés ici —
  # 10-env.sh forcerait OMARCHY_THEME_HEADLESS=1 et un OMARCHY_PATH devbox,
  # faux sur un vrai Omarchy. Le loader est AJOUTÉ à ~/.bashrc (jamais
  # réécrit), avec sauvegarde, s'il n'y est pas déjà.
  local f copied=()
  run mkdir -p "$RC_D"
  for f in "${OMARCHY_SAFE_RC[@]}"; do
    [[ -r "$OVERLAY_DIR/bash/rc.d/$f" ]] || continue
    run cp -af "$OVERLAY_DIR/bash/rc.d/$f" "$RC_D/$f"
    copied+=("$f")
  done
  remove_tmux_leftovers
  sync_private
  (( ${#copied[@]} )) || return 0
  ok "rc.d déposés → $RC_D : ${copied[*]}"
  if grep -q 'devbox/rc.d' "$HOME/.bashrc" 2>/dev/null; then
    ok "loader rc.d déjà dans ~/.bashrc"
  elif (( DRY_RUN )); then
    info "aurait ajouté le loader rc.d à ~/.bashrc"
  else
    if [[ -f "$HOME/.bashrc" ]]; then
      mkdir -p "$BACKUP_DIR"; cp -a "$HOME/.bashrc" "$BACKUP_DIR/.bashrc"
      info "sauvegarde: $BACKUP_DIR/.bashrc"
    fi
    printf '%s\n' '
# >>> devbox >>>
for _devbox_rc in "$HOME"/.config/devbox/rc.d/*.sh; do
  [[ -r "$_devbox_rc" ]] && source "$_devbox_rc"
done
unset _devbox_rc
# <<< devbox <<<' >> "$HOME/.bashrc"
    ok "loader rc.d ajouté à ~/.bashrc"
  fi
}

do_shell() {
  step "⑦" "Shell omarchy (prompt, alias, fonctions)"
  [[ -d "$OMARCHY_HOME/default/bash" ]] \
    || die "$OMARCHY_HOME/default/bash absent — l'étape ⑥ a-t-elle tourné ?"

  # ~/.bashrc et ~/.bash_profile appartiennent au dépôt : sauvegarde puis écrase
  local f dst
  for f in bashrc bash_profile; do
    dst="$HOME/.$f"
    [[ -r "$OVERLAY_DIR/bash/$f" ]] || continue
    if [[ -e "$dst" ]] && ! same_file "$OVERLAY_DIR/bash/$f" "$dst"; then
      run mkdir -p "$BACKUP_DIR"
      run cp -a "$dst" "$BACKUP_DIR/.$f"
      info "sauvegarde: $BACKUP_DIR/.$f"
    fi
    run cp -af "$OVERLAY_DIR/bash/$f" "$dst"
  done
  ok "~/.bashrc + ~/.bash_profile déployés (chaîne omarchy → \$OMARCHY_PATH)"

  # les rc.d : les vrais réglages, versionnés
  if [[ -d "$OVERLAY_DIR/bash/rc.d" ]]; then
    run mkdir -p "$RC_D"
    run cp -af "$OVERLAY_DIR/bash/rc.d/." "$RC_D/"
    ok "overlay rc.d déposé → $RC_D ($(ls "$OVERLAY_DIR/bash/rc.d" | wc -l | tr -d ' ') fichiers)"
  fi
  sync_private

  # override local (NE converge pas : propre à ce nœud)
  if [[ -n "$START_DIR" ]]; then
    run mkdir -p "$RC_D"
    runsh "printf 'export DEVBOX_START_DIR=%q\\n' '$START_DIR' > $(printf '%q' "$RC_D")/05-local-start-dir.sh"
    ok "override local : DEVBOX_START_DIR=$START_DIR"
  fi

  # configs livrées par le dépôt omarchy (prompt starship en tête)
  local pair src rel n=0
  for pair in "${DOTCONFIGS[@]}"; do
    src="$OMARCHY_HOME/${pair%%:*}"; rel="${pair#*:}"
    [[ -r "$src" ]] || { warn "absent du dépôt : ${pair%%:*}"; continue; }
    if [[ -e "$HOME/$rel" ]] && ! same_file "$src" "$HOME/$rel"; then
      run mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
      run cp -a "$HOME/$rel" "$BACKUP_DIR/$rel"
    fi
    run mkdir -p "$HOME/$(dirname "$rel")"
    run cp -af "$src" "$HOME/$rel"
    n=$((n+1))
  done
  ok "$n configs installées (starship.toml, lazygit, btop, git)"
  configure_starship_hostname
  install_git_identity
  install_mise_global_tasks
  install_lazygit_overlay
  remove_tmux_leftovers

  # terminfo Ghostty (TERM=xterm-ghostty) : Ghostty ne le publie pas en tant
  # que source (généré à sa compilation) et [omarchy] ne le publie qu'en
  # ARCH=x86_64 alors que le contenu est 100% portable (juste des séquences
  # d'échappement) — vendoré dans overlay/terminfo/, compilé ici avec tic.
  # Sans ça : `missing or unsuitable terminal: xterm-ghostty` en SSH depuis
  # un client Ghostty vers cette machine.
  local ti_src="$OVERLAY_DIR/terminfo/xterm-ghostty.terminfo"
  if [[ -r "$ti_src" ]] && has tic && ! infocmp xterm-ghostty >/dev/null 2>&1; then
    if asroot tic -x -o /usr/share/terminfo "$ti_src"; then
      ok "terminfo xterm-ghostty installé (/usr/share/terminfo)"
    else
      warn "tic a échoué sur $ti_src — TERM=xterm-ghostty restera cassé en SSH"
    fi
  fi
}

# ============================================================== ⑧ thème =====
do_theme() {
  step "⑧" "Thème headless : $THEME"
  export OMARCHY_PATH="$OMARCHY_HOME"
  export OMARCHY_THEME_HEADLESS=1
  export PATH="$OMARCHY_HOME/bin:$PATH"

  has omarchy-theme-set || die "omarchy-theme-set introuvable — l'étape ⑥ a-t-elle tourné ?"

  # overlay : les templates utilisateur priment sur les templates intégrés
  if [[ -d "$OVERLAY_DIR/omarchy/themed" ]]; then
    run mkdir -p "$HOME/.config/omarchy/themed"
    run cp -af "$OVERLAY_DIR/omarchy/themed/." "$HOME/.config/omarchy/themed/"
    ok "overlay templates déposé (zellij.kdl.tpl…)"
  fi

  run omarchy-theme-set "$THEME" || die "thème '$THEME' inconnu (voir $OMARCHY_HOME/themes/)"
  ok "thème appliqué → ~/.local/state/omarchy/current/theme/"

  # zellij : un lien + une ligne de config, zéro code
  if has zellij; then
    run mkdir -p "$HOME/.config/zellij/themes"
    run ln -nsf "$HOME/.local/state/omarchy/current/theme/zellij.kdl" \
                "$HOME/.config/zellij/themes/omarchy.kdl"
    if ! grep -q '^theme "omarchy"' "$HOME/.config/zellij/config.kdl" 2>/dev/null; then
      runsh "echo 'theme \"omarchy\"' >> \"\$HOME/.config/zellij/config.kdl\""
    fi
    ok "zellij câblé"
  fi
}

# ========================================================== ⑨ tailscale =====
# Pas de SERVEUR sshd : le seul accès entrant voulu est via la tailnet, donc
# c'est Tailscale SSH (`tailscale up --ssh`) qui sert — pas de port 22 ouvert
# ailleurs, l'ACL de la tailnet fait office de pare-feu. `--operator` évite
# d'avoir à sudo pour tailscale up/set/status au quotidien. Le paquet openssh
# reste installé : il fournit aussi le CLIENT `ssh` (git clone en ssh, etc.),
# qu'on ne veut surtout pas retirer — seul le service sshd est désactivé.

# sshd (le service, pas le paquet openssh — le binaire client ssh reste utile)
# n'a plus de raison de tourner une fois Tailscale SSH actif : son port 22
# resterait ouvert hors tailnet, contradiction directe avec l'ACL. N'est
# appelée qu'une fois la tailnet confirmée jointe (voir do_tailscale) —
# jamais tant qu'on n'a pas la certitude que la tailnet a pris le relais.
cleanup_sshd() {
  has sshd || return 0
  if systemctl is-active --quiet sshd 2>/dev/null || systemctl is-enabled --quiet sshd 2>/dev/null; then
    asroot systemctl disable --now sshd
    ok "sshd désactivé — accès distant 100% Tailscale SSH (client ssh conservé)"
  fi
}

# mosh : la poignée de main passe par Tailscale SSH (qui lance mosh-server),
# puis la session vit en UDP 60000-61000. ufw actif (vrai Omarchy : deny
# incoming par défaut) bloquerait ces paquets — Tailscale SSH, lui, est
# intercepté par tailscaled et ne passe pas par INPUT. On n'ouvre que sur
# tailscale0 : jamais exposé hors tailnet, l'ACL reste le vrai pare-feu.
open_mosh_ufw() {
  has mosh-server && has ufw || return 0
  asroot ufw status 2>/dev/null | grep -q '^Status: active' || return 0
  asroot ufw allow in on tailscale0 to any port 60000:61000 proto udp comment 'mosh via tailnet' >/dev/null \
    && ok "ufw : mosh (UDP 60000-61000) ouvert sur tailscale0" \
    || warn "ufw : règle mosh non posée — mosh retombera sur ssh"
}

# proxy SOCKS5 opt-in (--with-socks5) : microsocks lié à l'IP tailnet du nœud,
# jamais 0.0.0.0 — injoignable hors tailnet, l'ACL Tailscale décide qui s'en
# sert (sans auth côté proxy : tout nœud autorisé par l'ACL peut l'utiliser).
# IP figée dans l'unité : une IP tailnet est stable pour un nœud donné.
# Au boot, tailscale0 peut ne pas encore porter l'IP quand l'unité démarre :
# le bind échoue, Restart=always la relance jusqu'à ce que l'IP soit là.
# Sans le flag, rien n'est touché (ni installé, ni désactivé).
SOCKS5_UNIT=devbox-socks5.service
setup_socks5() {
  (( WITH_SOCKS5 )) || return 0
  [[ "$SOCKS5_PORT" =~ ^[0-9]+$ ]] && (( SOCKS5_PORT >= 1 && SOCKS5_PORT <= 65535 )) \
    || die "--with-socks5 : port invalide « $SOCKS5_PORT »"
  has microsocks || asroot pacman -S --needed --noconfirm microsocks
  local ip
  if (( DRY_RUN )); then ip="<ip-tailnet>"
  else
    ip="$(tailscale ip -4 2>/dev/null | head -1)"
    [[ -n "$ip" ]] || { warn "SOCKS5 : pas d'IP tailnet — proxy non installé"; return 0; }
  fi
  local unit="[Unit]
Description=devbox — proxy SOCKS5 (microsocks) sur la tailnet
After=tailscaled.service network-online.target
Wants=tailscaled.service network-online.target

[Service]
ExecStart=/usr/bin/microsocks -i $ip -p $SOCKS5_PORT
Restart=always
RestartSec=5
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait /etc/systemd/system/$SOCKS5_UNIT (microsocks -i $ip -p $SOCKS5_PORT)"
  elif [[ "$(cat "/etc/systemd/system/$SOCKS5_UNIT" 2>/dev/null)" != "$unit" ]]; then
    printf '%s\n' "$unit" | asroot tee "/etc/systemd/system/$SOCKS5_UNIT" >/dev/null
    asroot systemctl daemon-reload
    asroot systemctl restart "$SOCKS5_UNIT"
  fi
  asroot systemctl enable --now "$SOCKS5_UNIT"
  if has ufw && asroot ufw status 2>/dev/null | grep -q '^Status: active'; then
    asroot ufw allow in on tailscale0 to any port "$SOCKS5_PORT" proto tcp comment 'socks5 via tailnet' >/dev/null \
      && ok "ufw : SOCKS5 (TCP $SOCKS5_PORT) ouvert sur tailscale0" \
      || warn "ufw : règle SOCKS5 non posée"
  fi
  ok "proxy SOCKS5 actif : socks5://$TS_HOSTNAME:$SOCKS5_PORT ($ip) — à restreindre via l'ACL"
}

# proxy SOCKS5 local opt-in (--with-socks5-local) : le sens inverse de
# --with-socks5, pour un hôte qui n'est PAS sur la tailnet mais héberge ce nœud
# (Mac → VM OrbStack). microsocks écoute sur 127.0.0.1 — OrbStack le publie
# sur localhost du Mac, la tailnet ne le voit pas — et sort par ce nœud, donc
# atteint les services web tailnet-only. La résolution DNS (MagicDNS) se fait
# ici si le navigateur délègue le DNS au proxy (socks5h / « Proxy DNS »).
# Même port que --with-socks5 possible : adresses de bind différentes.
# Sans le flag, rien n'est touché.
SOCKS5_LOCAL_UNIT=devbox-socks5-local.service
setup_socks5_local() {
  (( WITH_SOCKS5_LOCAL )) || return 0
  [[ "$SOCKS5_LOCAL_PORT" =~ ^[0-9]+$ ]] && (( SOCKS5_LOCAL_PORT >= 1 && SOCKS5_LOCAL_PORT <= 65535 )) \
    || die "--with-socks5-local : port invalide « $SOCKS5_LOCAL_PORT »"
  has microsocks || asroot pacman -S --needed --noconfirm microsocks
  local unit="[Unit]
Description=devbox — proxy SOCKS5 (microsocks) 127.0.0.1:$SOCKS5_LOCAL_PORT vers la tailnet
After=tailscaled.service network-online.target
Wants=tailscaled.service network-online.target

[Service]
ExecStart=/usr/bin/microsocks -i 127.0.0.1 -p $SOCKS5_LOCAL_PORT
Restart=always
RestartSec=5
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait /etc/systemd/system/$SOCKS5_LOCAL_UNIT (microsocks -i 127.0.0.1 -p $SOCKS5_LOCAL_PORT)"
  elif [[ "$(cat "/etc/systemd/system/$SOCKS5_LOCAL_UNIT" 2>/dev/null)" != "$unit" ]]; then
    printf '%s\n' "$unit" | asroot tee "/etc/systemd/system/$SOCKS5_LOCAL_UNIT" >/dev/null
    asroot systemctl daemon-reload
    asroot systemctl restart "$SOCKS5_LOCAL_UNIT"
  fi
  asroot systemctl enable --now "$SOCKS5_LOCAL_UNIT"
  ok "proxy SOCKS5 local actif : navigateur du Mac → socks5://localhost:$SOCKS5_LOCAL_PORT (DNS via le proxy)"
}

# relais SOCKS5 opt-in (--with-socks5-relay <hôte:port>) : pour un hôte qui
# n'est PAS sur la tailnet mais héberge ce nœud (Mac → VM OrbStack) et veut
# le proxy SOCKS5 d'un AUTRE nœud tailnet (ex. iba, qui sort sur un réseau
# privé). Chrome ne sait pas chaîner deux proxies : socat relaie donc en TCP
# brut 127.0.0.1:<port> → <hôte:port> — OrbStack le publie sur localhost du
# Mac — et le navigateur parle SOCKS5 directement au proxy distant, qui résout
# lui-même les noms (DNS du réseau privé). Un PAC côté navigateur répartit
# entre ce relais et --with-socks5-local. Sans le flag, rien n'est touché.
SOCKS5_RELAY_UNIT=devbox-socks5-relay.service
setup_socks5_relay() {
  [[ -n "$SOCKS5_RELAY_UPSTREAM" ]] || return 0
  [[ "$SOCKS5_RELAY_UPSTREAM" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] \
    || die "--with-socks5-relay : hôte:port attendu, pas « $SOCKS5_RELAY_UPSTREAM »"
  [[ "$SOCKS5_RELAY_PORT" =~ ^[0-9]+$ ]] && (( SOCKS5_RELAY_PORT >= 1 && SOCKS5_RELAY_PORT <= 65535 )) \
    || die "--with-socks5-relay : port invalide « $SOCKS5_RELAY_PORT »"
  has socat || asroot pacman -S --needed --noconfirm socat
  local unit="[Unit]
Description=devbox — relais SOCKS5 127.0.0.1:$SOCKS5_RELAY_PORT -> $SOCKS5_RELAY_UPSTREAM
After=tailscaled.service network-online.target
Wants=tailscaled.service network-online.target

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:$SOCKS5_RELAY_PORT,bind=127.0.0.1,fork,reuseaddr TCP:$SOCKS5_RELAY_UPSTREAM
Restart=always
RestartSec=5
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait /etc/systemd/system/$SOCKS5_RELAY_UNIT (127.0.0.1:$SOCKS5_RELAY_PORT -> $SOCKS5_RELAY_UPSTREAM)"
  elif [[ "$(cat "/etc/systemd/system/$SOCKS5_RELAY_UNIT" 2>/dev/null)" != "$unit" ]]; then
    printf '%s\n' "$unit" | asroot tee "/etc/systemd/system/$SOCKS5_RELAY_UNIT" >/dev/null
    asroot systemctl daemon-reload
    asroot systemctl restart "$SOCKS5_RELAY_UNIT"
  fi
  asroot systemctl enable --now "$SOCKS5_RELAY_UNIT"
  ok "relais SOCKS5 actif : navigateur du Mac → socks5://localhost:$SOCKS5_RELAY_PORT (→ $SOCKS5_RELAY_UPSTREAM)"
}

# relais Obsidian LiveSync opt-in (--with-livesync-relay <url>) : pour un hôte
# qui n'est PAS sur la tailnet mais héberge ce nœud (Mac → VM OrbStack). socat
# écoute en HTTP sur 127.0.0.1 — OrbStack le publie sur localhost du Mac, la
# tailnet ne le voit pas — et ouvre lui-même le TLS vers <url>, certificat
# ts.net vérifié contre les CA système. Le nom du certificat colle donc
# toujours : rien à écrire dans /etc/hosts côté Mac, Obsidian pointe sur
# http://localhost:<port>. Le clair ne quitte pas la machine physique.
# Sans le flag, rien n'est touché.
LIVESYNC_UNIT=devbox-livesync-relay.service
setup_livesync_relay() {
  [[ -n "$LIVESYNC_URL" ]] || return 0
  [[ "$LIVESYNC_URL" =~ ^https://([A-Za-z0-9.-]+)(:([0-9]+))?/?$ ]] \
    || die "--with-livesync-relay : URL https://hôte[:port] attendue, pas « $LIVESYNC_URL »"
  local host="${BASH_REMATCH[1]}" rport="${BASH_REMATCH[3]:-443}"
  [[ "$LIVESYNC_PORT" =~ ^[0-9]+$ ]] && (( LIVESYNC_PORT >= 1 && LIVESYNC_PORT <= 65535 )) \
    || die "--with-livesync-relay : port invalide « $LIVESYNC_PORT »"
  has socat || asroot pacman -S --needed --noconfirm socat
  local unit="[Unit]
Description=devbox — relais Obsidian LiveSync 127.0.0.1:$LIVESYNC_PORT -> $LIVESYNC_URL
After=tailscaled.service network-online.target
Wants=tailscaled.service network-online.target

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:$LIVESYNC_PORT,bind=127.0.0.1,fork,reuseaddr OPENSSL:$host:$rport,verify=1,cafile=/etc/ssl/certs/ca-certificates.crt
Restart=always
RestartSec=5
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait /etc/systemd/system/$LIVESYNC_UNIT (127.0.0.1:$LIVESYNC_PORT -> $host:$rport)"
  elif [[ "$(cat "/etc/systemd/system/$LIVESYNC_UNIT" 2>/dev/null)" != "$unit" ]]; then
    printf '%s\n' "$unit" | asroot tee "/etc/systemd/system/$LIVESYNC_UNIT" >/dev/null
    asroot systemctl daemon-reload
    asroot systemctl restart "$LIVESYNC_UNIT"
  fi
  asroot systemctl enable --now "$LIVESYNC_UNIT"
  ok "relais LiveSync actif : Obsidian → http://localhost:$LIVESYNC_PORT (→ $LIVESYNC_URL)"
}

# serveur Rex (multiplexeur, superlogical.com/rex) joignable depuis Rex for Mac.
# Binaire seul (--tarball → /usr/local/bin) : pas d'unités système, pas de
# dépôt pacman (pacman -Syu est bloqué sous Omarchy). Serveur PERSONNEL en
# unité systemd --user + linger : il tourne sous notre compte, survit à la
# déconnexion et au reboot.
# Écoute sur l'IP tailnet (tailnet://:7297), PAS derrière Tailscale Serve :
# Serve ne transmet pas l'identité des appareils tagués — or toute la flotte
# l'est, Macs compris — et Rex les refuse alors tous (403). tailnet:// demande
# à tailscaled qui appelle (whois), ce qui marche pour les tagués.
# --tailnet-allow-identified : un nœud tag:omarchy n'a pas de propriétaire, le
# mode par défaut (propriétaire seul) n'admettrait personne. Tout appelant que
# l'ACL laisse joindre ce port a donc un shell sous notre compte : à restreindre
# via l'ACL. Une connexion depuis l'IP tailnet du nœud lui-même est refusée
# par Rex (voulu) : tester depuis une autre machine.
REX_BIN=/usr/local/bin/rex
REX_UNIT=rex.service
setup_rex() {
  (( WITH_REX )) || { skip "Rex désactivé (--no-rex)"; return 0; }
  [[ "$REX_PORT" =~ ^[0-9]+$ ]] && (( REX_PORT >= 1 && REX_PORT <= 65535 )) \
    || die "Rex : port invalide « $REX_PORT »"
  if [[ ! -x "$REX_BIN" ]]; then
    # le script gère lui-même sudo ; une relance le met à jour (cf. upgrade.sh)
    asrootsh "curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh -s -- --tarball" \
      || { warn "Rex : installation échouée — serveur non configuré"; return 0; }
  fi
  local uid; uid="$(id -u)"
  local udir="$HOME/.config/systemd/user"
  local unit="[Unit]
Description=devbox — serveur Rex, joignable sur la tailnet (:$REX_PORT)

[Service]
ExecStart=$REX_BIN server run --extra-listen tailnet://:$REX_PORT --tailnet-allow-identified
Restart=always
RestartSec=5

[Install]
WantedBy=default.target"
  # linger : le gestionnaire systemd --user démarre au boot, sans session ouverte
  [[ -e "/var/lib/systemd/linger/$DEVBOX_USER" ]] || asroot loginctl enable-linger "$DEVBOX_USER"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait $udir/$REX_UNIT ($REX_BIN server run --extra-listen tailnet://:$REX_PORT)"
    return 0
  fi
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$uid}"
  local changed=0
  if [[ "$(cat "$udir/$REX_UNIT" 2>/dev/null)" != "$unit" ]]; then
    mkdir -p "$udir"
    printf '%s\n' "$unit" > "$udir/$REX_UNIT"
    systemctl --user daemon-reload
    changed=1
  fi
  if ! systemctl --user is-active -q "$REX_UNIT"; then
    # un serveur lancé hors unité (`rex server start`, ou autostart d'une
    # commande rex) tient déjà le socket : on ne l'arrête que s'il est vide
    # status sort en ≠ 0 sans serveur : || true, sinon set -e coupe le bootstrap
    local st; st="$("$REX_BIN" --autostart=false server status 2>/dev/null || true)"
    if [[ -n "$st" ]]; then
      if grep -q '^sessions: 0$' <<<"$st"; then
        "$REX_BIN" server stop >/dev/null 2>&1 || true; sleep 1
      else
        warn "Rex : un serveur hors unité tourne avec des sessions — laissé en place. Puis : rex server stop && systemctl --user start $REX_UNIT"
        systemctl --user enable "$REX_UNIT" >/dev/null 2>&1 || true
        return 0
      fi
    fi
    systemctl --user enable --now "$REX_UNIT" || warn "Rex : démarrage de $REX_UNIT échoué"
  elif (( changed )); then
    warn "Rex : unité modifiée — redémarrage NON automatique (couperait les sessions). Quand c'est possible : systemctl --user restart $REX_UNIT"
  fi
  systemctl --user enable -q "$REX_UNIT" 2>/dev/null || true
  if has ufw && asroot ufw status 2>/dev/null | grep -q '^Status: active'; then
    asroot ufw allow in on tailscale0 to any port "$REX_PORT" proto tcp comment 'rex via tailnet' >/dev/null \
      && ok "ufw : Rex (TCP $REX_PORT) ouvert sur tailscale0" \
      || warn "ufw : règle Rex non posée"
  fi
  if systemctl --user is-active -q "$REX_UNIT"; then
    ok "serveur Rex actif : http://$TS_HOSTNAME.<tailnet>.ts.net:$REX_PORT (Rex for Mac → Add Remote Host)"
  else
    warn "Rex : $REX_UNIT inactif — journalctl --user -u $REX_UNIT"
  fi
}

# VM OrbStack : /etc/resolv.conf est à l'origine un lien vers le resolver du
# Mac (/opt/orbstack-guest/etc/resolv.conf). tailscaled le remplace par son
# propre fichier ; au démarrage suivant il voit ce fichier + le `resolvconf`
# de systemd-resolvconf (sans systemd-resolved) et passe en mode "openresolv",
# qui échoue → aucun DNS amont, plus rien ne se résout hors tailnet (vu sur
# mini). Remettre le lien avant chaque démarrage le garde en mode "direct".
TS_ORB_DROPIN=/etc/systemd/system/tailscaled.service.d/orbstack-dns.conf
fix_orbstack_dns() {
  local orb=/opt/orbstack-guest/etc/resolv.conf
  [[ -e "$orb" ]] || return 0
  local conf="[Service]
# devbox : resolv.conf ← resolver OrbStack avant démarrage (sinon mode openresolv cassé)
ExecStartPre=-/usr/bin/ln -sfn $orb /etc/resolv.conf"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait $TS_ORB_DROPIN (resolv.conf OrbStack avant tailscaled)"
    return 0
  fi
  [[ "$(cat "$TS_ORB_DROPIN" 2>/dev/null)" == "$conf" ]] && { ok "DNS OrbStack : drop-in tailscaled déjà posé"; return 0; }
  asroot mkdir -p "$(dirname "$TS_ORB_DROPIN")"
  printf '%s\n' "$conf" | asroot tee "$TS_ORB_DROPIN" >/dev/null
  asroot systemctl daemon-reload
  ok "DNS OrbStack : drop-in tailscaled posé (effet au prochain démarrage de tailscaled)"
}

# VM OrbStack sur un Mac sous WARP : tailscaled sonde en direct (UDP) les IP
# locales annoncées par les peers (bridges docker/incus : 10.13.228.1 de wk,
# 172.17–29.0.1 de node2…). Côté Mac elles partent dans WARP, tombent sur une
# appli Access privée gaming1 et ouvrent une popup "identity_denied" à chaque
# sonde. Le chemin direct est de toute façon impossible (relais DERP) : on jette
# l'UDP sortant du port tailscaled vers les plages privées routées par WARP —
# toutes, pas IP par IP (chaque peer en annonce d'autres). 192.168/16 (LAN
# maison) reste ouvert ; le reste de la VM n'est pas concerné (filtre sport).
TS_WARP_DENY=(${DEVBOX_TS_WARP_DENY:-10.0.0.0/8 172.16.0.0/12})
TS_WARP_PORT="${DEVBOX_TS_PORT:-41641}"
TS_WARP_NFT=/etc/devbox/warp-guard.nft
TS_WARP_DROPIN=/etc/systemd/system/tailscaled.service.d/warp-guard.conf
guard_orbstack_warp() {
  [[ -e /opt/orbstack-guest/etc/resolv.conf ]] || return 0
  has nft || { warn "nft absent : sondes tailscale vers ${TS_WARP_DENY[*]} non bloquées"; return 0; }
  local set; set="$(IFS=,; echo "${TS_WARP_DENY[*]}")"
  # table dédiée, recréée à chaque chargement (le `table` vide rend le delete sûr)
  local rules="table inet devbox_warp
delete table inet devbox_warp
table inet devbox_warp {
  chain output {
    type filter hook output priority 0; policy accept;
    ip daddr { $set } udp sport $TS_WARP_PORT counter drop comment \"tailscale -> WARP/Access\"
  }
}"
  local conf="[Service]
# devbox : UDP sortant vers ${TS_WARP_DENY[*]} jeté (popup Cloudflare Access via WARP du Mac)
ExecStartPre=-/usr/bin/nft -f $TS_WARP_NFT"
  if (( DRY_RUN )); then
    info "[dry-run] écrirait $TS_WARP_NFT + $TS_WARP_DROPIN (UDP → ${TS_WARP_DENY[*]} jeté)"
    return 0
  fi
  if [[ "$(cat "$TS_WARP_NFT" 2>/dev/null)" != "$rules" || "$(cat "$TS_WARP_DROPIN" 2>/dev/null)" != "$conf" ]]; then
    asroot mkdir -p "$(dirname "$TS_WARP_NFT")" "$(dirname "$TS_WARP_DROPIN")"
    printf '%s\n' "$rules" | asroot tee "$TS_WARP_NFT" >/dev/null
    printf '%s\n' "$conf" | asroot tee "$TS_WARP_DROPIN" >/dev/null
    asroot systemctl daemon-reload
  fi
  # chargé tout de suite aussi : pas besoin d'attendre un redémarrage de tailscaled
  asroot nft -f "$TS_WARP_NFT" \
    && ok "WARP : UDP sortant vers ${TS_WARP_DENY[*]} jeté (nft inet devbox_warp)" \
    || warn "WARP : échec du chargement de $TS_WARP_NFT"
}

do_tailscale() {
  step "⑨" "Tailscale"
  has tailscale || die "tailscale non installé (étape ③)."
  fix_orbstack_dns
  guard_orbstack_warp
  asroot systemctl enable --now tailscaled

  # opérateur/ssh/tag/cleanup sont idempotents : à rejouer à CHAQUE run dès
  # que la tailnet est jointe, pas seulement le run où --with-tailscale a été
  # passé — sinon un simple `mise run bootstrap` sans ce flag les saute tout
  # le temps une fois la tailnet déjà rejointe une première fois.
  #
  # Tout dans UN SEUL `tailscale up` (pas de `set` séparé) : --advertise-tags
  # n'existe que sur `up`, pas `set` ("flag provided but not defined") — et
  # `up` en reconfiguration exige de RE-mentionner tous les prefs non-défaut
  # déjà actifs ("requires mentioning all non-default flags"), donc operator
  # et --ssh doivent être sur la même ligne à chaque run, jamais posés à part.
  local up_flags=(--hostname="$TS_HOSTNAME" --accept-dns=true --advertise-tags=tag:omarchy --operator="$DEVBOX_USER" --ssh)

  if ! (( DRY_RUN )) && tailscale status >/dev/null 2>&1; then
    ok "déjà connecté à la tailnet"
    # prefs locales qu'on ne gère pas mais que `up` exige de re-mentionner :
    # un nœud avec --accept-routes (posé à la main) faisait échouer le up.
    asroot tailscale debug prefs 2>/dev/null | grep -q '"RouteAll": *true' && up_flags+=(--accept-routes)
    if ! asroot tailscale up "${up_flags[@]}"; then
      # SURTOUT ne pas enchaîner sur cleanup_sshd : sans Tailscale SSH actif,
      # couper sshd laisse la machine sans aucun accès distant. Cas typique :
      # session en cours via sshd sur la tailnet → tailscale refuse de la
      # couper sans --accept-risk=lose-ssh (voulu : on ne la coupe pas en auto).
      warn "tailscale up a échoué — sshd CONSERVÉ. Depuis une session locale (ou tmux) :
  sudo tailscale up ${up_flags[*]} --accept-risk=lose-ssh"
      open_mosh_ufw
      return 0
    fi
  elif (( WITH_TAILSCALE )); then
    info "authentification interactive — l'IdP est en OTP seul (code par mail)"
    asroot tailscale up "${up_flags[@]}"
    ok "tailnet rejointe en tant que $TS_HOSTNAME (tag:omarchy)"
  else
    skip "désactivé (--no-tailscale) — relance sans ce flag pour rejoindre la tailnet"
    return 0
  fi

  if (( DRY_RUN )) || asroot tailscale debug prefs 2>/dev/null | grep -q '"RunSSH": *true'; then
    ok "opérateur $DEVBOX_USER + Tailscale SSH actifs (tag:omarchy)"
    cleanup_sshd
  else
    warn "Tailscale SSH toujours inactif après tailscale up — sshd CONSERVÉ"
  fi
  open_mosh_ufw
  setup_socks5
  setup_socks5_local
  setup_socks5_relay
  setup_livesync_relay
  setup_rex
}

# ============================================================ ⑩ cli-auth =====
# gh + claude : mêmes machines à provisionner à chaque fois, donc auth
# interactive par défaut ici plutôt que manuelle poste par poste — mais
# jamais si déjà authentifié (idempotent, même logique que `tailscale up`
# plus haut : on vérifie l'état avant de redéclencher un flow interactif).
do_cli_auth() {
  step "⑩" "Auth CLI (gh, claude)"

  if ! has gh; then
    warn "gh non installé (étape ③) — auth GitHub sautée"
  elif (( DRY_RUN )); then
    info "gh auth login (dry-run, non exécuté)"
  elif gh auth status >/dev/null 2>&1; then
    ok "gh déjà authentifié"
  else
    info "gh auth login — interactif (navigateur)"
    gh auth login --hostname github.com --git-protocol https --web \
      || warn "gh auth login a échoué/été annulé — relance à la main : gh auth login"
  fi

  # claude n'est pas un paquet pacman (zéro AUR) : installeur officiel
  # curl.claude.ai/install.sh, binaire autonome dans ~/.local/bin.
  if ! has claude; then
    if (( DRY_RUN )); then
      info "claude absent — aurait installé via https://claude.ai/install.sh"
    else
      info "claude absent — installation (https://claude.ai/install.sh)"
      curl -fsSL https://claude.ai/install.sh | bash \
        || warn "installation de claude échouée — relance à la main"
      export PATH="$HOME/.local/bin:$PATH"
    fi
  fi

  if ! has claude; then
    (( DRY_RUN )) || warn "claude toujours absent après installation — auth sautée"
  elif (( DRY_RUN )); then
    info "claude auth login --claudeai --email $CLAUDE_EMAIL (dry-run, non exécuté)"
  elif claude auth status --json 2>/dev/null | grep -q '"loggedIn": *true'; then
    ok "claude déjà authentifié"
  else
    info "claude auth login — interactif ($CLAUDE_EMAIL)"
    claude auth login --claudeai --email "$CLAUDE_EMAIL" \
      || warn "claude auth login a échoué/été annulé — relance à la main : claude auth login --claudeai --email $CLAUDE_EMAIL"
  fi
}

# ======================================================= ⑩b claude-plugins ===
# Plugins Claude Code en scope user : actifs dans tous les projets. Non
# interactif (contrairement à cli-auth), donc rejoué aussi par sync-fleet.
do_claude_plugins() {
  step "⑩b" "Plugins Claude Code (scope user)"
  [[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"   # ssh non interactif (sync-fleet)
  has claude || { skip "claude absent — plugins sautés"; return 0; }
  # Format : "<plugin>@<marketplace> <source github>"
  local p id mkt src
  # tmux n'est plus utilisé : le plugin tmux-agent-sidebar (et ses hooks
  # Claude) est désinstallé s'il traîne d'une version précédente.
  if ! (( DRY_RUN )) && claude plugin list 2>/dev/null | grep -q '❯ tmux-agent-sidebar@hiroppy$'; then
    claude plugin uninstall tmux-agent-sidebar@hiroppy --scope user >/dev/null 2>&1 \
      && ok "plugin claude tmux-agent-sidebar désinstallé (tmux abandonné)" \
      || warn "désinstallation de tmux-agent-sidebar échouée — à la main : claude plugin uninstall tmux-agent-sidebar@hiroppy"
  fi
  for p in "adhd@adhd UditAkhourii/adhd" "brag@brag latent-spaces/brag" "egm@egm google/elephant-goldfish-model"; do
    read -r id src <<<"$p"; mkt="${id#*@}"
    if (( DRY_RUN )); then
      info "claude plugin install $id (dry-run, non exécuté)"
    elif claude plugin list 2>/dev/null | grep -q "❯ $id\$"; then
      ok "plugin claude $id déjà installé"
    else
      claude plugin marketplace list 2>/dev/null | grep -q "❯ $mkt\$" \
        || claude plugin marketplace add "$src" >/dev/null \
        || { warn "marketplace $src injoignable — plugin $id sauté"; continue; }
      claude plugin install "$id" --scope user >/dev/null \
        && ok "plugin claude $id installé" \
        || warn "installation du plugin $id échouée — relance à la main : claude plugin install $id --scope user"
    fi
  done

  # plugins intégrés à Claude Code (marketplace « builtin ») : rien à
  # installer, juste à activer — absents de `claude plugin list`, on lit
  # enabledPlugins dans settings.json.
  for id in cc-plugin-you-should-know@builtin; do
    if (( DRY_RUN )); then
      info "claude plugin enable $id (dry-run, non exécuté)"
    elif grep -q "\"$id\": *true" "$HOME/.claude/settings.json" 2>/dev/null; then
      ok "plugin claude $id déjà activé"
    else
      claude plugin enable "$id" --scope user >/dev/null \
        && ok "plugin claude $id activé" \
        || warn "activation du plugin $id échouée — relance à la main : claude plugin enable $id --scope user"
    fi
  done

  # Skills perso (overlay/claude/skills/<nom>/) → ~/.claude/skills/<nom>/,
  # remplacés à chaque passage. Seuls les skills du dépôt sont touchés : les
  # autres (twg, synced…) restent tels quels. Éditer dans le dépôt, pas sur l'hôte.
  local sk name
  for sk in "$OVERLAY_DIR"/claude/skills/*/; do
    [[ -f "$sk/SKILL.md" ]] || continue
    name="${sk%/}"; name="${name##*/}"
    if diff -rq "$sk" "$HOME/.claude/skills/$name" >/dev/null 2>&1; then
      ok "skill claude $name déjà à jour"
    else
      run mkdir -p "$HOME/.claude/skills"
      run rm -rf "$HOME/.claude/skills/$name"
      run cp -a "${sk%/}" "$HOME/.claude/skills/$name"
      ok "skill claude $name déposé → ~/.claude/skills/$name"
    fi
  done

  # Consignes globales (~/.claude/CLAUDE.md) : bloc géré entre marqueurs,
  # remplacé à chaque passage ; le reste du fichier n'est jamais touché.
  local md="$HOME/.claude/CLAUDE.md" src_md="$OVERLAY_DIR/claude/CLAUDE.md"
  local begin="<!-- devbox:begin (géré par bootstrap.sh, ne pas éditer) -->" end="<!-- devbox:end -->"
  if (( DRY_RUN )); then
    info "bloc devbox dans $md (dry-run, non écrit)"
  else
    mkdir -p "${md%/*}"; touch "$md"
    local rest; rest="$(awk -v b="$begin" -v e="$end" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$md")"
    { [[ -n "${rest//[$'\n' ]/}" ]] && printf '%s\n\n' "$rest"
      echo "$begin"; cat "$src_md"; echo "$end"; } > "$md.tmp"
    if cmp -s "$md" "$md.tmp"; then rm -f "$md.tmp"; ok "$md déjà à jour"
    else mv "$md.tmp" "$md"; ok "bloc devbox écrit → $md"; fi
  fi

  install_claude_preflight_hook
}

# Preflight (overlay/claude/preflight) : hook SessionStart qui vérifie les accès
# de la machine (SSO, glab, op, tailnet, disque, mémoire) au démarrage ou à la
# reprise d'une session, et ne parle que s'il y a un problème. Pointe sur le
# script du dépôt : un git pull suffit à le mettre à jour. Fusion par jq : les
# autres hooks (hummingbird, moshi) ne sont jamais touchés.
install_claude_preflight_hook() {
  local settings="$HOME/.claude/settings.json"
  local cmd="$OVERLAY_DIR/claude/preflight/claude-preflight --hook"
  has jq || { warn "jq absent — hook preflight non posé"; return 0; }
  if [[ -f "$settings" ]] && jq -e --arg c "$cmd" \
       '[.hooks.SessionStart[]?.hooks[]?.command] | index($c)' "$settings" >/dev/null 2>&1; then
    ok "hook Claude preflight déjà en place"
    return 0
  fi
  if (( DRY_RUN )); then info "ajouterait le hook SessionStart preflight dans $settings"; return 0; fi
  mkdir -p "${settings%/*}"; [[ -s "$settings" ]] || echo '{}' > "$settings"
  # Removes any older preflight entry (another path) before adding this one.
  jq --arg c "$cmd" '
    .hooks.SessionStart = ([.hooks.SessionStart[]?
        | .hooks |= map(select(.command | test("claude-preflight") | not))
        | select(.hooks | length > 0)]
      + [{matcher: "startup|resume", hooks: [{type: "command", command: $c, timeout: 15}]}])' \
    "$settings" > "$settings.tmp" && mv "$settings.tmp" "$settings" \
    && ok "hook Claude preflight posé (SessionStart) → $settings" \
    || { rm -f "$settings.tmp"; warn "hook preflight non posé — $settings illisible ?"; }
}

# ============================================================== ⑩c moshi =====
# moshi-hook (getmoshi.app) : relaie les demandes d'approbation des agents
# (Claude, Codex…) vers l'app Moshi du téléphone. Le token de pairing est un
# secret : il vit dans la couche privée ($PRIVATE_DIR/moshi/pairing-token),
# jamais dans ce dépôt public. Sans token : installé mais pas pairé.
do_moshi() {
  step "⑩c" "moshi-hook (approbations agents sur le téléphone)"
  [[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"   # ssh non interactif (sync-fleet)
  local token_file="$PRIVATE_DIR/moshi/pairing-token" changed=0

  if has moshi-hook; then
    ok "moshi-hook déjà installé ($(moshi-hook --version 2>/dev/null | head -1))"
  elif (( DRY_RUN )); then
    info "curl -fsSL https://getmoshi.app/install.sh | sh (dry-run, non exécuté)"
    return 0
  # script téléchargé PUIS lancé : `curl | sh </dev/null` donnerait /dev/null à sh
  # au lieu du script. stdin=/dev/null : pas de questions en sync-fleet.
  elif local inst; inst="$(mktemp)" \
       && curl -fsSL https://getmoshi.app/install.sh -o "$inst" \
       && sh "$inst" </dev/null >/dev/null 2>&1; rm -f "$inst"; has moshi-hook; then
    ok "moshi-hook installé → ~/.local/bin/moshi-hook"; changed=1
  else
    warn "installation de moshi-hook échouée — relance à la main : curl -fsSL https://getmoshi.app/install.sh | sh"
    return 0
  fi

  if moshi-hook status 2>/dev/null | grep -q '^status: *paired'; then
    ok "moshi-hook déjà pairé"
  elif [[ ! -r "$token_file" ]]; then
    warn "pas de token moshi ($token_file, couche privée) — pairing sauté"
  elif (( DRY_RUN )); then
    info "moshi-hook pair --token <couche privée> (dry-run, non exécuté)"
  else
    # pas de run() : en dry-run il afficherait le token
    moshi-hook pair --token "$(tr -d '[:space:]' <"$token_file")" >/dev/null \
      && { ok "moshi-hook pairé ($(hostname))"; changed=1; } \
      || warn "pairing moshi échoué — token expiré ? relance : moshi-hook pair --token <token>"
  fi

  # hooks agents : réécrits à chaque passage (nouvel agent installé depuis…)
  run moshi-hook install >/dev/null 2>&1 \
    && ok "hooks agents moshi installés" \
    || warn "moshi-hook install a échoué — relance à la main"

  if (( changed )) || ! systemctl --user is-active -q moshi-hook 2>/dev/null; then
    { run moshi-hook service install >/dev/null 2>&1; run moshi-hook service restart >/dev/null 2>&1; } \
      && ok "service moshi-hook (re)démarré" \
      || warn "service moshi-hook non démarré — relance : moshi-hook service restart"
  else
    ok "service moshi-hook actif"
  fi
}

# ============================================================ ⑩d cleanup ===
# Nettoyage disque régulier (overlay/cleanup/devbox-cleanup, en root) : ce qui
# n'a pas servi depuis IDLE_DAYS jours. Détail des règles en tête du script.
# Dry-run à la main : sudo devbox-cleanup -n ; journal : journalctl -u devbox-cleanup
CLEANUP_BIN=/usr/local/bin/devbox-cleanup
CLEANUP_UNIT=devbox-cleanup
do_cleanup() {
  step "⑩d" "nettoyage disque régulier (devbox-cleanup.timer)"
  local src="$SCRIPT_DIR/overlay/cleanup/devbox-cleanup" changed=0
  local svc="[Unit]
Description=devbox — nettoyage disque (sims Incus, images Docker, cache pacman, dumps Sonar)

[Service]
Type=oneshot
Environment=CLEANUP_USER=$(id -un) IDLE_DAYS=2
ExecStart=$CLEANUP_BIN
Nice=19
IOSchedulingClass=idle"
  local tmr="[Unit]
Description=devbox — nettoyage disque quotidien

[Timer]
OnCalendar=daily
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target"
  if (( DRY_RUN )); then
    info "[dry-run] installerait $CLEANUP_BIN + /etc/systemd/system/$CLEANUP_UNIT.{service,timer}"
    return 0
  fi
  same_file "$src" "$CLEANUP_BIN" || { asroot install -m 755 "$src" "$CLEANUP_BIN"; changed=1; }
  if [[ "$(cat "/etc/systemd/system/$CLEANUP_UNIT.service" 2>/dev/null)" != "$svc" ]]; then
    printf '%s\n' "$svc" | asroot tee "/etc/systemd/system/$CLEANUP_UNIT.service" >/dev/null; changed=1
  fi
  if [[ "$(cat "/etc/systemd/system/$CLEANUP_UNIT.timer" 2>/dev/null)" != "$tmr" ]]; then
    printf '%s\n' "$tmr" | asroot tee "/etc/systemd/system/$CLEANUP_UNIT.timer" >/dev/null; changed=1
  fi
  (( changed )) && asroot systemctl daemon-reload
  asroot systemctl enable --now "$CLEANUP_UNIT.timer" >/dev/null 2>&1 \
    && ok "$CLEANUP_UNIT.timer actif (prochain : $(systemctl show -P NextElapseUSecRealtime "$CLEANUP_UNIT.timer" 2>/dev/null))" \
    || warn "$CLEANUP_UNIT.timer non activé"
}

# ============================================================ ⑩e memcaps ===
# Plafonds mémoire (plan #fvr63b, incident #2yhrpb) : un manque de mémoire tue
# une compilation ou une session, jamais tout l'hôte. SEULEMENT sur les hôtes de
# MEMCAPS_HOSTS (dev, devmac) ; ailleurs (machines clientes) l'étape est sautée.
#  - devbox-build-caps (+ timer 5 min, root) : chaque moteur de build (Dagger,
#    buildkit) plafonné à 30 % de la mémoire + 1 Go de swap ;
#  - devbox-rex-scope : appelé par ~/.bashrc, place chaque session Rex dans son
#    propre scope (freinée à 40 %, tuée seule au-delà de 50 % + 1 Go de swap).
# Retour arrière : systemctl disable --now devbox-build-caps.timer ;
# rm /usr/local/bin/devbox-rex-scope.
BUILDCAPS_BIN=/usr/local/bin/devbox-build-caps
BUILDCAPS_UNIT=devbox-build-caps
REXSCOPE_BIN=/usr/local/bin/devbox-rex-scope
do_memcaps() {
  step "⑩e" "plafonds mémoire (moteurs de build, sessions Rex)"
  local host h on=0 changed=0
  host="$(hostname -s 2>/dev/null || echo '?')"
  for h in "${MEMCAPS_HOSTS[@]}"; do [[ "$host" == "$h" ]] && on=1; done
  (( on )) || { skip "hôte $host hors de MEMCAPS_HOSTS (${MEMCAPS_HOSTS[*]})"; return 0; }
  [[ -d /run/systemd/system ]] || { skip "pas de systemd"; return 0; }
  local svc="[Unit]
Description=devbox — plafond mémoire des moteurs de build (Dagger, buildkit)
After=docker.service

[Service]
Type=oneshot
ExecStart=$BUILDCAPS_BIN"
  local tmr="[Unit]
Description=devbox — plafond mémoire des moteurs de build, toutes les 5 min

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target"
  if (( DRY_RUN )); then
    info "[dry-run] installerait $BUILDCAPS_BIN, $REXSCOPE_BIN + /etc/systemd/system/$BUILDCAPS_UNIT.{service,timer}"
    return 0
  fi
  same_file "$OVERLAY_DIR/memcaps/devbox-build-caps" "$BUILDCAPS_BIN" \
    || { asroot install -m 755 "$OVERLAY_DIR/memcaps/devbox-build-caps" "$BUILDCAPS_BIN"; changed=1; }
  same_file "$OVERLAY_DIR/memcaps/devbox-rex-scope" "$REXSCOPE_BIN" \
    || asroot install -m 755 "$OVERLAY_DIR/memcaps/devbox-rex-scope" "$REXSCOPE_BIN"
  if [[ "$(cat "/etc/systemd/system/$BUILDCAPS_UNIT.service" 2>/dev/null)" != "$svc" ]]; then
    printf '%s\n' "$svc" | asroot tee "/etc/systemd/system/$BUILDCAPS_UNIT.service" >/dev/null; changed=1
  fi
  if [[ "$(cat "/etc/systemd/system/$BUILDCAPS_UNIT.timer" 2>/dev/null)" != "$tmr" ]]; then
    printf '%s\n' "$tmr" | asroot tee "/etc/systemd/system/$BUILDCAPS_UNIT.timer" >/dev/null; changed=1
  fi
  (( changed )) && asroot systemctl daemon-reload
  asroot systemctl enable --now "$BUILDCAPS_UNIT.timer" >/dev/null 2>&1 \
    && ok "$BUILDCAPS_UNIT.timer actif ; $REXSCOPE_BIN en place (sessions Rex plafonnées)" \
    || warn "$BUILDCAPS_UNIT.timer non activé"
}

# ============================================================== ⑪ hooks =====
# Chaque clone porte le hook post-commit : un commit sur N'IMPORTE quel nœud
# pousse puis resynchronise toute la flotte (sync dans tous les sens). Pour
# pousser sans terminal, git a besoin d'identifiants : on branche gh comme
# helper HTTPS s'il est authentifié et qu'aucun helper n'est déjà en place.
do_hooks() {
  step "⑪" "Git hook (commit → push → sync de la flotte)"
  if ! git -C "$SCRIPT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    skip "$SCRIPT_DIR n'est pas un clone git — hook sans objet"
    return 0
  fi
  if [[ "$(git -C "$SCRIPT_DIR" config --get core.hooksPath)" == hooks ]]; then
    ok "hook déjà actif (core.hooksPath=hooks)"
  else
    run git -C "$SCRIPT_DIR" config core.hooksPath hooks
    ok "hook activé (core.hooksPath=hooks)"
  fi

  if git -C "$SCRIPT_DIR" config --get-urlmatch credential.helper https://github.com >/dev/null 2>&1 \
     || [[ "$(git -C "$SCRIPT_DIR" remote get-url --push origin 2>/dev/null)" == git@* ]]; then
    ok "push : identifiants déjà configurés"
  elif has gh && gh auth status >/dev/null 2>&1; then
    run gh auth setup-git
    ok "push : gh branché comme helper git (HTTPS)"
  else
    warn "push impossible sans terminal (gh non authentifié) — le hook ne pourra pas synchroniser depuis ce nœud"
  fi
}

# ============================================================= ⑫ verify =====
CHECK_FAIL=0
check() { # check "libellé" "commande"
  local label="$1" cmd="$2" out rc
  # `out=$(...)` seul plante tout le script sous `set -e` dès que $cmd
  # échoue (l'affectation hérite du code de sortie) — un `if` l'exempte
  # d'errexit, indispensable puisque check() sert justement à tolérer
  # des échecs individuels sans interrompre la vérification.
  if out="$(bash -c "$cmd" 2>&1)"; then rc=0; else rc=$?; fi
  if (( rc == 0 )); then
    printf '  %s✅%s %-42s %s%s%s\n' "$GRN" "$R" "$label" "$DIM" "${out:0:38}" "$R"
  else
    printf '  %s❌%s %-42s %s%s%s\n' "$RED" "$R" "$label" "$DIM" "${out:0:38}" "$R"
    CHECK_FAIL=1
  fi
}

do_verify() {
  step "⑫" "Vérification"
  # contrôles propres à un devbox provisionné de bout en bout : sans objet sur
  # un vrai Omarchy, dont devbox n'a volontairement pas touché skel/bashrc/thème.
  local full=1
  omarchy_guarded skel && full=0
  export OMARCHY_PATH="$OMARCHY_HOME"
  export OMARCHY_THEME_HEADLESS=1
  export PATH="$OMARCHY_HOME/bin:$PATH"

  check "utilisateur non-root"    "test \"\$(id -un)\" != root && id -un"
  check "membre de wheel"         "id -nG | tr ' ' '\n' | grep -qx wheel && echo wheel"
  # getent (pas id -nG) : usermod écrit /etc/group immédiatement, mais la
  # session courante garde ses groupes en cache jusqu'à la prochaine
  # connexion — id -nG donnerait un faux ❌ juste après le run qui l'ajoute.
  has docker && check "membre de docker" "getent group docker | grep -qw \"\$(id -un)\" && echo docker"
  has docker && check "docker sans sudo"  "docker info >/dev/null 2>&1 && echo ok"
  has incus  && check "membre de incus-admin" "getent group incus-admin | grep -qw \"\$(id -un)\" && echo incus-admin"
  has incus  && check "incus sans sudo"   "incus storage list -f csv 2>/dev/null | grep -q . && echo ok"
  check "sudo fonctionnel"        "sudo -n true 2>/dev/null && echo 'sans mdp' || { sudo -v && echo 'avec mdp'; }"
  is_wsl && check "systemd actif" "systemctl is-system-running | grep -qE 'running|degraded' && systemctl is-system-running"
  is_wsl && check "wsl.conf: user par défaut" "grep -qE '^[[:space:]]*default[[:space:]]*=' /etc/wsl.conf && grep -E '^[[:space:]]*default' /etc/wsl.conf"
  is_wsl && check "WSL ouvre en non-root (DefaultUid)" "test \"\$(id -u)\" -ne 0 && echo \"uid \$(id -u)\""
  # SigLevel EFFECTIF : celui de la section [omarchy], sinon celui hérité de
  # [options] (vrai Omarchy : pas de SigLevel dans la section, Required global).
  check "dépôt [omarchy] signé"   "awk '/^\[/{sec=\$0} /^[[:space:]]*SigLevel/{if(sec==\"[options]\")g=\$0; if(sec==\"[omarchy]\")o=\$0} END{l=(o!=\"\"?o:g); if(l~/Required/){print l; exit 0}; exit 1}' /etc/pacman.conf"
  # ufw (WSL) et tout paquet que pacman -Si ne résout pas pour cet ARCH
  # (indisponible — cf. do_packages `unavailable`, ou récupéré hors pacman
  # via fetch_any_pkg comme omarchy-nvim en aarch64) ne peuvent structurellement
  # pas apparaître dans `pacman -Qq` : les compter comme manquants est un faux négatif.
  local missing_real missing_cmd
  # || true : même piège errexit que check() ci-dessus — le code de sortie
  # de la dernière itération du while (ex: dernier paquet non résolvable)
  # se propagerait sinon à cette affectation et planterait tout le script.
  missing_real="$(comm -23 <(pkg_list | sort) <(pacman -Qq | sort) | while read -r p; do
    [[ "$p" == ufw ]] && is_wsl && continue
    pacman -T "$p" >/dev/null 2>&1 && continue   # fourni par un autre paquet
    grep -qx "$p" "$STATE_DIR/packages.skipped" 2>/dev/null && continue   # refusé par pacman (conflit…), déjà signalé
    pacman -Si "$p" >/dev/null 2>&1 && printf '%s ' "$p"
  done)" || true
  if [[ -z "$missing_real" ]]; then
    missing_cmd="echo '0 manquant'"
  else
    missing_cmd="printf '%s\n' $(printf '%q' "$missing_real"); exit 1"
  fi
  check "paquets manquants" "$missing_cmd"
  (( full )) && check "loader rc.d dans ~/.bashrc"  "grep -q 'devbox/rc.d' \"\$HOME/.bashrc\" && ls \"$RC_D\" | tr '\n' ' '"
  # TERM forcé : sans terminal (sync-fleet), TERM est vide/dumb et l'init
  # omarchy saute starship — faux négatif, pas un vrai défaut de config.
  check "starship actif dans bash"  "TERM=xterm-256color bash -ic 'echo \"\${STARSHIP_SHELL:-KO}\"' 2>/dev/null | tail -1 | grep -qv KO && echo bash"
  check "prompt starship configuré" "test -r \"\$HOME/.config/starship.toml\" && head -1 \"\$HOME/.config/starship.toml\""
  check "hostname coloré dans le prompt" "grep -A3 '^\[hostname\]' \"\$HOME/.config/starship.toml\" 2>/dev/null | grep -o 'bold #[0-9a-fA-F]*' | head -1"
  (( full )) && check "locale utilisable"       "LC_ALL=${LOCALES%% *} locale >/dev/null 2>&1 && echo '${LOCALES%% *}'"
  (( full )) && check "configs /etc/skel"       "test -d \"\$HOME/.config/nvim\" && du -sh \"\$HOME/.config/nvim\" | cut -f1"
  (( full )) && check "plugins nvim pré-cachés" "test \$(ls \"\$HOME/.local/share/nvim/lazy\" 2>/dev/null | wc -l) -ge 40 && ls \"\$HOME/.local/share/nvim/lazy\" | wc -l"
  (( full )) && check "nvim démarre proprement" "nvim --headless +qa 2>&1 && echo 'exit 0'"
  # verrous/sockets runtime d'applis de bureau (Chromium Singleton*, pulse
  # *-runtime) : liens morts par nature dès que l'appli est fermée — pas un défaut.
  # mise garde un lien par config chargée/approuvée : projets supprimés et
  # scratchpads /tmp en laissent des morts en continu → on les oublie d'abord.
  (( DRY_RUN )) || { has mise && mise prune --configs >/dev/null 2>&1; }
  # Sauvegardes devbox exclues : un lien RELATIF recopié ailleurs casse forcément.
  # En échec, la sortie affiche le 1er lien mort (plus un ❌ muet).
  check "aucun lien cassé"        "l=\$(find \"\$HOME/.config\" \"\$HOME/.local/state\" -path '$STATE_DIR/backup' -prune -o -xtype l -not -name 'Singleton*' -not -name '*-runtime' -print 2>/dev/null); test -z \"\$l\" && echo '0 lien mort' || { printf '%s\n' \"\$l\" | head -1 | sed \"s|^\$HOME/||\"; exit 1; }"
  (( full )) && check "thème appliqué (nvim)"   "grep -ho 'colorscheme[^,}]*' \"\$HOME/.local/state/omarchy/current/theme/neovim.lua\" | head -1"
  has atuin     && check "atuin"                "atuin --version"
  (( full )) && has zellij && check "zellij config valide" "zellij setup --check 2>&1 | grep -qi 'well defined' && echo 'Well defined'"
  has tailscale && check "tailscale" "tailscale status >/dev/null 2>&1 && tailscale status --json | grep -o '\"BackendState\": *\"[^\"]*\"' | head -1"
  # `tailscale debug prefs` n'est PAS couvert par --operator (contrairement à
  # up/set/status/ping) : sudo -n requis, échec propre (❌, texte visible) si
  # NOPASSWD n'est pas actif plutôt qu'un grep -q muet sur une sortie vide.
  has tailscale && check "tailscale ssh actif" "sudo -n tailscale debug prefs 2>&1 | grep -q '\"RunSSH\": *true' && echo actif"
  has tailscale && check "opérateur tailscale" "sudo -n tailscale debug prefs 2>&1 | grep -q \"\\\"OperatorUser\\\": *\\\"\$(id -un)\\\"\" && id -un"
  has tailscale && check "tag:omarchy" "tailscale status --self --json 2>/dev/null | grep -q 'tag:omarchy' && echo 'tag:omarchy'"
  (( WITH_SOCKS5 )) || systemctl is-enabled --quiet "$SOCKS5_UNIT" 2>/dev/null && \
    check "proxy SOCKS5 (tailnet)" "systemctl is-active --quiet $SOCKS5_UNIT && grep -o -- '-i [^ ]* -p [0-9]*' /etc/systemd/system/$SOCKS5_UNIT"
  (( WITH_SOCKS5_LOCAL )) || systemctl is-enabled --quiet "$SOCKS5_LOCAL_UNIT" 2>/dev/null && \
    check "proxy SOCKS5 (local)" "systemctl is-active --quiet $SOCKS5_LOCAL_UNIT && grep -o -- '-i [^ ]* -p [0-9]*' /etc/systemd/system/$SOCKS5_LOCAL_UNIT"
  [[ -n "$SOCKS5_RELAY_UPSTREAM" ]] || systemctl is-enabled --quiet "$SOCKS5_RELAY_UNIT" 2>/dev/null && \
    check "relais SOCKS5" "systemctl is-active --quiet $SOCKS5_RELAY_UNIT && grep -o -- '-> .*' /etc/systemd/system/$SOCKS5_RELAY_UNIT"
  [[ -n "$LIVESYNC_URL" ]] || systemctl is-enabled --quiet "$LIVESYNC_UNIT" 2>/dev/null && \
    check "relais LiveSync" "systemctl is-active --quiet $LIVESYNC_UNIT && grep -o -- '-> .*' /etc/systemd/system/$LIVESYNC_UNIT"
  check "sshd désactivé"  "( ! command -v sshd >/dev/null 2>&1 || ! systemctl is-active --quiet sshd 2>/dev/null ) && echo 'ok'"
  check "client ssh présent"      "command -v ssh >/dev/null 2>&1 && ssh -V 2>&1"
  check "git hook actif"          "test \"\$(git -C '$SCRIPT_DIR' config --get core.hooksPath)\" = hooks && echo hooks"
  check "mosh-server présent"     "command -v mosh-server >/dev/null 2>&1 && mosh-server --version 2>&1 | head -1"
  check "yay présent"             "command -v yay >/dev/null 2>&1 && yay --version 2>&1 | head -1"
  # worktrunk-bin installe le binaire `wt`, pas `worktrunk` — via pacman
  # (AUR/yay) OU via install_worktrunk_fallback (~/.local/bin/wt, GitHub direct)
  check "worktrunk (wt)"          "command -v wt >/dev/null 2>&1 && wt --version 2>&1 | head -1"
  check "mise pkg-add (global)"   "(cd / && mise tasks 2>/dev/null | grep -q '^pkg-add ') && echo 'mise run pkg-add'"
  check "twg (Teamwork Graph)"    "command -v twg >/dev/null 2>&1 && twg -v 2>&1 | head -1"
  has gh     && check "gh authentifié"    "gh auth status >/dev/null 2>&1 && gh auth status 2>&1 | grep -o 'Logged in to [^ ]* as [^ ]*' | head -1"
  has claude && check "claude installé"    "claude --version 2>&1 | head -1"
  has claude && check "plugin claude adhd" "claude plugin list 2>/dev/null | grep -q '❯ adhd@adhd\$'"
  has claude && check "plugin claude egm" "claude plugin list 2>/dev/null | grep -q '❯ egm@egm\$'"
  has claude && check "plugin claude brag" "claude plugin list 2>/dev/null | grep -q '❯ brag@brag\$'"
  has claude && check "plugin claude you-should-know" "grep -q '\"cc-plugin-you-should-know@builtin\": *true' \"\$HOME/.claude/settings.json\" && echo activé"
  for _sk in "$OVERLAY_DIR"/claude/skills/*/; do
    _sk="${_sk%/}"; _sk="${_sk##*/}"
    has claude && check "skill claude $_sk" "test -f \"\$HOME/.claude/skills/$_sk/SKILL.md\" && echo présent"
  done
  has moshi-hook && check "moshi-hook pairé" "moshi-hook status 2>/dev/null | grep -q '^status: *paired' && moshi-hook status | sed -n 's/^display name: *//p'"
  has moshi-hook && check "service moshi-hook" "systemctl --user is-active moshi-hook"
  check "timer devbox-cleanup" "systemctl is-active devbox-cleanup.timer"
  has claude && check "claude authentifié" "claude auth status --json 2>/dev/null | grep -q '\"loggedIn\": *true' && claude auth status --json 2>/dev/null | grep -o '\"email\": *\"[^\"]*\"' | head -1"

  printf '\n'
  if (( CHECK_FAIL )); then
    printf '  %s🔴 des contrôles ont échoué — voir ci-dessus.%s\n\n' "$RED$B" "$R"
    return 1
  fi
  printf '  %s🟢 devbox conforme.%s\n\n' "$GRN$B" "$R"
}

# =============================================================== main ========
main() {
  preflight
  detect_omarchy
  printf '\n%s devbox bootstrap v%s %s  %s(%s · %s · canal %s%s)%s\n' \
    "$B$BLU" "$VERSION" "$R" "$DIM" \
    "$(is_wsl && echo WSL || { (( IS_OMARCHY )) && echo Omarchy || echo 'Arch nu'; })" \
    "$( (( ROOT_MODE )) && echo "root ▸ $DEVBOX_USER" || id -un)" \
    "$OMARCHY_CHANNEL" "$( (( DRY_RUN )) && echo ' · DRY-RUN')" "$R"

  if (( IS_OMARCHY )); then
    if (( FORCE_FULL )); then
      warn "Omarchy détecté ($OMARCHY_WHY) mais --force-full : TOUTES les étapes tournent, y compris celles qui écrasent sa config"
    else
      info "Omarchy détecté ($OMARCHY_WHY) — étapes sautées : ${OMARCHY_PROTECTED[*]} (--force-full pour forcer)"
    fi
  fi

  local s
  for s in "${STEPS[@]}"; do
    wanted "$s" || continue
    if omarchy_guarded "$s"; then
      [[ "$ONLY_STEP" == "$s" ]] && die "étape '$s' refusée : Omarchy détecté ($OMARCHY_WHY), elle écraserait sa config.
  Relance avec --force-full si c'est vraiment voulu."
      if [[ "$s" == shell ]]; then do_shell_light
      else step "·" "$s"; skip "géré par Omarchy — sauté (--force-full pour écraser)"
      fi
      continue
    fi
    case "$s" in
      user)      do_user ;;
      prereq)    do_prereq ;;
      repo)      do_repo ;;
      packages)  do_packages ;;
      locale)    do_locale ;;
      hostname)  do_hostname ;;
      skel)      do_skel ;;
      vendor)    do_vendor ;;
      shell)     do_shell ;;
      theme)     do_theme ;;
      tailscale) do_tailscale ;;
      cli-auth)  do_cli_auth ;;
      claude-plugins) do_claude_plugins ;;
      moshi)     do_moshi ;;
      cleanup)   do_cleanup ;;
      memcaps)   do_memcaps ;;
      hooks)     do_hooks ;;
      verify)    do_verify ;;
    esac
    # en root, tout ce qui suit prereq écrit dans $HOME : on bascule
    if (( ROOT_MODE )) && [[ "$s" == prereq ]] && wanted repo && ! (( NO_REEXEC )); then
      reexec_as_user
    fi
  done

  if (( ROOT_MODE )); then
    printf '\n  %sÉtapes root terminées.%s Reprends en %s%s%s :  %ssu - %s -c "cd %s && ./%s --from repo"%s\n\n' \
      "$B" "$R" "$B" "$DEVBOX_USER" "$R" "$B" "$DEVBOX_USER" "$SCRIPT_DIR" "$SCRIPT_NAME" "$R"
    return 0
  fi

  if (( IS_OMARCHY )) && ! (( FORCE_FULL )); then
    printf '\n  %sSuite :%s ouvrir un nouveau shell (prompt hostname, groupe docker)\n\n' "$B" "$R"
    return 0
  fi

  printf '
  %sSuite :%s
    %s·%s ouvrir un nouveau shell (ou %sexec bash%s) pour charger OMARCHY_PATH
    %s·%s changer de thème : %sOMARCHY_THEME_HEADLESS=1 omarchy-theme-set <nom>%s

' "$B" "$R" "$DIM" "$R" "$B" "$R" "$DIM" "$R" "$B" "$R"
}

main "$@"
