# Studio Dashboard

A native, local-first macOS project browser by ProtoParticle. See your project documents, builds, screenshots, recent changes and review queue without asking coding agents to report progress.

![Studio Dashboard projects, favourites and review badge, using fictional example projects](docs/screenshots/01-projects.png)

*All screenshots show the actual native Dashboard interface populated exclusively with fictional example data.*

## Features

- Automatic discovery of local Codex project folders, manually added folders, and **project collections** anywhere on your Mac or mounted external drives.
- A live, automatically refreshed view of local files, with no agent reporting, model calls or manual refresh needed.
- Read-only project summaries, Git status, Markdown previews, and clickable new/updated file badges with an expandable project changes list.
- On-demand review-to-review and Git document comparisons with added and removed lines, counts, context, and previous/next change navigation.
- Adaptive, on-demand search with optional history, in-document Find, match counts and navigation. Small collections stay in memory; large collections switch to a temporary local disk index.
- Full-tile click targets, centred Maximise / Restore for document/build/media previews, image galleries, video/audio playback, Quick Look, favourites and tested-build review markers.
- Vertical project tabs with local favicons, hover-expand or pin, drag reorder, wheel switching and middle-click closure. Restore open tabs, their order, active tab and scroll positions when relaunching; inactive content loads on demand.
- Native Settings (Command–comma), comprehensive Help tab, and a floating Go to top button on long pages. Smooth physical mouse-wheel scrolling is optional; trackpad gestures remain native.
- Compact List or visual Gallery in Recent activity and project media; project filtering in Review.
- Light, Dark and system appearance. No model calls, telemetry, accounts, background daemon, agent skills or custom project instructions.

Search begins unfocused on launch. Clicking away dismisses its focus outline without clearing the query.

## Screenshots

| Review queue | Recent activity |
| --- | --- |
| ![Builds awaiting manual review](docs/screenshots/02-review.png) | ![Recent activity gallery and filters in light appearance](docs/screenshots/03-recent-activity.png) |

[Project overview with documents, builds and media](docs/screenshots/04-project.png) · [Document Find with match navigation](docs/screenshots/05-document-find.png)

![Expanded project changes panel showing new and updated files, with Mark as seen and Mark all as seen](docs/screenshots/06-changes.png)

![Review comparison of a fictional document with colour-coded additions, removals and change navigation](docs/screenshots/07-git-diff.png)

![Three open vertical project tabs with distinct icons and compact media list](docs/screenshots/08-project-tabs.png)

| Help and navigation | Native Settings |
| --- | --- |
| ![Help tab with numbered side chapters](docs/screenshots/09-help.png) | ![Native General Settings startup and scrolling controls](docs/screenshots/10-settings.png) |

## Quick start

**Requirements:** macOS 15 or later, Apple Silicon or Intel Mac (runtime-tested on Apple Silicon), and a compatible Swift compiler/macOS SDK for building from source. No subscription, model calls, API key, paid SDK or extra packages.

**Recommended installation from source:**

```sh
git clone https://github.com/ProtoParticle/studio-dashboard.git
cd studio-dashboard
sh install.sh
```

The installer builds a native app, runs self-tests, verifies the bundle and installs it to `~/Applications`, without overwriting an existing version. Apple Command Line Tools or a compatible Xcode must already be installed.

