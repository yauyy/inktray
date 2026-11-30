#!/bin/bash
set -euo pipefail
umask 077

signing_dir="${1:?Usage: import-ci-signing.sh <signing-directory>}"
: "${INKTRAY_CI_SIGNING_P12:?Missing the CI signing identity secret.}"
: "${INKTRAY_CI_SIGNING_PASSWORD:?Missing the CI signing identity password.}"
mkdir "$signing_dir"

archive="$signing_dir/identity.p12"
keychain="$signing_dir/inktray-signing.keychain-db"
certificate="$signing_dir/certificate.cer"
keychain_password="$(/usr/bin/openssl rand -hex 32)"
trap 'rm -f "$archive"' EXIT

printf '%s' "$INKTRAY_CI_SIGNING_P12" | /usr/bin/base64 -D > "$archive"
/usr/bin/openssl pkcs12 -in "$archive" -clcerts -nokeys -passin env:INKTRAY_CI_SIGNING_PASSWORD \
  | /usr/bin/openssl x509 -outform DER > "$certificate"
fingerprint="$(/usr/bin/shasum -a 1 "$certificate" | awk '{print toupper($1)}')"

/usr/bin/security create-keychain -p "$keychain_password" "$keychain"
/usr/bin/security unlock-keychain -p "$keychain_password" "$keychain"
/usr/bin/security import "$archive" -k "$keychain" -f pkcs12 -t agg \
  -P "$INKTRAY_CI_SIGNING_PASSWORD" -x -T /usr/bin/codesign
/usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: \
  -s -k "$keychain_password" "$keychain" > /dev/null
if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
  /usr/bin/security list-keychains -d user -s "$keychain"
fi

# Some macOS runners require a trusted anchor even when signing by fingerprint.
probe="$signing_dir/signing-probe"
cp /usr/bin/true "$probe"
sign_probe=(/usr/bin/codesign --force --sign "$fingerprint" --keychain "$keychain" --timestamp=none "$probe")
if ! "${sign_probe[@]}" 2> "$signing_dir/signing-probe.log"; then
  cat "$signing_dir/signing-probe.log" >&2
  /usr/bin/security find-identity -p codesigning "$keychain"
  if [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    echo "Temporary CI certificate trust requires a GitHub-hosted runner." >&2
    exit 1
  fi
  sudo -n /usr/bin/security add-trusted-cert -d -r trustRoot -p codeSign \
    -k /Library/Keychains/System.keychain "$certificate"
  touch "$signing_dir/trust-added"
  "${sign_probe[@]}"
fi
/usr/bin/codesign --verify "$probe"
/usr/bin/security lock-keychain "$keychain"

# Match the fixed signing profile consumed by local_signing.py.
printf '%s' "$keychain_password" > "$signing_dir/keychain-password"
printf '{"name":"Inktray CI Development","identifier":"app.inktray.desktop","sha1":"%s"}\n' \
  "$fingerprint" > "$signing_dir/identity.json"
