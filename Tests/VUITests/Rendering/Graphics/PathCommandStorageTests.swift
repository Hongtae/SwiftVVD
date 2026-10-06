import Foundation
import VVD
import XCTest
@testable import VUI

private func scalar(_ value: CGFloat) -> String {
    String(Double(value).bitPattern, radix: 16)
}

private func point(_ value: CGPoint) -> [String] {
    [scalar(value.x), scalar(value.y)]
}

private func observation(_ id: String, _ path: Path) -> [String: Any] {
    let storage = Mirror(reflecting: path).children
        .first { $0.label == "storage" }!.value
    let active = Mirror(reflecting: storage).children.first
    let storageName = active?.label ?? "empty"
    var elements: [[String: Any]] = []
    path.forEach { element in
        switch element {
        case let .move(to):
            elements.append(["kind": "move", "points": [point(to)]])
        case let .line(to):
            elements.append(["kind": "line", "points": [point(to)]])
        case let .quadCurve(to, control):
            elements.append(["kind": "quad", "points": [point(to), point(control)]])
        case let .curve(to, control1, control2):
            elements.append(["kind": "cubic", "points": [point(to), point(control1), point(control2)]])
        case .closeSubpath:
            elements.append(["kind": "close", "points": []])
        }
    }
    let rect = path.boundingRect
    return ["id": id, "storage": storageName, "elements": elements,
            "current": path.currentPoint.map(point) ?? [],
            "bounds": [scalar(rect.origin.x), scalar(rect.origin.y),
                       scalar(rect.size.width), scalar(rect.size.height)]]
}

final class PathCommandStorageTests: XCTestCase {
    private func references() throws -> [[String: Any]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_command_storage", withExtension: "zst"))
        let compressed = try Data(contentsOf: url)
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: output, algorithm: .zstd) else {
            throw NSError(domain: "PathCommandStorageTests", code: 1)
        }
        let data = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    func testUntrimmedCommandProjectionAndCurrentPoint() throws {
        let expected = try references()
        let actual = observations()
        XCTAssertEqual(actual.count, 234)
        XCTAssertEqual(expected.count, actual.count)
        for (actual, expected) in zip(actual, expected) {
            let id = actual["id"] as! String
            XCTAssertEqual(id, expected["id"] as? String)
            // Partial trimming has its own geometry consumer.
            if id == "trim.partial" { continue }
            XCTAssertEqual(actual["elements"] as? NSArray, expected["elements"] as? NSArray, id)
            XCTAssertEqual(actual["current"] as? NSArray, expected["current"] as? NSArray, id)
        }
    }

    func testCachedBoundsForUntrimmedCommands() throws {
        let expected = try references()
        let actual = observations()
        XCTAssertEqual(expected.count, actual.count)
        for (actual, expected) in zip(actual, expected) {
            let id = actual["id"] as! String
            if id == "trim.partial" { continue }
            XCTAssertEqual(actual["bounds"] as? NSArray, expected["bounds"] as? NSArray, id)
        }
    }

    func testDefaultRoundedConstructorStyleIsContinuous() {
        let rect = CGRect(x: 3, y: 4, width: 23, height: 19)
        XCTAssertEqual(Path(roundedRect: rect, cornerRadius: 3),
                       Path(roundedRect: rect, cornerRadius: 3, style: .continuous))
        XCTAssertEqual(Path(roundedRect: rect, cornerSize: CGSize(width: 3, height: 4)),
                       Path(roundedRect: rect, cornerSize: CGSize(width: 3, height: 4), style: .continuous))
        var defaultStyle = Path()
        defaultStyle.move(to: .zero)
        var explicitStyle = defaultStyle
        defaultStyle.addRoundedRect(in: rect, cornerSize: CGSize(width: 3, height: 4))
        explicitStyle.addRoundedRect(in: rect, cornerSize: CGSize(width: 3, height: 4), style: .continuous)
        XCTAssertEqual(defaultStyle, explicitStyle)
    }

    func testBoundsCacheInvalidationPreservesSharedSource() throws {
        var source = Path()
        source.move(to: CGPoint(x: 1, y: 2))
        source.addLine(to: CGPoint(x: 3, y: 4))
        let original = source.boundingRect
        guard case .path(let sourceBox) = source.storage else {
            return XCTFail("Expected buffer storage")
        }
        XCTAssertEqual(sourceBox.cachedBounds.withLock { $0 }, original)
        var copy = source
        copy.addLine(to: CGPoint(x: 10, y: 20))
        guard case .path(let copyBox) = copy.storage else {
            return XCTFail("Expected buffer storage")
        }
        XCTAssertFalse(sourceBox === copyBox)
        XCTAssertNil(copyBox.cachedBounds.withLock { $0 })
        XCTAssertEqual(copy.boundingRect, CGRect(x: 1, y: 2, width: 9, height: 18))
        XCTAssertEqual(source.boundingRect, original)
        XCTAssertEqual(sourceBox.cachedBounds.withLock { $0 }, original)
    }

