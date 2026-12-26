# Install Studio Dashboard on macOS

Studio Dashboard is a native, read-only Mac app. It does not require a ChatGPT subscription, API key, paid models, a Codex subscription, a local server or third-party dependencies. Codex itself is optional.

## Requirements

| Requirement | Details |
| --- | --- |
| Operating system | macOS 15 (Sequoia) or later is the compiled minimum. The current release was runtime-tested on Apple Silicon with macOS 27; older OS versions are not independently verified yet. |
| Hardware | Apple Silicon (arm64) or Intel (x86_64). The preview ZIP contains both native slices; Intel has been compiled and signature-checked but not runtime-tested. |
| Disk space | The app bundle is under 20 MB when extracted. Large searched document collections can use disposable temporary SQLite storage while the app runs; space depends on indexed text. Building from source needs extra compiler/SDK space and a temporary Swift module cache. |
| Build tools (source installation only) | A compatible macOS SDK and Swift compiler from Apple Command Line Tools or Xcode (Swift 6 or newer). The actual release was built with Xcode 27.3. A Git client is useful but not required if downloading source as a ZIP. |
| Permissions | Ordinary access to the user's chosen project folders. macOS may prompt when projects are in privacy-protected locations. No Full Disk Access or administrator privileges are required by the app. |

## Recommended: build and install from source

This is the reliable local-build route because the public preview binary is not notarised.

1. Install Apple Command Line Tools, if not already installed, using Terminal:

   ```sh
   xcode-select --install
   ```

   Follow Apple's normal installation prompts. If the tools are too old for your macOS or the build reports an SDK/Swift incompatibility, update the Command Line Tools or install a compatible version of Xcode. No other packages are needed.

2. Download the repository's source ZIP using **Code → Download ZIP** and extract it, or clone it:

   ```sh
   git clone https://github.com/ProtoParticle/studio-dashboard.git
   cd studio-dashboard
   ```

   If you downloaded the ZIP instead, open Terminal in the extracted folder containing `install.sh`.

3. Build, verify and install into your own Applications folder:

   ```sh
   sh install.sh
   ```

   The script compiles for this Mac's native architecture, signs the local build ad hoc, runs the isolated self-tests, copies the app to `~/Applications/Studio Dashboard.app` and verifies the copied bundle. It stops rather than overwriting an existing app. No administrator access is needed.

4. In Finder, choose **Go → Go to Folder**, enter `~/Applications`, and open **Studio Dashboard.app**. The app does not launch agents or download tools.

To build without installing, use `sh build.sh`. The output identifies the staged application inside `.build/passive.*/`. To target both processor architectures, use `UNIVERSAL=1 sh build.sh`.

## Optional prebuilt preview ZIP

If a prebuilt ZIP is offered on the GitHub Releases page, download `Studio-Dashboard-v0.20.2-macOS-universal.zip` and its `SHA256SUMS.txt` from that same release. In the download folder, run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

A matching checksum verifies that the download matches the published bytes, not that it has been independently security reviewed. Extract the ZIP and move the app to Applications or your personal `~/Applications` folder. The app is ad-hoc signed, **not** Developer ID signed or notarised. Some macOS systems may block opening downloads with this signing status. If that happens, leave security protections enabled and follow the source installation instructions instead.

## First launch and project discovery

- **Projects:** choose whichever discovery sources work with your existing folder structure. Codex local projects are discovered automatically when enabled; `~/Projects` is a default collection only if that folder exists. There is no requirement to use or create it.
- Use **Settings → Projects → Add project folder…** for an individual project directory stored anywhere else.
- Use **Settings → Projects → Add project collection…** for a folder containing multiple projects, such as `~/Development` or a dedicated folder on an external drive. Each immediate subfolder is discovered, including new folders created later. You can select multiple collections. Nested source folders are not discovered recursively.
- Use the remove button beside a folder or collection in **Settings → Projects** to stop discovering a source; this never deletes any files. If a project is also registered through another source, it remains visible. A disconnected collection is remembered and will reappear automatically when available.
- Disable **Discover Codex projects** at any time to keep just regular folder discovery. Missing folders are skipped. The directory list is checked about every eight seconds while the window is open.
- If the registry is missing or an update changes its private schema, ordinary folder and collection discovery still works. This is not a cloud-project viewer or a tracker of live agent sessions.

