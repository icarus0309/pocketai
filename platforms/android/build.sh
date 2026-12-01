#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$APP_DIR/../.." && pwd)"
UI_DIST="$REPO_DIR/packages/shared-ui/dist"
if [[ ! -f "$UI_DIST/index.html" ]]; then
    (cd "$REPO_DIR" && npm ci && npm run build)
fi
mkdir -p "$APP_DIR/src/main/assets/agent"
cp -R "$UI_DIST/." "$APP_DIR/src/main/assets/agent/"
mkdir -p "$APP_DIR/src/main/assets/model-registry"
cp "$REPO_DIR/model-registry/"*-mnn.json "$APP_DIR/src/main/assets/model-registry/"
export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-/opt/pocket-ai-tools/android-sdk}"
BUILD_TOOLS="$ANDROID_SDK_ROOT/build-tools/35.0.0"
ANDROID_JAR="$ANDROID_SDK_ROOT/platforms/android-35/android.jar"
BUILD_DIR="$APP_DIR/build"
PACKAGE="cn.pocketai.offline"

for executable in aapt2 d8 zipalign apksigner; do
    test -x "$BUILD_TOOLS/$executable" || { echo "Missing build tool: $executable" >&2; exit 1; }
done
test -f "$ANDROID_JAR"
mkdir -p "$BUILD_DIR/generated" "$BUILD_DIR/classes" "$BUILD_DIR/dex"
mkdir -p "$APP_DIR/src/main/assets/licenses"
if [[ -f "$APP_DIR/../MNN/LICENSE.txt" ]]; then
    cp "$APP_DIR/../MNN/LICENSE.txt" "$APP_DIR/src/main/assets/licenses/MNN-APACHE-2.0.txt"
fi

python3 - "$APP_DIR/src/main/AndroidManifest.xml" "$BUILD_DIR/AndroidManifest.xml" "$PACKAGE" <<'PY'
import sys
import os
import xml.etree.ElementTree as ET
ET.register_namespace('android', 'http://schemas.android.com/apk/res/android')
tree = ET.parse(sys.argv[1])
tree.getroot().set('package', sys.argv[3])
tree.getroot().find('application').set('{http://schemas.android.com/apk/res/android}debuggable',
    'false' if os.environ.get('POCKETAI_RELEASE') == '1' else 'true')
tree.write(sys.argv[2], encoding='utf-8', xml_declaration=True)
PY

"$BUILD_TOOLS/aapt2" compile --dir "$APP_DIR/src/main/res" -o "$BUILD_DIR/resources.zip"
"$BUILD_TOOLS/aapt2" link -o "$BUILD_DIR/resources.apk" \
    -I "$ANDROID_JAR" --manifest "$BUILD_DIR/AndroidManifest.xml" \
    --java "$BUILD_DIR/generated" -A "$APP_DIR/src/main/assets" \
    --min-sdk-version 26 --target-sdk-version 35 --version-code "${POCKETAI_VERSION_CODE:-20000}" --version-name "${POCKETAI_VERSION:-0.2.0}" \
    "$BUILD_DIR/resources.zip"

find "$APP_DIR/src/main/java" "$BUILD_DIR/generated" -type f -name '*.java' -print0 > "$BUILD_DIR/java-sources.bin"
mapfile -d '' JAVA_SOURCES < "$BUILD_DIR/java-sources.bin"
"$JAVA_HOME/bin/javac" -encoding UTF-8 -source 8 -target 8 \
    -classpath "$ANDROID_JAR" -d "$BUILD_DIR/classes" "${JAVA_SOURCES[@]}"
mapfile -d '' CLASS_FILES < <(find "$BUILD_DIR/classes" -type f -name '*.class' -print0)
"$BUILD_TOOLS/d8" --lib "$ANDROID_JAR" --min-api 26 \
    --output "$BUILD_DIR/dex" "${CLASS_FILES[@]}"

python3 - "$APP_DIR" "$BUILD_DIR" <<'PY'
import os
import shutil
import sys
import zipfile
app, build = sys.argv[1:]
unsigned = os.path.join(build, 'pocket-ai-unsigned.apk')
shutil.copyfile(os.path.join(build, 'resources.apk'), unsigned)
with zipfile.ZipFile(unsigned, 'a') as apk:
    for filename in sorted(os.listdir(os.path.join(build, 'dex'))):
        if filename.endswith('.dex'):
            apk.write(os.path.join(build, 'dex', filename), filename, compress_type=zipfile.ZIP_DEFLATED)
    root = os.path.join(app, 'src', 'main', 'jniLibs')
    for directory, _, files in os.walk(root):
        for filename in sorted(files):
            full = os.path.join(directory, filename)
            relative = os.path.relpath(full, root).replace(os.sep, '/')
            apk.write(full, 'lib/' + relative, compress_type=zipfile.ZIP_STORED)
PY

KEYSTORE="$BUILD_DIR/debug.keystore"
if [[ ! -f "$KEYSTORE" ]]; then
    "$JAVA_HOME/bin/keytool" -genkeypair -noprompt -keystore "$KEYSTORE" \
        -storepass android -keypass android -alias androiddebugkey -keyalg RSA \
        -keysize 2048 -validity 10000 -dname 'CN=Pocket AI Development,O=Pocket AI,C=CN'
fi
"$BUILD_TOOLS/zipalign" -f -P 16 4 "$BUILD_DIR/pocket-ai-unsigned.apk" "$BUILD_DIR/pocket-ai-aligned.apk"
"$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-pass pass:android \
    --key-pass pass:android --ks-key-alias androiddebugkey \
    --out "$BUILD_DIR/pocket-ai-debug.apk" "$BUILD_DIR/pocket-ai-aligned.apk"
"$BUILD_TOOLS/apksigner" verify --verbose "$BUILD_DIR/pocket-ai-debug.apk"
"$BUILD_TOOLS/aapt2" dump badging "$BUILD_DIR/pocket-ai-debug.apk" > "$BUILD_DIR/apk-badging.txt"
sed -n '1,4p' "$BUILD_DIR/apk-badging.txt"
sha256sum "$BUILD_DIR/pocket-ai-debug.apk"
printf 'APK: %s\n' "$BUILD_DIR/pocket-ai-debug.apk"
