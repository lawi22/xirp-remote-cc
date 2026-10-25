#!/bin/bash
# Remove the claude-remote client.
#
#   ./uninstall.sh           remove the scripts and the PATH lines
#   ./uninstall.sh --purge   also delete ~/.config/claude-remote (your mappings)
#
# Placeholder folders (~/ClaudeRemote/...) and Xirp projects are left alone.
set -euo pipefail

# If Xirp is pinned to the shim (claude-remote xirp-pin), undo that first so
# Xirp doesn't keep launching a file that is about to disappear.
pin=${SQUAB_DIR:-$HOME/.squab}/harnesses/claude.json
if [ -f "$pin" ] && grep -qF '/.local/share/claude-remote/bin/claude' "$pin"; then
  if [ -f "$pin.bak" ]; then
    mv "$pin.bak" "$pin"
    echo "Restored Xirp's previous claude pin"
  else
    rm -f "$pin"
    echo "Removed Xirp's claude pin; Xirp finds claude via PATH again"
  fi
fi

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
