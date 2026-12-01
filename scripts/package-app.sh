#!/bin/bash
# Packages MacTorq.app, mactorqctl, and MacTorqDI (x64/x86 dinput8.dll) into dist/MacTorq.app and dist/MacTorq.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-1.2.0}"
CONFIG="${CONFIG:-release}"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/MacTorq.app"
DMG_STAGING="${DIST_DIR}/dmg_staging"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/swiftpm-module-cache}"

echo "==> Cleaning temporary distribution directories..."
rm -rf "${DIST_DIR}" .build/dmg_temp/

echo "==> Building Windows/MacTorqDI proxy DLLs..."
if command -v /opt/homebrew/bin/x86_64-w64-mingw32-gcc >/dev/null 2>&1 || command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    CC_X64="$(command -v /opt/homebrew/bin/x86_64-w64-mingw32-gcc || command -v x86_64-w64-mingw32-gcc)" \
    CC_X86="$(command -v /opt/homebrew/bin/i686-w64-mingw32-gcc || command -v i686-w64-mingw32-gcc || true)" \
    make -C Windows/MacTorqDI all
fi

echo "==> Building Swift targets (${CONFIG})..."
swift build -c "${CONFIG}" --disable-sandbox --cache-path /tmp/swiftpm-cache
BIN_DIR="$(swift build -c "${CONFIG}" --disable-sandbox --cache-path /tmp/swiftpm-cache --show-bin-path)"

echo "==> Assembling ${APP_BUNDLE}..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources/MacTorqDI/x64"
mkdir -p "${APP_BUNDLE}/Contents/Resources/MacTorqDI/x86"

cp "${BIN_DIR}/MacTorq" "${APP_BUNDLE}/Contents/MacOS/MacTorq"
cp "${BIN_DIR}/mactorqctl" "${APP_BUNDLE}/Contents/MacOS/mactorqctl"

if [ -f "Windows/MacTorqDI/build/x64/dinput8.dll" ]; then
    cp "Windows/MacTorqDI/build/x64/dinput8.dll" "${APP_BUNDLE}/Contents/Resources/MacTorqDI/x64/dinput8.dll"
fi
if [ -f "Windows/MacTorqDI/build/x86/dinput8.dll" ]; then
    cp "Windows/MacTorqDI/build/x86/dinput8.dll" "${APP_BUNDLE}/Contents/Resources/MacTorqDI/x86/dinput8.dll"
fi

if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

if [ -d "Resources/Games" ]; then
    mkdir -p "${APP_BUNDLE}/Contents/Resources/Games"
    cp -R Resources/Games/* "${APP_BUNDLE}/Contents/Resources/Games/"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MacTorq</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>app.mactorq.MacTorq</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacTorq</string>
    <key>CFBundleDisplayName</key>
    <string>MacTorq</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>MacTorq tunes F1 25's graphics and telemetry settings, which the game keeps in Documents/My Games.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>app.mactorq.MacTorq</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>mactorq</string>
            </array>
        </dict>
    </array>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "==> Creating archive ${DIST_DIR}/MacTorq-v${VERSION}-macos.zip..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${DIST_DIR}/MacTorq-v${VERSION}-macos.zip"

echo "==> Staging ${DMG_STAGING} with MacTorq.app and /Applications symlink..."
mkdir -p "${DMG_STAGING}"
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/MacTorq.app"
ln -s /Applications "${DMG_STAGING}/Applications"

echo "==> Creating master UDRW image ${DIST_DIR}/temp.dmg..."
hdiutil create -srcfolder "${DMG_STAGING}" -volname "MacTorq" -fs HFS+ -format UDRW "${DIST_DIR}/temp.dmg"

echo "==> Converting to compressed read-only UDZO ${DIST_DIR}/MacTorq.dmg..."
hdiutil convert "${DIST_DIR}/temp.dmg" -format UDZO -o "${DIST_DIR}/MacTorq.dmg"
rm -f "${DIST_DIR}/temp.dmg"
rm -rf "${DMG_STAGING}"

echo "==> Verifying DMG integrity..."
hdiutil verify "${DIST_DIR}/MacTorq.dmg"

echo "==> Done: ${DIST_DIR}/MacTorq.dmg and ${DIST_DIR}/MacTorq-v${VERSION}-macos.zip"