The [optional universal preview ZIP](https://github.com/ProtoParticle/studio-dashboard/releases/tag/v0.20.2) is ad-hoc signed, not notarised. If macOS blocks it, use the verified local-build route. No security settings should be changed.

Read the complete **[installation and troubleshooting guide](INSTALL.md)** for requirements, ZIP verification, first launch, upgrading and uninstalling.

## Where your projects can live

**There is no required project directory.** Open **Studio Dashboard → Settings → Projects** and choose the discovery sources that suit your setup:

| Source | What appears |
| --- | --- |
| Discover Codex projects | Local folders registered in the Codex desktop app. Toggle this on or off. |
| Add project folder… | One individual project directory, anywhere accessible on the Mac. |
| Add project collection… | Every immediate subfolder of a selected directory, including folders created later. Add multiple collections, including folders on mounted external drives. |
| Default collection | If `~/Projects` already exists, its immediate subfolders are included automatically. You do not have to create or use it. |

Paths are merged by canonical directory identity, so a project found through several sources appears once. A collection is not a recursive scan of an entire drive: nested source subfolders are not automatically treated as projects. Missing or disconnected folders are skipped and saved selections are rediscovered when available. Removing an explicitly added folder or collection changes only that discovery preference; it never removes files. Projects available through other sources remain visible.

Codex discovery reads only project names and root paths from the local desktop registry. Its internal schema is not a guaranteed public interface; if it changes or is unavailable, ordinary and manually added collections still work. Cloud-only projects without a local folder are not displayed.

### What files are displayed?

- **Documents:** STATUS.md, GOALS.md, BRIEF.md, HISTORY.md, README.md, GAME.md, ART_DIRECTION.md, ARCHITECTURE.md, ROADMAP.md and DECISIONS.md.
- **Builds and deliverables:** recognised app bundles and packages at the project root or in standard Builds, Deliverables, Dist and Releases folders.
- **Media:** recognised images, clips, PDFs and other supported preview types at the project root or in standard Previews, Screenshots, Clips, Captures and Deliverables folders.

The dashboard deliberately avoids recursively indexing arbitrary source files, engine asset/cache trees, hidden folders, symlinks and rollback directories. There is no special agent report format to maintain.

## How data stays up to date

Studio Dashboard reads your existing files, **not agent reports**. It updates automatically while its window is open:

1. **On launch** — discovers project directories, reads recognised file metadata and summaries, checks local Git status, and displays lightweight project tiles. Unchanged status summaries are reused. No document search index is built until you search.
2. **Live file updates** — uses macOS filesystem events (FSEvents) to watch the default collection, your selected collections and individual project folders. Relevant changes are coalesced for about 350 ms before refreshing in the background, avoiding a burst of repeated scans.
3. **New or disconnected projects** — a lightweight membership check runs approximately every 8 seconds. It checks the registered and selected directories, and only triggers a project refresh when membership changes.
4. **Safety refresh** — a full background scan normally runs every 60 seconds, or every 12 seconds if the default filesystem watcher cannot start. This catches events the watcher may have missed. Git information is refreshed periodically as part of these checks.
5. **Search and previews** — the search index is built on demand off the interface thread, then updates only changed files. Project details, full documents and larger media previews and thumbnails load on demand, without blocking project navigation.

The latest refresh time is displayed at the bottom of the window. No agent needs to send messages or generate files specifically for Dashboard; no AI calls or token allowance are involved. The app is not a live agent-session tracker. Recent Activity shows saved file changes, and a build's tested marker is explicitly set by you.

### Memory use and search

- Project tiles and Recent Activity retain lightweight file metadata and short status summaries, not full documents or decoded galleries. Thumbnails are loaded for visible gallery tiles; metadata-only lists do not decode them. View data is released when items disappear. The shared image caches use 48 MiB (grid) and 64 MiB (gallery) target budgets; these are cache targets, not hard limits on total app memory. Gallery cache entries are cleared when the gallery closes, both image caches when leaving a project or receiving macOS memory pressure. Thumbnails are decoded from their original files, never written to a disk thumbnail cache.
- The first search builds an index; unchanged records are reused and disabled history is excluded. Searches rank matching files before generating excerpts for the displayed results, which retain only metadata and short excerpts.
- At 32 MiB of eligible searchable source text (not total app RAM), or when macOS signals memory pressure, the search index switches to a private temporary SQLite database with an approximately 8 MiB page-cache target. It can return to RAM on a later index refresh below 24 MiB when pressure is normal. The gap prevents repeated switching; files are updated incrementally. If disk indexing fails, search streams recognised documents one at a time.
- SQLite manages the temporary database and removes it when closed; there is no persistent search-index database, dependency install, remote processing or project modification. Very large first searches can take longer while indexing. Actual memory and timings vary with content and hardware.

### Review new and updated files

The green changes badge counts recognised documents (except HISTORY.md), builds and media that are new or have changed since your last acknowledgement. Click the badge to open the project with its change list expanded, or open the project normally to see up to three recent changes and expand the rest. Open files directly in their existing previews. Choose **Mark as seen** in a change row or a document, media or build preview to acknowledge just the displayed revision. Other files stay pending, even across launches. Later edits appear again. **Mark all as seen** still acknowledges the whole project. Neither action marks a build as tested. Existing projects are initially baselined on first use; new projects are labelled separately.

The list uses local timestamps, file sizes and build metadata for the badge. Marking changes as seen saves bounded local text baselines for eligible current documents and is separate from marking a build tested.

### Inspect document changes

Open an updated document from the changes list to see **Since last review**, a literal comparison with the last saved text baseline. It includes cumulative edits, even outside Git or across multiple commits. Choose **Git: Working vs HEAD** or **Git: Latest commit** for independent local Git comparisons. Use **Show document** to return to the reader. Added lines are green, removed lines red; counts and previous/next change navigation help with long comparisons.

**Mark as seen** updates only the selected document’s eligible text baseline and review date. **Mark all as seen** saves one UTF-8 baseline per eligible recognised current document (up to 512 KiB each), capped at 32 MiB and 512 entries overall; the oldest snapshots are evicted first. Existing reviewed documents are baselined on upgrade only if their metadata still match. Older changes without a saved baseline cannot be reconstructed: the viewer explains this and the next acknowledgement establishes a baseline. HISTORY, builds, media, invalid and oversized text are excluded. Settings → General lets you clear saved text snapshots without changing review marks or project files.

Git modes require the optional system Git executable and relevant local history. A comparison that is unavailable is distinct from unchanged text. New documents open normally. No staging, commits, external diff drivers, hooks, network access or AI calls.

### Project tabs, browsing and previews

Click anywhere inside a project card or file row to open it, including empty padding. Stars, change badges and explicit controls keep their own actions. File previews do not take you away from your current list. Use the centred **Maximise** button to fill the Dashboard window and **Restore** to return to the default size. Text reflows and scrolls, images and video preserve their aspect ratios, and closing a preview resets its size.

Opening a project creates or selects its tab in the vertical icon rail. Home stays fixed; hover to expand the rail or pin it open. Drag tabs to reorder, scroll over the rail to switch adjacent tabs, and middle-click or use the close button to close. Control–Tab / Control–Shift–Tab cycle tabs; Command–1 returns Home; Command–W closes a selected tab. Projects can use a local favicon or application icon, an initials badge (or category icon), or an optional custom image chosen by right-clicking a card or project icon.

By default, open tabs, dragged order, active tab, scroll positions, expanded changes and per-project media mode are restored on relaunch, skipping missing projects. Fresh or previously closed tabs start at the top. Inactive pages are unmounted, so tabs do not duplicate the scanner or retain galleries. Long pages show a floating **Go to top** arrow after substantial scrolling.

Switch **List / Gallery** in Recent activity and in project media. List is compact and metadata-only; Gallery loads visible thumbnails progressively. The Review project filter shows counts by project without changing the global amber badge.

### Settings and Help

Open **Studio Dashboard → Settings** or press **Command–comma**. General controls session restoration, smooth physical mouse-wheel scrolling (native trackpad gestures are unchanged), and clearing saved text snapshots. Appearance chooses Auto (System), Light or Dark and the Auto-expand/Pinned rail mode; the window controls stay synchronized. Projects manages discovery without modifying project files. Turning off session restoration starts at Home rather than restoring tabs, without removing favourites or tested marks.

Click the fixed **?** at the bottom of the tab rail to open the closeable Help tab. The numbered left chapter list shows your current section and jumps there quickly; Overview and Go to top return to the top. Reduce Motion is respected.

The app itself has no automatic software updater; the current tested preview is available through the [GitHub releases page](https://github.com/ProtoParticle/studio-dashboard/releases). Superseded early public preview downloads were retired; their source versions remain available via the [Git tags](https://github.com/ProtoParticle/studio-dashboard/tags) and [changelog](CHANGELOG.md). See [upgrading](INSTALL.md#upgrading).

## Privacy

See [PRIVACY.md](PRIVACY.md). No project data is uploaded. Local app preferences and bounded document-review snapshots are persisted privately; large search indexes use disposable temporary local storage. Project files are not modified.

## Verification

Run the app executable with `--self-test` for isolated fixture checks of project discovery, registry fallback, preference compatibility, search, gallery navigation, review markers, individual acknowledgements, new/updated change lists, preview sizing, persisted tab state and scroll-position storage, settings compatibility, cumulative reviewed-text comparisons and snapshot bounds, category icon fallback, identical ordered RAM/disk/streaming search results, index threshold transitions and simulated pressure. The `--inspect` command prints an intentionally local summary of discoverable projects; do not share its output if your project names are private.

Licensed under the [MIT License](LICENSE). See [Changelog](CHANGELOG.md), [Contributing](CONTRIBUTING.md), and [Security](SECURITY.md). Older macOS and Intel runtime testing is still pending. Studio Dashboard is an independent project, not an official OpenAI product.
