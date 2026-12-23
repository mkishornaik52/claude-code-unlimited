#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/ccu-tests.XXXXXX")"
live_project=""
cleanup() {
    if [ -n "$live_project" ]; then
        HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
            CLAUDE_PROJECT_DIR="$live_project" "$repo_root/cache-live.sh" stop >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_root"
}
trap cleanup EXIT HUP INT TERM

project="$tmp_root/project"
home="$tmp_root/home"
cache="$tmp_root/cache"
mkdir -p "$project/src" "$project/vendor" "$home" "$cache"
git -C "$project" init -q
git -C "$project" config user.name "CCU Tests"
git -C "$project" config user.email "ccu-tests@example.invalid"

cat > "$project/README.md" <<'EOF'
Project docs.
Second line.
EOF
cat > "$project/src/main.js" <<'EOF'
export function start() {
  return true;
}
EOF
cat > "$project/src/old.js" <<'EOF'
// Old tracked file
module.exports = 1;
EOF
cat > "$project/vendor/dependency.js" <<'EOF'
This is excluded vendor content.
EOF
printf '\000binary\001' > "$project/image.png"
git -C "$project" add README.md src vendor image.png
git -C "$project" commit -qm "Initial project"

cat > "$project/src/recent.js" <<'EOF'
export const recent = true;
EOF
echo "untracked = true" > "$project/untracked.js"
git -C "$project" add src/recent.js
git -C "$project" commit -qm "Add recent source"

ingest="$repo_root/ccu-ingest.sh"
output="$(
    HOME="$home" \
    CCU_CACHE_ROOT="$cache" \
    CCU_MAX_TOKENS=10000 \
    CCU_MAX_FILE_TOKENS=10000 \
    CLAUDE_PROJECT_DIR="$project" \
    "$ingest"
)"
context_file="$(find "$cache" -name context.txt -print -quit)"
test -n "$context_file"
grep -q 'README.md:1: Project docs.' "$context_file"
grep -q 'src/main.js:1: export function start()' "$context_file"
grep -q 'src/recent.js:1: export const recent' "$context_file"
! grep -q 'vendor/dependency.js' "$context_file"
! grep -q 'image.png' "$context_file"
! grep -q 'untracked.js' "$context_file"
test "$output" = "$(cat "$context_file")"
readme_line="$(grep -n -m1 '^--- README.md ' "$context_file" | cut -d: -f1)"
recent_line="$(grep -n -m1 '^--- src/recent.js ' "$context_file" | cut -d: -f1)"
old_line="$(grep -n -m1 '^--- src/old.js ' "$context_file" | cut -d: -f1)"
test "$readme_line" -lt "$recent_line"
test "$recent_line" -lt "$old_line"

budget_output="$(
    HOME="$home" \
    CCU_CACHE_DIR="$tmp_root/budget-cache" \
    CCU_MAX_TOKENS=220 \
    CCU_MAX_FILE_TOKENS=10000 \
    CLAUDE_PROJECT_DIR="$project" \
    "$ingest"
)"
test -f "$tmp_root/budget-cache/skipped-files.txt"
grep -q 'Omitted [1-9][0-9]* files' "$tmp_root/budget-cache/context.txt"
grep -q 'src/old.js' "$tmp_root/budget-cache/skipped-files.txt"
test "$budget_output" = "$(cat "$tmp_root/budget-cache/context.txt")"

file_cache_root="$tmp_root/file-cache"
if HOME="$home" CCU_FILE_CACHE_ROOT="$project/.ccu-cache" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" path >/dev/null 2>&1; then
    echo "File cache must reject a location inside the worktree." >&2
    exit 1
