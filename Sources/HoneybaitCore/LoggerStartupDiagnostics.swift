import Foundation

/// Diagnoses startup without printing raw event records or any file paths.
public enum LoggerStartupDiagnostics {
    public static func isAccessDenial(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("err_not_permitted") ||
            text.contains("requires full disk access") ||
            text.contains("needs tcc full disk access") ||
            text.contains("not permitted to create an es client")
    }

    public static func schemaFailure(_ error: Error) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map(\.stringValue).joined(separator: ".")
        }
        switch error {
        case DecodingError.keyNotFound(let key, let context):
            return "Missing field: " + [path(context), key.stringValue].filter { !$0.isEmpty }.joined(separator: ".")
        case DecodingError.typeMismatch(_, let context):
            return "Unexpected field type: " + path(context)
        case DecodingError.valueNotFound(_, let context):
            return "Missing value: " + path(context)
        case DecodingError.dataCorrupted(let context):
            return "Invalid JSON value: " + path(context)
        default:
            return "Unsupported event data"
        }
    }
}
