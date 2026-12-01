#!/usr/bin/env bash
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then printf '%s\n' 'iOS archive/export requires macOS and Xcode.' >&2; exit 1; fi
: "${DEVELOPMENT_TEAM:?Set your own Apple development team ID. No account is created or logged in by this script.}"
: "${EXPORT_OPTIONS_PLIST:?Set a local Xcode export options plist matching your signing method/profile.}"
[[ -f "$EXPORT_OPTIONS_PLIST" ]] || { printf '%s\n' 'Export options plist not found.' >&2; exit 1; }
repo="$(cd "$(dirname "$0")/../.." && pwd)"
ios="$repo/platforms/ios"
# Prepare the SDK/resources and verify a normal unsigned device build first.
bash "$repo/scripts/ios/build.sh"
archive="$ios/export/PocketAI.xcarchive"
mkdir -p "$ios/export"
# Uses the developer's existing Xcode signing setup. Deliberately does not pass
# -allowProvisioningUpdates or log into/create an Apple developer account.
xcodebuild -project "$ios/PocketAI.xcodeproj" -scheme PocketAI -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -archivePath "$archive" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGNING_ALLOWED=YES \
  PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID:-cn.pocketai.offline}" archive
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$ios/export/signed" \
  -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"
printf '%s\n' "Xcode export output: $ios/export/signed"