fi
test ! -e "$project/.ccu-cache"
reported_cache="$(HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" path)"
test "$reported_cache" = "$file_cache_root/project-$(printf '%s' "$project" | cksum | awk '{print $1}')"
HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" start
test "$(cat "$reported_cache/files/src/main.js")" = "$(cat "$project/src/main.js")"
test ! -e "$reported_cache/files/vendor/dependency.js"
test ! -e "$reported_cache/files/image.png"
test ! -e "$reported_cache/files/untracked.js"
cache_status="$(HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" stats)"
printf '%s\n' "$cache_status" | grep -q 'Cached files: 4'
echo "export const recent = false;" > "$project/src/recent.js"
HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" sync >/dev/null
cached_read="$(HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" read src/recent.js)"
test "$cached_read" = 'export const recent = false;'
git -C "$project" rm -q src/old.js
git -C "$project" commit -qm "Remove old source"
HOME="$home" CCU_FILE_CACHE_ROOT="$file_cache_root" \
    CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" sync >/dev/null
test ! -e "$reported_cache/files/src/old.js"

if command -v fswatch >/dev/null 2>&1 || command -v inotifywait >/dev/null 2>&1; then
    live_project="$project"
    HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
        CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-live.sh" start
    live_status="$(HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
        CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-live.sh" status)"
    printf '%s\n' "$live_status" | grep -q 'watcher is running'
    echo "export const recent = 'live';" > "$project/src/recent.js"
    live_cache_dir="$(HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
        CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" path)"
    attempt=0
    while [ "$attempt" -lt 50 ] &&
        ! grep -q "recent = 'live'" "$live_cache_dir/files/src/recent.js" 2>/dev/null; do
        sleep 0.1
        attempt=$((attempt + 1))
    done
    grep -q "recent = 'live'" "$live_cache_dir/files/src/recent.js"
    HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
        CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-startup.sh" clear
    live_status="$(HOME="$home" CCU_FILE_CACHE_ROOT="$tmp_root/live-cache" \
        CLAUDE_PROJECT_DIR="$project" "$repo_root/cache-live.sh" status)"
    printf '%s\n' "$live_status" | grep -q 'watcher is not running'
    live_project=""
fi

read_output="$("$repo_root/smart-read.sh" --start 2 --end 2 "$project/src/main.js")"
test "$read_output" = '2:   return true;'

plain_project="$tmp_root/plain-project"
mkdir -p "$plain_project/lib"
git -C "$tmp_root" init -q plain-project
git -C "$plain_project" config user.name "CCU Tests"
git -C "$plain_project" config user.email "ccu-tests@example.invalid"
echo "export const value = 1;" > "$plain_project/lib/thing.js"
git -C "$plain_project" add lib/thing.js
GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" \
GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" \
    git -C "$plain_project" commit -qm "Initial plain project"
HOME="$home" \
CCU_CACHE_DIR="$tmp_root/plain-cache" \
CCU_MAX_TOKENS=10000 \
CLAUDE_PROJECT_DIR="$plain_project" \
    "$ingest" > "$tmp_root/plain-output"
grep -q 'lib/thing.js:1: export const value = 1;' "$tmp_root/plain-output"

settings_dir="$tmp_root/settings"
settings_file="$settings_dir/settings.json"
install_home="$tmp_root/home with spaces"
mkdir -p "$settings_dir" "$install_home/.claude"
cat > "$settings_file" <<'EOF'
{
  "hooks": {
    "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "existing"}]}]
  }
}
EOF
HOME="$install_home" \
CCU_INSTALL_DIR="$install_home/.claude/ccu" \
CLAUDE_SETTINGS_FILE="$settings_file" \
    "$repo_root/install.sh" >/dev/null
HOME="$install_home" \
CCU_INSTALL_DIR="$install_home/.claude/ccu" \
CLAUDE_SETTINGS_FILE="$settings_file" \
    "$repo_root/install.sh" >/dev/null
python3 - "$settings_file" "$install_home/.claude/ccu/ccu-ingest.sh" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as settings_file:
    settings = json.load(settings_file)
groups = settings["hooks"]["SessionStart"]
assert len(groups) == 1, groups
assert groups[0]["hooks"][0]["command"].endswith("'" + sys.argv[2] + "'")
assert settings["hooks"]["PreToolUse"][0]["hooks"][0]["command"] == "existing"
PY
test -x "$install_home/.claude/ccu/cache-live.sh"
test -f "$install_home/.claude/ccu/ccu-file-filter.sh"

echo "All CCU shell tests passed."
