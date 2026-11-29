#!/usr/bin/env bash
set -euo pipefail

app="${1:?path to the built maokai.app}"
output="${2:?output .pkg path}"
script_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
pkgbuild --component "$app" --install-location /Applications \
  --identifier io.github.renjiegod.maokai.pkg --version "$version" "$staging/Maokai-component.pkg"

if [[ -n "${MAOKAI_MACOS_INSTALLER_IDENTITY:-}" ]]; then
  set -- --sign "$MAOKAI_MACOS_INSTALLER_IDENTITY"
else
  set --
fi
productbuild "$@" --distribution "$script_dir/Distribution.xml" --package-path "$staging" "$output"
