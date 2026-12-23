# Version 0.19.6 — review document changes

- **Direct change review:** open an updated document from the project changes list and inspect its actual Git comparison. A clean working file falls back to its latest relevant committed change.
- **Readable diffs:** green additions, red deletions, context, added/removed line counts, previous/next change sections, aligned marker gutters and a resizable pane.
- **Two comparison modes:** working file versus HEAD (including staged and unstaged edits), or latest commit affecting this path versus its first parent. Return to the normal document reader at any time.
- **Safe and local:** reads tracked UTF-8 text and local Git objects only on demand. No agent calls, staging, Git history downloads, external diff drivers or project changes. Unsupported or unavailable comparisons are explained. A Git comparison is not a saved snapshot from the last review.

All previous improvements remain, including adaptive search and memory management, automatic discovery and updates, full-card click targets, resizable previews, media playback, favourites and manual build review.

The macOS 15+ universal build has been runtime-tested on Apple Silicon and compiled for Intel; Intel and the oldest supported macOS version have not been independently runtime-tested. The optional binary is ad-hoc signed, not notarised. If macOS blocks it, use the tested [source installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md) without changing security settings.

Previous source versions remain available via [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and the [changelog](https://github.com/ProtoParticle/studio-dashboard/blob/main/CHANGELOG.md).
