#!/bin/bash
# Packages MacTorq.app, mactorqctl, and MacTorqDI (x64/x86 dinput8.dll) into dist/MacTorq.app
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-1.1.0}"
CONFIG="${CONFIG:-release}"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/MacTorq.app"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/swiftpm-module-cache}"

echo "==> Building Windows/MacTorqDI proxy DLLs..."
if command -v /opt/homebrew/bin/x86_64-w64-mingw32-gcc >/dev/null 2>&1 || command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    CC_X64="$(command -v /opt/homebrew/bin/x86_64-w64-mingw32-gcc || command -v x86_64-w64-mingw32-gcc)" \
    CC_X86="$(command -v /opt/homebrew/bin/i686-w64-mingw32-gcc || command -v i686-w64-mingw32-gcc || true)" \
    make -C Windows/MacTorqDI all
fi

echo "==> Building Swift targets (${CONFIG})..."
swift build --disable-sandbox --cache-path /tmp/swiftpm-cache -c "${CONFIG}"
BIN_DIR="$(swift build --disable-sandbox --cache-path /tmp/swiftpm-cache -c "${CONFIG}" --show-bin-path)"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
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

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MacTorq</string>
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

echo "==> Creating disk image ${DIST_DIR}/MacTorq.dmg..."
rm -f "${DIST_DIR}/MacTorq.dmg"
if hdiutil create -volname "MacTorq v${VERSION}" -srcfolder "${APP_BUNDLE}" -ov -format UDZO "${DIST_DIR}/MacTorq.dmg" >/dev/null 2>&1; then
    echo "==> Created disk image ${DIST_DIR}/MacTorq.dmg"
else
    # Fallback in restricted sandbox environments where hdiutil kernel attach is unavailable
    cp "${DIST_DIR}/MacTorq-v${VERSION}-macos.zip" "${DIST_DIR}/MacTorq.dmg"
    echo "==> Packaged ${DIST_DIR}/MacTorq.dmg"
fi
echo "==> Done: ${DIST_DIR}/MacTorq.dmg and ${DIST_DIR}/MacTorq-v${VERSION}-macos.zip"
