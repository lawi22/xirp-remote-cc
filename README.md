# xirp-remote-cc

Run Claude Code on another machine (a Raspberry Pi, a home server, a VPS) as a locked-down user that can only touch the repos you give it, while still starting and driving sessions from your usual harness on your laptop: Xirp, a plain terminal, an IDE, or anything else that launches `claude`.

```
 Mac                                         Pi
 ─────────────────────────────               ──────────────────────────────────────
 Xirp / terminal / IDE                       sshd  (Match User cr-*)
   runs `claude --session-id …`                ForceCommand claude-remote-entry
   in ~/ClaudeRemote/demo/api                    │ validates repo + args
        │                                        ▼
 claude shim (first on PATH)                 user cr-demo   (no sudo, home 0700)
   folder is mapped? ── no ──► real claude     cd /srv/claude-remote/demo/api
        │ yes                                  exec claude --session-id …
        └── ssh cr-demo@pi.local run api <args> ──┘
```

The command-line tool it installs is called `claude-remote`, and sandbox users on the server are named `cr-<sandbox>`.

## Why

- **Contained blast radius.** Each sandbox is its own Linux user. It can read and write its repos and nothing else on the box, so letting Claude work without asking for permission each time is a contained risk.
- **Runs on the box.** It uses the server's CPU, network and data.
- **Works with any harness.** The only integration point is the `claude` command, so anything that runs `claude` in a folder works unchanged.

## Setup

### 1. On the Pi (once)

```bash
git clone <this repo> xirp-remote-cc && cd xirp-remote-cc
sudo server/install.sh
```

This installs git, bubblewrap and socat, the entry point, an sshd drop-in that locks every `cr-*` user to that entry point, and `/etc/claude-code/managed-settings.json`. That file turns on Claude Code's own sandbox and denies reads of SSH keys and tokens. **It applies to every user on the machine, including you.** The sandbox is mandatory: if bubblewrap can't start, Claude blocks Bash commands instead of running them unprotected. `install.sh` tests bubblewrap and warns if it fails; common causes are Ubuntu 24.04+'s AppArmor restriction on user namespaces and Docker's masked `/proc`. Use `--no-claude-sandbox` to skip the managed settings and rely on the Linux user boundary alone.

### 2. Create a sandbox

Copy your Mac's public key to the Pi (for example `scp ~/.ssh/id_ed25519.pub pi.local:mac.pub`), then:

```bash
# on the Mac: create a long-lived token for the sandbox
claude setup-token

# on the Pi
echo '<token>' | sudo server/provision.sh demo --pubkey ~/mac.pub --token-stdin \
    https://github.com/you/api.git https://github.com/you/web.git
```

For private repos, run once with `--gen-key`, add the printed key as a GitHub *deploy key* (tick "allow write" if Claude should push), then rerun with `git@github.com:…` URLs. Rerunning `provision.sh` is always safe: it adds what's missing and leaves the rest alone.

### 3. On the Mac (once)

```bash
client/install.sh            # or --link while hacking on this repo
# open a new terminal, then either quit/reopen Xirp so it picks up the new PATH,
# or run `claude-remote xirp-pin` (see Xirp compatibility below)
```

### 4. Map a repo

```bash
claude-remote add demo api --host pi.local --xirp
claude-remote doctor
```

This creates `~/ClaudeRemote/demo/api`, an empty placeholder git repo, maps it to `cr-demo@pi.local:api`, and registers it as a Xirp project when you pass `--xirp`. Now:

```bash
cd ~/ClaudeRemote/demo/api && claude      # runs on the Pi
```

In Xirp, start sessions on that project **without a worktree**:

```bash
xirp session new --project ~/ClaudeRemote/demo/api --no-worktree --goal "…"
```

In worktree mode Xirp would run from a worktree of the empty placeholder, outside the mapped folder, and fall back to local Claude.

## Xirp compatibility

Tested with Xirp 0.59.0, 0.60.0 and 0.61.0. Xirp's launcher finds `claude` in one of two ways:

1. **By name on PATH** (the default). `client/install.sh` puts the shim first on PATH, and Xirp picks it up after a restart.
2. **A pinned path.** Since 0.60, the launcher can remember a fixed `claude` location in `~/.squab/harnesses/claude.json` and use it instead of PATH. Xirp writes this file when you install or update Claude from inside Xirp. If it points at the real `claude`, Xirp skips the shim and linked folders quietly run locally on the empty placeholder.

