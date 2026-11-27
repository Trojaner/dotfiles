#!/bin/sh
# Supervisor loop for a `claude rc` (Remote Control) agent.
#
# Usage: claude-rc-supervisor.sh <name> <logfile>
#
# Runs `claude rc` forever, restarting it with exponential backoff if it exits
# (network blip, transient auth failure at login, crash). Keeping the loop in
# the pane is what stops tmux from tearing the session down when the command
# exits. The TUI stays on the pane so `tmux attach` shows the live UI; only
# supervisor events go to the log, because teeing the TUI would append its
# full-screen repaints at ~28 MiB/day.
#
# Session continuity across restarts: a plain `claude rc` started in the same
# directory brings back every session the previous server was serving (for
# about four hours after it stopped), so the sessions spawned from claude.ai
# come back online on their own once this loop restarts the server. Do NOT pass
# --no-create-session-in-dir: with it, Claude Code archives all of the
# server's sessions when the server stops, leaving nothing to bring back. The
# cost is one pre-created session per instance in the session list.
#
# Killed child sessions: the server itself re-serves a crashed or killed child
# the next time a message is sent to it (Claude Code >= 2.1.238), so no
# per-child respawning is needed here. Never start a second `claude rc`
# (e.g. --session-id) in the same directory to revive one: a second server in
# the directory makes Claude Code archive sessions instead of restoring them.
set -u

NAME="$1"
LOG="$2"

# A run lasting at least this long counts as healthy and resets the backoff, so
# a crash after days of uptime restarts in 5s instead of the 60s ceiling, which
# keeps the window where its sessions are offline short.
HEALTHY_RUN_SECS=300

# Stable executable path (macOS privacy permissions). `claude` disclaims
# responsibility for the session processes it spawns, so macOS charges every
# Files & Folders / Full Disk Access check to the session binary itself. A bare
# executable outside an .app bundle is recorded by its path, and `claude rc`
# respawns its sessions from its own resolved path, which is
# ~/.local/share/claude/versions/<version>: every update was a new path, a new
# row in Privacy & Security and a fresh set of prompts. Running the server from
# one fixed path keeps the row: the grant is stored with Anthropic's designated
# requirement (bundle id + team id), which every future version still meets.
# The copy is an APFS clone (no extra disk), replaced with mv so running
# processes keep their old file.
#
# Updates: the native updater installs into versions/ and moves the
# ~/.local/bin/claude link no matter where the running binary lives (the clone
# still counts as a native install). The copy is refreshed before each start
# and by a background check every STABLE_REFRESH_SECS. That second part keeps
# new sessions on new versions: `claude rc` spawns each session from its own
# path while that file exists, and only falls back to the newer install once
# an update deletes it, which never happens to the clone. Refreshing in place
# gives the same result (rc stays on its version until it restarts, new
# sessions run the latest) without a new path. A .version marker keeps the
# periodic check to a readlink when nothing changed.
CLAUDE_LINK="$HOME/.local/bin/claude"
STABLE_DIR="$HOME/.local/share/claude-rc"
STABLE_BIN="$STABLE_DIR/claude"
STABLE_MARK="$STABLE_DIR/.version"
STABLE_DEFER="$STABLE_DIR/.deferred"
STABLE_REFRESH_SECS=600
STABLE_DEFER_RECHECK_SECS=60

# Sessions (and the background agents inside them) still running from the
# copy. Replacing the file under a running session breaks its local network
# access: macOS checks the session's children against the session binary at
# that path, and once the file there is a different build the check fails
# without a prompt, so docker, dotnet, node and python in that session get "no
# route to host" until it restarts. An update therefore waits until no session
# runs from the copy. The rc server is left out: it only talks to Anthropic,
# and it starts every later session from the path, which then holds the update.
sessions_on_stable_bin() {
  ps -axo pid=,args= | awk -v bin="$STABLE_BIN" '$2 == bin && $3 != "rc" { n++ } END { print n + 0 }'
}

