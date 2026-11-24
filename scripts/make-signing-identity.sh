#!/bin/sh
# Creates a signing identity of your own for bmd, once. No Apple account needed.
#
# macOS remembers permissions such as Full Disk Access for a signature. An ad hoc signature
# is different for every build, so every build asks again. Builds signed with one kept
# certificate are the same app to macOS, and permissions survive updates.
#
# The identity is kept in ~/.config/bmd-signing, apart from your login keychain, which is not
# touched. Keep that folder private and backed up: whoever has it can sign programs that
# macOS takes for bmd, and without it the next build is a new app again.
set -e
DIR="${BMD_SIGNING:-$HOME/.config/bmd-signing}"
if [ -e "$DIR/bmd.keychain-db" ]; then
  echo "There is an identity in $DIR already; nothing to do."
  exit 0
fi
umask 077
mkdir -p "$DIR/home/Library/Preferences"
cat > "$DIR/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=bmd signing
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl rand -hex 24 > "$DIR/password"
PASSWORD="$(cat "$DIR/password")"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -keyout "$DIR/key.pem" -out "$DIR/cert.pem" -config "$DIR/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -out "$DIR/bmd.p12" -passout "pass:$PASSWORD" -name "bmd signing"
export HOME="$DIR/home"
security create-keychain -p "$PASSWORD" "$DIR/bmd.keychain-db"
security list-keychains -d user -s "$DIR/bmd.keychain-db"
security unlock-keychain -p "$PASSWORD" "$DIR/bmd.keychain-db"
security set-keychain-settings "$DIR/bmd.keychain-db"
security import "$DIR/bmd.p12" -k "$DIR/bmd.keychain-db" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASSWORD" "$DIR/bmd.keychain-db" >/dev/null 2>&1
# The key is in the keychain and, as a backup, in bmd.p12.
rm -f "$DIR/key.pem" "$DIR/cert.cnf"
echo "Created $DIR. Build again with scripts/build-app.sh, then switch Full Disk Access on once more:"
echo "from now on it stays on."
