#!/bin/bash
# End-to-end test of the client shim and the server entry point, without a Pi.
#
# A fake `ssh` on PATH runs server/entry.sh locally in a clean environment,
# the way sshd would via ForceCommand, and a fake remote `claude` prints what
# it received. Runs on macOS's bash 3.2 and on Linux.
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
check() {
  local name=$1 expected=$2 actual=$3
  if printf '%s' "$actual" | grep -qF -- "$expected"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL: %s\n  expected to contain: %s\n  got:\n%s\n' "$name" "$expected" "$actual" | sed '3,$s/^/    /'
  fi
}
check_not() {
  local name=$1 unexpected=$2 actual=$3
  if printf '%s' "$actual" | grep -qF -- "$unexpected"; then
    fail=$((fail + 1))
    printf 'FAIL: %s\n  should not contain: %s\n' "$name" "$unexpected"
  else
    pass=$((pass + 1))
  fi
}

# --- fake remote --------------------------------------------------------------
mkdir -p "$tmp/srv/demo/myrepo/sub" "$tmp/srv/demo/other" "$tmp/remote-bin"
cat >"$tmp/remote-bin/claude" <<'EOF'
#!/bin/bash
echo "REMOTE pwd=$(pwd -P)"
echo "argc=$#"
for a in "$@"; do printf 'arg=[%s]\n' "$a"; done
echo "TERM=${TERM:-} CHIRP_SESSION_ID=${CHIRP_SESSION_ID:-} SECRET=${SECRET:-}"
echo "TOKEN=${CLAUDE_CODE_OAUTH_TOKEN:-}"
EOF
chmod +x "$tmp/remote-bin/claude"
echo 'CLAUDE_CODE_OAUTH_TOKEN=tok123' >"$tmp/env"

remote_env=(
  env -i HOME="$tmp" PATH=/usr/bin:/bin
  CLAUDE_REMOTE_SANDBOX=demo
  CLAUDE_REMOTE_ROOT="$tmp/srv"
  CLAUDE_REMOTE_CLAUDE="$tmp/remote-bin/claude"
  CLAUDE_REMOTE_ENV_FILE="$tmp/env"
)
entry() { "${remote_env[@]}" SSH_ORIGINAL_COMMAND="$1" /bin/bash "$repo_root/server/entry.sh" 2>&1; }

# --- fake ssh + local claude --------------------------------------------------
mkdir -p "$tmp/fake-bin" "$tmp/local-bin"
cat >"$tmp/fake-bin/ssh" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do
  case \$1 in
    -o|-i|-p) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
dest=\$1; shift
echo "SSH dest=\$dest"
exec env -i HOME="$tmp" PATH=/usr/bin:/bin CLAUDE_REMOTE_SANDBOX=demo \\
  CLAUDE_REMOTE_ROOT="$tmp/srv" CLAUDE_REMOTE_CLAUDE="$tmp/remote-bin/claude" \\
  CLAUDE_REMOTE_ENV_FILE="$tmp/env" SSH_ORIGINAL_COMMAND="\$*" \\
  TERM="\${TERM:-}" /bin/bash "$repo_root/server/entry.sh"
EOF
printf '#!/bin/bash\necho "LOCAL claude $*"\n' >"$tmp/local-bin/claude"
chmod +x "$tmp/fake-bin/ssh" "$tmp/local-bin/claude"

mkdir -p "$tmp/ClaudeRemote/demo/myrepo/deeper" "$tmp/elsewhere"
printf '# comment\n%s\tpi.local\tcr-demo\tmyrepo\n' "$tmp/ClaudeRemote/demo/myrepo" >"$tmp/mappings"

shim() {
  (cd "$1" && shift && CLAUDE_REMOTE_CONFIG="$tmp/mappings" TERM=xterm-256color SECRET=leak \
    CHIRP_SESSION_ID=s-42 PATH="$repo_root/client/bin:$tmp/fake-bin:$tmp/local-bin:/usr/bin:/bin" \
    "$repo_root/client/bin/claude" "$@" </dev/null 2>&1)
}

