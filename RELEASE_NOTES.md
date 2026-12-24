# Version 0.19.7 — project tabs and flexible browsing

- **Project tabs:** keep several projects open, switch back to the same scroll position and media layout, and close tabs independently. Inactive pages unload; tabs share one local store.
- **List / Gallery:** choose compact, metadata-only file lists or progressive visual thumbnails in Recent activity and project media.
- **Review project filter:** check the queue for one project or all projects. The amber badge always shows the total.
- **Maximise / Restore:** the centred control expands documents, media and build-detail previews to the window, and restores their default size. Closing resets the preview; gallery navigation and playback remain supported.

All previous improvements remain, including on-demand Git comparisons, adaptive search, automatic discovery, live file monitoring, favourites and manual build verification. No AI calls, accounts or agent reporting.

The macOS 15+ universal build was runtime-tested on Apple Silicon and compiled for Intel. Intel and the oldest supported macOS version have not been independently runtime-tested. The optional preview binary is ad-hoc signed, not notarised; if macOS blocks it, use the tested [source installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md) without changing security settings.

Previous source versions remain available via [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and the [changelog](https://github.com/ProtoParticle/studio-dashboard/blob/main/CHANGELOG.md).
