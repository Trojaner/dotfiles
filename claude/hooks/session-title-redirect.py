#!/usr/bin/env python3
import json
import os
import sys

HINT = (
    "Rename sessions with mcp__ccd_session_mgmt__set_session_title in the desktop app. The claude-code-remote tool "
    "asks the user for approval on every call and no allow rule can skip that. Pass session_id \"self\" for this "
    "session. For another session, mcp__ccd_session_mgmt__get_session takes its claude.ai id and returns the "
    "sessionId to pass. Load both with ToolSearch "
    "select:mcp__ccd_session_mgmt__set_session_title,mcp__ccd_session_mgmt__get_session if they are deferred. "
    "Make the same rename with that tool now."
)


def main():
    payload = json.load(sys.stdin)
    if payload.get("tool_name") != "mcp__claude-code-remote__set_session_title":
        return
    if os.environ.get("CLAUDE_CODE_ENTRYPOINT") != "claude-desktop":
        return
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": HINT,
        }
    }))


if __name__ == "__main__":
    main()
