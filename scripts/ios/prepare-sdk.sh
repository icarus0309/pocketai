#!/usr/bin/env bash
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' 'This preparation script requires macOS and Xcode command line tools.' >&2
  exit 1
fi
repo="$(cd "$(dirname "$0")/../.." && pwd)"
ios="$repo/platforms/ios"
version=3.6.2
asset="mnn_${version}_ios_armv82_cpu_metal.zip"
url="https://github.com/alibaba/MNN/releases/download/$version/$asset"
zip_sha=e095b387a85339d3926ba090e2d48fa2303a43f11e1cb3115f91b77174c9b9dd
binary_sha=4942d54ea7d28f966cb2507fc75b09c387c079aa9bf8bb19eaff14b12343fe24
license_sha=a830d59c4f98d110e0540d0581efada06192ba6e798434307d1794b07a290302
commit=7e3c6fb5225d3ccf22807ee641332669df34650d
cache="$ios/vendor/.cache"
destination="$ios/vendor/mnn-$version"
mkdir -p "$cache" "$destination"
archive="$cache/$asset"
if [[ -f "$archive" ]] && [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" != "$zip_sha" ]]; then
  cached_size="$(wc -c < "$archive" | tr -d '[:space:]')"
  if [[ "$cached_size" -ge 3639079 ]]; then
    # A complete corrupt file cannot be repaired by an EOF Range request.
    # Preserve it for inspection and start this pinned asset from byte zero.
    mv "$archive" "$archive.bad.$(date +%Y%m%d%H%M%S).$$"
  fi
fi
if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" != "$zip_sha" ]]; then
  curl --fail --location --retry 3 --connect-timeout 15 --continue-at - \
    --proto '=https' --proto-redir '=https' --output "$archive" "$url"
fi
[[ "$(wc -c < "$archive" | tr -d '[:space:]')" == 3639079 ]] || { printf '%s\n' 'MNN archive size mismatch.' >&2; exit 1; }
[[ "$(shasum -a 256 "$archive" | awk '{print $1}')" == "$zip_sha" ]] || { printf '%s\n' 'MNN archive SHA-256 mismatch; cache was not extracted.' >&2; exit 1; }
mkdir -p "$cache/unpacked-$version"
unzip -oq "$archive" -d "$cache/unpacked-$version"
framework="$cache/unpacked-$version/MNN-iOS-CPU-GPU/Static/MNN.framework"
[[ "$(shasum -a 256 "$framework/MNN" | awk '{print $1}')" == "$binary_sha" ]] || { printf '%s\n' 'MNN framework binary SHA-256 mismatch.' >&2; exit 1; }
[[ -f "$framework/Headers/llm/llm.hpp" ]] || { printf '%s\n' 'Official framework has no LLM header.' >&2; exit 1; }
xcrun lipo -info "$framework/MNN" > "$destination/architecture.txt"
xcrun nm -g -U "$framework/MNN" > "$destination/symbols.mangled.txt"
xcrun c++filt < "$destination/symbols.mangled.txt" > "$destination/symbols.txt"
# Check mangled definitions too: c++filt's handling of Mach-O's leading
# underscore differs between toolchain versions, while these pinned symbols do not.
for symbol in '3MNN11Transformer3Llm9createLLM' '3MNN11Transformer3Llm7destroy' '3MNN11Transformer3Llm4loadEv' '3MNN11Transformer3Llm10set_config' '3MNN11Transformer3Llm5resetEv' '3MNN11Transformer3Llm16tokenizer_encodeERKNSt3__112basic_string' '3MNN11Transformer3Llm19apply_chat_template'; do
  grep -Fq "$symbol" "$destination/symbols.mangled.txt" || { printf 'Missing real LLM definition: %s\n' "$symbol" >&2; exit 1; }
done
grep -Fq '3MNN11Transformer3Llm8responseERKNSt3__16vectorINS2_4pairI' "$destination/symbols.mangled.txt" || {
  printf '%s\n' 'Missing ChatMessages response definition.' >&2; exit 1;
}
ditto "$framework" "$destination/MNN.framework"
curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
  --output "$destination/LICENSE.txt" "https://raw.githubusercontent.com/alibaba/MNN/$commit/LICENSE.txt"
[[ "$(shasum -a 256 "$destination/LICENSE.txt" | awk '{print $1}')" == "$license_sha" ]] || { printf '%s\n' 'MNN source license SHA-256 mismatch.' >&2; exit 1; }
cp "$ios/sdk-manifest.json" "$destination/provenance.json"
printf '%s\n' "Prepared verified official iOS device framework: $destination/MNN.framework"
printf '%s\n' 'This verifies the SDK bytes and LLM symbols; it is not an iOS app build or device test.'
