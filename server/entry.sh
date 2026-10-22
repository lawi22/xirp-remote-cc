#!/bin/bash
# claude-remote entry point, installed as /usr/local/bin/claude-remote-entry.
#
# sshd runs this as the ForceCommand for every cr-* user, so it is the only
# thing a sandbox key can execute. The client sends one of:
#
#   run <repo> <payload>   start claude in /srv/claude-remote/<sandbox>/<repo>
#   list                   print the repos in this sandbox
#   doctor                 print a short health report
#
# <payload> is base64 of NUL-terminated records: "A:<arg>" for each claude
# argument and "E:<NAME>=<value>" for allowlisted environment variables.
# "-" means an empty payload.
#
# Kept compatible with bash 3.2 so the test suite can run it on macOS.
set -euo pipefail

user=$(id -un)
sandbox=${CLAUDE_REMOTE_SANDBOX:-${user#cr-}}
root=${CLAUDE_REMOTE_ROOT:-/srv/claude-remote}/$sandbox
claude_bin=${CLAUDE_REMOTE_CLAUDE:-$HOME/.local/bin/claude}
env_file=${CLAUDE_REMOTE_ENV_FILE:-$HOME/.config/claude-remote/env}

die() {
  printf 'claude-remote: %s\n' "$*" >&2
  exit 1
}

valid_repo() {
  [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]
}

allowed_env() {
  [[ $1 =~ ^(TERM|COLORTERM|LANG|LC_ALL|CHIRP_[A-Z0-9_]+)$ ]]
}

verb='' repo='' payload='' extra=''
read -r verb repo payload extra <<<"${SSH_ORIGINAL_COMMAND:-}" || true

case $verb in
  list)
    for dir in "$root"/*/; do
      [ -d "$dir" ] && basename "$dir"
    done
    exit 0
    ;;

  doctor)
    printf 'user:    %s\n' "$user"
    printf 'sandbox: %s (%s)\n' "$sandbox" "$root"
    if [ -x "$claude_bin" ]; then
      printf 'claude:  %s\n' "$("$claude_bin" --version 2>/dev/null || echo 'installed, --version failed')"
    else
      printf 'claude:  MISSING (%s)\n' "$claude_bin"
    fi
    if [ -r "$env_file" ] && grep -Eq '^(CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY)=.' "$env_file"; then
      echo 'auth:    token configured'
    else
      echo 'auth:    no token (run provision.sh --token-stdin, or log in interactively)'
    fi
    exit 0
    ;;

  run) ;;

  '')
    die "interactive shells are disabled for this account; use the claude-remote client"
    ;;

  *)
    die "command not allowed: $verb"
    ;;
esac

[ -z "$extra" ] || die "unexpected extra arguments"
valid_repo "$repo" || die "invalid repo name: $repo"
[ -d "$root/$repo" ] || die "no such repo in sandbox '$sandbox': $repo"
[[ $payload =~ ^([A-Za-z0-9+/=]*|-)$ ]] || die "malformed payload"
[ -x "$claude_bin" ] || die "claude is not installed at $claude_bin"

if [ -r "$env_file" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$env_file"
  set +a
fi

args=()
if [ "$payload" != "-" ] && [ -n "$payload" ]; then
  while IFS= read -r -d '' rec; do
    case $rec in
      A:*)
        args+=("${rec#A:}")
        ;;
      E:*)
        kv=${rec#E:}
        if allowed_env "${kv%%=*}"; then
          export "${kv?}"
        fi
        ;;
    esac
  done < <(printf '%s' "$payload" | base64 -d)
fi

export CLAUDE_REMOTE_SANDBOX_NAME=$sandbox
export PATH="$(dirname "$claude_bin"):$PATH"
cd "$root/$repo"
exec "$claude_bin" ${args[@]+"${args[@]}"}
