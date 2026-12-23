# Version 0.19.4 — refined native navigation and previews

The current public preview brings together the initial release and subsequent improvements.

- **Full-tile clicks:** open projects, recent files, favourites, review entries and search results by clicking anywhere inside their card, including empty padding. Stars and change badges retain their independent actions.
- **Resizable previews:** drag the subtle corner grip on documents, images, video and build details. The pointer uses the native macOS frame-resize cursor. Text reflows and scrolls, and media maintains its proportions.
- **Actionable change badges:** click to see new and updated files, open them directly and mark all as seen when ready. Acknowledgements persist across launches.
- **Flexible project discovery:** register individual projects or multiple collections on local and mounted drives. Automatic, coalesced filesystem updates keep the Dashboard current.
- Native search, document Find, media previews, favourites and build review markers remain local, with no AI calls, agent reporting, telemetry or background daemon.

The early superseded preview download listings have been consolidated; earlier source versions remain available through [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and the [changelog](https://github.com/ProtoParticle/studio-dashboard/blob/main/CHANGELOG.md).

Tested on Apple Silicon, including real empty-card clicks, independent controls, resizing and layout checks using fictional projects, regression tests, and the approved installed app. The universal preview targets macOS 15+; Intel and older macOS are compile targets not independently runtime-tested. The binary is ad-hoc signed, not notarised. If macOS blocks it, use the tested [source installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md) without changing security settings.
