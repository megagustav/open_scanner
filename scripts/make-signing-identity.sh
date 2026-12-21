#!/bin/zsh
# Makes a self-signed code-signing certificate, "OpenFF680W Local Signing", in your login keychain, for
# scripts/build-app.sh. Builds signed with it keep the app's permissions (Photos, USB) between updates.
# It is only for apps you build yourself on this Mac; it isn't trusted for anything else.
set -euo pipefail
NAME="OpenFF680W Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "\"$NAME\" is already in your keychain."
    exit 0
fi
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT
cat > "$DIR/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cert.cnf" \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
PASS=$(openssl rand -hex 16)
openssl pkcs12 -export -legacy -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
    -out "$DIR/identity.p12" -passout "pass:$PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
    -out "$DIR/identity.p12" -passout "pass:$PASS"
# Only codesign may use the key without asking.
security import "$DIR/identity.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASS" -T /usr/bin/codesign
echo "Made \"$NAME\". The next build is signed with it; allow Photos once more, then it stays allowed."
