#!/bin/bash
# One-time setup: create a self-signed code signing certificate in your login
# keychain. build.sh signs both apps with it, so their signature stays the same
# across rebuilds and macOS keeps the Accessibility permission. (With ad-hoc
# signing, every rebuild looks like a brand-new app to macOS.)
#
# The certificate is only used for signing locally. It is not trusted as a root
# and doesn't change what your Mac trusts.

set -e

NAME="WindowResizer Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Signing certificate \"$NAME\" already exists."
    exit 0
fi

WORK="$(mktemp -d)"
# Blank out the private key copies on disk however the script exits.
trap ': > "$WORK/key.pem" 2>/dev/null; : > "$WORK/identity.p12" 2>/dev/null; true' EXIT

cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

# 3DES/SHA1 PKCS#12 so macOS's `security import` can read it with OpenSSL 3.
PASS="windowresizer-$$"
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 \
    -passout "pass:$PASS" -out "$WORK/identity.p12"

security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign

echo "Created signing certificate \"$NAME\"."
