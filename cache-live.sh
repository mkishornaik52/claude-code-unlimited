#!/usr/bin/env bash
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
STARTUP_SCRIPT="$SCRIPT_DIR/cache-startup.sh"
SELF_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"

project_root() {
    local root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
    if [ -z "$root" ] || ! root="$(cd "$root" 2>/dev/null && pwd -P)"; then
        echo "No git project found. Run this command from inside a git worktree." >&2
        return 1
    fi
    printf '%s\n' "$root"
}

is_live_process() {
    local pid="$1"
    local command
    case "$pid" in
        ""|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$pid" 2>/dev/null || return 1
    command="$(ps -p "$pid" -o args= 2>/dev/null || true)"
    case "$command" in
        *"$SELF_PATH"*"_watch_loop"*) return 0 ;;
    esac
    return 1
}

root="$(project_root)" || exit 1
cache_dir="$(CLAUDE_PROJECT_DIR="$root" "$STARTUP_SCRIPT" path)" || exit 1
pid_file="$cache_dir/watcher.pid"
log_file="$cache_dir/watcher.log"

start_watcher() {
    local watcher=""
    if command -v fswatch >/dev/null 2>&1; then
        watcher="fswatch"
    elif command -v inotifywait >/dev/null 2>&1; then
        watcher="inotifywait"
    else
        echo "Live watching requires fswatch (macOS/Linux) or inotifywait (Linux)." >&2
        echo "Install fswatch with Homebrew, or inotify-tools with your Linux package manager." >&2
        return 1
    fi

    if [ -f "$pid_file" ] && is_live_process "$(cat "$pid_file")"; then
        echo "Live cache watcher is already running (PID $(cat "$pid_file"))."
        return 0
    fi
    rm -f "$pid_file"
    "$STARTUP_SCRIPT" start >/dev/null || return 1
    nohup bash "$SELF_PATH" _watch_loop "$root" "$watcher" >> "$log_file" 2>&1 </dev/null &
    local pid=$!
    printf '%s\n' "$pid" > "$pid_file"
    sleep 1
    if is_live_process "$pid"; then
        echo "Live cache watcher started (PID $pid; $watcher)."
        echo "Cache: $cache_dir"
    else
        rm -f "$pid_file"
        echo "Live cache watcher did not start. See $log_file for details." >&2
        return 1
    fi
}

stop_watcher() {
    local pid
    if [ ! -f "$pid_file" ]; then
        echo "No live cache watcher is recorded for this project."
        return 0
    fi
    pid="$(cat "$pid_file")"
    if is_live_process "$pid"; then
        if ! kill "$pid" 2>/dev/null; then
            echo "Could not stop live cache watcher (PID $pid)." >&2
            return 1
        fi
        local attempts=0
        while is_live_process "$pid" && [ "$attempts" -lt 30 ]; do
            sleep 0.1
            attempts=$((attempts + 1))
        done
        if is_live_process "$pid"; then
            echo "Live cache watcher did not stop (PID $pid)." >&2
            return 1
        fi
        echo "Stopped live cache watcher (PID $pid)."
    else
        echo "Removed stale live cache watcher record."
    fi
    rm -f "$pid_file"
}

watch_loop() {
    local watch_root="$1"
    local watcher="$2"
    local watcher_pid=""
    local event
    local exclude='(^|/)(\.git|node_modules|vendor|dist|build|target)(/|$)'

    cleanup_watcher() {
        if [ -n "$watcher_pid" ]; then
            kill "$watcher_pid" 2>/dev/null || true
            wait "$watcher_pid" 2>/dev/null || true
        fi
    }
    trap cleanup_watcher EXIT
    trap 'exit 0' HUP INT TERM

    case "$watcher" in
        fswatch)
            exec 3< <(fswatch -o -r -e "$exclude" "$watch_root" 2>> "$log_file")
            watcher_pid=$!
            ;;
        inotifywait)
            exec 3< <(inotifywait -m -r -q \
                -e close_write,create,delete,move \
                --exclude "$exclude" --format '%w%f' "$watch_root" 2>> "$log_file")
            watcher_pid=$!
            ;;
        *)
            echo "Unknown watcher: $watcher" >&2
            return 2
            ;;
    esac

    while :; do
        if IFS= read -r -t 1 -u 3 event; then
            if ! CLAUDE_PROJECT_DIR="$watch_root" "$STARTUP_SCRIPT" sync >> "$log_file" 2>&1; then
                echo "Cache sync failed after a filesystem event." >> "$log_file"
            fi
        elif ! kill -0 "$watcher_pid" 2>/dev/null; then
            wait "$watcher_pid"
            echo "File watcher exited." >&2
            return 1
        fi
    done
}

case "${1:-}" in
    start)
        start_watcher
        ;;
    stop)
        stop_watcher
        ;;
    status)
        if [ -f "$pid_file" ] && is_live_process "$(cat "$pid_file")"; then
            echo "Live cache watcher is running (PID $(cat "$pid_file"))."
            echo "Cache: $cache_dir"
        else
            echo "Live cache watcher is not running."
            [ ! -f "$pid_file" ] || rm -f "$pid_file"
        fi
        ;;
    _watch_loop)
        [ "$#" -eq 3 ] || { echo "Invalid watcher arguments." >&2; exit 2; }
        watch_loop "$2" "$3"
        ;;
    --help|-h|help)
        echo "Usage: $0 [start|status|stop]"
        echo "Start or manage a live watcher for eligible tracked text files."
        ;;
    *)
        echo "Usage: $0 [start|status|stop]" >&2
        exit 2
        ;;
esac
