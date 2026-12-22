# Privacy and permissions

Studio Dashboard runs locally. It does not connect to an AI model or remote service, record telemetry or read Codex chat transcripts, session logs, authentication tokens or account data.

When Codex discovery is enabled, it queries only project names and directory paths from the local registry in read-only mode. The currently supported registry format is not a stable public API. Disable Codex discovery if you prefer to select projects manually.

The app reads recognised documents and selected build/media metadata in discovered project directories; file previews are opened on request. It excludes symlinked files, hidden paths and common source/cache/rollback directories. Filesystem event monitoring operates while the dashboard is open. Searches and thumbnail caches use memory.

Standard macOS preferences store theme, custom folder and collection paths, favourites, review markers and project visits. Removing a custom folder or collection does not delete or move it. Collections are user-selected roots whose immediate subfolders are considered projects; there is no recursive drive-wide project search. The app does not edit projects or the Codex registry. macOS may ask for ordinary permission to access a selected folder; do not grant more access than you need.
