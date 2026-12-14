#!/bin/sh
# Usage: scripts/verify/build.sh
# Builds the two apps the end-to-end checks drive, into build/verify/:
# Wield.app with the test hooks compiled in, and WieldFixture.app, the window
# the checks point at.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
fixture="${root}/build/verify/WieldFixture.app"

WIELD_TEST_HOOKS=1 "${root}/scripts/bundle.sh"

bin_path=$(swift build -c release --package-path "$root" \
    --scratch-path "${root}/.build/verify" -Xswiftc -DWIELD_TEST_HOOKS --show-bin-path)
rm -rf "$fixture"
mkdir -p "${fixture}/Contents/MacOS"
cp "${bin_path}/WieldFixture" "${fixture}/Contents/MacOS/WieldFixture"
cat > "${fixture}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>WieldFixture</string>
    <key>CFBundleIdentifier</key>
    <string>com.airshiplabs.wield.fixture</string>
    <key>CFBundleExecutable</key>
    <string>WieldFixture</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$fixture"
echo "$fixture"
