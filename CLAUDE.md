# CCU project context

When CCU is installed, its SessionStart hook adds eligible tracked project text
files to the initial context. Each source line has a `path:line: content`
prefix. The ingest output names the cache file and reports any omitted files;
check that report before assuming a file was included.

Use the ingested context to locate code and understand the project. Its line
numbers describe the state at session start, so reread a file before another
edit if it has changed since ingestion. Continue to use normal file-reading and
search tools for omitted files, untracked work, or changes made during a session.

To add the SessionStart hook manually, see the setup instructions in
[README.md](README.md).
