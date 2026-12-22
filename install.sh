#!/bin/sh
# Build a native copy from this checkout and install it for the current user.
# No sudo, network calls, package installation, security changes or project modifications.
set -eu
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then
    echo "Studio Dashboard is a macOS app." >&2; exit 1
fi
case "$(uname -m)" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture." >&2; exit 1;; esac
major=$(sw_vers -productVersion | cut -d. -f1)
if [ "$major" -lt 15 ]; then
    echo "macOS 15 or later is required." >&2; exit 1
fi
for command in swiftc xcrun codesign ditto; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "Missing $command. Install a compatible Xcode or Apple Command Line Tools; see INSTALL.md." >&2; exit 1
    fi
done
if ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
    echo "A compatible macOS SDK is required; see INSTALL.md." >&2; exit 1
fi
destination=${1:-"$HOME/Applications"}
mkdir -p "$destination"
destination=$(cd "$destination" && pwd -P)
target="$destination/Studio Dashboard.app"
if [ -e "$target" ] || [ -L "$target" ]; then
    echo "An app already exists at $target. Nothing was replaced. See the upgrade instructions in INSTALL.md." >&2
    exit 1
fi
echo "Building and running self-tests…"
if ! output=$(sh build.sh); then
    echo "$output" >&2
    echo "Build failed; no app installed. See INSTALL.md." >&2
    exit 1
fi
printf '%s\n' "$output"
built=$(printf '%s\n' "$output" | sed -n 's/^Staged native app: //p')
case "$built" in .build/passive.*/Studio\ Dashboard.app) ;; *) echo "Unexpected build output; stopping." >&2; exit 1;; esac
if [ ! -x "$built/Contents/MacOS/Dashboard" ]; then echo "Built executable missing." >&2; exit 1; fi
temp=$(mktemp -d "$destination/.studio-dashboard-install.XXXXXX")
trap 'rm -rf "$temp"' EXIT HUP INT TERM
ditto "$built" "$temp/Studio Dashboard.app"
codesign --verify --deep --strict "$temp/Studio Dashboard.app"
"$temp/Studio Dashboard.app/Contents/MacOS/Dashboard" --self-test
if [ -e "$target" ] || [ -L "$target" ]; then echo "Destination now exists; nothing was replaced." >&2; exit 1; fi
# Only create the final directory once, never copy into an existing bundle.
mkdir "$target"
if ! ditto "$temp/Studio Dashboard.app" "$target" || ! codesign --verify --deep --strict "$target"; then
    echo "Could not finish installation. The incomplete app is at $target; remove it before retrying." >&2; exit 1
fi
echo "Installed: $target"
echo "Open the app from Finder. No system settings were changed."
