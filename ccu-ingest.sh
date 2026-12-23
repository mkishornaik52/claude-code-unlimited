#!/usr/bin/env bash
set -o pipefail

MAX_TOKENS="${CCU_MAX_TOKENS:-800000}"
MAX_FILE_TOKENS="${CCU_MAX_FILE_TOKENS:-200000}"
RECENT_DAYS="${CCU_RECENT_DAYS:-30}"
CACHE_ROOT="${CCU_CACHE_ROOT:-${HOME:?HOME must be set}/.claude/cache/ccu}"

usage() {
    echo "Usage: $0 [--help]" >&2
    echo "Ingest eligible git-tracked project files into the Claude Code session context." >&2
}

if [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

case "$MAX_TOKENS:$MAX_FILE_TOKENS:$RECENT_DAYS" in
    *[!0-9:]* | :* | *: | *::*)
        echo "[CCU] Token limits and recent days must be non-negative integers." >&2
        exit 2
        ;;
esac
if [ "$MAX_TOKENS" -lt 1 ] || [ "$MAX_FILE_TOKENS" -lt 1 ]; then
    echo "[CCU] Token limits must be greater than zero." >&2
    exit 2
fi

PROJECT_ROOT="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
if [ -z "$PROJECT_ROOT" ] || ! PROJECT_ROOT="$(cd "$PROJECT_ROOT" 2>/dev/null && pwd -P)"; then
    echo "[CCU] No git project found; ingestion skipped." >&2
    echo "CCU: no git project found; project ingestion was skipped."
    exit 0
fi
if ! git -C "$PROJECT_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "[CCU] $PROJECT_ROOT is not a git worktree; ingestion skipped." >&2
    echo "CCU: $PROJECT_ROOT is not a git worktree; project ingestion was skipped."
    exit 0
fi

PROJECT_NAME="$(basename "$PROJECT_ROOT")"
PROJECT_CHECKSUM="$(printf '%s' "$PROJECT_ROOT" | cksum | awk '{print $1}')"
CACHE_DIR="${CCU_CACHE_DIR:-$CACHE_ROOT/${PROJECT_NAME}-${PROJECT_CHECKSUM}}"
CONTEXT_FILE="$CACHE_DIR/context.txt"
SKIPPED_FILE="$CACHE_DIR/skipped-files.txt"
MANIFEST_FILE="$CACHE_DIR/ingested-files.txt"

if ! mkdir -p "$CACHE_DIR"; then
    echo "[CCU] Cannot create cache directory: $CACHE_DIR" >&2
    exit 1
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ccu-ingest.XXXXXX")" || {
    echo "[CCU] Cannot create temporary directory." >&2
    exit 1
}
context_tmp=""
cleanup() {
    [ -z "$context_tmp" ] || rm -f "$context_tmp"
    rm -rf "$tmp_dir"
}
trap cleanup EXIT HUP INT TERM

files="$tmp_dir/files"
important="$tmp_dir/important"
recent="$tmp_dir/recent"
ordered="$tmp_dir/ordered"
: > "$files"
: > "$important"

