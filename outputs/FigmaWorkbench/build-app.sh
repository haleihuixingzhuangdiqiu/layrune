#!/bin/zsh
set -eu
SCRIPT_DIR="${0:A:h}"
TASK_DIR="${SCRIPT_DIR:h:h}"
CACHE_DIR="$TASK_DIR/work/swiftpm-cache"
MODULE_DIR="$TASK_DIR/work/swift-module-cache"
BUILD_DIR="$TASK_DIR/work/figman-swift-build"
mkdir -p "$CACHE_DIR" "$MODULE_DIR"
export CLANG_MODULE_CACHE_PATH="$MODULE_DIR"
export SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_DIR"
swift build --disable-sandbox --arch arm64 --package-path "$SCRIPT_DIR" --cache-path "$CACHE_DIR" --scratch-path "$BUILD_DIR" -c release -j 4
BIN_DIR=$(swift build --disable-sandbox --arch arm64 --package-path "$SCRIPT_DIR" --cache-path "$CACHE_DIR" --scratch-path "$BUILD_DIR" -c release --show-bin-path)
[[ $(/usr/bin/lipo -archs "$BIN_DIR/FigmaWorkbench") == arm64 ]]
ARCHIVE="${SCRIPT_DIR:h}/Layrune-0.1.0-arm64.zip"
PACKAGE_CACHE="$TASK_DIR/work/.figman-package.noindex"
mkdir -p "$PACKAGE_CACHE"
STAGING_ROOT=$(mktemp -d "$PACKAGE_CACHE/stage.XXXXXX")
trap 'rm -rf "$STAGING_ROOT"' EXIT
STAGED_APP="$STAGING_ROOT/Layrune.app"
# Build from an empty directory. Only the executable and brand icon are distributable.
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BIN_DIR/FigmaWorkbench" "$STAGED_APP/Contents/MacOS/FigmaWorkbench"
cp "$SCRIPT_DIR/Branding/Layrune.icns" "$STAGED_APP/Contents/Resources/Layrune.icns"
cat > "$STAGED_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Layrune</string>
<key>CFBundleDisplayName</key><string>Layrune</string>
<key>CFBundleIconFile</key><string>Layrune.icns</string>
<key>CFBundleIdentifier</key><string>com.lgj.figmaworkbench</string>
<key>CFBundleExecutable</key><string>FigmaWorkbench</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>33</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSSupportsAutomaticTermination</key><false/>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>com.lgj.figman.oauth</string>
<key>CFBundleURLSchemes</key><array><string>figman</string></array>
</dict></array>
</dict></plist>
PLIST
# This optional input contains public deployment values only. No client secret is accepted.
if [[ -n "${FIGMAN_OAUTH_PUBLIC_CONFIG:-}" ]]; then
    python3 "$SCRIPT_DIR/scripts/package-oauth-config.py" "$FIGMAN_OAUTH_PUBLIC_CONFIG" "$STAGED_APP/Contents/Info.plist"
fi
if [[ -n "${FIGMAN_PLATFORM_PUBLIC_CONFIG:-}" ]]; then
    python3 "$SCRIPT_DIR/scripts/package-platform-config.py" "$FIGMAN_PLATFORM_PUBLIC_CONFIG" "$STAGED_APP/Contents/Info.plist"
fi
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"
# Only a ZIP is retained in outputs. Test/build bundles must not become launcher entries.
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$STAGING_ROOT/Layrune.zip"
mv "$STAGING_ROOT/Layrune.zip" "$ARCHIVE"
print -r -- "Package ready: $ARCHIVE"
print -r -- "Install/update the single entry with: $SCRIPT_DIR/install-app.sh"
