# Version 0.19.5 — responsive, memory-conscious project browsing

- **On-demand search and browsing:** lightweight project tiles, lazy project detail and media, first-search indexing, incremental index updates and short ranked excerpts. Full document and thumbnail view data is released when closed or scrolled away.
- **Adaptive search:** a private, temporary native SQLite index takes over at 32 MiB of eligible document text or macOS memory pressure; below 24 MiB it can switch back to RAM on a later refresh. Disk failures fall back to streaming individual documents. No persistent search database, network requests or project writes.
- **Thumbnail memory management:** clear large preview cache on close, both image caches on project exit or OS memory pressure. No disk thumbnail copies.
- **Appearance:** black clock in Light mode, amber in Dark.

In a synthetic 100-project fixture with large history documents (approximately 156 MiB text), the search-model process measured about 58–62 MiB physical footprint with the adaptive index, compared with 887 MiB for the earlier implementation. Median common searches (including ranking and excerpts) took about 26 ms after indexing; first history indexing took about 2.9 s. These are synthetic model-only measurements on Apple Silicon, not promises of total application memory or performance. Full ordered search result and excerpt parity tested in RAM, disk and simulated failure modes, including Unicode, literal queries, history, updates and removals.

Earlier improvements remain: clickable change badges, full-card click targets, native resizable previews, flexible project collections, automatic filesystem updates, local search and document Find, favourites and manual build review.

The universal preview targets macOS 15+; Apple Silicon runtime-tested, Intel compiled and signature-checked but not independently runtime-tested. Native memory-pressure handling was exercised through the simulated index transition; no system-wide stress test. The optional binary is ad-hoc signed, not notarised. If macOS blocks it, use the tested [source installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md) without changing security settings.

Earlier source versions remain available through [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and the [changelog](https://github.com/ProtoParticle/studio-dashboard/blob/main/CHANGELOG.md).
