#!/bin/bash
# Sets up the Apple signature once. Run it yourself: it handles the private key and the secrets, and prints none of them.
#   mac-signing.sh request                                         makes the private key and the request for the certificate
#   mac-signing.sh store <.cer> <AuthKey_….p8> <issuer id>          checks them and puts them into the repository's secrets
set -euo pipefail
umask 077
safe="$HOME/.config/gaugewell" key="$HOME/.config/gaugewell/developer-id.key" request="$HOME/Desktop/Gaugewell.certSigningRequest"
case "${1:-}" in
request)
  mkdir -p "$safe"
  [ -f "$key" ] || openssl genrsa -out "$key" 2048 2> /dev/null
  openssl req -new -key "$key" -subj "/CN=Gaugewell Developer ID/C=US" -out "$request"
  echo "The request is on your desktop: $(basename "$request")"
  ;;
store)
  cer=$2 p8=$3 issuer=$4
  id=$(basename "$p8" | sed -nE 's/^AuthKey_([A-Z0-9]+)\.p8$/\1/p')
  [ -n "$id" ] || { echo "The key file must keep its name, AuthKey_….p8"; exit 1; }
  p8=$(cd "$(dirname "$p8")" && pwd)/$(basename "$p8")
  work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
  openssl x509 -inform DER -in "$cer" -out "$work/id.pem"
  openssl x509 -in "$work/id.pem" -noout -subject | grep -q "Developer ID Application" || { echo "This is not a Developer ID Application certificate"; exit 1; }
  [ "$(openssl x509 -in "$work/id.pem" -noout -pubkey)" = "$(openssl rsa -in "$key" -pubout 2> /dev/null)" ] || { echo "This certificate belongs to another request"; exit 1; }
  echo "ok: the certificate fits the key"
  xcrun notarytool history --key "$p8" --key-id "$id" --issuer "$issuer" > /dev/null || { echo "Apple did not accept the key file or the issuer id"; exit 1; }
  echo "ok: Apple accepts the key for notarization"
  openssl rand -hex 24 > "$work/password"
  # The system's own openssl and older algorithms: macOS refuses the newer ones. The random password protects the file.
  /usr/bin/openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -inkey "$key" -in "$work/id.pem" -name "Gaugewell Developer ID" -passout "file:$work/password" -out "$work/id.p12"
  cd "$(dirname "$0")/.."
  base64 -i "$work/id.p12" | gh secret set MAC_CERTIFICATE
  tr -d '\n' < "$work/password" | gh secret set MAC_CERTIFICATE_PASSWORD
  gh secret set NOTARY_KEY < "$p8"
  printf %s "$id" | gh secret set NOTARY_KEY_ID
  printf %s "$issuer" | gh secret set NOTARY_ISSUER
  echo "Done. Keep $key and the .p8 file in your password manager."
  ;;
*) sed -n 2,4p "$0"; exit 1 ;;
esac
