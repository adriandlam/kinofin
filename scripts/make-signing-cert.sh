#!/bin/sh
# Creates the one self-signed code-signing identity every Kinofin build uses.
# Safe to run again: it does nothing when the identity exists.
# Remove it with: security delete-identity -c "Kinofin Self-Signed" ~/Library/Keychains/login.keychain-db
set -eu
NAME="Kinofin Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
# Guard on the certificate, not on find-identity: a certificate that imported but is not
# listed as an identity must not get a second copy.
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "identity \"$NAME\" already exists; nothing to do"
    exit 0
fi
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
cat > "$DIR/cs.cnf" <<EOF
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=$NAME
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cs.cnf" \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem"
PW=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
    -out "$DIR/id.p12" -passout "pass:$PW"
security import "$DIR/id.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign
security find-identity -p codesigning "$KEYCHAIN" | grep "\"$NAME\""
