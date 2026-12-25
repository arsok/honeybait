import Foundation
import XCTest
@testable import HoneybaitCore

final class CatalogTests: XCTestCase {
    func testRecoveryPhraseAgainstIndependentSHA256Vectors() throws {
        // Given
        let vectors: [(String, String)] = [
            ("00000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"),
            ("ffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong"),
            ("000102030405060708090a0b0c0d0e0f", "abandon amount liar amount expire adjust cage candy arch gather drum buyer"),
            ("701cff19abe7b468f23bcef483c4c561", "hybrid tree shoe fit kitten crucial similar keep virus bullet course section"),
            ("7d2adede98b1c33c568c7a57d0b6e9f6", "large finger response cousin bring owner focus monster fit mad risk ugly"),
        ]
        for (hex, expected) in vectors {
            let chars = Array(hex)
            let bytes = Data(stride(from: 0, to: chars.count, by: 2).map { UInt8(String(chars[$0...$0+1]), radix: 16)! })
            // When
            let phrase = try RecoveryPhrase.make(entropy: bytes)
            // Then
            XCTAssertEqual(phrase, expected)
        }
        // When
        let token = UUID().uuidString
        let first = try Catalog.content(Catalog.names[10], token: token)
        let second = try Catalog.content(Catalog.names[10], token: token)
        // Then
        XCTAssertEqual(RecoveryPhrase.words.count, 2048)
        XCTAssertEqual(Set(RecoveryPhrase.words).count, 2048)
        XCTAssertNotEqual(first, second)
    }

    func testDefaultLocationAndAllCredentialFormats() throws {
        // Given
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let token = UUID().uuidString
        // When
        let directory = Catalog.defaultDirectory(home: home)
        // Then
        XCTAssertEqual(directory.path, "/Users/example/secrets")
        for (index, name) in Catalog.names.enumerated() {
            // When
            let bytes = try Catalog.content(name, token: token)
            // Then
            XCTAssertGreaterThan(bytes.count, 20, name)
            if index == 12 {
                XCTAssertTrue(bytes.starts(with: Data("SQLite format 3\0".utf8)))
                continue
            }
            let text = String(decoding: bytes, as: UTF8.self)
            XCTAssertFalse(text.contains("honeybait"), name)
            switch index {
            case 0...2: XCTAssertTrue(text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
            case 3...5: XCTAssertTrue(text.hasPrefix("-----BEGIN PRIVATE KEY-----"))
            case 6: XCTAssertTrue(text.hasPrefix("AGE-SECRET-KEY-1"))
            case 7: XCTAssertTrue(text.hasPrefix("-----BEGIN PGP PRIVATE KEY BLOCK-----"))
            case 8: XCTAssertNotNil(text.trimmingCharacters(in: .newlines).range(of: "^0x[0-9a-f]{64}$", options: .regularExpression))
            case 9: XCTAssertNotNil((try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["crypto"])
            case 10: XCTAssertEqual(text.split(whereSeparator: \.isWhitespace).count, 12)
            case 11: XCTAssertTrue(text.contains("Vault password:"))
            case 13: XCTAssertEqual(((try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["logins"] as? [[String: Any]])?.count, 3)
            case 14: XCTAssertTrue(text.contains("DB_PASSWORD="))
            case 15: XCTAssertNotNil(text.range(of: "_authToken=npm_[A-Za-z0-9]{36}\n$", options: .regularExpression))
            case 16: XCTAssertNotNil(text.range(of: "^https://x-access-token:ghp_[A-Za-z0-9]{36}@github\\.com\n$", options: .regularExpression))
            case 17:
                XCTAssertNotNil(text.range(of: "aws_access_key_id = AKIA[A-Z2-7]{16}\n", options: .regularExpression))
                XCTAssertNotNil(text.range(of: "aws_secret_access_key = [A-Za-z0-9+/]{40}\n$", options: .regularExpression))
            case 18: XCTAssertNotNil(text.range(of: "    token: [0-9a-f]{64}\n", options: .regularExpression))
            case 19:
                let servers = (try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["mcpServers"] as? [String: [String: Any]]
                XCTAssertNotNil((servers?["github"]?["env"] as? [String: String])?["GITHUB_PERSONAL_ACCESS_TOKEN"])
            default: break
            }
        }
        XCTAssertNotEqual(try Catalog.content(Catalog.names[8], token: token), try Catalog.content(Catalog.names[8], token: token))
    }
}
