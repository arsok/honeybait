import Foundation
import Darwin
import HoneybaitUI
import HoneybaitMonitor

@main enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--monitor-service"]) {
            guard geteuid() == 0 else { exit(77) }
            MonitorDaemon.run()
        }
        // Root runs only the service: no GUI, no user settings.
        guard geteuid() != 0 else { exit(77) }
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            let message = "honeybait must run from its packaged .app. Select the honeybaitrun scheme in Xcode or run bash scripts/local-package-mac.sh --open.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(78)
        }
        HoneybaitUIRuntime.launch()
    }
}
