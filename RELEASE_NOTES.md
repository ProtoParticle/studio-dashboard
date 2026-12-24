# Version 0.20.1 — review-to-review comparisons

- **Since last review:** see cumulative added and removed text in updated documents, including files outside Git. Git working and latest-commit comparisons remain available as separate choices.
- **Private bounded snapshots:** Mark all as seen establishes text baselines (512 KiB per document, 32 MiB/512 entries overall). Older changes without baselines are clearly marked unavailable. Clear snapshots from Settings → General without modifying projects or removing review marks.
- **Search focus:** no field is selected on launch; clicking away removes the search outline without clearing your query.

All previous navigation, discovery, search, previews, Help and review features remain. No model calls, accounts, agent reporting or project writes.

Universal macOS 15+ preview compiled for Apple Silicon and Intel; runtime testing on Apple Silicon. Intel and the oldest supported macOS version are not independently runtime-tested. The optional ZIP is ad-hoc signed, not notarised; if macOS blocks it, follow the [source installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md) without changing security settings.

Previous source versions remain available through [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and [changelog](https://github.com/ProtoParticle/studio-dashboard/blob/main/CHANGELOG.md).
