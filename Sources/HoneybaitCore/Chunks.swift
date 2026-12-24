import Foundation
import Darwin

/// Returns what one read gives, however short, and nil at the end.
public enum Chunks {
    public static func read(_ descriptor: Int32) throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: 32_768)
        while true {
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count > 0 { return Data(bytes.prefix(count)) }
            if count == 0 { return nil }
            let code = errno
            if code != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
    }
}
