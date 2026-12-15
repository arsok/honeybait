import XCTest
@testable import honeybaitcore

final class MenuBarGlyphTests: XCTestCase {
    private func points(_ commands: [MenuBarGlyph.Command]) -> [(x: Double, y: Double)] {
        commands.flatMap { command -> [(x: Double, y: Double)] in
            switch command {
            case let .move(x, y), let .line(x, y): return [(x, y)]
            case let .curve(x1, y1, x2, y2, x, y): return [(x1, y1), (x2, y2), (x, y)]
            case .close: return []
            }
        }
    }

    private func lines(_ commands: [MenuBarGlyph.Command]) -> [(from: (x: Double, y: Double), to: (x: Double, y: Double))] {
        var current: (x: Double, y: Double)?, result: [(from: (x: Double, y: Double), to: (x: Double, y: Double))] = []
        for command in commands {
            switch command {
            case let .move(x, y): current = (x, y)
            case let .line(x, y):
                if let start = current { result.append((start, (x, y))) }
                current = (x, y)
            case let .curve(_, _, _, _, x, y): current = (x, y)
            case .close: break
            }
        }
        return result
    }

    func testGlyphParsesAndStaysInsideItsCanvas() throws {
        // Given
        func count(_ commands: [MenuBarGlyph.Command], _ match: (MenuBarGlyph.Command) -> Bool) -> Int {
            commands.filter(match).count
        }
        let isMove: (MenuBarGlyph.Command) -> Bool = { if case .move = $0 { return true }; return false }
        let inset = MenuBarGlyph.lineWidth / 2, bead = MenuBarGlyph.bead
        // When
        let page = try MenuBarGlyph.commands(), hook = try MenuBarGlyph.commands(MenuBarGlyph.hookData)
        // Then
        XCTAssertEqual(count(page, isMove), 2)
        XCTAssertEqual(count(page) { $0 == .close }, 1)
        XCTAssertEqual(count(hook, isMove), 1)
        XCTAssertEqual(hook.last, .close)
        XCTAssertEqual(count(hook) { $0 == .close }, 1)
        for point in points(page) {
            XCTAssertTrue(point.x - inset >= 0 && point.y - inset >= 0, "\(point)")
            XCTAssertTrue(point.x + inset <= MenuBarGlyph.size && point.y + inset <= MenuBarGlyph.size, "\(point)")
        }
        for point in points(hook) {
            XCTAssertTrue(point.x >= 0 && point.y >= 0 && point.x <= MenuBarGlyph.size && point.y <= MenuBarGlyph.size, "\(point)")
        }
        XCTAssertGreaterThanOrEqual(bead.y - bead.radius, 0.5)
        XCTAssertLessThanOrEqual(bead.x + bead.radius, MenuBarGlyph.size)
    }

    func testGlyphIsMenuBarSizedAndPixelAligned() throws {
        // Given
        let page = try MenuBarGlyph.commands(), hook = try MenuBarGlyph.commands(MenuBarGlyph.hookData)
        // When
        let pageLines = lines(page), hookLines = lines(hook)
        // Then
        XCTAssertEqual(MenuBarGlyph.size, 18)
        XCTAssertEqual(MenuBarGlyph.lineWidth, 1.5)
        XCTAssertEqual(MenuBarGlyph.halo, 0.8)
        var edges = 0
        for line in pageLines {
            for (start, end) in [(line.from.x, line.to.x), (line.from.y, line.to.y)] where start == end {
                edges += 1
                for side in [start - MenuBarGlyph.lineWidth / 2, start + MenuBarGlyph.lineWidth / 2] {
                    XCTAssertEqual((side * 2).rounded(), side * 2, "\(line)")
                }
            }
        }
        XCTAssertEqual(edges, 6)
        var shaftSides: [Double] = []
        for line in hookLines where line.from.x == line.to.x {
            shaftSides.append(line.from.x)
            XCTAssertEqual((line.from.x * 2).rounded(), line.from.x * 2, "\(line)")
        }
        XCTAssertEqual(shaftSides.count, 2)
        XCTAssertEqual(abs(shaftSides[0] - shaftSides[1]), 1.5)
    }

    func testFishhookPiercesThePageFromItsBead() throws {
        // Given
        let page = try MenuBarGlyph.commands(), hook = try MenuBarGlyph.commands(MenuBarGlyph.hookData)
        let stroke = MenuBarGlyph.lineWidth / 2, halo = MenuBarGlyph.halo, bead = MenuBarGlyph.bead
        // When
        let pagePoints = points(page)
        let top = pagePoints.map(\.y).min()!, bottom = pagePoints.map(\.y).max()!
        let left = pagePoints.map(\.x).min()!, right = pagePoints.map(\.x).max()!
        guard case let .move(foldX, foldY)? = page.last(where: { if case .move = $0 { return true }; return false }) else {
            return XCTFail("The crease is the second subpath")
        }
        guard case let .move(shaftRight, shaftTop)? = hook.first,
              case let .line(_, bendTop)? = hook.dropFirst().first,
              case let .line(shaftLeft, shaftEnd)? = hook.dropLast().last else {
            return XCTFail("The hook starts and ends with its shaft")
        }
        let hookPoints = points(hook)
        let arm = hookPoints.filter { $0.x < shaftLeft - 1 }
        let tip = arm.min { $0.y < $1.y }!
        // Then
        XCTAssertEqual([top, bottom, left, right], [6.75, 17.25, 2.75, 15.25])
        XCTAssertEqual(foldY, top)
        XCTAssertEqual(shaftEnd, shaftTop)
        XCTAssertEqual((shaftLeft + shaftRight) / 2, bead.x)
        XCTAssertLessThan(bead.y, shaftTop)
        XCTAssertGreaterThan(bead.y + bead.radius, shaftTop)
        XCTAssertGreaterThan(bead.radius * 2, shaftRight - shaftLeft)
        XCTAssertLessThanOrEqual(bead.y + bead.radius + 1.5, top - stroke)
        XCTAssertGreaterThan(bendTop, top + stroke)
        XCTAssertGreaterThanOrEqual(foldX - (shaftRight + halo), 1.25)
        XCTAssertGreaterThan(hookPoints.map(\.x).min()! - halo, left + stroke)
        XCTAssertLessThanOrEqual(hookPoints.map(\.y).max()! + halo + 2, bottom - stroke)
        XCTAssertGreaterThan(tip.y - halo, top + stroke)
        XCTAssertLessThan(tip.y, bendTop)
    }

    func testAttachedLettersAndRejection() throws {
        // Given
        let attached = "M1 2L3,4Z", rejected = ["M1 2 Q3 4 5 6", "L1 2", "M1"]
        // When
        let parsed = try MenuBarGlyph.commands(attached)
        // Then
        XCTAssertEqual(parsed, [.move(x: 1, y: 2), .line(x: 3, y: 4), .close])
        for path in rejected {
            XCTAssertThrowsError(try MenuBarGlyph.commands(path))
        }
    }
}
