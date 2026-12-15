#!/bin/bash
# Builds a Debug OsXLand for this Mac only, signed with a self-signed
# "OsXLand Local" certificate made on first run. Signed ad hoc instead, every
# rebuild would look like a new app to macOS and lose its Accessibility
# permission; with one certificate, the permission is granted once.
#
# The certificate lives in the login keychain and is trusted by nothing: it is
# not an Apple certificate, so a build signed with it runs only on the Mac that
# built it. For a build to share, use build-debug.sh or release.sh.
#
# Usage: scripts/build-local.sh      → build/local/Build/Products/Debug/OsXLand.app
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IDENTITY="OsXLand Local"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if ! security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Making the \"$IDENTITY\" signing certificate in the login keychain"
    WORK=$(mktemp -d)
    trap 'rm -rf "$WORK"' EXIT
    cat >"$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
    # the system LibreSSL writes a .p12 that `security import` reads
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
    PASS=$(/usr/bin/openssl rand -hex 16)
    /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
        -name "$IDENTITY" -passout "pass:$PASS" -out "$WORK/identity.p12"
    # -T: codesign may use the key without asking each time
    security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
fi

xcodegen generate --spec "$ROOT/project.yml" --project "$ROOT" --quiet
xcodebuild -project "$ROOT/OsXLand.xcodeproj" -scheme OsXLand -configuration Debug \
    -derivedDataPath "$ROOT/build/local" \
    CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
    build -quiet

APP="$ROOT/build/local/Build/Products/Debug/OsXLand.app"
codesign --verify --deep --strict "$APP"
codesign -dr - "$APP" 2>&1 | grep -q 'certificate leaf' \
    || { echo "error: $APP is not signed with \"$IDENTITY\"" >&2; exit 1; }
echo "Built $APP"