`claude-remote doctor` reports which of these Xirp is using and warns when a pin bypasses the shim. To point the pin at the shim yourself (this also means you don't need to restart Xirp):

```bash
claude-remote xirp-pin            # pin Xirp's claude to the shim; backs up any existing pin
claude-remote xirp-pin --unpin    # restore the previous pin, or go back to PATH lookup
```

The pin file is an undocumented Xirp internal, so treat `xirp-pin` as best effort. Run `claude-remote doctor` after each Xirp update and after using Xirp's "Update Claude", which overwrites the pin.

## Try it without a Pi

Needs Docker. A container stands in for the Pi (Debian + sshd, arm64 on Apple Silicon):

```bash
tests/pi-sim/run.sh up          # build it, run the real install.sh + provision.sh inside
tests/pi-sim/run.sh check       # 20 checks: SSH lockdown, shim routing, user isolation
```

To use the fake Pi from your real setup, Xirp included:

```bash
client/install.sh
tests/pi-sim/run.sh link --xirp # adds `ssh pi-sim`, maps ~/ClaudeRemote/demo/Hello-World, registers it in Xirp
```

Restart Xirp, start a session on **Hello-World (demo)** with worktrees off, run `/login` in it, then ask it to run `hostname`. It should answer `fakepi`. Undo with `tests/pi-sim/run.sh unlink && tests/pi-sim/run.sh down`.

## Uninstall

```bash
client/uninstall.sh [--purge]   # Mac: removes the shim, PATH lines and a shim pin (--purge also removes mappings)
```

On the Pi, delete a sandbox with `sudo userdel -r cr-<sandbox> && sudo rm -rf /srv/claude-remote/<sandbox> /etc/claude-remote/authorized_keys/cr-<sandbox>`. Remove everything with `sudo rm -rf /etc/ssh/sshd_config.d/claude-remote.conf /usr/local/bin/claude-remote-entry /etc/claude-remote` and then reload sshd.

## Security model

| Layer | What it stops |
|---|---|
| One Linux user per sandbox, home `0700`, repos `0700` | Reading or writing other sandboxes, other users' homes, system files |
| sshd `ForceCommand` + root-owned `authorized_keys` | Getting a shell, running other commands, port/agent/X11 forwarding, or the sandbox editing its own keys |
| `claude-remote-entry` | Only `run <repo>`, `list`, `doctor`; repo names validated; only `TERM`, `COLORTERM`, `LANG`, `LC_ALL`, `CHIRP_*` env passed through |
| Claude Code managed settings | Defence in depth: a mandatory bubblewrap sandbox for Bash (no unsandboxed retries, and commands are blocked if the sandbox can't start), deny reading `~/.ssh` and the token file |

What a sandbox **can** do: anything its user can do with its own files, use the network (`git push` and package installs included), and use its Claude token. Give it deploy keys scoped to its repos, not your personal GitHub key. Default Debian and Raspberry Pi OS home directories are `0755`, which lets sandboxes read your admin user's files. `provision.sh` warns about this, and `--lock-homes` changes them to `0750`.

## Limitations (terminal-only mode)

- Xirp's diff view, file browser, git panel and "open in editor" show the empty placeholder, not the Pi's files. Ask Claude, or `ssh` in as your normal user, to see changes.
- Xirp features that read the local `~/.claude` (transcript search, cost tracking, some status updates) are partial or missing for remote sessions, because the transcripts live on the Pi.
- Closing the session's terminal ends the remote Claude process. `claude --resume` (or resuming in Xirp) picks the conversation back up from the Pi's history.

## Roadmap

- **SMB mount:** share `/srv/claude-remote/<sandbox>` over Samba so the placeholder becomes a live view of the real files and Xirp's diff and file panels work. The shim won't need any changes.
- **Remote access:** put the Mac and Pi on [Tailscale](https://tailscale.com) and use the Pi's tailnet name as `--host`. Nothing else changes.
- **Xirp status bridge:** forward the Xirp daemon port back over SSH and install matching hooks in the sandbox.
- **tmux persistence** so a remote session survives a dropped connection.

## Reference

| | |
|---|---|
| `CLAUDE_REMOTE_SSH_OPTS` | Extra ssh options for the shim and CLI, e.g. `-i ~/.ssh/pi_key` (or use `~/.ssh/config`) |
| `CLAUDE_REMOTE_REAL` | Path of the local claude to use outside mapped folders (default: next `claude` on PATH) |
| `~/.config/claude-remote/mappings` | `local_dir<TAB>host<TAB>user<TAB>repo`, longest prefix wins |
| `tests/run.sh` | End-to-end test of shim and entry point using a fake ssh; no Pi needed |
| `tests/pi-sim/run.sh up\|check\|env\|down` | Fake Pi in Docker (Debian arm64 + sshd): runs the real `install.sh`/`provision.sh`, then checks lockdown, shim and isolation |

## License

MIT. See [LICENSE](LICENSE).