    func testSinglePrimitiveReturnsBoundsWithoutPopulatingCache() {
        var path = Path(ellipseIn: CGRect(x: 3.5, y: 4.25, width: 12.5, height: 20.25))
        path.closeSubpath()
        guard case .path(let box) = path.storage else {
            return XCTFail("Expected buffer storage")
        }
        XCTAssertTrue(box.data.isSingleCommand)
        XCTAssertEqual(path.boundingRect, CGRect(x: 3.5, y: 4.25, width: 12.5, height: 20.25))
        XCTAssertNil(box.cachedBounds.withLock { $0 })
    }

    private func observations() -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let values: [CGFloat] = [4.968220338983051, .pi, 1 + 1 / 33_554_432,
                                 -1 - 1 / 33_554_432, 1e-20, 1e20]
        let maps: [(String, CGAffineTransform)] = [
            ("identity", .identity),
            ("translation", .init(translationX: 3.125 + 1 / 59, y: -2.75 + 1 / 59)),
            ("scale", .init(scaleX: -0.31, y: 1.625)),
            ("shear", .init(a: 0.91, b: -0.37, c: 0.625, d: 1.11,
                            tx: 0.3, ty: -0.2))
        ]
        for (index, value) in values.enumerated() {
            let p0 = CGPoint(x: value, y: -value)
            let p1 = CGPoint(x: value + 18.125, y: value + 7.375)
            let p2 = CGPoint(x: value - 3.625, y: value + 11.75)
            let p3 = CGPoint(x: value + 5.25, y: value - 4.125)
            var path = Path()
            path.move(to: p0)
            rows.append(observation("\(index).move", path))
            path.addLine(to: p1)
            rows.append(observation("\(index).line", path))
            path.addQuadCurve(to: p2, control: p3)
            rows.append(observation("\(index).quad", path))
            path.addCurve(to: p3, control1: p1, control2: p2)
            rows.append(observation("\(index).cubic", path))
            path.closeSubpath()
            rows.append(observation("\(index).close", path))

            var lines = Path()
            lines.addLines([p0, p1, p2, p3])
            rows.append(observation("\(index).bulkLines", lines))
            var duplicate = path
            duplicate.move(to: p2)
            rows.append(observation("\(index).cowSource", path))
            rows.append(observation("\(index).cowMutation", duplicate))

            for (name, map) in maps {
                rows.append(observation("\(index).bufferApplying.\(name)", path.applying(map)))
                var destination = Path()
                destination.move(to: p3)
                destination.addPath(path, transform: map)
                rows.append(observation("\(index).bufferAppend.\(name)", destination))
            }
        }

        let rect = CGRect(x: 4.968220338983051, y: 2.718281828459045,
                          width: 13.123456789, height: 17.987654321)
        let shapes: [(String, Path)] = [
            ("rect", Path(rect)), ("ellipse", Path(ellipseIn: rect)),
            ("rounded", Path(roundedRect: rect, cornerRadius: 3.141592653589793)),
            ("continuous", Path(roundedRect: rect, cornerRadius: 3.141592653589793,
                                style: .continuous))
        ]
        for (name, source) in shapes {
            rows.append(observation("shape.\(name).specialized", source))
            var closed = source
            closed.closeSubpath()
            rows.append(observation("shape.\(name).promoteClose", closed))
            var moved = source
            moved.move(to: CGPoint(x: .pi, y: -.pi))
            rows.append(observation("shape.\(name).promoteMove", moved))
            for (mapName, map) in maps {
                rows.append(observation("shape.\(name).applying.\(mapName)", source.applying(map)))
                var destination = Path()
                destination.move(to: CGPoint(x: -1.125, y: 1.375))
                destination.addPath(source, transform: map)
                rows.append(observation("shape.\(name).append.\(mapName)", destination))
            }
        }
        let tolerance = CGFloat(Float(1e-5))
        let scalarInputs: [CGPoint] = [
            CGPoint(x: 32767, y: 0),
            CGPoint(x: CGFloat(32767).nextDown, y: .pi),
            CGPoint(x: CGFloat(32767).nextUp, y: .pi),
            CGPoint(x: -32767, y: 0),
            CGPoint(x: CGFloat(-32767).nextDown, y: .pi),
            CGPoint(x: tolerance.nextDown, y: 0),
            CGPoint(x: tolerance, y: 0),
            CGPoint(x: tolerance.nextUp, y: 0),
            CGPoint(x: -tolerance, y: 0),
            CGPoint(x: -tolerance.nextUp, y: 0),
            CGPoint(x: 1e20, y: .pi)
        ]
        for (index, input) in scalarInputs.enumerated() {
            var path = Path()
            path.move(to: input)
            rows.append(observation("mixed.\(index).move", path))
            let control = CGPoint(x: .pi, y: -.pi)
            path.addQuadCurve(to: input, control: control)
            rows.append(observation("mixed.\(index).quad", path))
        }
        var trimSource = Path()
        trimSource.move(to: .zero)
        trimSource.addLine(to: CGPoint(x: 10, y: 0))
        trimSource.addQuadCurve(to: CGPoint(x: 20, y: 0), control: CGPoint(x: 15, y: 0))
        trimSource.addCurve(to: CGPoint(x: 30, y: 0),
                            control1: CGPoint(x: 20.0 + 10.0 / 3.0, y: 0),
                            control2: CGPoint(x: 20.0 + 20.0 / 3.0, y: 0))
        trimSource.closeSubpath()
        trimSource.move(to: CGPoint(x: 100, y: 0))
        trimSource.addLine(to: CGPoint(x: 110, y: 0))
        rows.append(observation("trim.source", trimSource))
        rows.append(observation("trim.partial", trimSource.trimmedPath(from: 0.125, to: 0.875)))

