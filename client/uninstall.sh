#!/bin/bash
# Remove the claude-remote client.
#
#   ./uninstall.sh           remove the scripts and the PATH lines
#   ./uninstall.sh --purge   also delete ~/.config/claude-remote (your mappings)
#
# Placeholder folders (~/ClaudeRemote/...) and Xirp projects are left alone.
set -euo pipefail

rm -rf "$HOME/.local/share/claude-remote"
echo "Removed ~/.local/share/claude-remote"

for rc in "$HOME/.zshrc" "$HOME/.zprofile"; do
  [ -f "$rc" ] && grep -qF '# claude-remote' "$rc" || continue
  tmp=$(mktemp)
  grep -vF '# claude-remote' "$rc" >"$tmp" || true
  cat "$tmp" >"$rc"
  rm -f "$tmp"
  echo "Removed PATH line from $rc"
done

if [ "${1:-}" = --purge ]; then
  rm -rf "$HOME/.config/claude-remote"
  echo "Removed ~/.config/claude-remote"
fi

echo "Open a new terminal (and restart Xirp) to drop the shim from PATH."
