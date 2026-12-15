#!/bin/bash
# Builds honeybait from this checkout and installs it in Applications.
# Run: bash scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
me="scripts/$(basename "$0")"

finish() {
  if (( $? != 0 )); then printf '\nhoneybait was not installed.\n' >&2; fi
}
trap finish EXIT
fail() { printf '\n%s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || fail "honeybait runs on macOS only."
os="$(sw_vers -productVersion)"
(( ${os%%.*} >= 26 )) || fail "honeybait needs macOS 26 or later. This Mac runs macOS $os."
[[ -f Package.swift && -f scripts/package-mac.sh ]] || fail "Keep $me in the scripts folder of the honeybait download, next to package-mac.sh."

if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  fail "Building honeybait needs Apple's Command Line Tools. Install them in the window that just opened (or install Xcode from the App Store), then run bash $me again."
fi
if ! sdk_version="$(xcrun --sdk macosx --show-sdk-version)"; then
  fail "Apple's developer tools aren't ready (see the message above). If you use Xcode, open it once to finish its setup, then run bash $me again."
fi
(( ${sdk_version%%.*} >= 26 )) || fail "Building honeybait needs Xcode 26 or the Command Line Tools for Xcode 26 (found SDK $sdk_version). Update them, then run bash $me again."

quit_first() {
  if /usr/bin/pgrep -u "$(id -u)" -x honeybait >/dev/null; then
    fail "Quit honeybait (Command-Q), then run bash $me again."
  fi
}
quit_first
apps=/Applications
if [[ ! -w "$apps" ]]; then
  apps="$HOME/Applications"
  mkdir -p "$apps"
fi

printf 'Building honeybait. The first build takes a few minutes.\n'
/bin/bash scripts/package-mac.sh || fail "The build failed. The messages above say why."

# Copy next to the old app first, so a failed copy leaves it in place.
quit_first
app="$apps/honeybait.app"
staged="$apps/.honeybait.app.installing"
rm -rf "$staged"
ditto dist/honeybait.app "$staged"
codesign --verify --deep --strict "$staged" || fail "The copied app's signature is not valid."
rm -rf "$app" || fail "Cannot replace $app. Move it to the Trash, then run bash $me again."
mv "$staged" "$app"
rm -rf dist/honeybait.app

printf '\nInstalled %s.\n' "$app"
printf 'In honeybait, choose Enable Background Service, then allow honeybait in Full Disk Access.\n'
open "$app"