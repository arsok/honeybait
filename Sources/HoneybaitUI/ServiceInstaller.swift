import Foundation
import HoneybaitCore
import HoneybaitIPC

/// Cancelling the administrator prompt changes nothing, so the app shows no message.
struct AuthorizationCancelled: Error {}

/// macOS shows its own password prompt, so honeybait never sees the password.
enum ServiceInstaller {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func run(_ config: Configuration, remove: Bool = false) throws {
        guard config.valid else { throw Issue("Open the packaged honeybait.app.") }
        let client = remove ? "" : try Configuration.hash()
        let command = ["/bin/bash", "-c", installer, "honeybait-install", config.mach,
                       Bundle.main.bundleURL.path, client, remove ? "remove" : "install"]
            .map(quote).joined(separator: " ")
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "on run argv\n do shell script (item 1 of argv) with administrator privileges\nend run", command]
        task.standardOutput = output; task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("(-128)") { throw AuthorizationCancelled() }
            throw Issue("honeybait couldn’t install the background service: " + String(detail.suffix(500)))
        }
    }

    /// The script lives in the signed executable, so no file on disk can change what runs as root.
    static let installer = #"""
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022
[[ $EUID == 0 ]]
label=$1; source=$2; client=$3; action=$4
[[ $label =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\.daemon$ ]]
base=/Library/PrivilegedHelperTools
launch=/Library/LaunchDaemons
dest="$base/$label"
plist="$launch/$label.plist"
job="system/$label"
# Refuse symlinks or non-root/writable installation locations.
trusted() {
  [[ ! -L "$1" && -e "$1" ]] || return 1
  local owner mode
  owner=$(/usr/bin/stat -f '%u' "$1")
  mode=$(/usr/bin/stat -f '%Lp' "$1")
  [[ $owner == 0 && $((8#$mode & 022)) == 0 ]]
}
trusted /Library && trusted "$launch" && [[ -d "$launch" ]]
if [[ ! -e "$base" && ! -L "$base" ]]; then /bin/mkdir -m 755 "$base"; fi
trusted "$base" && [[ -d "$base" ]]
if [[ -e "$dest" || -L "$dest" ]]; then trusted "$dest" && [[ -d "$dest" ]]; fi
if [[ -e "$plist" || -L "$plist" ]]; then trusted "$plist" && [[ -f "$plist" ]]; fi
# Serialize privileged transactions. The lock is inside a root-owned directory.
lock="$base/.$label.lock"
/bin/mkdir -m 700 "$lock" || { echo 'Another installation is running.' >&2; exit 1; }
stage=''; stagedPlist=''; oldDir=0; oldPlist=0; newDir=0; newPlist=0; committed=0; unloaded=0
cleanup() {
  local rc=$?
  trap - EXIT
  set +e
  if [[ $committed == 0 && $unloaded == 1 ]]; then
    /bin/launchctl bootout "$job" 2>/dev/null
    [[ $newPlist == 0 ]] || /bin/rm -f "$plist"
    [[ $newDir == 0 ]] || /bin/rm -rf "$dest"
    [[ $oldDir == 0 ]] || /bin/mv "$stage/old" "$dest"
    [[ $oldPlist == 0 ]] || /bin/mv "$stage/old.plist" "$plist"
    if [[ -f "$plist" ]]; then /bin/launchctl bootstrap system "$plist" 2>/dev/null; fi
  fi
  [[ -z "$stagedPlist" ]] || /bin/rm -f "$stagedPlist"
  # Preserve rollback material if restoring it failed.
  if [[ -n "$stage" ]]; then
    if [[ $committed == 1 || (! -e "$stage/old" && ! -e "$stage/old.plist") ]]; then /bin/rm -rf "$stage"; fi
  fi
  /bin/rmdir "$lock"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
stage=$(/usr/bin/mktemp -d "$base/.$label.XXXXXXXX")
if [[ $action == install ]]; then
  [[ $client =~ ^[0-9a-f]{40}$ ]]
  /bin/mkdir -m 755 "$stage/new"
  # The input is user-owned; copy to private root staging, reject links and
  # validate the exact signed code before it ever becomes a launch target.
  # No quarantine, extended attributes or resource forks (man ditto:
  # --noextattr requires --norsrc; --noqtn drops quarantine information). A
  # downloaded app's quarantine flag made Gatekeeper block this root copy on
  # every launch, although it is the same code (cdhash below) the person
  # already approved with Open Anyway.
  /usr/bin/ditto --norsrc --noextattr --noacl --noqtn "$source" "$stage/new/honeybait.app"
  bundle="$stage/new/honeybait.app"
  [[ -d "$bundle" && ! -L "$bundle" ]]
  [[ -z $(/usr/bin/find "$bundle" \! -type d \! -type f -print -quit) ]]
  [[ -z $(/usr/bin/find "$bundle" -type f -links +1 -print -quit) ]]
  # The installed image must be one application, with no nested app identity.
  [[ -z $(/usr/bin/find "$bundle/Contents" -iname '*.app' -print -quit) ]]
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist") == "${label%.daemon}" ]]
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist") == honeybait ]]
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$bundle/Contents/Info.plist") == honeybait ]]
  /usr/sbin/chown -R root:wheel "$stage/new"
  /usr/bin/find "$bundle" -type d -exec /bin/chmod 755 {} +
  /usr/bin/find "$bundle" -type f -exec /bin/chmod 644 {} +
  /bin/chmod 755 "$bundle/Contents/MacOS/honeybait"
  /usr/bin/codesign --verify --deep --strict -R="cdhash H\"$client\"" "$bundle"
  printf '%s\n' "$client" > "$stage/new/client.cdhash"
  stagedPlist=$(/usr/bin/mktemp "$launch/.$label.XXXXXXXX")
  /bin/cat > "$stagedPlist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$dest/honeybait.app/Contents/MacOS/honeybait</string><string>--monitor-service</string></array>
<key>AssociatedBundleIdentifiers</key><array><string>${label%.daemon}</string></array>
<key>MachServices</key><dict><key>$label</key><true/></dict>
<key>ProcessType</key><string>Background</string>
<key>AbandonProcessGroup</key><false/>
</dict></plist>
PLIST
  /usr/bin/plutil -lint "$stagedPlist"
  /usr/sbin/chown root:wheel "$stagedPlist"
  /bin/chmod 644 "$stagedPlist"
elif [[ $action != remove ]]; then exit 64; fi
# Only touch honeybait's exact jobs, never global background settings.
if /bin/launchctl print "$job" >/dev/null 2>&1; then /bin/launchctl bootout "$job"; fi
unloaded=1
if [[ -e "$dest" ]]; then /bin/mv "$dest" "$stage/old"; oldDir=1; fi
if [[ -e "$plist" ]]; then /bin/mv "$plist" "$stage/old.plist"; oldPlist=1; fi
if [[ $action == install ]]; then
  /bin/mv "$stage/new" "$dest"; newDir=1
  /bin/mv "$stagedPlist" "$plist"; newPlist=1; stagedPlist=''
  /bin/launchctl enable "$job"
  /bin/launchctl bootstrap system "$plist"
  /bin/launchctl print "$job" >/dev/null

fi
committed=1
"""#
}
