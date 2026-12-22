#!/bin/bash
# Builds honeybait.

set -euo pipefail
script="$(cd "$(dirname "$0")" >/dev/null && pwd)/$(basename "$0")"
cd "$(dirname "$0")/.."
version="$(sed -n 's/^APP_VERSION *= *//p' Packaging/Version.xcconfig)"
mode=experimental
launch=0
dmg=0
notary=
while (($#)); do
  case "$1" in
    --open) launch=1 ;;
    --dmg) dmg=1 ;;
    --release) mode=native ;;
    --notarize) shift; notary="${1:?pass a notarytool keychain profile}" ;;
    *) echo "Usage: scripts/local-package-mac.sh [--open] [--dmg] [--release] [--notarize KEYCHAIN_PROFILE]" >&2; exit 64 ;;
  esac
  shift
done
if [[ "$(uname -s)" != Darwin ]]; then echo "Building honeybait.app requires macOS with macOS SDK 26 or newer." >&2; exit 69; fi
# The UID filter skips the root daemon; it runs the administrator-installed copy.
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
# --release, --notarize and --dmg run Python; dmgbuild (--dmg) needs 3.11 or newer.
python="$(command -v python3 || true)"
if (( dmg )) || [[ "$mode" == native || -n "$notary" ]]; then
  if [[ -z "$python" ]] || ! "$python" -I -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
    echo "This build needs Python 3.11 or newer as python3, for example from Homebrew: brew install python" >&2
    exit 69
  fi
fi
app_id="${HONEYBAIT_BUNDLE_ID:-com.qbutton.honeybait}"
team="${HONEYBAIT_TEAM_ID:-}"
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/honeybait.app"
adhoc=false
sign=(--force --options runtime)
if [[ "$mode" == native ]]; then
  : "${HONEYBAIT_SIGN_IDENTITY:?Set a Developer ID Application signing identity}" "${HONEYBAIT_TEAM_ID:?Set your Apple Team ID}" "${HONEYBAIT_MONITOR_PROFILE:?Set the application Developer ID provisioning profile}"
  [[ -r "$HONEYBAIT_MONITOR_PROFILE" ]] || { echo "Cannot read the application profile." >&2; exit 66; }
  security cms -D -i "$HONEYBAIT_MONITOR_PROFILE" > "$stage/profile.plist"
  identity="$HONEYBAIT_SIGN_IDENTITY"
  sign+=(--timestamp --sign "$identity")
else
  # eslogger build: signs ad hoc unless HONEYBAIT_LOCAL_SIGN_IDENTITY names an identity.
  identity="${HONEYBAIT_LOCAL_SIGN_IDENTITY:--}"
  if [[ "$identity" == "-" ]]; then
    [[ -z "$notary" ]] || { echo "--notarize needs a Developer ID identity in HONEYBAIT_LOCAL_SIGN_IDENTITY, or --release" >&2; exit 64; }
    adhoc=true
  fi
  # Notarization requires a secure timestamp; local builds skip the network call.
  if [[ -n "$notary" ]]; then sign+=(--timestamp --sign "$identity")
  else sign+=(--timestamp=none --sign "$identity"); fi
fi
build=(xcrun --sdk macosx swift build -c release --sdk "$sdk")
"${build[@]}" --product honeybait
bin="$("${build[@]}" --show-bin-path)"

# launchd and XPC pair the app with its root job by the application identity both plists name.
id_chars='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-'
id_pattern="^[$id_chars]+([.][$id_chars]+)+\$"
if [[ ! "$app_id" =~ $id_pattern ]]; then
  echo "HONEYBAIT_BUNDLE_ID must be a reverse-DNS bundle identifier" >&2
  exit 64
fi
mach="$app_id.daemon"
program="/Library/PrivilegedHelperTools/$mach/honeybait.app/Contents/MacOS/honeybait"
# HoneybaitTeam is free text in eslogger builds, so escape it for XML.
if [[ -n "$(printf '%s' "$team" | LC_ALL=C tr -dc '\001-\010\013\014\016-\037')" ]]; then
  echo "HONEYBAIT_TEAM_ID cannot contain control characters" >&2
  exit 64
