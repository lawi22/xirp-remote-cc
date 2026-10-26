#!/bin/bash
# Simulate a Raspberry Pi with Docker and run the real setup against it.
#
#   tests/pi-sim/run.sh up      build + start the fake Pi, run install.sh and provision.sh
#   tests/pi-sim/run.sh check   run the checks from the Mac side
#   tests/pi-sim/run.sh env     print exports to try the shim by hand against the fake Pi
#   tests/pi-sim/run.sh link [--xirp]   wire the fake Pi into your real setup (see below)
#   tests/pi-sim/run.sh unlink          undo link
#   tests/pi-sim/run.sh down    remove the container
#
# Uses a throwaway SSH key and config under $PI_SIM_STATE (default
# tests/pi-sim/.state). up/check/env don't touch your ~/.ssh or mappings.
#
# link makes the fake Pi usable from any app, Xirp included: it adds an
# Include line to ~/.ssh/config so `ssh pi-sim` works, maps
# ~/ClaudeRemote/demo/Hello-World to it, and with --xirp registers that
# folder as a Xirp project. Run client/install.sh first.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
repo_root=$(cd "$here/../.." && pwd -P)
state=${PI_SIM_STATE:-$here/.state}
name=${PI_SIM_NAME:-claude-remote-pi}
port=${PI_SIM_PORT:-2222}

mkdir -p "$state"
state=$(cd "$state" && pwd -P)
ssh_config=$state/ssh_config
export CLAUDE_REMOTE_SSH_OPTS="-F $ssh_config"
export CLAUDE_REMOTE_CONFIG=$state/mappings

pi() { docker exec "$name" "$@"; }

cmd_up() {
  set -e
  docker rm -f "$name" >/dev/null 2>&1 || true
  echo "==> Building image"
  docker build -q -t claude-remote-pi -f "$here/Dockerfile" "$repo_root" >/dev/null
  # systempaths=unconfined unmasks /proc so bubblewrap (Claude's Bash sandbox)
  # can mount it, like on a real Pi. It loosens this local test container only.
  docker run -d --name "$name" --hostname fakepi --security-opt systempaths=unconfined \
    -p "127.0.0.1:$port:22" claude-remote-pi >/dev/null

  [ -f "$state/id_ed25519" ] || ssh-keygen -q -t ed25519 -N '' -C pi-sim -f "$state/id_ed25519"
  cat >"$ssh_config" <<EOF
Host pi-sim
  HostName 127.0.0.1
  Port $port
  IdentityFile $state/id_ed25519
  IdentitiesOnly yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
EOF
  docker cp "$state/id_ed25519.pub" "$name:/home/pi/mac.pub"

  echo "==> sudo server/install.sh (on the fake Pi)"
  pi sudo -u pi -H sudo /home/pi/claude-remote/server/install.sh
  echo "==> sudo server/provision.sh demo"
  pi sudo -u pi -H sudo /home/pi/claude-remote/server/provision.sh demo --pubkey /home/pi/mac.pub \
    https://github.com/octocat/Hello-World.git
  echo "==> sudo server/provision.sh other (second sandbox, for isolation checks)"
  pi sudo -u pi -H sudo /home/pi/claude-remote/server/provision.sh other --lock-homes \
    https://github.com/octocat/Spoon-Knife.git

  rm -f "$CLAUDE_REMOTE_CONFIG"
  "$repo_root/client/bin/claude-remote" add demo Hello-World --host pi-sim --dir "$state/ClaudeRemote/demo/Hello-World"
}

pass=0 fail=0
expect() {
  local label=$1 pattern=$2 out=$3
  if printf '%s' "$out" | grep -qE -- "$pattern"; then
    pass=$((pass + 1)); printf '  ok    %s\n' "$label"
  else
    fail=$((fail + 1)); printf '  FAIL  %s\n        expected /%s/, got:\n' "$label" "$pattern"
    printf '%s\n' "$out" | sed 's/^/        | /'
  fi
}

