#!/usr/bin/env bash
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=ccu-file-filter.sh
. "$SCRIPT_DIR/ccu-file-filter.sh"

PROJECT_ROOT="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
if [ -z "$PROJECT_ROOT" ] || ! PROJECT_ROOT="$(cd "$PROJECT_ROOT" 2>/dev/null && pwd -P)"; then
    echo "No git project found. Run this command from inside a git worktree." >&2
    exit 1
fi
if ! git -C "$PROJECT_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "$PROJECT_ROOT is not a git worktree." >&2
    exit 1
fi

PROJECT_NAME="$(basename "$PROJECT_ROOT")"
PROJECT_CHECKSUM="$(printf '%s' "$PROJECT_ROOT" | cksum | awk '{print $1}')"
CACHE_ROOT="${CCU_FILE_CACHE_ROOT:-${XDG_CACHE_HOME:-${HOME:?HOME must be set}/.cache}/ccu}"
case "$CACHE_ROOT" in
    /*) ;;
    *) CACHE_ROOT="$PWD/$CACHE_ROOT" ;;
esac
case "$CACHE_ROOT/" in
    "$PROJECT_ROOT/"*)
        echo "File cache must be outside the project directory: $CACHE_ROOT" >&2
        exit 1
        ;;
esac
if ! mkdir -p "$CACHE_ROOT"; then
    echo "Cannot create file cache root: $CACHE_ROOT" >&2
    exit 1
fi
CACHE_ROOT="$(cd "$CACHE_ROOT" && pwd -P)" || exit 1
CACHE_DIR="$CACHE_ROOT/${PROJECT_NAME}-${PROJECT_CHECKSUM}"
FILES_DIR="$CACHE_DIR/files"
MANIFEST_FILE="$CACHE_DIR/manifest.txt"

case "$CACHE_DIR/" in
    "$PROJECT_ROOT/"*)
        echo "File cache must be outside the project directory: $CACHE_DIR" >&2
        exit 1
        ;;
esac

validate_relative_path() {
    case "$1" in
        ""|/*|../*|*/../*|*/..|*$'\n'*)
            return 1
            ;;
    esac
    return 0
}

sync_files() {
    local temporary_manifest temporary_list rel full destination
    local file_count=0

    if ! mkdir -p "$FILES_DIR"; then
        echo "Cannot create file cache directory: $FILES_DIR" >&2
        return 1
    fi
    temporary_manifest="$(mktemp "$CACHE_DIR/.manifest.XXXXXX")" || {
        echo "Cannot create a temporary cache manifest." >&2
        return 1
    }
    temporary_list="$(mktemp "$CACHE_DIR/.files.XXXXXX")" || {
        rm -f "$temporary_manifest"
        echo "Cannot create a temporary tracked-file list." >&2
        return 1
    }
    if ! git -C "$PROJECT_ROOT" ls-files -z > "$temporary_list"; then
        rm -f "$temporary_manifest" "$temporary_list"
        echo "Could not list tracked project files." >&2
        return 1
    fi

    while IFS= read -r -d '' rel; do
        validate_relative_path "$rel" || continue
        full="$PROJECT_ROOT/$rel"
        [ -f "$full" ] || continue
        [ -L "$full" ] && continue
        ccu_is_excluded_path "$rel" && continue
        ccu_is_binary_file "$full" && continue

        destination="$FILES_DIR/$rel"
        if [ -L "$destination" ]; then
            rm -f "$destination"
        fi
        if ! mkdir -p "$(dirname "$destination")"; then
            rm -f "$temporary_manifest" "$temporary_list"
            echo "Cannot create cache directory for: $rel" >&2
            return 1
        fi
        if ! cmp -s "$full" "$destination"; then
            if ! cp "$full" "$destination"; then
                rm -f "$temporary_manifest" "$temporary_list"
                echo "Could not cache tracked file: $rel" >&2
                return 1
            fi
        fi
        printf '%s\n' "$rel" >> "$temporary_manifest"
        file_count=$((file_count + 1))
    done < "$temporary_list"
    rm -f "$temporary_list"

    if [ -f "$MANIFEST_FILE" ]; then
        while IFS= read -r rel; do
            validate_relative_path "$rel" || continue
            if ! grep -Fqx "$rel" "$temporary_manifest"; then
                rm -f "$FILES_DIR/$rel"
            fi
        done < "$MANIFEST_FILE"
    fi
    if ! mv "$temporary_manifest" "$MANIFEST_FILE"; then
        rm -f "$temporary_manifest"
        echo "Could not update cache manifest: $MANIFEST_FILE" >&2
        return 1
    fi
    echo "Cached $file_count tracked text files."
    echo "Cache directory: $CACHE_DIR"
}

show_status() {
    local file_count size
    if [ ! -d "$FILES_DIR" ]; then
        echo "No file cache for $PROJECT_NAME. Run '$0 start' to create it."
        return 0
    fi
    file_count=0
    [ ! -f "$MANIFEST_FILE" ] || file_count="$(wc -l < "$MANIFEST_FILE" | tr -d ' ')"
    size="$(du -sh "$FILES_DIR" 2>/dev/null | awk '{print $1}')"
    echo "Project: $PROJECT_NAME"
    echo "Cache: $CACHE_DIR"
    echo "Cached files: $file_count"
    echo "Cache size: ${size:-unknown}"
}

read_cached_file() {
    local requested="$1"
    local rel
    case "$requested" in
        "$PROJECT_ROOT"/*) rel="${requested#"$PROJECT_ROOT"/}" ;;
        /*)
            echo "File is outside the current project: $requested" >&2
            return 2
            ;;
        *) rel="$requested" ;;
    esac
    validate_relative_path "$rel" || {
        echo "Invalid project-relative path: $requested" >&2
        return 2
    }
    if [ ! -f "$FILES_DIR/$rel" ]; then
        echo "File is not present in the cache: $rel" >&2
        return 1
    fi
    cat "$FILES_DIR/$rel"
}

case "${1:-status}" in
    start|sync)
        sync_files
        ;;
    status|stats)
        show_status
        ;;
    path)
        printf '%s\n' "$CACHE_DIR"
        ;;
    read)
        if [ "$#" -ne 2 ]; then
            echo "Usage: $0 read <project-relative-file>" >&2
            exit 2
        fi
        read_cached_file "$2"
        ;;
    clear)
        if [ -d "$CACHE_DIR" ]; then
            if [ -f "$CACHE_DIR/watcher.pid" ] && [ -x "$SCRIPT_DIR/cache-live.sh" ]; then
                CLAUDE_PROJECT_DIR="$PROJECT_ROOT" "$SCRIPT_DIR/cache-live.sh" stop || exit 1
            fi
            rm -rf "$CACHE_DIR"
            echo "Cleared file cache for $PROJECT_NAME."
        else
            echo "No file cache to clear for $PROJECT_NAME."
        fi
        ;;
    --help|-h|help)
        echo "Usage: $0 [start|sync|status|stats|path|read FILE|clear]"
        echo "Cache eligible git-tracked text files outside the project directory."
        ;;
    *)
        echo "Unknown command: $1" >&2
        echo "Usage: $0 [start|sync|status|stats|path|read FILE|clear]" >&2
        exit 2
        ;;
esac