# --- shim → entry round trip --------------------------------------------------
out=$(shim "$tmp/ClaudeRemote/demo/myrepo" --resume abc -p 'it'"'"'s "quoted" $HOME `x`' $'multi\nline' 'ünïcødé ✓' '')
check "routes to ssh" "SSH dest=cr-demo@pi.local" "$out"
check "runs in remote repo" "REMOTE pwd=$tmp/srv/demo/myrepo" "$out"
check "arg count" "argc=7" "$out"
check "plain arg" "arg=[--resume]" "$out"
check "quotes and metachars" 'arg=[it'"'"'s "quoted" $HOME `x`]' "$out"
check "newline arg" $'arg=[multi\nline]' "$out"
check "unicode arg" "arg=[ünïcødé ✓]" "$out"
check "empty arg" "arg=[]" "$out"
check "allowlisted env forwarded" "TERM=xterm-256color CHIRP_SESSION_ID=s-42 SECRET=" "$out"
check_not "other env not forwarded" "SECRET=leak" "$out"
check "token loaded" "TOKEN=tok123" "$out"

out=$(shim "$tmp/ClaudeRemote/demo/myrepo")
check "no args" "argc=0" "$out"

out=$(shim "$tmp/ClaudeRemote/demo/myrepo/deeper" --version)
check "subdir maps to repo" "REMOTE pwd=$tmp/srv/demo/myrepo" "$out"

out=$(shim "$tmp/elsewhere" --version)
check "unmapped dir runs local claude via PATH" "LOCAL claude --version" "$out"

mkdir -p "$tmp/shim-copy"
cp "$repo_root/client/bin/claude" "$tmp/shim-copy/claude"
(cd "$tmp/elsewhere" && CLAUDE_REMOTE_CONFIG="$tmp/mappings" \
  PATH="$repo_root/client/bin:$tmp/shim-copy:$tmp/local-bin:/usr/bin:/bin" \
  exec "$repo_root/client/bin/claude" --version) >"$tmp/loop.out" 2>&1 &
loop_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  kill -0 "$loop_pid" 2>/dev/null || break
  sleep 0.25
done
if kill -0 "$loop_pid" 2>/dev/null; then
  # The shims exec into each other, so the loop keeps this pid.
  kill -9 "$loop_pid" 2>/dev/null
  echo "still running after 5s (hand-off loop)" >>"$tmp/loop.out"
fi
wait "$loop_pid" 2>/dev/null
check "two shim copies on PATH don't loop" "LOCAL claude --version" "$(cat "$tmp/loop.out")"

out=$(cd "$tmp/elsewhere" && CLAUDE_REMOTE_CONFIG="$tmp/mappings" CLAUDE_REMOTE_REAL="$tmp/local-bin/claude" \
  PATH="$repo_root/client/bin:/usr/bin:/bin" "$repo_root/client/bin/claude" -c 2>&1)
check "CLAUDE_REMOTE_REAL override" "LOCAL claude -c" "$out"

out=$(cd "$tmp/elsewhere" && CLAUDE_REMOTE_CONFIG="$tmp/missing" PATH="$repo_root/client/bin:$tmp/local-bin:/usr/bin:/bin" \
  "$repo_root/client/bin/claude" x 2>&1)
check "no mappings file runs local" "LOCAL claude x" "$out"

# --- entry hardening ----------------------------------------------------------
check "list" "myrepo" "$(entry 'list')"
check "list other" "other" "$(entry 'list')"
check "no shell" "interactive shells are disabled" "$(entry '')"
check "arbitrary command" "command not allowed: cat" "$(entry 'cat /etc/passwd')"
check "path traversal" "invalid repo name" "$(entry 'run ../demo -')"
check "absolute path" "invalid repo name" "$(entry 'run /etc -')"
check "dotfile repo" "invalid repo name" "$(entry 'run .hidden -')"
check "missing repo" "no such repo" "$(entry 'run nope -')"
check "malformed payload" "malformed payload" "$(entry 'run myrepo $(id)')"
check "extra args" "unexpected extra arguments" "$(entry 'run myrepo - extra')"
check "doctor" "auth:    token configured" "$(entry 'doctor')"

# --- claude-remote CLI --------------------------------------------------------
cli() { CLAUDE_REMOTE_CONFIG="$tmp/cli-mappings" HOME="$tmp/home" PATH="$tmp/fake-bin:/usr/bin:/bin" \
  "$repo_root/client/bin/claude-remote" "$@" 2>&1; }
