#!/bin/sh
# Usage: scripts/bundle.sh
# Builds a release binary and assembles a signed build/Wield.app.
# Set WIELD_SIGN_IDENTITY to pick the codesigning identity.
# With no "Apple Development" identity, run scripts/dev-cert.sh once first.
# Set WIELD_ARCHS to pick the architectures, for example "arm64 x86_64" for a
# universal binary. The default is the architecture of this Mac.
# Set WIELD_VERSION and WIELD_BUILD to replace the version and build number
# from Resources/Info.plist.
# Set WIELD_TEST_HOOKS=1 to compile the test hooks in Sources/Wield/TestHooks
# and write build/verify/Wield.app instead. Never set it for a release.
# That app's executable is named WieldVerify, so "make stop" in any checkout
# leaves it running.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
out="${root}/build"
executable=Wield
set --
if [ -n "${WIELD_TEST_HOOKS:-}" ]; then
    out="${root}/build/verify"
    executable=WieldVerify
    set -- --scratch-path "${root}/.build/verify" -Xswiftc -DWIELD_TEST_HOOKS
fi
app="${out}/Wield.app"
binary="${app}/Contents/MacOS/${executable}"
dev_keychain="${HOME}/Library/Keychains/wield-dev.keychain-db"

identity=${WIELD_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
    if security find-identity -v -p codesigning | grep -q '"Apple Development'; then
        identity="Apple Development"
    elif [ -e "$dev_keychain" ]; then
        security unlock-keychain -p wield-dev "$dev_keychain"
        identity="Wield Dev"
    else
        echo "error: no stable codesigning identity found." >&2
        echo "macOS ties the Accessibility grant to the code signature." >&2
        echo "Run scripts/dev-cert.sh once to create a local certificate." >&2
        echo "Or set WIELD_SIGN_IDENTITY to an identity from:" >&2
        echo "  security find-identity -v -p codesigning" >&2
        echo "Or sign ad hoc with WIELD_SIGN_IDENTITY=- and re-grant" >&2
        echo "Accessibility after every build." >&2
        exit 1
    fi
fi

archs=${WIELD_ARCHS:-$(uname -m)}
slices="${out}/slices"
plist="${app}/Contents/Info.plist"

rm -rf "$app" "$slices"
mkdir -p "${app}/Contents/MacOS" "${app}/Contents/Resources" "$slices"

for arch in $archs; do
    swift build -c release --package-path "$root" --arch "$arch" "$@"
    bin_path=$(swift build -c release --package-path "$root" --arch "$arch" "$@" --show-bin-path)
    cp "${bin_path}/Wield" "${slices}/${arch}"
done

set -- "$slices"/*
if [ "$#" -eq 1 ]; then
    cp "$1" "$binary"
else
    lipo -create "$@" -output "$binary"
fi
rm -rf "$slices"
for arch in $archs; do
    lipo "$binary" -verify_arch "$arch"
done

cp "${root}/Resources/Info.plist" "$plist"
cp "${root}/Resources/AppIcon.icns" "${app}/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ${executable}" "$plist"

if [ -n "${WIELD_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${WIELD_VERSION}" "$plist"
fi
if [ -n "${WIELD_BUILD:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${WIELD_BUILD}" "$plist"
fi

set -- --force --sign "$identity" --identifier com.airshiplabs.wield \
    --options runtime --entitlements "${root}/Resources/Wield.entitlements"
case "$identity" in
    "Developer ID"*) set -- "$@" --timestamp ;;
esac
codesign "$@" "$app"
codesign --verify --strict "$app"
echo "$app"
