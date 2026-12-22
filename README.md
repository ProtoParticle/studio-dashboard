# Studio Dashboard

A native, local-first macOS project browser by ProtoParticle. See your project documents, builds, screenshots, recent changes and review queue without asking coding agents to report progress.

![Studio Dashboard projects, favourites and review badge, using fictional example projects](docs/screenshots/01-projects.png)

*All screenshots show the actual native Dashboard interface populated exclusively with fictional example data.*

## Features

- Automatic discovery of local Codex project folders and visible directories under `~/Projects`.
- Optional individual project folders and **project collections** (discover every immediate subfolder), with an option to disable Codex discovery.
- Read-only project summaries, Git status, Markdown previews, and live file changes.
- Search with optional history, in-document Find, match count and navigation.
- Native image galleries, video/audio playback, Quick Look, favourites and tested-build review markers.
- Light, Dark and system appearance. No model calls, telemetry, accounts, background daemon, agent skills or custom project instructions.

## Screenshots

| Review queue | Recent activity |
| --- | --- |
| ![Builds awaiting manual review](docs/screenshots/02-review.png) | ![Recent files and preview thumbnails in light appearance](docs/screenshots/03-recent-activity.png) |

[Project overview with documents, builds and media](docs/screenshots/04-project.png) · [Document Find with match navigation](docs/screenshots/05-document-find.png)

## Quick start

**Requirements:** macOS 15 or later, Apple Silicon or Intel Mac (runtime-tested on Apple Silicon), and a compatible Swift compiler/macOS SDK for building from source. No subscription, model calls, API key, paid SDK or extra packages.

**Recommended installation from source:**

```sh
git clone https://github.com/ProtoParticle/studio-dashboard.git
cd studio-dashboard
sh install.sh
```

The installer builds a native app, runs self-tests, verifies the bundle and installs it to `~/Applications`, without overwriting an existing version. Apple Command Line Tools or a compatible Xcode must already be installed.

The [optional universal preview ZIP](https://github.com/ProtoParticle/studio-dashboard/releases/tag/v0.19.2) is ad-hoc signed, not notarised. If macOS blocks it, use the verified local-build route. No security settings should be changed.

Read the complete **[installation and troubleshooting guide](INSTALL.md)** for requirements, ZIP verification, first launch, upgrading and uninstalling.

## How discovery works

On the Projects tab, use **Project folders** to toggle automatic Codex discovery or select additional individual project directories or project collections. A collection is any user-selected folder containing project subfolders: choose **Add project collection…** to discover each immediate subfolder automatically. Multiple collections and mounted external drives are supported; nested source folders are not recursively imported. Existing folders under `~/Projects` are always included. Missing paths and duplicate directory identities are skipped; disconnected collections are remembered and rediscovered when available. Removing a custom folder or collection removes only that discovery preference, not the files.

Codex discovery uses a read-only query of the local desktop registry's project names and root paths. This is an internal registry schema, not a guaranteed public interface; if the schema changes, ordinary folder discovery and manually added folders remain available. Cloud-only projects with no local folder are not displayed.

Recognised documents: STATUS.md, GOALS.md, BRIEF.md, HISTORY.md, README.md, GAME.md, ART_DIRECTION.md, ARCHITECTURE.md, ROADMAP.md and DECISIONS.md. Builds are discovered in top-level project files and standard build/deliverable/release folders; preview media includes images, clips and other supported types. The dashboard deliberately does not recurse through arbitrary source files, Unity asset trees or rollback folders.

File events trigger coalesced background refresh. A lightweight membership check handles newly registered folders; no polling for model or agent status. Local timestamps are not proof that a task is currently running.

## Privacy

See [PRIVACY.md](PRIVACY.md). No project data is uploaded. Only local app preferences are persisted. Project files are not modified.

## Verification

Run the app executable with `--self-test` for isolated fixture checks of project discovery, registry fallback, preference compatibility, search, gallery navigation and review markers. The `--inspect` command prints an intentionally local summary of discoverable projects; do not share its output if your project names are private.

Licensed under the [MIT License](LICENSE). See [Changelog](CHANGELOG.md), [Contributing](CONTRIBUTING.md), and [Security](SECURITY.md). Older macOS and Intel runtime testing is still pending. Studio Dashboard is an independent project, not an official OpenAI product.