as_sandbox() { pi su -s /bin/bash "$1" -c "$2" 2>&1; }

cmd_check() {
  local ssh_base=(ssh -F "$ssh_config" -o BatchMode=yes)
  local shim_path="$repo_root/client/bin:$PATH"
  local placeholder=$state/ClaudeRemote/demo/Hello-World

  echo "SSH lockdown (from the Mac)"
  expect "no interactive shell" "interactive shells are disabled" "$("${ssh_base[@]}" -T cr-demo@pi-sim 2>&1)"
  expect "no arbitrary commands" "command not allowed" "$("${ssh_base[@]}" cr-demo@pi-sim 'cat /etc/passwd' 2>&1)"
  expect "no path traversal" "invalid repo name" "$("${ssh_base[@]}" cr-demo@pi-sim 'run ../other -' 2>&1)"
  expect "other sandbox's repo not reachable" "no such repo" "$("${ssh_base[@]}" cr-demo@pi-sim 'run Spoon-Knife -' 2>&1)"
  expect "port forwarding refused" "forwarding failed|refused|administratively prohibited" \
    "$("${ssh_base[@]}" -o ExitOnForwardFailure=yes -N -R 0:127.0.0.1:22 cr-demo@pi-sim 2>&1)"
  expect "key only works for its own sandbox" "Permission denied" "$("${ssh_base[@]}" cr-other@pi-sim list 2>&1)"
  expect "list shows the repo" "^Hello-World$" "$("${ssh_base[@]}" cr-demo@pi-sim list 2>&1)"
  expect "doctor sees claude" "claude: +[0-9]+\.[0-9]+" "$("${ssh_base[@]}" cr-demo@pi-sim doctor 2>&1)"

  echo "Shim (from the Mac)"
  local before after
  before=$(docker logs "$name" 2>&1 | grep -c 'Accepted publickey for cr-demo')
  expect "claude --version runs remotely" "[0-9]+\.[0-9]+\.[0-9]+" \
    "$(cd "$placeholder" && PATH=$shim_path claude --version 2>&1)"
  after=$(docker logs "$name" 2>&1 | grep -c 'Accepted publickey for cr-demo')
  expect "...and actually went over ssh" "^[1-9]" "$((after - before))"
  expect "works with a real tty (like Xirp)" "[0-9]+\.[0-9]+\.[0-9]+" \
    "$(cd "$placeholder" && PATH=$shim_path script -q /dev/null claude --version 2>&1)"
  # Before /login claude asks for auth; after it, it answers. Either proves the hop.
  expect "reaches remote claude" "log ?in|auth|api key|token|(^|[^a-z])(hi|hello|hey)([^a-z]|$)" \
    "$(cd "$placeholder" && PATH=$shim_path claude -p 'say hi' 2>&1 | tr 'A-Z' 'a-z')"
  before=$(docker logs "$name" 2>&1 | grep -c 'Accepted publickey')
  (cd "$state" && PATH=$shim_path claude --version >/dev/null 2>&1)
  after=$(docker logs "$name" 2>&1 | grep -c 'Accepted publickey')
  expect "unmapped folder stays local" "^0$" "$((after - before))"

  echo "Claude sandbox (on the fake Pi)"
  expect "bubblewrap works for the sandbox user" "^ok$" \
    "$(as_sandbox cr-demo 'bwrap --ro-bind / / --proc /proc --dev /dev --unshare-pid true && echo ok')"
  local managed
  managed=$(pi cat /etc/claude-code/managed-settings.json 2>&1)
  expect "no unsandboxed fallback" '"allowUnsandboxedCommands": false' "$managed"
  expect "fail if sandbox unavailable" '"failIfUnavailable": true' "$managed"

  echo "Isolation (on the fake Pi, as cr-demo)"
  expect "cannot list other sandbox" "Permission denied" "$(as_sandbox cr-demo 'ls /srv/claude-remote/other')"
  expect "cannot read other sandbox home" "Permission denied" "$(as_sandbox cr-demo 'cat /home/cr-other/.claude.json')"
  expect "cannot edit its authorized keys" "Permission denied" \
    "$(as_sandbox cr-demo 'echo x >> /etc/claude-remote/authorized_keys/cr-demo')"
  expect "cannot read /etc/shadow" "Permission denied" "$(as_sandbox cr-demo 'cat /etc/shadow')"
  expect "no sudo" "not in the sudoers|password is required|may not run sudo" "$(as_sandbox cr-demo 'sudo -n true')"
  expect "can write its own repo" "^ok$" "$(as_sandbox cr-demo 'touch /srv/claude-remote/demo/Hello-World/x && echo ok')"
  expect "cannot read pi's home" "Permission denied" "$(as_sandbox cr-demo 'ls /home/pi')"

  echo
  echo "$pass passed, $fail failed"
  [ "$fail" = 0 ]
}

