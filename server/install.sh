#!/bin/bash
# One-time setup on the Pi (or any Debian-based Linux box).
#
#   sudo ./install.sh [--force-settings] [--no-claude-sandbox]
#
# - installs git, curl, and bubblewrap + socat (used by Claude Code's sandbox)
# - installs the SSH entry point to /usr/local/bin/claude-remote-entry
# - adds an sshd drop-in that locks every cr-* user to that entry point
# - installs /etc/claude-code/managed-settings.json (applies to ALL users on
#   this machine, including your own; skipped if one already exists unless
#   --force-settings is given)
set -euo pipefail

die() {
  printf 'install: %s\n' "$*" >&2
  exit 1
}

[ "$(id -u)" = 0 ] || die "run with sudo"
command -v apt-get >/dev/null || die "only Debian-based systems (Raspberry Pi OS, Ubuntu) are supported"

here=$(cd "$(dirname "$0")" && pwd)
force_settings=0
claude_sandbox=1
for arg in "$@"; do
  case $arg in
    --force-settings) force_settings=1 ;;
    --no-claude-sandbox) claude_sandbox=0 ;;
    *) die "unknown option: $arg" ;;
  esac
done

echo "==> Installing packages"
apt-get update -qq
apt-get install -y -qq git curl ca-certificates bubblewrap socat >/dev/null

echo "==> Installing entry point"
install -m 0755 "$here/entry.sh" /usr/local/bin/claude-remote-entry
install -d -m 0755 /etc/claude-remote /etc/claude-remote/authorized_keys /srv/claude-remote

echo "==> Configuring sshd"
dropin=/etc/ssh/sshd_config.d/claude-remote.conf
cat >"$dropin" <<'EOF'
# Managed by claude-remote. Sandbox users can only run the entry point.
Match User cr-*
    AuthorizedKeysFile /etc/claude-remote/authorized_keys/%u
    ForceCommand /usr/local/bin/claude-remote-entry
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding no
    AllowStreamLocalForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTunnel no
    PermitUserRC no
EOF
chmod 0644 "$dropin"
if ! grep -Eqs '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
  die "/etc/ssh/sshd_config does not Include sshd_config.d; add 'Include /etc/ssh/sshd_config.d/*.conf' at the top and rerun"
fi
install -d -m 0755 /run/sshd
sshd -t || die "sshd config test failed; inspect $dropin"
if systemctl is-active --quiet ssh 2>/dev/null; then
  systemctl reload ssh
elif systemctl is-active --quiet sshd 2>/dev/null; then
  systemctl reload sshd
elif [ -s /run/sshd.pid ] && kill -HUP "$(cat /run/sshd.pid)" 2>/dev/null; then
  :
else
  echo "    sshd is not running; the config applies when it starts"
fi

echo "==> Claude Code managed settings"
managed=/etc/claude-code/managed-settings.json
if [ "$claude_sandbox" = 1 ]; then
  # The managed settings make the sandbox mandatory: if bubblewrap can't start,
  # every Bash command is blocked instead of running unconfined. Check now.
  if su -s /bin/sh nobody -c 'bwrap --ro-bind / / --proc /proc --dev /dev --unshare-pid true' >/dev/null 2>&1; then
    echo "    bubblewrap works for unprivileged users"
  else
    echo "    WARNING: bubblewrap can't start here, so Claude would refuse every Bash command."
    echo "    Common causes: unprivileged user namespaces disabled (Ubuntu 24.04+ AppArmor:"
    echo "    sysctl kernel.apparmor_restrict_unprivileged_userns), or a container with a masked /proc."
    echo "    Fix that, or rerun with --no-claude-sandbox to rely on the Linux user boundary alone."
  fi
fi
if [ "$claude_sandbox" = 0 ]; then
  echo "    skipped (--no-claude-sandbox)"
elif [ -e "$managed" ] && ! cmp -s "$here/managed-settings.json" "$managed" && [ "$force_settings" = 0 ]; then
  echo "    $managed already exists and differs; left untouched (use --force-settings to replace)"
else
  install -d -m 0755 /etc/claude-code
  [ -e "$managed" ] && cp "$managed" "$managed.bak.$(date +%s)"
  install -m 0644 "$here/managed-settings.json" "$managed"
  echo "    installed $managed"
fi

echo
echo "Done. Next: sudo $here/provision.sh <sandbox> --pubkey <your-mac-key.pub> <git-url>..."
