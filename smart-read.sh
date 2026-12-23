#!/usr/bin/env bash
set -o pipefail

usage() {
    cat >&2 <<'EOF'
Usage: smart-read.sh [--start LINE] [--end LINE] [--match TEXT] [--context LINES] FILE

Print a file with stable source line numbers, or show context around literal matches.
With no options, the whole file is printed.
EOF
}

start_line=""
end_line=""
match_text=""
context_lines=3

while [ "$#" -gt 0 ]; do
    case "$1" in
        --start)
            [ "$#" -ge 2 ] || { usage; exit 2; }
            start_line="$2"
            shift 2
            ;;
        --end)
            [ "$#" -ge 2 ] || { usage; exit 2; }
            end_line="$2"
            shift 2
            ;;
        --match)
            [ "$#" -ge 2 ] || { usage; exit 2; }
            match_text="$2"
            shift 2
            ;;
        --context)
            [ "$#" -ge 2 ] || { usage; exit 2; }
            context_lines="$2"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage
            exit 2
            ;;
        *)
            break
            ;;
    esac
done

if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
    echo "Expected one existing file." >&2
    usage
    exit 2
fi

file="$1"
for value in "$start_line" "$end_line" "$context_lines"; do
    [ -z "$value" ] && continue
    case "$value" in
        *[!0-9]*)
            echo "Line numbers and context must be non-negative integers." >&2
            exit 2
            ;;
    esac
done
if [ -n "$start_line" ] && [ "$start_line" -lt 1 ]; then
    echo "--start must be at least 1." >&2
    exit 2
fi
if [ -n "$end_line" ] && [ "$end_line" -lt 1 ]; then
    echo "--end must be at least 1." >&2
    exit 2
fi
if [ -n "$start_line" ] && [ -n "$end_line" ] && [ "$end_line" -lt "$start_line" ]; then
    echo "--end must not be before --start." >&2
    exit 2
fi

if [ -n "$match_text" ]; then
    grep -n -F -C "$context_lines" -- "$match_text" "$file"
    result=$?
    if [ "$result" -eq 1 ]; then
        echo "No literal matches found." >&2
        exit 1
    fi
    exit "$result"
fi

awk -v start="${start_line:-1}" -v end="${end_line:-0}" '
    NR >= start && (end == 0 || NR <= end) {
        printf "%d: %s\n", NR, $0
    }
' "$file"