mkdir -p "$tmp/home"
out=$(cli add demo myrepo --host pi.local)
check "add maps folder" "Mapped $tmp/home/ClaudeRemote/demo/myrepo -> cr-demo@pi.local:myrepo" "$out"
check "add creates git placeholder" "claude-remote placeholder" "$(git -C "$tmp/home/ClaudeRemote/demo/myrepo" log --oneline 2>&1)"
check "add rejects unknown repo" "not found in sandbox" "$(cli add demo ghost --host pi.local)"
cli add demo myrepo --host pi.local >/dev/null
check "add is idempotent" "1" "$(grep -c myrepo "$tmp/cli-mappings")"
check "list" "-> cr-demo@pi.local:myrepo" "$(cli list)"
check "remove" "Removed mapping" "$(cli remove "$tmp/home/ClaudeRemote/demo/myrepo")"
check "remove unknown" "no mapping for" "$(cli remove "$tmp/nowhere")"

# --- Xirp harness pin ---------------------------------------------------------
pin_home=$tmp/pinhome
pin=$tmp/squab/harnesses/claude.json
mkdir -p "$pin_home/.local/share/claude-remote/bin" "$tmp/squab/harnesses"
cp "$repo_root/client/bin/claude" "$pin_home/.local/share/claude-remote/bin/claude"
printf '#!/bin/bash\necho "$*" >>"%s/xirp.log"\n' "$tmp" >"$tmp/fake-bin/xirp"
chmod +x "$tmp/fake-bin/xirp"
pcli() { HOME="$pin_home" SQUAB_DIR="$tmp/squab" CLAUDE_REMOTE_CONFIG="$tmp/no-mappings" \
  PATH="$pin_home/.local/share/claude-remote/bin:$tmp/fake-bin:$tmp/local-bin:/usr/bin:/bin" \
  "$repo_root/client/bin/claude-remote" "$@" 2>&1; }

check "doctor: no pin" "no pin, finds claude via PATH" "$(pcli doctor)"
printf '{\n  "schema": "squab.harness-executable/v1",\n  "agentName": "claude",\n  "binaryPath": "/opt/real/claude",\n  "version": "9.9.9"\n}\n' >"$pin"
check "doctor: foreign pin warns" "WARNING: Xirp skips the shim" "$(pcli doctor)"

out=$(pcli xirp-pin)
check "xirp-pin backs up foreign pin" "Saved Xirp's previous pin (/opt/real/claude)" "$out"
check "xirp-pin pins shim" "Pinned Xirp's claude to $pin_home/.local/share/claude-remote/bin/claude" "$out"
check "pin schema" '"schema": "squab.harness-executable/v1"' "$(cat "$pin")"
check "pin binaryPath" "\"binaryPath\": \"$pin_home/.local/share/claude-remote/bin/claude\"" "$(cat "$pin")"
check "pin version from local claude" '"version": "LOCAL claude --version"' "$(cat "$pin")"
check "pin mode 0600" "-rw-------" "$(ls -l "$pin")"
if command -v python3 >/dev/null; then
  check "pin is valid JSON" "ok" "$(python3 -c 'import json,sys; json.load(open(sys.argv[1])); print("ok")' "$pin" 2>&1)"
fi
check "xirp-pin refreshes Xirp" "api send agents:list --param refresh=true" "$(cat "$tmp/xirp.log")"
check "doctor: pinned to shim" "Xirp: pinned to the shim" "$(pcli doctor)"
check "xirp-pin is idempotent" "already pinned" "$(pcli xirp-pin)"

check "unpin restores backup" "Restored Xirp's previous pin (/opt/real/claude)" "$(pcli xirp-pin --unpin)"
check "unpin removes foreign pin" "Removed the pin" "$(pcli xirp-pin --unpin)"
check "unpin with no pin" "No pin to remove" "$(pcli xirp-pin --unpin)"

pcli xirp-pin >/dev/null
out=$(HOME="$pin_home" SQUAB_DIR="$tmp/squab" "$repo_root/client/uninstall.sh" 2>&1)
check "uninstall removes shim pin" "Removed Xirp's claude pin" "$out"
check "uninstall leaves no pin" "absent" "$([ -e "$pin" ] && echo present || echo absent)"

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
