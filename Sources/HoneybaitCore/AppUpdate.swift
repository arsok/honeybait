import Foundation

/// Compares versions such as 0.2 and v0.2.0 part by part, with missing parts as zero.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ text: String) {
        let number = text.hasPrefix("v") || text.hasPrefix("V") ? String(text.dropFirst()) : text
        var parts: [Int] = []
        for field in number.split(separator: ".", omittingEmptySubsequences: false) {
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(field) else { return nil }
            parts.append(value)
        }
        self.parts = parts
    }

    /// Drops zero parts after the second, so the tag v0.2.0 reads 0.2 like the app's own version.
    public var description: String {
        var shown = parts
        while shown.count > 2 && shown.last == 0 { shown.removeLast() }
        return shown.map(String.init).joined(separator: ".")
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { a.padded(to: b) == b.padded(to: a) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        a.padded(to: b).lexicographicallyPrecedes(b.padded(to: a))
    }

    private func padded(to other: AppVersion) -> [Int] {
        parts + Array(repeating: 0, count: max(0, other.parts.count - parts.count))
    }
}

public struct GitHubRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let name: String
        public let url: URL
        public let digest: String?
        enum CodingKeys: String, CodingKey { case name, url = "browser_download_url", digest }
    }

    public let tag: String
    public let page: URL
    public let assets: [Asset]
    enum CodingKeys: String, CodingKey { case tag = "tag_name", page = "html_url", assets }

    public func update(from current: AppVersion, file name: String) -> AvailableUpdate? {
        guard let version = AppVersion(tag), version > current else { return nil }
        let download = assets.first { $0.name == name }.flatMap { asset in
            asset.digest.flatMap(Self.sha256).map { AvailableUpdate.Download(url: asset.url, sha256: $0) }
        }
        return AvailableUpdate(version: version, page: page, download: download)
    }

    /// Reads GitHub's "sha256:<hex>" asset digest.
    static func sha256(_ digest: String) -> String? {
        let prefix = "sha256:"
        guard digest.hasPrefix(prefix) else { return nil }
        let hex = digest.dropFirst(prefix.count).lowercased()
        let valid = hex.utf8.count == 64 && hex.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        return valid ? hex : nil
    }
}

public struct AvailableUpdate: Sendable, Equatable {
    public struct Download: Sendable, Equatable {
        public let url: URL
        public let sha256: String
    }

    public let version: AppVersion
    public let page: URL
    /// Stays nil when the release lacks the file or its SHA-256; honeybait then opens the release page.
    public let download: Download?
}

public enum UpdateSchedule {
    public static let interval: TimeInterval = 24 * 60 * 60

    /// Treats a clock set back as due.
    public static func checkDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval || now < last
    }

    /// Allows one offer per calendar day, so a declined update comes back the next day.
    public static func offerDue(last: Date?, now: Date, calendar: Calendar) -> Bool {
        guard let last else { return true }
        return !calendar.isDate(last, inSameDayAs: now)
    }
}
