#!/bin/sh
# Does a fresh remote install into /Applications or a clean replacement of the old version.
# curl -fsSL https://raw.githubusercontent.com/arsok/honeybait/master/scripts/install.sh | bash

set -eu

NAME=honeybait
URL="https://github.com/arsok/honeybait/releases/latest/download/$NAME.dmg"
APP="/Applications/$NAME.app"

if [ -t 1 ]; then
    BOLD=$(printf '\033[1m') GREEN=$(printf '\033[32m')
    RED=$(printf '\033[31m') RESET=$(printf '\033[0m')
else
    BOLD='' GREEN='' RED='' RESET=''
fi

step() { printf '%s==>%s %s\n' "$BOLD" "$RESET" "$*"; }
ok() { printf '%s ✓ %s %s\n' "$GREEN" "$RESET" "$*"; }
die() { printf '%s ✗ %s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }

version() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
        "$1/Contents/Info.plist" 2>/dev/null || echo '?'
}

cleanup() {
    status=$?
    set +e # best effort: one failed step must not skip the rest
    # Put the old app back if the swap did not finish.
    if [ -e "$backup" ] && [ ! -e "$APP" ]; then
        $sudo mv "$backup" "$APP" ||
            printf 'Warning: the old app is still at %s\n' "$backup" >&2
    fi
    if [ -e "$staged" ]; then $sudo rm -rf "$staged"; fi
    if [ -n "$detach" ]; then $detach "$tmp/mnt" >/dev/null 2>&1; fi
    rm -rf "$tmp"
    exit "$status"
}

# Everything runs from main, so a half-downloaded script does nothing.
main() {
    [ "$(uname -s)" = Darwin ] || die "This installer is for macOS only"

    sudo=''
    detach=''
    macos=$(sw_vers -productVersion)
    [ "${macos%%.*}" -ge 26 ] || die "$NAME needs macOS 26 or later"
    # uname reports x86_64 in a Terminal that runs under Rosetta.
    [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || die "$NAME needs a Mac with Apple silicon"
    staged="/Applications/.$NAME-new.$$"
    backup="/Applications/.$NAME-old.$$"
    tmp=$(mktemp -d)
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    step "Downloading $NAME"
    curl -fL --retry 2 --progress-bar -o "$tmp/$NAME.dmg" "$URL" ||
        die "Download failed: $URL"

    step "Opening the disk image"
    mkdir "$tmp/mnt"
    # macOS 27 deprecates hdiutil attach/detach in favor of diskutil.
    if [ "${macos%%.*}" -ge 27 ]; then
        diskutil image attach --mountOptions nobrowse --readOnly \
            --mountPoint "$tmp/mnt" "$tmp/$NAME.dmg" >/dev/null
        detach='diskutil eject'
    else
        hdiutil attach "$tmp/$NAME.dmg" -nobrowse -readonly \
            -mountpoint "$tmp/mnt" >/dev/null
        detach='hdiutil detach'
    fi
    [ -f "$tmp/mnt/$NAME.app/Contents/Info.plist" ] ||
        die "No complete $NAME.app in the disk image"

    # Ask for a password only if this user cannot replace the app.
    if [ ! -w /Applications ] || { [ -e "$APP" ] && [ ! -w "$APP" ]; }; then
        sudo=sudo
        step "Administrator password required"
        sudo -v
    fi

    old=''
    if [ -e "$APP" ]; then old=$(version "$APP"); fi

    step "Copying to /Applications"
    $sudo ditto "$tmp/mnt/$NAME.app" "$staged"

    # Swap whole bundles: no stale files, and a failure keeps the old app.
    if [ -e "$APP" ]; then $sudo mv "$APP" "$backup"; fi
    $sudo mv "$staged" "$APP"
    $sudo rm -rf "$backup" ||
        printf 'Warning: the old copy is still at %s\n' "$backup" >&2

    # Never kill the app: it may hold unsaved state.
    if pgrep -f "^$APP/Contents/" >/dev/null 2>&1; then
        step "Old processes still run: reopen $NAME, or log out and back in"
    fi

    step "Launching $NAME"
    open "$APP"

    new=$(version "$APP")
    if [ -n "$old" ]; then
        ok "$NAME updated [$old -> $new] and launched"
    else
        ok "$NAME $new installed and launched"
    fi
}

main