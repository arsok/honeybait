import Foundation

public enum MenuBarGlyph {
    public static let size: Double = 18
    /// Edges sit at .25 and .75 points, so a 1.5 pt stroke covers whole pixels at 2×.
    public static let lineWidth: Double = 1.5
    /// SVG coordinates: y points down.
    public static let pathData = "M12.25 6.75 L4.75 6.75 C3.65 6.75 2.75 7.65 2.75 8.75 L2.75 15.25 C2.75 16.35 3.65 17.25 4.75 17.25 L13.25 17.25 C14.35 17.25 15.25 16.35 15.25 15.25 L15.25 9.75 L12.25 6.75 Z M12.25 6.75 L12.25 8.85 C12.25 9.35 12.65 9.75 13.15 9.75 L15.25 9.75"
    public static let hookData = "M10 3.3 L10 10.5 C10 11.99 8.79 13.2 7.3 13.2 C5.81 13.2 4.6 11.99 4.6 10.5 C4.6 9.34 5.32 8.85 5.67 8.4 C6.15 9.55 6.1 10.15 6.1 10.5 C6.1 11.16 6.64 11.7 7.3 11.7 C7.96 11.7 8.5 11.16 8.5 10.5 L8.5 3.3 Z"
    /// Clears this much page around the hook, so the two shapes stay apart.
    public static let halo: Double = 0.8
    public static let bead = (x: 9.25, y: 2.15, radius: 1.55)

    public enum Command: Equatable, Sendable {
        case move(x: Double, y: Double)
        case line(x: Double, y: Double)
        case curve(x1: Double, y1: Double, x2: Double, y2: Double, x: Double, y: Double)
        case close
    }

    public struct ParseError: Error, Equatable {
        public let token: String
    }

    /// Parses absolute M, L, C and Z commands; a letter can touch its first number ("M6.2").
    public static func commands(_ data: String = pathData) throws -> [Command] {
        var spaced = ""
        for character in data {
            if "MLCZ".contains(character) { spaced += " \(character) " }
            else if character == "," || character.isNewline { spaced += " " }
            else { spaced.append(character) }
        }
        let tokens = spaced.split(separator: " ").map(String.init)
        var index = 0
        func numbers(_ count: Int) throws -> [Double] {
            var values: [Double] = []
            for _ in 0..<count {
                guard index < tokens.count, let value = Double(tokens[index]), value.isFinite else {
                    throw ParseError(token: index < tokens.count ? tokens[index] : "<end>")
                }
                values.append(value)
                index += 1
            }
            return values
        }
        var result: [Command] = []
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            switch token {
            case "M":
                let v = try numbers(2)
                result.append(.move(x: v[0], y: v[1]))
            case "L":
                let v = try numbers(2)
                result.append(.line(x: v[0], y: v[1]))
            case "C":
                let v = try numbers(6)
                result.append(.curve(x1: v[0], y1: v[1], x2: v[2], y2: v[3], x: v[4], y: v[5]))
            case "Z":
                result.append(.close)
            default:
                throw ParseError(token: token)
            }
        }
        guard case .move = result.first else { throw ParseError(token: tokens.first ?? "<empty>") }
        return result
    }
}
