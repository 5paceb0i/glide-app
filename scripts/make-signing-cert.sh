#!/bin/bash
# One-time setup: creates a self-signed code-signing certificate, "Glide Self-Signed", in your
# login keychain. scripts/package.sh signs every release with it.
#
# Why: Gatekeeper treats it the same as an unsigned app (users still click "Open Anyway" once),
# but every release has the same signing identity. That keeps Screen Recording, camera and
# microphone permissions granted across updates, and lets Sparkle verify that an update comes
# from the same developer as the installed app.
#
# Keep it: back it up (Keychain Access › My Certificates › Glide Self-Signed › Export). A new
# certificate means a new identity, and users would have to grant permissions again.
set -euo pipefail

NAME="Glide Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
    echo "\"$NAME\" already exists and is valid for code signing. Nothing to do."
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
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

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -out "$TMP/identity.p12" -passout pass:glide

security import "$TMP/identity.p12" -k "$KEYCHAIN" -P glide -T /usr/bin/codesign >/dev/null
echo "Imported \"$NAME\". macOS will now ask for your password to trust it for code signing."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

security find-identity -v -p codesigning | grep "\"$NAME\"" \
    && echo "Done: \"$NAME\" is ready. scripts/package.sh will use it." \
    || { echo "The certificate was imported but isn't valid for code signing yet."; exit 1; }
