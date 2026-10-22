#!/bin/bash
# Install the claude-remote client on macOS (or Linux).
#
#   ./install.sh          copy the scripts to ~/.local/share/claude-remote/bin
#   ./install.sh --link   symlink them instead (for working on this repo)
#
# Puts that directory first on PATH via ~/.zshrc and ~/.zprofile, so `claude`
# resolves to the shim in terminals and in apps that inherit a login shell.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
dest=$HOME/.local/share/claude-remote/bin
mode=copy
[ "${1:-}" = --link ] && mode=link

mkdir -p "$dest"
for f in claude claude-remote; do
  rm -f "$dest/$f"
  if [ "$mode" = link ]; then
    ln -s "$here/bin/$f" "$dest/$f"
  else
    install -m 0755 "$here/bin/$f" "$dest/$f"
  fi
done
echo "Installed scripts to $dest ($mode)"

line='export PATH="$HOME/.local/share/claude-remote/bin:$PATH"  # claude-remote'
for rc in "$HOME/.zshrc" "$HOME/.zprofile"; do
  if ! grep -qF '# claude-remote' "$rc" 2>/dev/null; then
    printf '\n%s\n' "$line" >>"$rc"
    echo "Added PATH line to $rc"
  fi
done

mkdir -p "$HOME/.config/claude-remote"
touch "$HOME/.config/claude-remote/mappings"

cat <<EOF

Next:
  1. Open a new terminal (and restart Xirp so it picks up the new PATH).
  2. claude-remote add <sandbox> <repo> --host <pi-hostname>.local --xirp
  3. claude-remote doctor
EOF
