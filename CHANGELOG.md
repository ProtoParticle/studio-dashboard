# Changelog

## 0.20.2 — individual file review

- Choose **Mark as seen** from a change row or a document, media or build preview to acknowledge one file. Other changes stay pending.
- Only the displayed revision is acknowledged. A later edit appears again, and other documents keep their own comparison baselines and review dates.
- **Mark all as seen** remains available. Build testing is still a separate action, and existing review preferences remain compatible.

## 0.20.1 — review-to-review comparisons and search focus

- Compare updated documents against their last reviewed text, including untracked files and cumulative edits across commits. Separate explicit Git comparison modes.
- Bounded private local review snapshots, honest unavailable states and Settings control to clear saved text; no project writes or AI.
- Search starts unfocused and clicking away dismisses its focus outline without clearing the query.
- Added regression checks for review baseline migration, cumulative changes, cache limits and clearance.

## 0.20.0 — vertical workspace, session restoration and Settings

- Native vertical icon rail with hover expansion/pin, drag reordering, adjacent wheel navigation, middle-click closure and keyboard shortcuts; the Home tab remains fixed.
- Local project icons, optional custom images, deterministic fallback badges, cache freshness and opaque initial rail appearance.
- Restore open tabs, their order, active selection, scroll positions, expanded changes and per-project media mode on launch; inactive pages stay unmounted, and new tabs start at the top.
- Single native Settings window (General, Appearance, Projects) for startup restoration, optional smooth physical wheel scrolling, theme, rail pin and project discovery.
- Closeable Help tab with numbered, scroll-aware chapter navigation; floating Go to top button on long pages. Trackpad scrolling and Reduce Motion remain native.
- Consolidated project-folder management in Settings; all prior discovery, search, read-only previews, review and Git comparison features remain.
- Universal build and isolated regression tests; fictional examples and documentation updated.

## 0.19.7 — project tabs and flexible browsing

- Open multiple project tabs with individual scroll positions, expanded changes and media layout; inactive pages unload and share one scanner/store.
- Switch between compact metadata-only lists and visual galleries in Recent activity and project media.
- Filter Review by project without changing the total badge.
- Centre Maximise / Restore in document, build and media previews; closing resets their size.
- Native Apple Silicon interface and isolated regression tests verified; universal source and preview build compiled.

## 0.19.6 — on-demand document changes

- Open updated tracked documents directly in a Git comparison; clean working files fall back to the latest relevant committed change.
- Toggle between document reading and changes, compare working content against HEAD or the latest commit against its first parent.
- Added line totals, previous/next change sections, clear unavailable states, separate marker gutter and full-width coloured bands with rounded outer corners.
- Read bounded local Git objects without modifying the index, invoking project diff drivers, or fetching history.
- Added isolated Git fixtures covering working, committed, clean, renamed, untracked, missing, unsupported and driver/lock safety cases.

## 0.19.5 — on-demand loading and adaptive search

- Defer indexing until first search; reuse unchanged normalized records and build excerpts only for the displayed results.
- Use private temporary native SQLite for large text collections or macOS memory pressure; 32/24 MiB hysteresis and per-document streaming fallback.
- Lazily load project details and media; release view data and clear decoded caches on navigation or memory pressure.
- Black clock in Light appearance; warm amber unchanged in Dark appearance.
- Verify literal substring and Unicode matching, ranking, history, incremental edits/removal, threshold transitions and simulated disk failure across search modes.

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
