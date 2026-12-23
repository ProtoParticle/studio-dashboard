#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
stage=$(mktemp -d .build/passive.XXXXXX)
app="$stage/Studio Dashboard.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp StudioDashboard.icns "$app/Contents/Resources/"
# Build a native executable by default; UNIVERSAL=1 also compiles the Intel slice.
# macOS 15 is the deployment target; source builds use an installed compatible Xcode.
build_slice() {
    swiftc -target "$1-apple-macosx15.0" -parse-as-library -module-cache-path ".build/cache-passive-$1" PassiveModel.swift LocalGitChanges.swift PassiveChecks.swift PassiveDashboard.swift -o "$2"
}
if [ "${UNIVERSAL:-0}" = 1 ]; then
    build_slice arm64 "$stage/Dashboard-arm64"
    build_slice x86_64 "$stage/Dashboard-x86_64"
    lipo -create "$stage/Dashboard-arm64" "$stage/Dashboard-x86_64" -output "$app/Contents/MacOS/Dashboard"
    rm "$stage/Dashboard-arm64" "$stage/Dashboard-x86_64"
else
    build_slice "$(uname -m)" "$app/Contents/MacOS/Dashboard"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Dashboard" --self-test
echo "Staged native app: $app"
