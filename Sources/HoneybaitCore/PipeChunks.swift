import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Returns after one successful read, including a short read from a live pipe.
public enum PipeChunks {
    public static func read(_ fd: Int32, limit: Int = 32_768) throws -> Data? {
        guard limit > 0 && limit <= 65_536 else { throw Issue("Invalid pipe read size.") }
        var bytes = [UInt8](repeating: 0, count: limit)
        while true {
            let count = bytes.withUnsafeMutableBytes { buffer in
                #if canImport(Darwin)
                Darwin.read(fd, buffer.baseAddress, buffer.count)
                #else
                Glibc.read(fd, buffer.baseAddress, buffer.count)
                #endif
            }
            if count > 0 { return Data(bytes.prefix(count)) }
            if count == 0 { return nil }
            let code = errno
            if code != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
    }
}

/// Readiness needs an open by the app's own client.
public struct ReadProbe: Sendable {
    public let key: FileKey
    public let pid: Int32
    public let notBefore: Date
    public init(key: FileKey, pid: Int32, notBefore: Date = .now) {
        self.key = key; self.pid = pid; self.notBefore = notBefore
    }
    public func matches(_ event: OpenRecord) -> Bool {
        event.key == key && event.origin.pid == pid && event.flags & 1 != 0 && event.time >= notBefore
    }
}
