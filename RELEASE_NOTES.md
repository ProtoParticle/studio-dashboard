# Version 0.19.2 — project collections

New: **Projects → Project folders → Add project collection…**.

Choose a folder that contains multiple projects; Dashboard automatically discovers every immediate project subfolder, including newly created ones. Add multiple collections on local or mounted external drives. Existing Codex discovery, optional default collection and individual project selections remain available together, without duplicates. There is no required folder location; choose collections anywhere accessible on the Mac or mounted external drive. Removing a collection changes only the Dashboard preference and never removes files.

- Disconnected collections are remembered and rediscovered when available.
- macOS filesystem events trigger coalesced background refresh, a lightweight eight-second membership check handles project additions/removals, and a 60-second safety scan catches missed changes (12 seconds if the default watcher fails). See [how data updates automatically](https://github.com/ProtoParticle/studio-dashboard#how-data-stays-up-to-date).
- Collection discovery never recursively imports deeply nested source folders.
- Existing favourites, review markers and search behaviour are preserved.

The universal Mac preview targets macOS 15+ (Apple Silicon runtime-tested; Intel and older macOS are compile targets not independently runtime-tested). The downloadable app is ad-hoc signed, not notarised. Use the included tested source installer if macOS blocks the download; see [INSTALL.md](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md). No security settings need to be changed.