is_excluded_path() {
    case "/$1/" in
        */.git/*|*/node_modules/*|*/vendor/*|*/dist/*|*/build/*|*/target/*|\
        */__pycache__/*|*/.next/*|*/.nuxt/*|*/.svelte-kit/*|*/.cache/*|\
        */.turbo/*|*/coverage/*|*/.tox/*|*/.mypy_cache/*|*/.pytest_cache/*|\
        */.venv/*|*/venv/*|*/.eggs/*|*/Pods/*|*/.gradle/*|*/.idea/*|\
        */.terraform/*|*/bower_components/*)
            return 0
            ;;
    esac

    case "${1##*.}" in
        png|PNG|jpg|JPG|jpeg|JPEG|gif|GIF|webp|WEBP|ico|ICO|icns|ICNS|\
        woff|WOFF|woff2|WOFF2|ttf|TTF|otf|OTF|eot|EOT|\
        mp3|MP3|mp4|MP4|wav|WAV|avi|AVI|mov|MOV|mkv|MKV|flac|FLAC|ogg|OGG|\
        zip|ZIP|tar|TAR|gz|GZ|bz2|BZ2|7z|7Z|rar|RAR|xz|XZ|\
        pdf|PDF|doc|DOC|docx|DOCX|xls|XLS|xlsx|XLSX|ppt|PPT|pptx|PPTX|\
        exe|EXE|dll|DLL|so|SO|dylib|DYLIB|o|O|a|A|pyc|PYC|pyo|PYO|\
        class|CLASS|wasm|WASM|map|MAP|db|DB|sqlite|SQLITE|sqlite3|SQLITE3|\
        psd|PSD|ai|AI|sketch|SKETCH)
            return 0
            ;;
    esac
    return 1
}

is_binary_file() {
    local path="$1"
    local mime
    if command -v file >/dev/null 2>&1; then
        if [ "$(uname -s)" = "Darwin" ]; then
            mime="$(file -bI "$path" 2>/dev/null || true)"
            case "$mime" in
                *"charset=binary"*) return 0 ;;
            esac
        else
            mime="$(file -b --mime-encoding "$path" 2>/dev/null || true)"
            case "$mime" in
                binary) return 0 ;;
            esac
        fi
        return 1
    fi

    [ -s "$path" ] && ! LC_ALL=C grep -Iq . "$path"
}

while IFS= read -r -d '' rel; do
    # Newline-delimited manifests cannot represent these names safely.
    case "$rel" in
        *$'\n'*) continue ;;
    esac
    full="$PROJECT_ROOT/$rel"
    [ -f "$full" ] || continue
    is_excluded_path "$rel" && continue
    is_binary_file "$full" && continue
    printf '%s\n' "$rel" >> "$files"

    case "$rel" in
        CLAUDE.md|AGENTS.md|README|README.*|Makefile|justfile|\
        package.json|pyproject.toml|Cargo.toml|go.mod|Gemfile|composer.json|\
        src/main.*|src/index.*|app/main.*|app/index.*|cmd/*)
            printf '%s\n' "$rel" >> "$important"
            ;;
    esac
done < <(git -C "$PROJECT_ROOT" ls-files -z)

if [ ! -s "$files" ]; then
    printf 'CCU PROJECT CONTEXT\nNo eligible tracked text files found in %s.\n' "$PROJECT_NAME" > "$CONTEXT_FILE"
    : > "$SKIPPED_FILE"
    : > "$MANIFEST_FILE"
    echo "[CCU] No eligible tracked text files found in $PROJECT_NAME." >&2
    cat "$CONTEXT_FILE"
    exit 0
fi

git -C "$PROJECT_ROOT" log --since="$RECENT_DAYS days ago" \
    --format= --name-only 2>/dev/null | awk 'NF && !seen[$0]++' > "$recent"

# Keep important project instructions and entry points first, then recent files,
# then the remaining tracked files in git's stable order.
awk 'FILENAME == ARGV[1] { important[$0] = 1; next }
     $0 in important && !seen[$0]++ { print }' "$important" "$files" > "$ordered"
awk 'FILENAME == ARGV[1] { tracked[$0] = 1; next }
     FILENAME == ARGV[2] { important[$0] = 1; next }
     $0 in tracked && !($0 in important) && !seen[$0]++ { print }' \
    "$files" "$ordered" "$recent" > "$tmp_dir/recent-tracked"
cat "$ordered" "$tmp_dir/recent-tracked" > "$tmp_dir/priority-prefix"
awk 'FILENAME == ARGV[1] { seen[$0] = 1; next }
     !($0 in seen) && !added[$0]++ { print }' \
    "$tmp_dir/priority-prefix" "$files" > "$tmp_dir/remainder"
cat "$tmp_dir/priority-prefix" "$tmp_dir/remainder" > "$ordered"

# Reserve enough room for headers and a complete list of omitted paths.
reserved_tokens="$(awk '{ total += length($0) + 8 } END { print int((total + 3) / 4) + 128 }' "$files")"
content_budget=$((MAX_TOKENS - reserved_tokens))
[ "$content_budget" -lt 0 ] && content_budget=0

: > "$SKIPPED_FILE"
: > "$MANIFEST_FILE"
body="$tmp_dir/body"
: > "$body"
loaded_tokens=0
loaded_files=0
budget_reached=0
file_count="$(wc -l < "$files" | tr -d ' ')"

while IFS= read -r rel; do
    if [ "$budget_reached" -eq 1 ]; then
        printf '%s\n' "$rel" >> "$SKIPPED_FILE"
        continue
    fi

    full="$PROJECT_ROOT/$rel"
    size="$(wc -c < "$full" | tr -d ' ')"
    line_count="$(awk 'END { print NR + 0 }' "$full")"
    # Include the per-line path and line-number prefix in the conservative estimate.
    file_tokens=$(((size + line_count * ${#rel} + line_count * 14 + 3) / 4))

    if [ "$file_tokens" -gt "$MAX_FILE_TOKENS" ]; then
        printf '%s\n' "$rel" >> "$SKIPPED_FILE"
        continue
    fi
    if [ $((loaded_tokens + file_tokens)) -gt "$content_budget" ]; then
        budget_reached=1
        printf '%s\n' "$rel" >> "$SKIPPED_FILE"
        continue
    fi

    printf '%s\n' "--- $rel ($line_count lines, estimated $file_tokens tokens) ---" >> "$body"
    awk -v path="$rel" '{ printf "%s:%d: %s\n", path, NR, $0 }' "$full" >> "$body"
    printf '\n' >> "$body"
    printf '%s\n' "$rel" >> "$MANIFEST_FILE"
    loaded_tokens=$((loaded_tokens + file_tokens))
    loaded_files=$((loaded_files + 1))
done < "$ordered"

skipped_count="$(wc -l < "$SKIPPED_FILE" | tr -d ' ')"
context_tmp="$(mktemp "$CACHE_DIR/.context.XXXXXX")" || {
    echo "[CCU] Cannot create a temporary context file in $CACHE_DIR" >&2
    exit 1
}
{
    printf 'CCU PROJECT CONTEXT\n'
    printf 'Project: %s\nRoot: %s\n' "$PROJECT_NAME" "$PROJECT_ROOT"
    printf 'Files loaded: %s/%s; estimated source tokens: %s; budget: %s\n' \
        "$loaded_files" "$file_count" "$loaded_tokens" "$MAX_TOKENS"
    printf 'Priority: project instructions/entry points, recent changes (%s days), then other tracked files.\n\n' "$RECENT_DAYS"
    cat "$body"
    printf '\nINGEST SUMMARY\n'
    printf 'Loaded %s files. Omitted %s files.\n' "$loaded_files" "$skipped_count"
    if [ "$skipped_count" -gt 0 ]; then
        printf 'Omitted file list: %s\n' "$SKIPPED_FILE"
        printf 'Use the normal file-reading tools for omitted files.\n'
    fi
    printf 'Use the path:line prefixes above as the source line references.\n'
} > "$context_tmp"
if ! mv "$context_tmp" "$CONTEXT_FILE"; then
    echo "[CCU] Cannot replace context file: $CONTEXT_FILE" >&2
    exit 1
fi
context_tmp=""

if [ "$skipped_count" -gt 0 ]; then
    echo "[CCU] $skipped_count files omitted; full list: $SKIPPED_FILE" >&2
fi
echo "[CCU] $PROJECT_NAME: loaded $loaded_files/$file_count files (~$loaded_tokens source tokens)." >&2
echo "[CCU] Context cache: $CONTEXT_FILE" >&2

# SessionStart hooks add plain-text stdout to Claude's context.
cat "$CONTEXT_FILE"
