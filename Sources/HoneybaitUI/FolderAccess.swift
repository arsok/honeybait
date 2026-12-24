import Foundation

/// honeybait's own access to the honeypot folder. macOS treats the folder as a network volume and asks once per app.
enum FolderAccess: Equatable, Sendable {
    case unknown, asking, allowed, denied

    var pending: Bool { self == .unknown || self == .asking }

    /// Opens the folder and waits while macOS asks the user. With `resetting`, a refusal is cleared first, so macOS asks again.
    static func request(_ folder: String, resetting appID: String? = nil) async -> FolderAccess {
        await withCheckedContinuation { answer in
            DispatchQueue.global(qos: .userInitiated).async {
                var access = check(folder)
                if access == .denied, let appID {
                    _ = try? SystemCommand.run("/usr/bin/tccutil", ["reset", "SystemPolicyNetworkVolumes", appID])
                    access = check(folder)
                }
                answer.resume(returning: access)
            }
        }
    }
    private static func check(_ folder: String) -> FolderAccess {
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor < 0 else { close(descriptor); return .allowed }
        return errno == EPERM || errno == EACCES ? .denied : .unknown
    }
}
