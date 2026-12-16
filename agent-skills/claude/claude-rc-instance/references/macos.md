# macOS

Files per instance: `~/.local/bin/start-claude-rc-<name>.sh` (launcher) and
`~/Library/LaunchAgents/com.esozbek.claude-rc-<name>.plist` (LaunchAgent). Logs:
`~/Library/Logs/claude-rc-<name>/` (`session.log` from the supervisor, `launchd.log` from the
launcher). Shared: `~/.local/bin/claude-rc-supervisor.sh`, `~/.local/bin/claude-disclaim`,
`~/.local/bin/tmux-aqua-ready.sh` and
the tmux server LaunchAgent `com.esozbek.tmux-server`.

## Why the tmux server is a LaunchAgent

A tmux server that starts itself (any `tmux new-session` with no server up) daemonizes into the
Background session, where the login keychain is locked, so `claude rc` under it fails its
keychain lookups. `com.esozbek.tmux-server` runs `tmux -u -D` (foreground) in the Aqua session
instead, and every launcher calls `tmux-aqua-ready.sh` right before `tmux new-session`, giving up
when that server is not running rather than starting a daemonized one.

## Checks before creating

- `~/.local/bin/start-claude-rc-$NAME.sh` and `~/Library/LaunchAgents/com.esozbek.claude-rc-$NAME.plist`
  do not exist, and `tmux has-session -t='claude-rc-$NAME'` fails.
- `launchctl print gui/$(id -u)/com.esozbek.tmux-server` shows `state = running`. If the label
  does not exist (a fresh Mac), install it first (below).

## First instance on a machine

Install the shared pieces once (skip any that exist; never overwrite a running machine's copies):

```sh
S=<this skill's directory>/assets
BREW_PREFIX=$(brew --prefix)
install -m 755 "$S/claude-rc-supervisor.sh" ~/.local/bin/claude-rc-supervisor.sh
cc -O2 -o ~/.local/bin/claude-disclaim "$S/macos/claude-disclaim.c"
codesign -s - -f ~/.local/bin/claude-disclaim
install -m 755 "$S/macos/tmux-aqua-ready.sh" ~/.local/bin/tmux-aqua-ready.sh
mkdir -p ~/Library/Logs/tmux-server
sed -e "s|@HOME@|$HOME|g" -e "s|@BREW_PREFIX@|$BREW_PREFIX|g" \
  "$S/macos/com.esozbek.tmux-server.plist" > ~/Library/LaunchAgents/com.esozbek.tmux-server.plist
```

Loading `com.esozbek.tmux-server` (`launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.esozbek.tmux-server.plist`)
starts a persistent process: ask first. If a self-started tmux server is already running in the
Background session, its sessions have to move before the LaunchAgent can own the default socket;
tell the user instead of killing it.

## Create the instance

```sh
S=<this skill's directory>/assets
BREW_PREFIX=$(brew --prefix)
subst() { sed -e "s|@NAME@|$NAME|g" -e "s|@WORKDIR@|$WORKDIR|g" -e "s|@HOME@|$HOME|g" -e "s|@BREW_PREFIX@|$BREW_PREFIX|g" "$1"; }
subst "$S/macos/start-claude-rc.sh" > ~/.local/bin/start-claude-rc-$NAME.sh
chmod +x ~/.local/bin/start-claude-rc-$NAME.sh
mkdir -p ~/Library/Logs/claude-rc-$NAME
subst "$S/macos/com.esozbek.claude-rc.plist" > ~/Library/LaunchAgents/com.esozbek.claude-rc-$NAME.plist
```

The plist keeps `RunAtLoad true` and `StartInterval 120`. After the user confirms:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.esozbek.claude-rc-$NAME.plist
```

(Check `launchctl list | grep claude-rc-$NAME` first; use `launchctl load` only if `bootstrap`
reports an already-loaded conflict.)

## Privacy permissions (Full Disk Access, App Data, Local Network)

macOS charges every privacy check to a process's *responsible process*, which a
child inherits from its parent. Under the launchd-owned tmux server that is
`/opt/homebrew/bin/tmux` for `claude rc` and every session it spawns, and tmux is
ad-hoc signed, so macOS knows it only by its hash. A Full Disk Access grant given
to a Claude binary therefore never applied, and prompts such as "would like to
access data from other apps" kept coming back.

`claude-rc-supervisor.sh` starts `claude rc` through `claude-disclaim` (built from
`assets/macos/claude-disclaim.c`), which spawns it with the responsibility
disclaim flag, so the rc server answers for itself and its sessions inherit it.
The binary it runs is Claude Code's own bundle,
`~/.local/share/claude/ClaudeCode.app/Contents/MacOS/claude`: a fixed path the
native installer refreshes on every update, and the one the background session
daemon (`claude --bg`) already charges its sessions to. Inside a bundle macOS
records grants by bundle id (`com.anthropic.claude-code`) and Anthropic's
designated requirement, so one grant covers remote-control and background
sessions and lasts across updates. Grant it once: System Settings, Privacy &
Security, Full Disk Access, `+`, Cmd-Shift-G,
`~/.local/share/claude/ClaudeCode.app` (it is listed as "Claude Code").

Updates need nothing from the supervisor: the installer replaces the file by
rename, running processes keep their build, and the next `claude rc` start and
every session it spawns run the new version.

Check a running instance: `responsibility_get_pid_responsible_for_pid` on the rc
server's pid must return the rc server's own pid, not tmux:

```sh
python3 -c 'import ctypes,sys;print(ctypes.CDLL(None).responsibility_get_pid_responsible_for_pid(int(sys.argv[1])))' <pid>
```

The supervisor used to run a cloned copy at `~/.local/share/claude-rc/claude` and
hold updates until no session ran from it. With always-on sessions that never
happened, so the copy stayed on one version for weeks. The directory is unused
now and can be deleted once no process runs from it.

## Verify

`tmux list-sessions | grep claude-rc-$NAME` shows the session within 120 s, and
`~/Library/Logs/claude-rc-$NAME/session.log` shows `starting claude rc --name $NAME` with no
`exited` line right after it. `tmux attach -t 'claude-rc-$NAME'` shows the live TUI
(detach with the prefix key, then `d`; never Ctrl+C there).

## Stop, start, pause

- Pause re-checks (keeps the running session): `launchctl bootout gui/$(id -u)/com.esozbek.claude-rc-$NAME`
- Resume: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.esozbek.claude-rc-$NAME.plist`
  (`RunAtLoad` runs the launcher at once).
- Stop the listener cleanly: `tmux send-keys -t 'claude-rc-$NAME:0' C-c`, wait until
  `pgrep -f "claude rc --name $NAME"` is empty, then `tmux kill-session -t '=claude-rc-$NAME'`
  within the supervisor's 5 s backoff.

Quote `=`-prefixed tmux targets: in zsh an unquoted `=word` expands to a command path.
`send-keys` does not accept the `=` form; target the pane as `'<session>:0'`.

## Removing an instance

```sh
launchctl bootout gui/$(id -u)/com.esozbek.claude-rc-$NAME
rm ~/Library/LaunchAgents/com.esozbek.claude-rc-$NAME.plist
rm ~/.local/bin/start-claude-rc-$NAME.sh
tmux kill-session -t '=claude-rc-$NAME'   # only if the live session should go now too
```
