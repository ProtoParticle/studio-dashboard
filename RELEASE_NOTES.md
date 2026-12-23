# Version 0.19.3 — actionable change badges

See what actually changed in your projects rather than just a count.

- Click the green **new or changed** badge to open the project's expanded changes list.
- Enter a project normally for a compact list of its three most recent pending changes; expand it to see the rest.
- Files are labelled **New** or **Updated**, with their type and modification time. Open any file directly in its existing preview.
- **Mark all as seen** clears the indicator; changes stay pending until acknowledged, even across launches. This is separate from marking a build tested.
- The dashboard reuses existing file snapshots and metadata: no extra scanning, AI calls, reporting, database or service. HISTORY.md edits remain excluded.

Tested on Apple Silicon, including the actual installed app and isolated regression checks. The universal preview targets macOS 15+; Intel and older macOS versions are compile targets not independently runtime-tested. The downloadable app remains ad-hoc signed, not notarised. Use the tested source installer if macOS blocks the download: [installation guide](https://github.com/ProtoParticle/studio-dashboard/blob/main/INSTALL.md). No security settings need to be changed.
