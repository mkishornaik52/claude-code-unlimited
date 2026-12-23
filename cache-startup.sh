#!/usr/bin/env bash
set -o pipefail

PROJECT_ROOT="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
if [ -z "$PROJECT_ROOT" ] || ! PROJECT_ROOT="$(cd "$PROJECT_ROOT" 2>/dev/null && pwd -P)"; then
    echo "No git project found. Run this command from inside a git worktree." >&2
    exit 1
fi

PROJECT_NAME="$(basename "$PROJECT_ROOT")"
PROJECT_CHECKSUM="$(printf '%s' "$PROJECT_ROOT" | cksum | awk '{print $1}')"
CACHE_ROOT="${CCU_CACHE_ROOT:-${HOME:?HOME must be set}/.claude/cache/ccu}"
CACHE_DIR="${CCU_CACHE_DIR:-$CACHE_ROOT/${PROJECT_NAME}-${PROJECT_CHECKSUM}}"

case "${1:-status}" in
    path)
        printf '%s\n' "$CACHE_DIR"
        ;;
    status)
        if [ -f "$CACHE_DIR/context.txt" ]; then
            echo "CCU context cache: $CACHE_DIR/context.txt"
            echo "Updated: $(date -r "$CACHE_DIR/context.txt" 2>/dev/null || stat -f 'Updated: %Sm' "$CACHE_DIR/context.txt" 2>/dev/null || echo 'unknown')"
            if [ -f "$CACHE_DIR/ingested-files.txt" ]; then
                printf 'Loaded files: '
                wc -l < "$CACHE_DIR/ingested-files.txt" | tr -d ' '
            fi
            if [ -f "$CACHE_DIR/skipped-files.txt" ]; then
                printf 'Omitted files: '
                wc -l < "$CACHE_DIR/skipped-files.txt" | tr -d ' '
                echo "Omitted list: $CACHE_DIR/skipped-files.txt"
            fi
        else
            echo "No CCU context cache for $PROJECT_NAME. Run ccu-ingest.sh to create it."
        fi
        ;;
    clear)
        if [ -d "$CACHE_DIR" ]; then
            rm -f "$CACHE_DIR/context.txt" "$CACHE_DIR/ingested-files.txt" "$CACHE_DIR/skipped-files.txt"
            echo "Cleared CCU context cache for $PROJECT_NAME."
        else
            echo "No CCU context cache to clear for $PROJECT_NAME."
        fi
        ;;
    --help|-h|help)
        echo "Usage: $0 [status|path|clear]"
        echo "Manage the optional per-project CCU context cache."
        ;;
    *)
        echo "Unknown command: $1" >&2
        echo "Usage: $0 [status|path|clear]" >&2
        exit 2
        ;;
esac
