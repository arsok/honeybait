#!/bin/bash
# Builds honeybait and installs it in /Applications.

set -euo pipefail

cd "$(dirname "$0")/.."
me="scripts/$(basename "$0")"

NAME=honeybait
APP="/Applications/$NAME.app"
BUILT_APP="$PWD/dist/$NAME.app"
STAGED="/Applications/.$NAME-new.$$"
BACKUP="/Applications/.$NAME-old.$$"

needs_sudo=0
launch=0

while (( $# )); do
    case "$1" in
        --open) launch=1 ;;
        *) printf 'Usage: bash %s [--open]\n' "$me" >&2; exit 64 ;;
    esac
    shift
done

step() { printf '\n==> %s\n' "$*"; }
ok() { printf '\n✓ %s\n' "$*"; }
fail() { printf '\nError: %s\n' "$*" >&2; exit 1; }

run_privileged() {
    if (( needs_sudo )); then
        sudo "$@"
    else
        "$@"
    fi
}

version() {
    /usr/libexec/PlistBuddy \
        -c 'Print :CFBundleShortVersionString' \
        "$1/Contents/Info.plist" 2>/dev/null || printf '?'
}

valid_app() {
    [[ -d "$1" &&
       -f "$1/Contents/Info.plist" &&
       -x "$1/Contents/MacOS/honeybait" ]]
}

cleanup() {
    status=$?
    trap - EXIT INT TERM HUP
    set +e

    # Restore the old installation if the replacement did not complete.
    if [[ -e "$BACKUP" && ! -e "$APP" ]]; then
        run_privileged mv "$BACKUP" "$APP" ||
            printf 'Warning: previous installation remains at %s\n' "$BACKUP" >&2
    fi

    if [[ -e "$STAGED" ]]; then
        run_privileged rm -rf "$STAGED"
    fi

    exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# Platform checks.
[[ "$(uname -s)" == Darwin ]] ||
    fail "honeybait runs on macOS only."

os="$(sw_vers -productVersion)"
(( ${os%%.*} >= 26 )) ||
    fail "honeybait needs macOS 26 or later. This Mac runs macOS $os."

[[ -f Package.swift && -f scripts/local-package-mac.sh ]] ||
    fail "Keep $me in the honeybait repository, next to Package.swift and scripts/local-package-mac.sh."

# Developer tools.
if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install >/dev/null 2>&1 || true
    fail "Building honeybait needs Apple's Command Line Tools. Install them, then run bash $me again."
fi

if ! sdk_version="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null)"; then
    fail "Apple's developer tools aren't ready. Open Xcode once to finish setup, then run bash $me again."
fi

(( ${sdk_version%%.*} >= 26 )) ||
    fail "Building honeybait needs Xcode 26 or newer (found SDK $sdk_version)."

# Check installation permissions before spending time building.
if [[ ! -w /Applications ]] ||
   { [[ -e "$APP" ]] && [[ ! -w "$APP" ]]; }; then
    needs_sudo=1
    step "Administrator permission required"
    sudo -v
fi

# Build and package.
bash scripts/local-package-mac.sh ||
    fail "The build failed. See the messages above."

# Verify build output.
valid_app "$BUILT_APP" ||
    fail "The build did not produce a valid application at $BUILT_APP."

old=''
if [[ -e "$APP" ]]; then
    old="$(version "$APP")"
fi

new="$(version "$BUILT_APP")"

# Stage the new bundle before touching the existing installation.
step "Preparing installation"

run_privileged ditto "$BUILT_APP" "$STAGED"

valid_app "$STAGED" ||
    fail "The staged application is incomplete."

# Replace the entire bundle, avoiding stale files from previous versions.
step "Installing to /Applications"

if [[ -e "$APP" ]]; then
    run_privileged mv "$APP" "$BACKUP"
fi

if ! run_privileged mv "$STAGED" "$APP"; then
    if [[ -e "$BACKUP" && ! -e "$APP" ]]; then
        run_privileged mv "$BACKUP" "$APP"
    fi
    fail "Installation failed. The previous version has been preserved."
fi

# Verify the installed bundle.
if ! valid_app "$APP"; then
    run_privileged rm -rf "$APP"

    if [[ -e "$BACKUP" ]]; then
        run_privileged mv "$BACKUP" "$APP"
    fi

    fail "Installed application failed verification. Previous version restored."
fi

# Remove the previous version only after successful verification.
if [[ -e "$BACKUP" ]]; then
    run_privileged rm -rf "$BACKUP" ||
        printf 'Warning: previous version remains at %s\n' "$BACKUP" >&2
fi

if [[ -n "$old" ]]; then
    ok "$NAME updated: $old -> $new"
else
    ok "$NAME $new installed"
fi

printf 'Location: %s\n' "$APP"

if (( launch )); then
    open "$APP"
fi
