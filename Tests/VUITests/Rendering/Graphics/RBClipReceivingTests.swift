import Foundation
import XCTest
import VVD
@testable import VUI

final class RBClipReceivingTests: XCTestCase {
    private struct ClipData: Decodable {
        let id: Int
        let primitive, transform, bounds: [Double]
        let alpha: Float
        let mode, flags: UInt8
    }
    private struct NodeData: Decodable {
        let id: Int
        let clip: ClipData
        let bounds: [Double]
        let tagged: Int
    }
    private struct CopyData: Decodable {
        let source, result: [NodeData]
        let receiver: [Double]
        let includeOuter: Bool
        let profile: UInt8
    }
    private struct AppendData: Decodable {
        let clips, result: [NodeData]
        let primitive, transform: [Double]
        let profile: UInt8
    }
    private struct Fixture: Decodable {
        let copies: [CopyData]
        let appends: [AppendData]
    }

    private func fixture() throws -> Fixture {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode(Fixture.self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func rect(_ value: [Double]) -> RBRect {
        .init(origin: SIMD2(Float(value[0]), Float(value[1])),
              size: SIMD2(Float(value[2]), Float(value[3])))
    }

    private func matrix(_ value: [Double]) -> VUI.CGAffineTransform {
        .init(a: value[0], b: value[1], c: value[2], d: value[3], tx: value[4], ty: value[5])
    }

    private func primitive(_ values: [Double]) -> RBCoverage.Primitive {
        var result = RBCoverage.Primitive()
        result.rect = rect(values)
        result.cornerRadii = SIMD4(Float(values[4]), Float(values[5]), Float(values[6]), Float(values[7]))
        result.aspect = Float(values[8])
        result.strokeWidth = Float(values[9])
        result.blurDistance = Float(values[10])
        result.kind = UInt8(values[11])
        result.mode = UInt8(values[12])
        result.flags = UInt8(values[13])
        return result
    }

    private func clip(_ value: ClipData) -> RBDisplayList.GenericClip<RBCoverage.Primitive> {
        let command = GraphicsContext.DrawingClip(transform: matrix(value.transform),
            contents: .path(Path(rect(value.primitive).cgRect),
                            .init(antialiased: value.primitive[12] == 0), []))
        return .init(coverage: primitive(value.primitive), transform: matrix(value.transform),
                     alpha: value.alpha, mode: value.mode, command: command, additionalFlags: value.flags & 4)
    }

    private func nodes(_ values: [NodeData]) -> RBDisplayList.ClipNode? {
        var head: RBDisplayList.ClipNode?
        for value in values.reversed() { head = .init(clip: clip(value.clip), next: head) }
        return head
    }

    private func check(_ head: RBDisplayList.ClipNode?, _ values: [NodeData],
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(head?.count ?? 0, values.count, file: file, line: line)
        var current = head
        for (index, value) in values.enumerated() {
            guard let node = current,
                  let clip = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> else {
                XCTFail("Missing typed clip node", file: file, line: line)
                return
            }
            XCTAssertEqual(node.count, values.count - index, file: file, line: line)
            XCTAssertEqual(node.bounds, rect(value.bounds), file: file, line: line)
            XCTAssertEqual(node.isRectangular, value.tagged != 0, file: file, line: line)
            XCTAssertEqual(clip.bounds, rect(value.clip.bounds), file: file, line: line)
            XCTAssertEqual(clip.coverage, primitive(value.clip.primitive), file: file, line: line)
            let actual = clip.transform, expected = matrix(value.clip.transform)
            for (a, e) in zip([actual.a, actual.b, actual.c, actual.d, actual.tx, actual.ty],
                              [expected.a, expected.b, expected.c, expected.d, expected.tx, expected.ty]) {
                XCTAssertEqual(Double(a).bitPattern, Double(e).bitPattern, file: file, line: line)
            }
            XCTAssertEqual(clip.flags, value.clip.flags, file: file, line: line)
            XCTAssertEqual(clip.alpha, value.clip.alpha, file: file, line: line)
            XCTAssertEqual(clip.mode, value.clip.mode, file: file, line: line)
            current = node.next
        }
        XCTAssertNil(current, file: file, line: line)
    }

    private func item(coverage: RBCoverage.Primitive, transform: VUI.CGAffineTransform = .identity,
                      clip: RBDisplayList.ClipNode?) -> RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        .init(coverage: coverage,
              fill: .init(value: RecordedColor(SIMD4<Float>(0, 0, 1, 0.625), colorSpace: .sRGB)),
              transform: transform, clip: clip)
    }

    func testAllReceivingClipCopiesAndAppendOwnership() throws {
        let rows = try fixture()
        XCTAssertEqual(rows.copies.count, 128)
        XCTAssertEqual(rows.appends.count, 192)
        for row in rows.copies {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: row.profile))
            let source = nodes(row.source)
            let cache = RBDisplayList.CachedTransform(builder: builder, transform: matrix(row.receiver))
            let result = cache.transformClip(source, includeOuter: row.includeOuter)
            check(source, row.source)
            check(result, row.result)
            XCTAssertFalse(result === source)
            XCTAssertTrue(cache.transformClip(source, includeOuter: row.includeOuter) === result)
            var old = source, new = result
            while let first = old, let second = new {
                XCTAssertFalse(first.clip === second.clip)
                old = first.next
                new = second.next
            }
        }
        for row in rows.appends {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: row.profile))
            let source = nodes(row.clips)
            let value = item(coverage: primitive(row.primitive), transform: matrix(row.transform), clip: source)
            let layer = RBDisplayList.Layer()
            builder.draw(value, in: layer)
            XCTAssertTrue(layer.firstItem === value)
            XCTAssertTrue(layer.lastItem === value)
            check(source, row.clips)
            check(value.clip, row.result)
            let kept = Set(row.result.map(\.clip.id))
            var old = source, new = value.clip
            for record in row.clips {
                let node = try XCTUnwrap(old)
                if kept.contains(record.clip.id) {
                    XCTAssertTrue(new?.clip === node.clip)
                    new = new?.next
                }
                old = node.next
            }
            XCTAssertNil(new)
            XCTAssertEqual(value.clip === source, row.clips.map(\.id) == row.result.map(\.id))
        }
    }

    func testOuterSelectionCacheAndEmptyClipPrecedence() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let row = try XCTUnwrap(fixture().copies.first)
        let source = try XCTUnwrap(nodes(row.source))
        let outer = RBDisplayList.ClipNode(clip: source.clip, next: nil)
        let cache = RBDisplayList.CachedTransform(builder: builder, outerClip: outer)
        XCTAssertNil(cache.transformClip(nil, includeOuter: false))
        XCTAssertTrue(cache.transformClip(nil, includeOuter: true) === outer)
        let included = try XCTUnwrap(cache.transformClip(source, includeOuter: true))
        let excluded = try XCTUnwrap(cache.transformClip(source, includeOuter: false))
        XCTAssertFalse(included === excluded)
        XCTAssertTrue(included.clip === excluded.clip, "Per-clip copies survive a chain-key change")
        XCTAssertTrue(cache.transformClip(source, includeOuter: false) === excluded)
        var tail: RBDisplayList.ClipNode? = excluded
        for _ in row.source { tail = tail?.next }
        XCTAssertNil(tail)
        tail = included
        for _ in row.source { tail = tail?.next }
        XCTAssertTrue(tail === outer)
        let value = item(coverage: primitive(row.source[0].clip.primitive), clip: source)
        value.applyTransform(cache, applyingOuterState: false)
        tail = value.clip
        for _ in row.source { tail = tail?.next }
        XCTAssertNil(tail, "An inner copy must not inherit the receiver's outer clip")

        var emptyCoverage = primitive(row.source[0].clip.primitive)
        emptyCoverage.rect = RBRect(.zero)
        let emptyCommand = GraphicsContext.DrawingClip(transform: .identity,
            contents: .path(Path(), .init(), []))
        let empty = RBDisplayList.GenericClip(coverage: emptyCoverage, transform: .identity,
            alpha: 1, mode: 0, command: emptyCommand)
        let first = RBDisplayList.ClipNode(clip: empty, next: source)
        tail = first
        XCTAssertTrue(RBDisplayList.ClipNode.elideAppend(&tail, clip: source.clip))
        XCTAssertTrue(tail === first)
        tail = source
        XCTAssertFalse(RBDisplayList.ClipNode.elideAppend(&tail, clip: empty))
        XCTAssertNil(tail)
        let emptyHead = RBDisplayList.ClipNode(clip: empty, next: source)
        let collapsed = try XCTUnwrap(cache.transformClip(emptyHead, includeOuter: false))
        XCTAssertEqual(collapsed.count, 1)
        XCTAssertEqual(collapsed.commands.count, collapsed.count)
        XCTAssertTrue(collapsed.clip.bounds.isEmpty)
        XCTAssertNil(collapsed.next, "An incoming empty clip replaces the older tail")
    }

    func testAppendReusesOnlyTheWholePreviousClipSequence() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let row = try XCTUnwrap(fixture().appends.last)
        let coverage = primitive(row.primitive), basis = matrix(row.transform)
        let source = try XCTUnwrap(nodes(row.clips))
        let covering = try XCTUnwrap(nodes(try fixture().copies[0].source).flatMap { $0.next?.next?.clip })
        let tail = RBDisplayList.ClipNode(clip: covering, next: nil)
        let head = RBDisplayList.ClipNode(clip: source.clip, next: tail)
        let layer = RBDisplayList.Layer()
        let first = item(coverage: coverage, transform: basis, clip: head)
        builder.draw(first, in: layer)
        let retained = try XCTUnwrap(first.clip)
        XCTAssertNil(retained.next)
        let second = item(coverage: coverage, transform: basis, clip: head)
        builder.draw(second, in: layer)
        XCTAssertTrue(second.clip === retained)
        let third = item(coverage: coverage, transform: basis,
                         clip: .init(clip: source.clip, next: .init(clip: source.clip, next: tail)))
        builder.draw(third, in: layer)
        XCTAssertFalse(third.clip === retained, "Equal first clip alone cannot reuse a shorter chain")
        XCTAssertTrue(third.clip?.next?.clip === source.clip)
        XCTAssertTrue(first.next === second)
        XCTAssertTrue(second.next === third)
    }

    func testPrimitiveClipContainmentModesUseCoverageAndStrictIntersection() throws {
        let row = try XCTUnwrap(fixture().copies.first?.source.first?.clip)
        let coverage = primitive(row.primitive)
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .path(Path(coverage.rect.cgRect), .init(), []))
        let inside = RBRect(CGRect(x: 4, y: 5, width: 1, height: 1))
        let touching = RBRect(CGRect(x: 13.5, y: 5, width: 1, height: 1))
        for alpha: Float in [0, 0.5, 1] {
            let ordinary = RBDisplayList.GenericClip(coverage: coverage, transform: .identity,
                alpha: alpha, mode: 0, command: command)
            let inverse = RBDisplayList.GenericClip(coverage: coverage, transform: .identity,
                alpha: alpha, mode: 1, command: command)
            XCTAssertEqual(ordinary.contains(inside), alpha == 1)
            XCTAssertEqual(inverse.contains(inside), alpha == 0)
            XCTAssertTrue(inverse.contains(touching), "Touching edges have no intersection")
            XCTAssertFalse(ordinary.contains(touching))
        }
        let negative = RBRect(CGRect(x: 6, y: 7, width: -2, height: -2))
        XCTAssertTrue(negative.intersects(inside))
        XCTAssertFalse(negative.intersects(touching))
        XCTAssertFalse(negative.intersects(RBRect(CGRect(x: 5, y: 6, width: 0, height: 2))))
    }

    private let records = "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"
}
