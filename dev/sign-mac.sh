#!/bin/bash
# sign-mac.sh <folder with the .app.tar.gz> <folder for the signed packages>
# Signs the app with the Developer ID certificate and has Apple notarize it. Used by CI, in a job that compiles nothing.
# Needs MAC_CERTIFICATE (.p12 in base64), MAC_CERTIFICATE_PASSWORD, NOTARY_KEY (.p8), NOTARY_KEY_ID and NOTARY_ISSUER.
set -euo pipefail
for name in MAC_CERTIFICATE MAC_CERTIFICATE_PASSWORD NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER; do [ -n "${!name:-}" ] || { echo "The secret $name is missing, see dev/mac-signing.sh"; exit 1; }; done
here=$(cd "$(dirname "$0")" && pwd) work=$(mktemp -d) out=$2
chain="$work/secret/sign.keychain-db"
trap 'security delete-keychain "$chain" 2>/dev/null || true; rm -rf "$work"' EXIT
# The app comes from a job that runs other people's code. It is unpacked alone and before any secret is here, so that a link in it cannot reach one.
mkdir "$work/app" "$work/secret"
chmod 700 "$work/secret"
tar -xzf "$1"/*.app.tar.gz -C "$work/app"
app="$work/app/Gaugewell.app"
[ -d "$app" ] && [ -z "$(find "$work/app" \( -type l -o -type f -links +1 \) -print)" ] || { echo "The package holds no app, or links"; exit 1; }
[ "$(ls -A "$work/app")" = Gaugewell.app ] || { echo "The package holds more than the app"; exit 1; }
base64 -d <<< "$MAC_CERTIFICATE" > "$work/secret/id.p12"
printf '%s\n' "$NOTARY_KEY" > "$work/secret/notary.p8"
secret=$(uuidgen)
security create-keychain -p "$secret" "$chain"
security set-keychain-settings -t 1800 "$chain"
security unlock-keychain -p "$secret" "$chain"
# The certificate that vouches for it. codesign puts both into the app.
curl -sSf --proto '=https' https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer -o "$work/apple.cer"
security import "$work/apple.cer" -k "$chain" > /dev/null
security import "$work/secret/id.p12" -f pkcs12 -k "$chain" -P "$MAC_CERTIFICATE_PASSWORD" -T /usr/bin/codesign > /dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$secret" "$chain" > /dev/null
security list-keychains -d user -s "$chain" $(security list-keychains -d user | tr -d '"')
identity=$(security find-identity -v -p codesigning "$chain" | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$identity" ] || { echo "No valid Developer ID Application certificate"; exit 1; }
# Apple looks at the file and answers within minutes. Its log says what is wrong when it refuses.
notarize() {
  local answer id
  answer=$(xcrun notarytool submit "$1" --key "$work/secret/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait --timeout 30m --output-format json) || true
  id=$(jq -r '.id // empty' <<< "$answer")
  if [ "$(jq -r '.status // empty' <<< "$answer")" != Accepted ]; then
    echo "Apple did not accept $(basename "$1"): $answer"
    [ -z "$id" ] || xcrun notarytool log "$id" --key "$work/secret/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
    exit 1
  fi
  echo "Apple accepted $(basename "$1")"
}
codesign --force --options runtime --timestamp --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$work/app.zip"
notarize "$work/app.zip"
xcrun stapler staple -q "$app"
"$here/pack-mac.sh" "$app" "$out"
dmg=$(echo "$out"/*.dmg)
codesign --force --timestamp --sign "$identity" "$dmg"
notarize "$dmg"
xcrun stapler staple -q "$dmg"
spctl --assess --type execute -vv "$app" 2>&1 | tee "$work/verdict"
grep -q "Notarized Developer ID" "$work/verdict"
spctl --assess --type open --context context:primary-signature -v "$dmg"
