#!/bin/zsh
# Signs an app with a certificate made once on this Mac, so macOS keeps Notch Dock's permissions after updates.
#   ./sign.sh "build/Notch Dock.app"
# The certificate lives in its own keychain file, apart from yours, and no other Mac trusts it.
set -e
keys="$HOME/Library/Application Support/Notch Dock/signing.keychain-db"
password=notchdock # Only so that the tools don't ask. What protects the file is that only you can read it.

if [[ ! -f $keys ]]; then
    mkdir -p "${keys:h}"; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    cat > "$tmp/config" <<'C'
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = Notch Dock (this Mac only)
[use]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/config" -keyout "$tmp/key" -out "$tmp/cert" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -out "$tmp/both" -passout pass:$password
    new="$tmp/signing.keychain-db"
    security create-keychain -p $password "$new"
    security import "$tmp/both" -k "$new" -f pkcs12 -P $password -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k $password "$new" >/dev/null
    chmod 600 "$new"; mv "$new" "$keys" # Last, so a failure never leaves half a keychain behind.
fi
security unlock-keychain -p $password "$keys"
id=$(security find-certificate -Z "$keys" | awk '/SHA-1/ { print $NF; exit }')
[[ -n $id ]] || { echo "No certificate in $keys"; exit 1 }
sign() { codesign --force --keychain "$keys" --sign "$id" "$1" }
if ! sign "$1" 2>/dev/null; then
    # Older versions of macOS only look in keychains on your list, so ours is on it while signing.
    list=(${(f)"$(security list-keychains -d user | sed 's/^ *"//; s/"$//')"})
    security list-keychains -d user -s $list "$keys"
    sign "$1" && result=0 || result=$?
    security list-keychains -d user -s $list
    exit $result
fi
