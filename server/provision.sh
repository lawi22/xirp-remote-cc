#!/bin/bash
# Create or update a sandbox: a locked-down Linux user that owns a set of repos
# and runs its own Claude Code install. Safe to rerun; existing repos, keys and
# installs are left alone.
#
#   sudo ./provision.sh <sandbox> [options] [git-url ...]
#
# Options:
#   --pubkey FILE   authorize this SSH public key (your Mac's ~/.ssh/id_ed25519.pub); repeatable
#   --token-stdin   read a Claude token from stdin (output of `claude setup-token`)
#   --api-key       store the token as ANTHROPIC_API_KEY instead of CLAUDE_CODE_OAUTH_TOKEN
#   --gen-key       create an SSH key for the sandbox user and print it, for use as a
#                   GitHub deploy key on private repos (add it, then rerun with the URLs)
#   --lock-homes    chmod 0750 any other home directory that other users can read
set -euo pipefail

die() {
  printf 'provision: %s\n' "$*" >&2
  exit 1
}

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

[ "$(id -u)" = 0 ] || die "run with sudo"
[ -x /usr/local/bin/claude-remote-entry ] || die "run install.sh first"

[ $# -ge 1 ] || usage 1
case $1 in -h|--help) usage ;; esac
sandbox=$1
shift
[[ $sandbox =~ ^[a-z][a-z0-9-]{0,24}$ ]] || die "sandbox name must be lowercase letters, digits and dashes"

pubkeys=() urls=() token_stdin=0 token_var=CLAUDE_CODE_OAUTH_TOKEN gen_key=0 lock_homes=0
while [ $# -gt 0 ]; do
  case $1 in
    --pubkey) [ $# -ge 2 ] || die "--pubkey needs a file"; pubkeys+=("$2"); shift ;;
    --token-stdin) token_stdin=1 ;;
    --api-key) token_var=ANTHROPIC_API_KEY ;;
    --gen-key) gen_key=1 ;;
    --lock-homes) lock_homes=1 ;;
    -h|--help) usage ;;
    -*) die "unknown option: $1" ;;
    *) urls+=("$1") ;;
  esac
  shift
done

user=cr-$sandbox
home=/home/$user
root=/srv/claude-remote/$sandbox
as_user() { sudo -u "$user" -H "$@"; }

echo "==> User $user"
if ! id "$user" >/dev/null 2>&1; then
  useradd --create-home --home-dir "$home" --shell /bin/bash --user-group "$user"
fi
passwd -l "$user" >/dev/null
chmod 0700 "$home"
install -d -o "$user" -g "$user" -m 0700 "$root"

echo "==> Authorized keys"
keyfile=/etc/claude-remote/authorized_keys/$user
touch "$keyfile"
chmod 0644 "$keyfile"
for pub in ${pubkeys[@]+"${pubkeys[@]}"}; do
  [ -r "$pub" ] || die "cannot read $pub"
  key=$(grep -E '^(ssh-|ecdsa-|sk-)' "$pub" | head -n1)
  [ -n "$key" ] || die "$pub does not look like an SSH public key"
  if ! grep -qF "$key" "$keyfile"; then
    printf 'restrict,pty %s\n' "$key" >>"$keyfile"
    echo "    added $(printf '%s' "$key" | awk '{print $1, $3}')"
  fi
done
[ -s "$keyfile" ] || echo "    WARNING: no keys authorized yet; rerun with --pubkey"

echo "==> Claude Code"
if [ ! -x "$home/.local/bin/claude" ]; then
  as_user bash -c 'curl -fsSL https://claude.ai/install.sh | bash'
fi
# Skip the first-run onboarding screens; the trust prompt still appears per repo.
if [ ! -e "$home/.claude.json" ]; then
  printf '{"hasCompletedOnboarding": true}\n' | as_user tee "$home/.claude.json" >/dev/null
fi

if [ "$token_stdin" = 1 ]; then
  echo "==> Token"
  IFS= read -r token || true
  token=$(printf '%s' "$token" | tr -d '[:space:]')
  [[ $token =~ ^[A-Za-z0-9_-]+$ ]] || die "token is empty or has unexpected characters"
  as_user install -d -m 0700 "$home/.config/claude-remote"
  printf '%s=%s\n' "$token_var" "$token" | as_user tee "$home/.config/claude-remote/env" >/dev/null
  chmod 0600 "$home/.config/claude-remote/env"
  echo "    stored as $token_var"
fi

if [ "$gen_key" = 1 ] && [ ! -e "$home/.ssh/id_ed25519" ]; then
  as_user install -d -m 0700 "$home/.ssh"
  as_user ssh-keygen -q -t ed25519 -N '' -C "$user@$(hostname)" -f "$home/.ssh/id_ed25519"
fi
if [ -e "$home/.ssh/id_ed25519.pub" ]; then
  echo "==> Deploy key for $user (add to GitHub > repo > Settings > Deploy keys):"
  echo "    $(cat "$home/.ssh/id_ed25519.pub")"
fi

for url in ${urls[@]+"${urls[@]}"}; do
  name=$(basename "$url")
  name=${name%.git}
  [[ $name =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || die "cannot derive a repo name from $url"
  echo "==> Repo $name"
  if [ -d "$root/$name" ]; then
    echo "    already present"
    continue
  fi
  if [[ $url =~ ^[^@/]+@([^:/]+): ]]; then
    host=${BASH_REMATCH[1]}
    as_user install -d -m 0700 "$home/.ssh"
    if ! as_user ssh-keygen -F "$host" >/dev/null 2>&1; then
      ssh-keyscan -t ed25519 "$host" 2>/dev/null | as_user tee -a "$home/.ssh/known_hosts" >/dev/null
    fi
  fi
  as_user git clone -q -- "$url" "$root/$name"
done

echo "==> Checking other home directories"
for dir in /home/*/; do
  dir=${dir%/}
  [ "$dir" = "$home" ] && continue
  if [ $(( 0$(stat -c %a "$dir") & 05 )) -ne 0 ]; then
    if [ "$lock_homes" = 1 ]; then
      chmod 0750 "$dir"
      echo "    locked $dir (0750)"
    else
      echo "    WARNING: $dir is readable by sandbox users; fix with --lock-homes or: sudo chmod 0750 $dir"
    fi
  fi
done

echo
echo "Sandbox '$sandbox' ready. Repos:"
ls -1 "$root" | sed 's/^/    /'
echo "On your Mac: claude-remote add $sandbox <repo> --host $(hostname).local"