fi
shopt -u patsub_replacement 2>/dev/null || true
cr=$'\r'
lf=$'\n'
team_xml="${team//$cr$lf/$lf}"
team_xml="${team_xml//$cr/$lf}"
team_xml="${team_xml//&/&amp;}"
team_xml="${team_xml//</&lt;}"
team_xml="${team_xml//>/&gt;}"
# The build ID pairs the GUI with its root job; hashing this script covers the bundle metadata it writes.
if [[ "$adhoc" == true ]]; then variant="$mode/$app_id/$team/True"; else variant="$mode/$app_id/$team/False"; fi
build_id="$({ printf '%s' "$variant"; cat "$bin/honeybait" "$script"; } | shasum -a 256)"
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
$t<key>HoneybaitLocalAdHoc</key>
$t<$adhoc/>
$t<key>HoneybaitMachService</key>
$t<string>$mach</string>
$t<key>HoneybaitProvider</key>
$t<string>$mode</string>
$t<key>HoneybaitTeam</key>
$t<string>$team_xml</string>
$t<key>LSApplicationCategoryType</key>
$t<string>public.app-category.utilities</string>
$t<key>LSMinimumSystemVersion</key>
$t<string>26.0</string>
$t<key>NSAccentColorName</key>
$t<string>AccentColor</string>
$t<key>NSDocumentsFolderUsageDescription</key>
$t<string>Create synthetic honeypots in the folder you choose.</string>
$t<key>NSHighResolutionCapable</key>
$t<true/>
$t<key>NSPrincipalClass</key>
$t<string>NSApplication</string>
</dict>
</plist>
PLIST
}
job_plist() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
$t<key>AbandonProcessGroup</key>
$t<false/>
$t<key>AssociatedBundleIdentifiers</key>
$t<array>
$t$t<string>$app_id</string>
$t</array>
$t<key>Label</key>
$t<string>$mach</string>
$t<key>MachServices</key>
$t<dict>
$t$t<key>$mach</key>
$t$t<true/>
$t</dict>
$t<key>ProcessType</key>
$t<string>Background</string>
$t<key>ProgramArguments</key>
$t<array>
$t$t<string>$program</string>
$t$t<string>--monitor-service</string>
$t</array>
</dict>
</plist>
PLIST
}
mkdir -p "$app/Contents/Resources"
info_plist > "$app/Contents/Info.plist"
job_plist > "$app/Contents/Resources/$mach.plist"
if [[ "$mode" == native ]]; then
  # The signed entitlements are exactly the ones the Developer ID profile grants.
  "$python" -I - "$stage/profile.plist" "$app_id" "$team" "$stage/Monitor.entitlements" <<'PYPROFILE'
import datetime as dt, plistlib, re, sys
source, app_id, team, target = sys.argv[1:]
with open(source, "rb") as stream:
    profile = plistlib.load(stream)
if not re.fullmatch(r"[A-Z0-9]{10}", team) or not profile:
    raise SystemExit("Native distribution requires an Apple team and a Developer ID profile")
ent = profile["Entitlements"]
aid = ent.get("com.apple.application-identifier", "")
allowed_ids = {prefix + "." + app_id for prefix in profile.get("ApplicationIdentifierPrefix", [])}
if (ent.get("com.apple.developer.endpoint-security.client") is not True
        or aid not in allowed_ids or team not in profile["TeamIdentifier"]
        or ent.get("com.apple.developer.team-identifier", team) != team
        or ent.get("com.apple.security.get-task-allow", False)
        or profile.get("ProvisionedDevices") or not profile.get("ProvisionsAllDevices")
        or profile["ExpirationDate"].replace(tzinfo=dt.timezone.utc) <= dt.datetime.now(dt.timezone.utc)):
    raise SystemExit("Profile must be current and authorize this application ID, team and Endpoint Security for Developer ID")
with open(target, "wb") as stream:
    stream.write(plistlib.dumps({"com.apple.application-identifier": aid,
                                 "com.apple.developer.team-identifier": team,
                                 "com.apple.developer.endpoint-security.client": True}, sort_keys=True))