        let replayRect = CGRect(x: 2, y: 4, width: 12, height: 20)
        let replayMap = CGAffineTransform(a: 0, b: -2, c: 3, d: 0, tx: 7, ty: -11)
        let replayShapes = [("rect", Path(replayRect)),
                            ("ellipse", Path(ellipseIn: replayRect)),
                            ("rounded", Path(roundedRect: replayRect,
                                             cornerSize: CGSize(width: 4, height: 7), style: .circular))]
        for (name, source) in replayShapes {
            func base() -> Path {
                var path = Path()
                path.move(to: CGPoint(x: -2, y: -3))
                path.addLine(to: CGPoint(x: -1, y: -1))
                return path
            }
            var appended = base()
            appended.addPath(source, transform: replayMap)
            rows.append(observation("replay.\(name).append", appended))
            var replay = base()
            source.forEach { element in
                switch element {
                case let .move(to): replay.move(to: to.applying(replayMap))
                case let .line(to): replay.addLine(to: to.applying(replayMap))
                case let .quadCurve(to, control):
                    replay.addQuadCurve(to: to.applying(replayMap), control: control.applying(replayMap))
                case let .curve(to, control1, control2):
                    replay.addCurve(to: to.applying(replayMap), control1: control1.applying(replayMap),
                                    control2: control2.applying(replayMap))
                case .closeSubpath: replay.closeSubpath()
                }
            }
            rows.append(observation("replay.\(name).scalar", replay))
        }
        let commandRects = [
            CGRect(x: 2, y: -4, width: 12, height: 20),
            rect,
            CGRect(x: 40000, y: .pi, width: 12.125, height: 20.375)
        ]
        let commandMaps: [(String, CGAffineTransform)] = [
            ("identity", .identity),
            ("integer", replayMap),
            ("fractional", maps[3].1),
            ("wide", .init(a: 1, b: 0, c: 0, d: 1, tx: 40000, ty: .pi)),
            ("nearIdentity", .init(a: 1.000001, b: 0, c: 0, d: 1, tx: 0, ty: 0))
        ]
        for (rectIndex, commandRect) in commandRects.enumerated() {
            for (mapName, commandMap) in commandMaps {
                var ellipse = Path()
                ellipse.move(to: .zero)
                ellipse.addEllipse(in: commandRect, transform: commandMap)
                rows.append(observation("command.\(rectIndex).ellipse.\(mapName)", ellipse))
                var rounded = Path()
                rounded.move(to: .zero)
                rounded.addRoundedRect(in: commandRect,
                                       cornerSize: CGSize(width: CGFloat.pi, height: 40000),
                                       style: .circular, transform: commandMap)
                rows.append(observation("command.\(rectIndex).rounded.\(mapName)", rounded))
            }
        }
        var commandSource = Path()
        commandSource.move(to: CGPoint(x: .pi, y: -.pi))
        commandSource.addLine(to: CGPoint(x: 12.125, y: 20.375))
        for (mapName, commandMap) in commandMaps {
            let mapped = commandSource.applying(commandMap)
            rows.append(observation("command.buffer.\(mapName)", mapped))
            rows.append(observation("command.nested.\(mapName)", mapped.applying(maps[3].1)))
        }
        let preparedRects = [rect, CGRect(x: 2, y: -4, width: 12, height: 20),
                             CGRect(x: 19.125, y: 23.375, width: -13.625, height: -17.875)]
        for (index, preparedRect) in preparedRects.enumerated() {
            let corners = [CGSize(width: abs(preparedRect.width) * 0.48,
                                  height: abs(preparedRect.height) * 0.48),
                           CGSize(width: abs(preparedRect.width) * 0.49, height: 1.125)]
            for (corner, size) in corners.enumerated() {
                for (styleName, style) in [("circular", RoundedCornerStyle.circular),
                                            ("continuous", RoundedCornerStyle.continuous)] {
                    for (mapName, map) in [maps[0], maps[3]] {
                        var path = Path()
                        path.move(to: .zero)
                        path.addRoundedRect(in: preparedRect, cornerSize: size,
                                            style: style, transform: map)
                        rows.append(observation("prepared.\(index).\(corner).\(styleName).\(mapName)", path))
                    }
                }
            }
        }
        return rows
    }
}
