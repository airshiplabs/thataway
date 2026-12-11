#!/bin/sh
# Usage: scripts/bundle.sh
# Builds a release binary and assembles a signed build/Thataway.app.
# Set THATAWAY_SIGN_IDENTITY to pick the codesigning identity.
# With no "Apple Development" identity, run scripts/dev-cert.sh once first.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
app="${root}/build/Thataway.app"
dev_keychain="${HOME}/Library/Keychains/thataway-dev.keychain-db"

identity=${THATAWAY_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
    if security find-identity -v -p codesigning | grep -q '"Apple Development'; then
        identity="Apple Development"
    elif [ -e "$dev_keychain" ]; then
        security unlock-keychain -p thataway-dev "$dev_keychain"
        identity="Thataway Dev"
    else
        echo "error: no stable codesigning identity found." >&2
        echo "macOS ties the Accessibility grant to the code signature." >&2
        echo "Run scripts/dev-cert.sh once to create a local certificate." >&2
        echo "Or set THATAWAY_SIGN_IDENTITY to an identity from:" >&2
        echo "  security find-identity -v -p codesigning" >&2
        echo "Or sign ad hoc with THATAWAY_SIGN_IDENTITY=- and re-grant" >&2
        echo "Accessibility after every build." >&2
        exit 1
    fi
fi

swift build -c release --package-path "$root"
binary="$(swift build -c release --package-path "$root" --show-bin-path)/Thataway"

rm -rf "$app"
mkdir -p "${app}/Contents/MacOS" "${app}/Contents/Resources"
cp "$binary" "${app}/Contents/MacOS/Thataway"
cp "${root}/Resources/Info.plist" "${app}/Contents/Info.plist"
cp "${root}/Resources/AppIcon.icns" "${app}/Contents/Resources/AppIcon.icns"

codesign --force --sign "$identity" --identifier com.airshiplabs.thataway "$app"
codesign --verify --strict "$app"
echo "$app"
