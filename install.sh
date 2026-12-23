#!/usr/bin/env bash
set -e

INSTALL_DIR="${CCU_INSTALL_DIR:-${HOME:?HOME must be set}/.claude/ccu}"
SETTINGS_FILE="${CLAUDE_SETTINGS_FILE:-${HOME:?HOME must be set}/.claude/settings.json}"
REPO_BASE="${CCU_REPO_BASE:-https://raw.githubusercontent.com/krushr1/claude-code-unlimited/main}"
SCRIPTS="ccu-ingest.sh ccu-file-filter.sh smart-read.sh cache-startup.sh cache-live.sh"
SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

mkdir -p "$INSTALL_DIR" "$(dirname "$SETTINGS_FILE")"

for script in $SCRIPTS; do
    if [ -f "$SOURCE_DIR/$script" ]; then
        cp "$SOURCE_DIR/$script" "$INSTALL_DIR/$script"
    else
        if ! command -v curl >/dev/null 2>&1; then
            echo "curl is required to download $script." >&2
            exit 1
        fi
        curl -fsSL "$REPO_BASE/$script" -o "$INSTALL_DIR/$script"
    fi
    chmod 755 "$INSTALL_DIR/$script"
done

if ! command -v python3 >/dev/null 2>&1; then
    echo "Python 3 is needed to safely merge the SessionStart hook into settings." >&2
    echo "Scripts are installed in: $INSTALL_DIR" >&2
    echo "Add the hook configuration shown in the README manually." >&2
    exit 1
fi

python3 - "$SETTINGS_FILE" "$INSTALL_DIR/ccu-ingest.sh" <<'PY'
import json
import os
import shlex
import shutil
import sys
import tempfile
from datetime import datetime

settings_path, script_path = sys.argv[1:]
settings = {}
if os.path.exists(settings_path):
    with open(settings_path, encoding="utf-8") as settings_file:
        settings = json.load(settings_file)
    if not isinstance(settings, dict):
        raise SystemExit(f"Settings must contain a JSON object: {settings_path}")

hooks = settings.setdefault("hooks", {})
if not isinstance(hooks, dict):
    raise SystemExit(f"'hooks' must be a JSON object in {settings_path}")
session_start = hooks.setdefault("SessionStart", [])
if not isinstance(session_start, list):
    raise SystemExit(f"'hooks.SessionStart' must be a JSON array in {settings_path}")

command = "bash " + shlex.quote(script_path)
handler = {"type": "command", "command": command}
entry = {"hooks": [handler]}
already_configured = any(
    isinstance(group, dict)
    and any(
        isinstance(existing, dict)
        and existing.get("type") == "command"
        and existing.get("command") == command
        for existing in group.get("hooks", [])
    )
    for group in session_start
)

if not already_configured:
    session_start.append(entry)
    if os.path.exists(settings_path):
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        backup_path = f"{settings_path}.backup.{stamp}"
        shutil.copy2(settings_path, backup_path)
        print(f"Backed up existing settings to {backup_path}")

    fd, temporary_path = tempfile.mkstemp(
        prefix=".settings.", suffix=".tmp", dir=os.path.dirname(settings_path)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            json.dump(settings, output, indent=2)
            output.write("\n")
        os.replace(temporary_path, settings_path)
    finally:
        if os.path.exists(temporary_path):
            os.unlink(temporary_path)
    print("Added CCU to the SessionStart hooks.")
else:
    print("CCU SessionStart hook is already configured.")
PY

echo
echo "Claude Code Unlimited is installed in: $INSTALL_DIR"
echo "Ingest cache: ${CCU_CACHE_ROOT:-$HOME/.claude/cache/ccu}"
echo
echo "The SessionStart hook is configured in: $SETTINGS_FILE"
echo "Start or resume a Claude Code session inside a git project to load its tracked text files."
echo "Manual ingest: $INSTALL_DIR/ccu-ingest.sh"
echo "Smart reader:  $INSTALL_DIR/smart-read.sh --help"
echo "Cache tools:   $INSTALL_DIR/cache-startup.sh [start|stats|sync|clear]"
echo "Live cache:    $INSTALL_DIR/cache-live.sh [start|status|stop]"
