#!/usr/bin/env bash
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then printf '%s\n' 'A Mac with Xcode is required; Windows cannot produce an iOS app.' >&2; exit 1; fi
repo="$(cd "$(dirname "$0")/../.." && pwd)"
ios="$repo/platforms/ios"
command -v xcodegen >/dev/null || { printf '%s\n' 'Install XcodeGen first (for example: brew install xcodegen).' >&2; exit 1; }
command -v npm >/dev/null || { printf '%s\n' 'Node.js 20+ and npm are required for the pinned shared Pi bundle.' >&2; exit 1; }
xcrun --find xcodebuild >/dev/null
bash "$repo/scripts/ios/prepare-sdk.sh"
if [[ "${SKIP_WEB_BUILD:-0}" != 1 ]]; then
  (cd "$repo" && npm ci --ignore-scripts && npm run build)
fi
mkdir -p "$ios/Resources/SharedUI" "$ios/Resources/ModelRegistry"
cp "$ios/vendor/mnn-3.6.2/LICENSE.txt" "$ios/Resources/MNN-LICENSE.txt"
for resource in index.html pocketai.js pocketai.css THIRD-PARTY-NOTICES.txt; do
  [[ -f "$repo/packages/shared-ui/dist/$resource" ]] || { printf 'Missing shared UI resource: %s\n' "$resource" >&2; exit 1; }
  cp "$repo/packages/shared-ui/dist/$resource" "$ios/Resources/SharedUI/$resource"
done
for model in qwen3.5-0.8b-mnn qwen3.5-2b-mnn; do
  cp "$repo/model-registry/$model.json" "$ios/Resources/ModelRegistry/$model.json"
done
xcodegen generate --spec "$ios/project.yml" --project "$ios"
xcodebuild -project "$ios/PocketAI.xcodeproj" -scheme PocketAI -configuration Debug \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$ios/DerivedData" \
  CODE_SIGNING_ALLOWED=NO PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID:-cn.pocketai.offline}" build
printf '%s\n' "Unsigned device .app: $ios/DerivedData/Build/Products/Debug-iphoneos/PocketAI.app"
printf '%s\n' 'This build is not installable on an iPhone until legitimately signed. No model weights are bundled.'