PYPROFILE
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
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
if ! cmp -s "$app/Contents/Info.plist" <(info_plist); then
  echo "The application has unexpected identity metadata" >&2
  exit 1
fi
if [[ -n "$(find "$app/Contents" -iname '?*.app')" ]]; then
  echo "Unexpected nested application bundle" >&2
  exit 1
fi
if ! cmp -s "$app/Contents/Resources/$mach.plist" <(job_plist); then
  echo "Launch configuration does not use the same application identity" >&2
  exit 1
fi
if [[ "$mode" == native ]]; then
  cp "$HONEYBAIT_MONITOR_PROFILE" "$app/Contents/embedded.provisionprofile"
  codesign "${sign[@]}" --entitlements "$stage/Monitor.entitlements" "$app"
  codesign --verify --strict --verbose=2 "$app"
  codesign -d --entitlements - --xml "$app" > "$stage/actual.plist"
  codesign -d --extract-certificates="$stage/cert" "$app"
  "$python" -I - "$stage" <<'PY'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1])
load = lambda name: plistlib.loads((p / name).read_bytes())
if load("actual.plist") != load("Monitor.entitlements"):
    raise SystemExit("Signed app entitlements do not match the authorized set")
if (p / "cert0").read_bytes() not in load("profile.plist")["DeveloperCertificates"]:
    raise SystemExit("Signing certificate is not authorized by the application profile")
PY
else
  codesign "${sign[@]}" "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"
if [[ "$mode" == native ]]; then
  authority="anchor apple generic and certificate leaf[subject.OU] = \"$team\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
  codesign --verify -R="$authority and identifier \"$app_id\"" "$app"
fi
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Resources/$app_id.daemon.plist"
if [[ -n "$notary" ]]; then
  ditto -c -k --keepParent "$app" "$stage/submit.zip"
  xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$notary" --wait --output-format json > "$stage/notary.json"
  "$python" -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["id"],r["status"]); sys.exit(r["status"]!="Accepted")' "$stage/notary.json"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
fi
# Keep the previous bundle until the new one is in place.
require_gui_quit
if [[ -e dist/honeybait.app ]]; then mv dist/honeybait.app "$stage/previous.app"; fi
if ! mv "$app" dist/honeybait.app; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" dist/honeybait.app; fi
  exit 1
fi
echo "dist/honeybait.app ($mode; SDK $sdk_version)"
if [[ -n "$notary" ]]; then ditto -c -k --keepParent dist/honeybait.app "$stage/honeybait.zip"; mv "$stage/honeybait.zip" dist/honeybait.zip; fi
if (( dmg )); then
  "$python" -I -m venv "$stage/dmgbuild"
  "$stage/dmgbuild/bin/python" -I -m pip install --quiet --disable-pip-version-check \
    --only-binary :all: dmgbuild==2.0.0 ds-store==1.3.4 mac-alias==2.2.4
  # dmgbuild reads Layout.json in appdmg's format, with paths from the repository root.
  # Its window height includes the title bar, so the 440 pt WindowBackground.png leaves no edge;
  # the icons sit on either side of the chevron in that image.
  "$stage/dmgbuild/bin/python" -I -m dmgbuild -s Packaging/DMG/Layout.json honeybait "$stage/honeybait.dmg"
  if [[ -n "$notary" ]]; then
    # A signed, notarized and stapled image opens without a Gatekeeper prompt, offline too.
    codesign --force --timestamp --sign "$identity" "$stage/honeybait.dmg"
    xcrun notarytool submit "$stage/honeybait.dmg" --keychain-profile "$notary" --wait --output-format json > "$stage/notary-dmg.json"
    "$python" -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r["id"],r["status"]); sys.exit(r["status"]!="Accepted")' "$stage/notary-dmg.json"
    xcrun stapler staple "$stage/honeybait.dmg"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$stage/honeybait.dmg"
  fi
  mv -f "$stage/honeybait.dmg" dist/honeybait.dmg
  echo "dist/honeybait.dmg ($(uname -m)), release tag v$version"
fi
if (( launch )); then open dist/honeybait.app; fi