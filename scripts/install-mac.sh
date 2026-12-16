#!/usr/bin/env bash
# Builds HomeHub for this Mac and installs it in /Applications, keeping your home, scenes and Keychain credentials.
#
#   scripts/install-mac.sh 0.3.0
#
# macOS ties an app's data and Keychain items to its bundle ID and signing team. Every install from this script
# uses the same two, read from .homehub.env (not committed), so updates never start from an empty home:
#
#   TUIST_BUNDLE_ID=com.yourname.homehub
#   TUIST_DEVELOPMENT_TEAM=ABCDE12345
#
# The portable download (build-mac-release.sh) is a different app to macOS; don't use it on a Mac set up with this one.
set -euo pipefail

version="${1:?usage: scripts/install-mac.sh <version>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
env_file="$root/.homehub.env"

[[ -f "$env_file" ]] || { echo "Missing $env_file with TUIST_BUNDLE_ID and TUIST_DEVELOPMENT_TEAM (see this script's header)." >&2; exit 1; }
set -a; source "$env_file"; set +a
: "${TUIST_BUNDLE_ID:?set TUIST_BUNDLE_ID in .homehub.env}"
: "${TUIST_DEVELOPMENT_TEAM:?set TUIST_DEVELOPMENT_TEAM in .homehub.env}"

build="$root/build/local"
app="$build/Build/Products/Release-maccatalyst/HomeHub.app"
target="/Applications/HomeHub.app"

cd "$root"
tuist install
tuist generate --no-open

xcodebuild build \
  -workspace HomeHub.xcworkspace \
  -scheme HomeHub \
  -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath "$build" \
  -allowProvisioningUpdates \
  MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="$version" \
  > "$root/build/local.log" 2>&1 \
  || { tail -30 "$root/build/local.log"; echo "Build failed, full log: build/local.log" >&2; exit 1; }

expected="maccatalyst.$TUIST_BUNDLE_ID"
built=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
[[ "$built" == "$expected" && "$team" == "$TUIST_DEVELOPMENT_TEAM" ]] \
  || { echo "Refusing to install: built $built (team $team), expected $expected (team $TUIST_DEVELOPMENT_TEAM)." >&2; exit 1; }

if [[ -d "$target" ]]; then
  installed=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)
  [[ "$installed" == "$expected" ]] || echo "Replacing $target ($installed), a different app to macOS whose data stays in its own container."
fi

pkill -f "$target/Contents/MacOS/HomeHub" 2>/dev/null && sleep 1 || true
rm -rf "$target"
ditto "$app" "$target"
# Leave a single HomeHub on this Mac: Spotlight and Launchpad would otherwise also offer the build copy.
rm -rf "$app"
open "$target"
echo "Installed HomeHub $version ($expected, team $team)."
