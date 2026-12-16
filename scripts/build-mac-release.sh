#!/usr/bin/env bash
# Builds the downloadable Mac app: dist/HomeHub-<version>-mac.zip
#
#   scripts/build-mac-release.sh 1.0.0
#
# The result is ad-hoc signed (no Apple account needed) and not notarized, so on first launch macOS asks
# you to confirm it (see README). HomeKit is left out: it requires a provisioning profile.
set -euo pipefail

version="${1:?usage: scripts/build-mac-release.sh <version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/build/release"
dist="$root/dist"

cd "$root"
tuist install
tuist generate --no-open

rm -rf "$build"
mkdir -p "$root/build"
xcodebuild build \
  -workspace HomeHub.xcworkspace \
  -scheme HomeHub \
  -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath "$build" \
  MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="$version" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) PORTABLE' \
  CODE_SIGN_ENTITLEMENTS="$root/App/Release/HomeHub-Portable.entitlements" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  DEVELOPMENT_TEAM= \
  PROVISIONING_PROFILE_SPECIFIER= \
  > "$root/build/release.log" 2>&1 \
  || { tail -30 "$root/build/release.log"; echo "Build failed, full log: build/release.log" >&2; exit 1; }

app="$build/Build/Products/Release-maccatalyst/HomeHub.app"
[[ -d "$app" ]] || { echo "Build failed: $app not found" >&2; exit 1; }
# One ad-hoc identity for everything inside the app, or macOS refuses to load the frameworks.
find "$app/Contents/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0 2>/dev/null \
  | xargs -0 -I{} codesign --force --sign - {}
codesign --force --sign - --entitlements "$root/App/Release/HomeHub-Portable.entitlements" "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$dist"
zip="$dist/HomeHub-$version-mac.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
# The zip is the product; a loose copy would show up in Spotlight as a second, empty HomeHub.
rm -rf "$app"
shasum -a 256 "$zip" | tee "$zip.sha256"
echo "Built $zip"
