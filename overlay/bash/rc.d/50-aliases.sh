# devbox — alias perso, chargés APRÈS ceux d'Omarchy (default/bash/aliases).
# c : Claude Code au lieu d'opencode (alias c='opencode --auto' côté Omarchy).
alias c='claude'

# EDITOR : nvim directement, au lieu de omarchy-launch-editor --inline.
# Ici et pas dans 10-env.sh : ce fichier est aussi posé sur un vrai Omarchy.
export EDITOR=nvim

# Vérifie les accès dont une session Claude a besoin sur cette machine.
alias preflight="$HOME/devbox/overlay/claude/preflight/claude-preflight"
