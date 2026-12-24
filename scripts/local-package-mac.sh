#!/bin/bash
# Builds honeybait.

set -euo pipefail
script="$(cd "$(dirname "$0")" >/dev/null && pwd)/$(basename "$0")"
cd "$(dirname "$0")/.."
version="$(sed -n 's/^APP_VERSION *= *//p' Packaging/Version.xcconfig)"
launch=0
dmg=0
while (($#)); do
  case "$1" in
    --open) launch=1 ;;
    --dmg) dmg=1 ;;
    *) echo "Usage: scripts/local-package-mac.sh [--open] [--dmg]" >&2; exit 64 ;;
  esac
  shift
done
if [[ "$(uname -s)" != Darwin ]]; then echo "Building honeybait.app requires macOS with macOS SDK 26 or newer." >&2; exit 69; fi
# The service runs as root from its own copy and can stay.
require_gui_quit() {
  if /usr/bin/pgrep -u "$(id -u)" -x honeybait >/dev/null; then
    echo "Quit the running honeybait app, then run the build again." >&2
    exit 75
  fi
}
require_gui_quit
sdk="$(xcrun --sdk macosx --show-sdk-path)"
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if (( ${sdk_version%%.*} < 26 )); then echo "Found SDK $sdk_version; macOS SDK 26 or newer is required." >&2; exit 69; fi
if (( dmg )); then
  # dmgbuild needs Python 3.11 or newer.
  python="$(command -v python3 || true)"
  if [[ -z "$python" ]] || ! "$python" -I -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
    echo "This build needs Python 3.11 or newer as python3, for example from Homebrew: brew install python" >&2
    exit 69
  fi
fi
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/honeybait.app"
build=(xcrun --sdk macosx swift build -c release --sdk "$sdk")
"${build[@]}" --product honeybait
bin="$("${build[@]}" --show-bin-path)"

app_id=com.qbutton.honeybait
mach="$app_id.daemon"
# honeybait opens on Setup when the build ID changes. This script writes the Info.plist, so it counts too.
build_id="$(cat "$bin/honeybait" "$script" | shasum -a 256)"
build_id="${build_id:0:20}"
t=$'\t'
info_plist() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
$t<key>CFBundleDevelopmentRegion</key>
$t<string>en</string>
$t<key>CFBundleDisplayName</key>
$t<string>honeybait</string>
$t<key>CFBundleExecutable</key>
$t<string>honeybait</string>
$t<key>CFBundleIconFile</key>
$t<string>honeybait.icns</string>
$t<key>CFBundleIdentifier</key>
$t<string>$app_id</string>
$t<key>CFBundleInfoDictionaryVersion</key>
$t<string>6.0</string>
$t<key>CFBundleName</key>
$t<string>honeybait</string>
$t<key>CFBundlePackageType</key>
$t<string>APPL</string>
$t<key>CFBundleShortVersionString</key>
$t<string>$version</string>
$t<key>CFBundleVersion</key>
$t<string>$version</string>
$t<key>HoneybaitAppID</key>
$t<string>$app_id</string>
$t<key>HoneybaitBuild</key>
$t<string>$build_id</string>
$t<key>HoneybaitMachService</key>
$t<string>$mach</string>
$t<key>LSApplicationCategoryType</key>
$t<string>public.app-category.utilities</string>
$t<key>LSMinimumSystemVersion</key>
$t<string>26.0</string>
$t<key>NSAccentColorName</key>
$t<string>AccentColor</string>
$t<key>NSHighResolutionCapable</key>
$t<true/>
$t<key>NSNetworkVolumesUsageDescription</key>
$t<string>honeybait needs this to monitor its virtual volume with the fake secrets.</string>
$t<key>NSPrincipalClass</key>
$t<string>NSApplication</string>
</dict>
</plist>
PLIST
}
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
info_plist > "$app/Contents/Info.plist"
install -m 644 Packaging/honeybait.icns "$app/Contents/Resources/honeybait.icns"
# macOS shows the accent colour only while the user's accent setting is Multicolor.
# The catalog holds only AccentColor; the bundle icon stays honeybait.icns.
if actool="$(xcrun --sdk macosx --find actool 2>/dev/null)"; then
  if ! "$actool" --compile "$app/Contents/Resources" --platform macosx --target-device mac \
      --minimum-deployment-target 26.0 --accent-color AccentColor \
      --output-partial-info-plist "$stage/accent.plist" Packaging/Accent/Assets.xcassets >/dev/null; then
    echo "Warning: actool could not compile the accent colour; selection keeps the system accent." >&2
  fi
else
  echo "Warning: actool not found (install Xcode); selection keeps the system accent." >&2
fi
install -m 755 "$bin/honeybait" "$app/Contents/MacOS/honeybait"
codesign --force --options runtime --timestamp=none --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
plutil -lint "$app/Contents/Info.plist"
# Keep the previous bundle until the new one is in place.
require_gui_quit
if [[ -e dist/honeybait.app ]]; then mv dist/honeybait.app "$stage/previous.app"; fi
if ! mv "$app" dist/honeybait.app; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" dist/honeybait.app; fi
  exit 1
fi
echo "dist/honeybait.app (SDK $sdk_version)"
if (( dmg )); then
  "$python" -I -m venv "$stage/dmgbuild"
  "$stage/dmgbuild/bin/python" -I -m pip install --quiet --disable-pip-version-check \
    --only-binary :all: dmgbuild==2.0.0 ds-store==1.3.4 mac-alias==2.2.4
  # dmgbuild reads Layout.json in appdmg's format, with paths from the repository root.
  # Its window height includes the title bar, so the 440 pt WindowBackground.png leaves no edge;
  # the icons sit on either side of the chevron in that image.
  "$stage/dmgbuild/bin/python" -I -m dmgbuild -s Packaging/DMG/Layout.json honeybait "$stage/honeybait.dmg"
  mv -f "$stage/honeybait.dmg" dist/honeybait.dmg
  echo "dist/honeybait.dmg ($(uname -m)), release tag v$version"
fi
if (( launch )); then open dist/honeybait.app; fi