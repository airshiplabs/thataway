#!/bin/sh
# Usage: scripts/dev-cert.sh
# For contributors with no "Apple Development" identity. Creates a self-signed
# code-signing certificate named "Thataway Dev". scripts/bundle.sh signs with
# it when it exists, so the Accessibility grant survives rebuilds.
#
# The certificate goes in its own keychain, which is added to your keychain
# search list. The keychain password below is not a secret: the key signs
# local builds only, and nothing trusts the certificate.
#
# Undo: security delete-keychain ~/Library/Keychains/thataway-dev.keychain-db
set -eu

name="Thataway Dev"
keychain="${HOME}/Library/Keychains/thataway-dev.keychain-db"
password="thataway-dev"

if [ -e "$keychain" ]; then
    echo "\"${name}\" already exists in ${keychain}"
    exit 0
fi

work=$(mktemp -d)
finished=0
cleanup() {
    rm -rf "$work"
    if [ "$finished" -eq 0 ]; then
        security delete-keychain "$keychain" 2>/dev/null || true
    fi
}
trap cleanup EXIT

cat > "${work}/request.cnf" <<EOF
[req]
distinguished_name = subject
x509_extensions = extensions
prompt = no
[subject]
CN = ${name}
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "${work}/request.cnf" \
    -keyout "${work}/key.pem" -out "${work}/certificate.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export \
    -inkey "${work}/key.pem" -in "${work}/certificate.pem" \
    -name "$name" -passout "pass:${password}" -out "${work}/identity.p12"

security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "${work}/identity.p12" -k "$keychain" -P "$password" \
    -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" \
    "$keychain" >/dev/null

set --
while IFS= read -r line; do
    path=$(printf '%s' "$line" | sed 's/^ *"//; s/"$//')
    if [ -n "$path" ]; then
        set -- "$@" "$path"
    fi
done <<EOF
$(security list-keychains -d user)
EOF
security list-keychains -d user -s "$@" "$keychain"

finished=1
echo "Created \"${name}\" in ${keychain}"
echo "Next: make run"
