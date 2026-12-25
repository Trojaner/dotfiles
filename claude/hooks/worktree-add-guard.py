#!/usr/bin/env python3
import json
import os
import re
import shlex
import subprocess
import sys

GIT_OPTIONS_WITH_VALUE = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--config-env", "--super-prefix"}
WRAPPERS = {"sudo", "env", "command", "exec", "time", "nohup", "nice", "xargs", "builtin"}
SHELLS = {"sh", "bash", "zsh", "dash", "ksh", "fish"}
SEPARATOR = re.compile(r"^[;&|()<>]+$")
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
FALLBACK = re.compile(r"\bgit\b(?:\s+(?:-C|-c)\s+\S+|\s+--\S+)*\s+worktree\s+add\b")
UNKNOWN = object()
GUARDED_REMOTE = re.compile(r"[:/]eksenova/eksenova(?:\.git)?/?$", re.IGNORECASE)
GUARDED_PATHS = {os.path.realpath(os.path.expanduser("~/repos/eksenova/eksenova/.git"))}
OVERRIDE = "EKS_ALLOW_WORKTREE_ADD=1"

HINT = (
    "Manual `git worktree add` is blocked for the eksenova repository (github.com/eksenova/Eksenova). Create its "
    "worktrees with the EnterWorktree tool instead: EnterWorktree with `name` creates a new worktree under "
    ".claude/worktrees/ on a new branch and moves the session into it, and EnterWorktree with `path` enters a "
    "worktree that already exists. Leave it with ExitWorktree (keep or remove). If the ToolSearch list shows "
    "EnterWorktree as deferred, load it first with ToolSearch select:EnterWorktree. `git worktree add` is allowed "
    "for every other repository (for example `git -C ~/repos/eksenova/eks-harness worktree add ...`). A target the "
    "hook cannot resolve (a path built from variables or command substitution) is blocked too: write the path out. "
    "When the user has explicitly asked for a manual worktree (for example a detached one outside the clone), "
    "prefix that git command with `EKS_ALLOW_WORKTREE_ADD=1`, as in "
    "`EKS_ALLOW_WORKTREE_ADD=1 git worktree add --detach /path/outside/clone <commit>`; never use it on your own."
)


def tokenize(command):
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = "#"
    return list(lexer)


def segments(tokens):
    current = []
    for token in tokens:
        if SEPARATOR.match(token):
            if current:
                yield current
            current = []
        else:
            current.append(token.lstrip("$") if token.startswith("$(") else token)
    if current:
        yield current


def resolve(base, path):
    if base is UNKNOWN:
        return UNKNOWN
    expanded = os.path.expanduser(path)
    if "$" in expanded or "`" in expanded:
        return UNKNOWN
    return os.path.normpath(os.path.join(base, expanded))


def worktree_add_targets(argv, cwd, depth):
    overridden = False
    while argv and (ASSIGNMENT.match(argv[0]) or os.path.basename(argv[0]) in WRAPPERS or argv[0].startswith("-") and argv[0] != "-c"):
        if argv[0] == OVERRIDE:
            overridden = True
        argv = argv[1:]
    if overridden and argv and os.path.basename(argv[0]) == "git":
        return []
    if not argv:
        return []
    program = os.path.basename(argv[0])
    if program in SHELLS and depth < 4:
        for index, arg in enumerate(argv[1:-1], start=1):
            if arg == "-c" or (arg.startswith("-") and not arg.startswith("--") and "c" in arg):
                return command_targets(argv[index + 1], cwd, depth + 1)
        return []
    if program == "eval" and depth < 4:
        return command_targets(" ".join(argv[1:]), cwd, depth + 1)
    if program != "git":
        return []
    target = cwd
    rest = argv[1:]
    while rest and rest[0].startswith("-"):
        option = rest[0]
        if option in GIT_OPTIONS_WITH_VALUE:
            if option == "-C" and len(rest) > 1:
                target = resolve(target, rest[1])
            elif option in {"--git-dir", "--work-tree"}:
                target = UNKNOWN
            rest = rest[2:]
        else:
            if option.startswith(("--git-dir=", "--work-tree=")):
                target = UNKNOWN
            rest = rest[1:]
    if len(rest) >= 2 and rest[0] == "worktree" and rest[1] == "add":
        return [target]
    return []


def command_targets(command, cwd, depth=0):
    try:
        tokens = tokenize(command)
    except ValueError:
        return [UNKNOWN] if FALLBACK.search(command) else []
    targets = []
    current = cwd
    for segment in segments(tokens):
        if segment and segment[0] in {"cd", "pushd"}:
            current = resolve(current, segment[1]) if len(segment) > 1 else os.path.expanduser("~")
            continue
        targets.extend(worktree_add_targets(segment, current, depth))
    return targets


def common_dir(path):
    if path is UNKNOWN or not path or not os.path.isdir(path):
        return None
    try:
        result = subprocess.run(
            ["git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    return os.path.realpath(result.stdout.strip())


def remote_urls(path):
    try:
        result = subprocess.run(
            ["git", "-C", path, "config", "--get-regexp", r"^remote\..*\.url$"],
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return []
    return [line.split(None, 1)[1].strip() for line in result.stdout.splitlines() if " " in line]


def is_guarded(target):
    if target is UNKNOWN:
        return True
    repo = common_dir(target)
    if repo is None:
        return False
    if repo in GUARDED_PATHS:
        return True
    return any(GUARDED_REMOTE.search(url) for url in remote_urls(target))


def deny():
    json.dump(
        {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": HINT,
            }
        },
        sys.stdout,
    )


def main():
    try:
        payload = json.load(sys.stdin)
    except json.JSONDecodeError:
        return 0
    if payload.get("tool_name") not in {"Bash", "PowerShell"}:
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if "worktree" not in command:
        return 0
    session_cwd = payload.get("cwd") or os.getcwd()
    targets = command_targets(command, session_cwd)
    if not targets:
        return 0
    if any(is_guarded(target) for target in targets):
        deny()
    return 0


if __name__ == "__main__":
    sys.exit(main())
