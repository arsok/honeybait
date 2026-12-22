import Foundation
import Darwin

// Xcode runs this dev launcher in place of the unbundled GUI. The app bundle leaves it out.
let source = URL(fileURLWithPath: #filePath)
let root = source.deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let script = root.appendingPathComponent("scripts/local-package-mac.sh")

/// Exits with EX_CONFIG.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(78)
}

guard FileManager.default.fileExists(atPath: script.path),
      FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) else {
    fail("Cannot locate the source checkout. Run bash scripts/local-package-mac.sh --open from the project directory.")
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/bin/bash")
process.arguments = [script.path, "--open"]
process.currentDirectoryURL = root
// Keep the debugger's injected libraries out of the packaging tools.
process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }
do {
    try process.run()
    process.waitUntilExit()
    exit(process.terminationReason == .exit ? process.terminationStatus : 1)
} catch {
    fail("Cannot start packaging: \(error.localizedDescription)")
}