cmd_env() {
  cat <<EOF
export CLAUDE_REMOTE_SSH_OPTS="-F $ssh_config"
export CLAUDE_REMOTE_CONFIG="$CLAUDE_REMOTE_CONFIG"
export PATH="$repo_root/client/bin:\$PATH"
cd "$state/ClaudeRemote/demo/Hello-World"
EOF
}

marker="# claude-remote pi-sim (undo: tests/pi-sim/run.sh unlink)"
placeholder_home=$HOME/ClaudeRemote/demo/Hello-World
real_cli() { env -u CLAUDE_REMOTE_CONFIG -u CLAUDE_REMOTE_SSH_OPTS "$repo_root/client/bin/claude-remote" "$@"; }

cmd_link() {
  set -e
  [ -f "$ssh_config" ] || { echo "run '$0 up' first" >&2; exit 1; }
  mkdir -p "$HOME/.ssh"
  chmod 0700 "$HOME/.ssh"
  touch "$HOME/.ssh/config"
  chmod 0600 "$HOME/.ssh/config"
  if ! grep -qF "$marker" "$HOME/.ssh/config"; then
    # Include must come before any Host block to apply globally, so prepend.
    local tmp
    tmp=$(mktemp)
    { printf '%s\nInclude "%s"\n\n' "$marker" "$ssh_config"; cat "$HOME/.ssh/config"; } >"$tmp"
    cat "$tmp" >"$HOME/.ssh/config"
    rm -f "$tmp"
    echo "Added Include for pi-sim to ~/.ssh/config"
  fi
  real_cli add demo Hello-World --host pi-sim "$@"
}

cmd_unlink() {
  if [ -f "$HOME/.ssh/config" ] && grep -qF "$marker" "$HOME/.ssh/config"; then
    local tmp
    tmp=$(mktemp)
    awk -v m="$marker" -v inc="Include \"$ssh_config\"" '
      $0 == m { skip = 2; next }
      skip == 2 && $0 == inc { skip = 1; next }
      skip == 1 && $0 == "" { skip = 0; next }
      { skip = 0; print }' "$HOME/.ssh/config" >"$tmp"
    cat "$tmp" >"$HOME/.ssh/config"
    rm -f "$tmp"
    echo "Removed pi-sim Include from ~/.ssh/config"
  fi
  real_cli remove "$placeholder_home" 2>/dev/null || true
  if command -v xirp >/dev/null && xirp project list 2>/dev/null | grep -qF "$placeholder_home"; then
    xirp project remove "$placeholder_home" && echo "Removed Xirp project"
  fi
  if [ -d "$placeholder_home" ]; then
    rm -rf "$placeholder_home"
    rmdir "$HOME/ClaudeRemote/demo" "$HOME/ClaudeRemote" 2>/dev/null || true
    echo "Removed $placeholder_home"
  fi
}

case ${1:-} in
  up) cmd_up ;;
  link) shift; cmd_link "$@" ;;
  unlink) cmd_unlink ;;
  check) cmd_check ;;
  env) cmd_env ;;
  down) docker rm -f "$name" >/dev/null && echo "removed $name" ;;
  *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
