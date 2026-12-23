# Claude Code Unlimited

Load a project's git-tracked text files into Claude Code at session start, with
stable `path:line: content` references. CCU prioritizes project instructions and
entry points, followed by recently changed files. Binary files and common
generated/vendor directories are skipped.

## Requirements

- macOS or Linux
- Bash, Git, and `file` (available by default on both platforms)
- Python 3 for the installer to safely update Claude Code settings
- `curl` only for the one-line remote installer

## Install

From a clone:

```bash
git clone https://github.com/krushr1/claude-code-unlimited.git
cd claude-code-unlimited
./install.sh
```

Or install from the repository:

```bash
curl -fsSL https://raw.githubusercontent.com/krushr1/claude-code-unlimited/main/install.sh | bash
```

The installer puts the scripts in `~/.claude/ccu`, safely adds a `SessionStart`
hook to `~/.claude/settings.json`, and makes a timestamped backup if it changes
an existing settings file. The hook applies to all of your projects. It invokes
the ingest script, and Claude Code adds its plain-text output to the session
context. See the [Claude Code hooks documentation](https://code.claude.com/docs/en/hooks)
for details.

If you prefer to add the hook yourself, merge this entry into your settings
file's existing `hooks` object (do not replace other hooks):

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash \"$HOME/.claude/ccu/ccu-ingest.sh\""
          }
        ]
      }
    ]
  }
}
```

Start or resume Claude Code from a git project to run the hook. To ingest
manually, run `~/.claude/ccu/ccu-ingest.sh` from inside the project.

## What gets loaded

The ingest script:

1. Gets files from `git ls-files`, so untracked and ignored files are not read.
2. Skips common dependency/build directories and binary/media/archive formats.
3. Places root instructions, readmes, manifests, and common entry points first;
   recently changed tracked files follow, then the remaining tracked files.
4. Prefixes each source line with its relative path and original line number.
5. Stops before the estimated token budget is exceeded and records omitted
   paths in a per-project report.

The context output is also saved at
`~/.claude/cache/ccu/<project>-<id>/context.txt`. Omitted file paths are listed
in the sibling `skipped-files.txt`; successfully loaded paths are in
`ingested-files.txt`. Token counts are estimates based on bytes and line-prefix
overhead, not model tokenizer measurements.

The line references describe the files as they were when ingestion ran. If
Claude edits a file, or if it changes during the session, read its current
contents before making a subsequent edit to that file.

## Configuration

Set these environment variables before starting Claude Code or running the
script:

| Variable | Default | Description |
| --- | ---: | --- |
| `CCU_MAX_TOKENS` | `800000` | Approximate budget for source content; metadata and omitted-path reporting are reserved separately. |
| `CCU_MAX_FILE_TOKENS` | `200000` | Skip an individual file above this estimate. |
| `CCU_RECENT_DAYS` | `30` | How far back to prioritize changed files. |
| `CCU_CACHE_ROOT` | `~/.claude/cache/ccu` | Root directory for per-project cache files. |
| `CCU_CACHE_DIR` | unset | Override the cache directory for this invocation. |

Example:

```bash
CCU_MAX_TOKENS=150000 CCU_MAX_FILE_TOKENS=50000 \
  ~/.claude/ccu/ccu-ingest.sh
```

## Helper scripts

### Smart read

Print a file or a selected range with line numbers, or find literal text with
surrounding context:

```bash
~/.claude/ccu/smart-read.sh src/server.ts
~/.claude/ccu/smart-read.sh --start 40 --end 90 src/server.ts
~/.claude/ccu/smart-read.sh --match 'createServer' --context 8 src/server.ts
```

### Optional context cache management

The cache keeps the most recent ingest output and the loaded/omitted file lists
for each project. Manage the current project's cache with:

```bash
~/.claude/ccu/cache-startup.sh status
~/.claude/ccu/cache-startup.sh path
~/.claude/ccu/cache-startup.sh clear
```

## Development checks

Run the focused cross-platform shell tests with:

```bash
./tests/run.sh
```
