#!/usr/bin/env bash
set -euo pipefail

if ! xcodebuild -version 2>/dev/null | grep -Eq '^Xcode (2[6-9]|[3-9][0-9])\.'; then
  xcode="$(ls -d /Applications/Xcode_2[6-9]*.app /Applications/Xcode_[3-9][0-9]*.app 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -z "$xcode" ]]; then
    echo "::error::No Xcode 26+ installation found on runner."
    exit 1
  fi
  export DEVELOPER_DIR="$xcode/Contents/Developer"
fi

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::Resources/Info.plist must contain a three-part version."
  exit 1
fi
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" != "v$version" ]]; then
  echo "::error::The release tag must match Resources/Info.plist (v$version)."
  exit 1
fi

signing_dir="${RUNNER_TEMP:?RUNNER_TEMP is required}/inktray-signing"
cleanup() {
  if [[ -f "$signing_dir/trust-added" ]]; then
    certificate="$signing_dir/certificate.cer"
    fingerprint="$(shasum -a 1 "$certificate" | awk '{print toupper($1)}')"
    sudo -n security remove-trusted-cert -d "$certificate" || true
    sudo -n security delete-certificate -Z "$fingerprint" /Library/Keychains/System.keychain || true
  fi
  if [[ -f "$signing_dir/inktray-signing.keychain-db" ]]; then
    security delete-keychain "$signing_dir/inktray-signing.keychain-db" || true
  fi
  rm -f "$signing_dir/keychain-password"
}
trap cleanup EXIT

bash scripts/import-ci-signing.sh "$signing_dir"
export INKTRAY_SIGNING_DIR="$signing_dir"
zsh scripts/package-release.sh arm64 "$RUNNER_TEMP/inktray-dmg"
