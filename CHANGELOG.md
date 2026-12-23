# Changelog

## 0.19.4 — full-tile clicks and resizable previews

- Open projects and files by clicking their full card or row, including empty padding; independent favourites and change controls keep their own actions.
- Resize document, media and build-detail previews using their bottom-right corner grip and the standard AppKit resize pointer.
- Text wraps on resize, build details scroll if needed, and media scales to fit without distortion.
- Added tests for preview sizing bounds and exercised actual pointer clicks and corner dragging in an isolated native fixture.
- Consolidated rapid early public previews into the current release; older source tags and changelog remain.

## 0.19.3 — actionable change badges

- Click a green new/changed badge to open the project's expanded changes panel.
- Normal project entry shows up to three recent changes, with an option to expand the list.
- New and updated labels, file type, modification time and direct file previews.
- Changes remain until explicitly marked seen; acknowledgements persist across launches without marking builds tested.
- Uses existing metadata, omits history changes and needs no extra scans or services.
- Added regression checks for badge/list parity, classification, ordering, persistence, acknowledgement and later changes.

## 0.19.2 — project collections

- Add multiple project collection folders, automatically discovering their immediate subfolders.
- Merge collections with Codex and individual project sources without duplicate projects.
- Watch selected collections for additions, changes and removals; remember unavailable collections and rediscover them when accessible.
- New isolated tests cover nested collections, duplicate paths, missing folders, reconnection and existing preferences.

## 0.19.1 — public preview candidate

- Improved light-theme clock contrast and readability.
- Added an installation script that builds and verifies a local native app without overwriting an existing installation.
- Added documentation and screenshots based exclusively on fictional projects.

## 0.19.0

- Portable automatic discovery of local Codex project folders, optional custom folders and missing-directory handling.
- Local project browsing, search, document Find, favourites, recent activity, media previews and manual build review.
- Native Apple Silicon and Intel compilation, with macOS 15 deployment target. Runtime verification on Apple Silicon.