refresh_stable_bin() {
  target=$(readlink -f "$CLAUDE_LINK" 2>/dev/null) || return 1
  [ -x "$target" ] || return 1
  if [ -x "$STABLE_BIN" ] && [ "$(cat "$STABLE_MARK" 2>/dev/null)" = "$target" ]; then
    return 0
  fi
  if [ -x "$STABLE_BIN" ] && cmp -s "$target" "$STABLE_BIN"; then
    printf '%s\n' "$target" > "$STABLE_MARK"
    return 0
  fi
  busy=$(sessions_on_stable_bin)
  if [ "$busy" -gt 0 ]; then
    if [ "$(cat "$STABLE_DEFER" 2>/dev/null)" != "$target" ]; then
      printf '%s\n' "$target" > "$STABLE_DEFER"
      echo "$(date '+%Y-%m-%dT%H:%M:%S%z') update to ${target##*/} waits for $busy session(s) running from $STABLE_BIN" >> "$LOG"
    fi
    return 2
  fi
  rm -f "$STABLE_DEFER"
  mkdir -p "$STABLE_DIR" || return 1
  # A private temp dir per call: the background check and the start-up refresh
  # share $$, and cp -c only clones onto a path that does not exist yet.
  tmpdir=$(mktemp -d "$STABLE_DIR/.refresh.XXXXXX") || return 1
  tmp="$tmpdir/claude"
  if { cp -c "$target" "$tmp" 2>/dev/null || cp "$target" "$tmp"; } &&
    chmod 755 "$tmp" && mv -f "$tmp" "$STABLE_BIN"; then
    rmdir "$tmpdir"
  else
    rm -rf "$tmpdir"
    return 1
  fi
  printf '%s\n' "$target" > "$STABLE_MARK"
  echo "$(date '+%Y-%m-%dT%H:%M:%S%z') stable binary now ${target##*/} at $STABLE_BIN" >> "$LOG"
}

# Background refresh. It dies with the supervisor: tmux hangs up the pane's
# process group when the session goes away, and the parent check covers the
# supervisor being killed on its own.
if [ "$(uname -s)" = Darwin ]; then
  (
    parent=$$
    while true; do
      if [ -f "$STABLE_DEFER" ]; then
        sleep "$STABLE_DEFER_RECHECK_SECS"
      else
        sleep "$STABLE_REFRESH_SECS"
      fi
      kill -0 "$parent" 2>/dev/null || exit 0
      refresh_stable_bin
    done
  ) &
fi

delay=5
while true; do
  CLAUDE_BIN=claude
  if [ "$(uname -s)" = Darwin ]; then
    refresh_stable_bin
    refreshed=$?
    if [ "$refreshed" -eq 0 ]; then
      CLAUDE_BIN="$STABLE_BIN"
    elif [ "$refreshed" -eq 2 ] && [ -x "$STABLE_BIN" ]; then
      echo "$(date '+%Y-%m-%dT%H:%M:%S%z') starting the current copy; the update waits for its sessions to exit" >> "$LOG"
      CLAUDE_BIN="$STABLE_BIN"
    elif [ -x "$STABLE_BIN" ]; then
      echo "$(date '+%Y-%m-%dT%H:%M:%S%z') could not refresh $STABLE_BIN; starting the copy already there" >> "$LOG"
      CLAUDE_BIN="$STABLE_BIN"
    else
      echo "$(date '+%Y-%m-%dT%H:%M:%S%z') could not create $STABLE_BIN; falling back to claude on PATH" >> "$LOG"
    fi
  fi
  echo "$(date '+%Y-%m-%dT%H:%M:%S%z') starting $CLAUDE_BIN rc --name $NAME" >> "$LOG"
  started=$(date +%s)
  "$CLAUDE_BIN" rc \
    --name "$NAME" \
    --remote-control-session-name-prefix "$NAME" \
    --permission-mode auto \
    --spawn same-dir
  code=$?
  if [ $(( $(date +%s) - started )) -ge "$HEALTHY_RUN_SECS" ]; then
    delay=5
  fi
  echo "$(date '+%Y-%m-%dT%H:%M:%S%z') claude rc exited (code $code); restarting in ${delay}s" >> "$LOG"
  sleep "$delay"
  # Back off up to 60s so a persistent failure does not spin hot. The clamp
  # after doubling is what actually holds the ceiling at 60s: testing only
  # "delay < 60" before doubling lets the value overshoot to 80s and stay there.
  if [ "$delay" -lt 60 ]; then
    delay=$((delay * 2))
    [ "$delay" -gt 60 ] && delay=60
  fi
done