### Automatic data refresh

There is no manual refresh button and no agent integration. While Dashboard is open, filesystem events trigger a coalesced background refresh (about 350 ms); project membership is checked every 8 seconds; a periodic safety scan normally runs every 60 seconds (12 seconds if the default watcher cannot start). The footer shows when data last refreshed. See [how data stays up to date](README.md#how-data-stays-up-to-date) for details. These are local file refreshes, not automatic app downloads.
- Add ordinary project files, not special agent reports. Read [project layout](README.md#what-files-are-displayed) for recognised document and artifact locations. The app can work with any local project: even an empty folder appears until recognised files are available.

### Reviewing changes

Click a green new/changed badge to open the project's expanded change list. Normal project navigation shows its compact list. Choose **Mark as seen** on one change row or preview, or **Mark all as seen** for the whole project. Check that other pending files remain after an individual review. Neither action marks a build tested. Eligible document text is saved for later comparison. See [review new and updated files](README.md#review-new-and-updated-files).

### Project tabs, browsing and previews

Choose **Maximise** at the centre of any document, build or media preview header to fill the window, or **Restore** to return to its default size. Text reflows and media retains its aspect ratio. Use Done or Escape to return to the same list; reopening starts at its default size.

Project tabs stay open when you return Home. Hover over the vertical icon rail to expand, pin the rail to keep it open, drag tabs to rearrange, wheel over the rail to switch, or middle-click to close. Each open project retains its scroll position, expanded changes and media layout. Tabs, their order and active selection restore automatically across relaunch by default. Close a tab to release its state; reopening starts at the top. The floating up-arrow on long pages goes to the top. Press Command–comma for Settings to change restoration, smooth mouse-wheel scrolling, appearance, rail behavior or discovery. The fixed question-mark button opens a browsable Help tab. Recent activity and project media provide compact List and visual Gallery modes. Review offers a project filter; the global badge always shows the total.

## Upgrading

Quit Studio Dashboard. For a source upgrade, get the new source and run `sh build.sh`, then replace the old app bundle using Finder after verifying the new build. Do not replace it while it is running. Keep the previous app locally if you want a binary rollback. The early superseded preview downloads were retired; their original source versions remain as Git tags. Standard per-app macOS preferences preserve your pinned files, review markers, folder and collection selections, change acknowledgement snapshots, appearance, custom icons, open tab state and Settings choices.

The `install.sh` convenience script is intentionally a first-install tool: it refuses to replace existing bundles. This avoids silently overwriting a working app.

## Uninstalling

To remove private review-text copies first, use Settings → General → Clear saved text snapshots. Quit the app and move its app bundle to Trash. The snapshot directory is under the app’s own Application Support folder; any retained local preferences and snapshots are not project files. Your project files stay untouched. SQLite temporary search storage is disposed of when the database closes. Local preferences may remain in macOS UserDefaults; uninstalling does not delete or edit your actual projects or Codex data.

## Troubleshooting

- **No projects:** check that the actual folders still exist; add a project manually in Settings → Projects.
- **Missing documents, builds or media:** check the recognised names and directories in the README. Arbitrary source files, hidden files, symlinks, rollback folders and cloud-only workspaces are intentionally omitted.
- **No recognised Codex registry:** use ordinary folder discovery or add folders manually. The registry format is not a stable public API.
- **Cannot access a selected folder:** macOS may need permission for the ordinary folder you chose; use a folder you can access. Do not broaden access to unrelated files.
- **Binary blocked by macOS:** build locally with the source instructions. Do not disable macOS security protections.
- **Build fails:** report the macOS version, Intel/Apple Silicon, Swift version (`swiftc --version`), and relevant error text with personal paths or tokens removed. Never include registry databases, chat logs, real project documents or secrets.

### Document comparisons

Since last review works with or without Git once a previous text baseline exists. For older changes without a saved baseline, use Show document, then Mark as seen when ready to establish a new baseline. Settings → General can clear the bounded local text cache. The optional Git modes require system Git and local tracked history. No remote or account is required; the app does not initialise repositories, modify the index or retrieve missing history.
