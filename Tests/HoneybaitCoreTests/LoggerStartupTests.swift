import Foundation
import XCTest
@testable import HoneybaitCore

final class LoggerStartupTests: XCTestCase {
    func testAccessDenialClassification() {
        // Given
        let denials = ["Failed to create ES client: Not permitted to create an ES Client, responsible process needs TCC Full Disk Access authorization (ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED)",
                       "requires Full Disk Access"]
        let others = ["ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED", "Operation not permitted", "JSON schema unsupported"]
        // When
        let denied = denials.map(LoggerStartupDiagnostics.isAccessDenial)
        let notDenied = others.map(LoggerStartupDiagnostics.isAccessDenial)
        // Then
        XCTAssertEqual(denied, [true, true])
        XCTAssertEqual(notDenied, [false, false, false])
    }
    func testDecodeFailureDoesNotIncludeRecordValues() throws {
        // Given
        struct Frame: Decodable { let time: String }
        let record = Data("{\"time\":123,\"private\":\"secret\"}".utf8)
        do {
            // When
            _ = try JSONDecoder().decode(Frame.self, from: record)
            XCTFail("Expected type mismatch")
        } catch {
            // Then
            XCTAssertEqual(LoggerStartupDiagnostics.schemaFailure(error), "Unexpected field type: time")
        }
    }
}
