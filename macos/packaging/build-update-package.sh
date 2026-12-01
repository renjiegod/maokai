#!/usr/bin/env bash
set -euo pipefail

app="${1:?path to the built maokai.app}"
output="${2:?output .pkg path}"
script_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
mkdir "$staging/root"
ditto "$app" "$staging/root/maokai.app"
# The PKG payload is owned by root. Give all users read and directory search access.
chmod -R a+rX "$staging/root/maokai.app"
# Updates always replace /Applications/maokai.app. A relocatable bundle makes Installer
# update another copy with the same identifier instead, such as a development build,
# and the user ends up with two apps. pkgbuild only turns relocation off by default on
# macOS 27, so state it. The other keys keep the defaults of `pkgbuild --component`.
cat > "$staging/components.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>RootRelativeBundlePath</key>
		<string>maokai.app</string>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleHasStrictIdentifier</key>
		<true/>
		<key>BundleIsVersionChecked</key>
		<true/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
	</dict>
</array>
</plist>
PLIST
pkgbuild --root "$staging/root" --component-plist "$staging/components.plist" --install-location /Applications \
  --identifier io.github.renjiegod.maokai.pkg --version "$version" "$staging/Maokai-component.pkg"

if [[ -n "${MAOKAI_MACOS_INSTALLER_IDENTITY:-}" ]]; then
  set -- --sign "$MAOKAI_MACOS_INSTALLER_IDENTITY"
else
  set --
fi
productbuild "$@" --distribution "$script_dir/Distribution.xml" --package-path "$staging" "$output"
