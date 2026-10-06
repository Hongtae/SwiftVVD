import Foundation
import XCTest
import VVD
@testable import VUI

final class RBClipFactoryTests: XCTestCase {
    private typealias PrimitiveClip = RBDisplayList.GenericClip<RBCoverage.Primitive>
    private typealias PathClip = RBDisplayList.GenericClip<RBCoverage.Path>
    private typealias StrokeClip = RBDisplayList.GenericClip<RBCoverage.Stroke<RBCoverage.StrokeablePath>>
    private struct CoverageFields: Decodable {
        let fields: [UInt32]
        let options: [UInt8]
    }
    private struct ClipFields: Decodable {
        let kind: String
        let bounds: [UInt32]
        let transform: [Double]
        let flags, mode: UInt8
        let alpha: UInt32
        let fields, rectangle, widthPhase, dash: [UInt32]?
        let options: [UInt8]?
        let rule, aliasing: UInt8?
        let scalar, miter: UInt32?
        let coverageTransform: [Double]?
    }
    private struct ItemFields: Decodable {
        let coverage: CoverageFields
        let transform: [Double]
        let alpha: UInt16
        let clip: ClipFields?
    }
    private struct Row: Decodable {
        let factory: ClipFields
        let owned: [ClipFields?]
        let items: [ItemFields]
    }
    private final class Completion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }

    private func fixture() throws -> [Row] {
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: Self.records)))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Row].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func matrix(_ value: VUI.CGAffineTransform) -> [Double] {
        [value.a, value.b, value.c, value.d, value.tx, value.ty].map(Double.init)
    }
    private func rectangle(_ value: RBRect) -> [UInt32] {
        [value.origin.x, value.origin.y, value.size.x, value.size.y].map(\.bitPattern)
    }
    private func check(_ coverage: RBCoverage.Primitive, fields: [UInt32], options: [UInt8],
                       file: StaticString = #filePath, line: UInt = #line) {
        let values = rectangle(coverage.rect) + [coverage.cornerRadii.x, coverage.cornerRadii.y,
            coverage.cornerRadii.z, coverage.cornerRadii.w, coverage.aspect, coverage.strokeWidth,
            coverage.blurDistance].map(\.bitPattern)
        XCTAssertEqual(values, fields, file: file, line: line)
        XCTAssertEqual([coverage.kind, coverage.mode, coverage.flags], options, file: file, line: line)
    }
    private func check(_ clip: RBDisplayList.Clip, _ expected: ClipFields,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(rectangle(clip.bounds), expected.bounds, file: file, line: line)
        XCTAssertEqual(clip.flags, expected.flags, file: file, line: line)
        XCTAssertEqual(clip.mode, expected.mode, file: file, line: line)
        let transform: VUI.CGAffineTransform
        let alpha: Float
        switch expected.kind {
        case "primitive":
            let value = try XCTUnwrap(clip as? PrimitiveClip, file: file, line: line)
            transform = value.transform
            alpha = value.alpha
            check(value.coverage, fields: expected.fields!, options: expected.options!, file: file, line: line)
        case "path":
            let value = try XCTUnwrap(clip as? PathClip, file: file, line: line)
            transform = value.transform
            alpha = value.alpha
            XCTAssertEqual(value.coverage.rule, expected.rule, file: file, line: line)
            XCTAssertEqual(value.coverage.mode, expected.aliasing, file: file, line: line)
            XCTAssertEqual(value.coverage.scalar.bitPattern, expected.scalar, file: file, line: line)
            XCTAssertEqual(value.coverage.transform.map(matrix), expected.coverageTransform, file: file, line: line)
        default:
            let value = try XCTUnwrap(clip as? StrokeClip, file: file, line: line)
            transform = value.transform
            alpha = value.alpha
            let coverage = value.coverage
            XCTAssertEqual(rectangle(coverage.cachedBounds), expected.rectangle, file: file, line: line)
            let cap: UInt8 = coverage.cap == .round ? 0 : coverage.cap == .square ? 1 : 2
            let join: UInt8 = coverage.join == .miter ? 0 : coverage.join == .round ? 1 : 2
            XCTAssertEqual([coverage.kind, cap, join, coverage.flags, coverage.mode], expected.options, file: file, line: line)
            XCTAssertEqual(coverage.miterLimit.bitPattern, expected.miter, file: file, line: line)
            XCTAssertEqual([coverage.path.width.bitPattern, coverage.path.phase.bitPattern], expected.widthPhase, file: file, line: line)
            XCTAssertEqual(coverage.path.transform.map { matrix($0.pointee) }, expected.coverageTransform, file: file, line: line)
            XCTAssertEqual(coverage.path.dash.map(\.bitPattern), expected.dash, file: file, line: line)
            XCTAssertTrue(coverage.path.path.callbacks is RBPath.NestedCallbacks)
        }
        XCTAssertEqual(matrix(transform).map(\.bitPattern), expected.transform.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(alpha.bitPattern, expected.alpha, file: file, line: line)
    }

    private let viewport = CGRect(x: -128, y: -128, width: 256, height: 256)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func specification(_ scenario: Int) -> Int {
        if scenario < 128 { return scenario }
        let index = scenario - 128
        return 96 + [2, 4, 5, 6][index % 4] + (index / 4 % 2) * 8 + (index / 8) * 16
    }
    private func shape(_ value: Int) -> Path {
        let scenario = specification(value)
        let geometry = scenario & 7
        if geometry == 0 {
            return Path(CGRect(x: 3, y: 4, width: 12, height: 10)).strokedPath(.init(lineWidth: 3))
        }
        if geometry == 1 {
            var line = Path()
            line.move(to: CGPoint(x: 3, y: 4))
            line.addLine(to: CGPoint(x: 17, y: 15))
            return line.strokedPath(.init(lineWidth: 2.5, lineCap: .round))
        }
        var curve = Path()
        curve.move(to: CGPoint(x: 2, y: 3))
        curve.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1))
        curve.addCurve(to: CGPoint(x: 5, y: 18), control1: CGPoint(x: 22, y: 7), control2: CGPoint(x: 4, y: 21))
        curve.closeSubpath()
        if geometry == 7 { return curve }
        let dash: [CGFloat]
        switch geometry {
        case 2, 3: dash = [2.1250001192092896, 3.5]
        case 4: dash = []
        case 5: dash = [2, 3, 4]
        default: dash = (0..<1025).map { $0.isMultiple(of: 2) ? 2.125 : 3.5 }
        }
        let path = curve.strokedPath(.init(lineWidth: 2.123456789, lineCap: .round,
            lineJoin: .bevel, miterLimit: 40000.125, dash: dash, dashPhase: -1.25))
        if geometry == 2 { return path.applying(.init(a: 0, b: 2, c: -2, d: 0, tx: 2, ty: 3)) }
        if geometry == 3 { return path.applying(.init(a: 2, b: 0, c: 0, d: 1, tx: 1, ty: -3)) }
        if geometry == 5 { return path.applying(.init(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: -3)) }
        return path
    }

    func testPublicFactorySelectsTypedClipFamilies() throws {
        let records = try fixture()
        for scenario in 0..<128 {
            let input = specification(scenario)
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: input & 32 == 0 ? 0 : 2))
            var drawing = context(list)
            if input & 1 != 0 {
                drawing.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1.25, tx: 3, ty: -2))
            }
            drawing.clip(to: shape(scenario), style: .init(eoFill: input & 1 != 0,
                antialiased: input & 16 != 0), options: input & 8 == 0 ? [] : .inverse)
            let clip = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip)
            let geometry = input & 7
            let family = input & 32 == 0 || geometry == 3 || geometry == 7 ? "Path" :
                geometry <= 1 ? "Primitive" : "Stroke<VUI.RBCoverage.StrokeablePath>"
            XCTAssertEqual(String(reflecting: type(of: clip)),
                "VUI.RBDisplayList.GenericClip<VUI.RBCoverage.\(family)>", "case \(scenario)")
            try check(clip, records[scenario].factory)
            withExtendedLifetime((drawing, list)) {}
        }
    }
    private func ownedClips(in heap: RBHeap.Storage) -> [RBDisplayList.Clip] {
        heap.withUnsafeMutablePointerToHeader { header in
            var node = header.pointee.head
            var clips: [RBDisplayList.Clip] = []
            while let current = node {
                if current.pointee.kind == .object,
                   let clip = Unmanaged<AnyObject>.fromOpaque(current.pointee.value)
                       .takeUnretainedValue() as? RBDisplayList.Clip { clips.append(clip) }
                node = current.pointee.next
            }
            return clips
        }
    }

    private func check(_ contents: RBMovedDisplayListContents, _ expected: Row, stage: Int) throws -> RBDisplayList.Clip? {
        let owner = try XCTUnwrap(contents.contents)
        let clips = ownedClips(in: owner.heap)
        if let fields = expected.owned[stage] {
            XCTAssertEqual(clips.count, 1)
            try check(try XCTUnwrap(clips.first), fields)
        } else { XCTAssertTrue(clips.isEmpty) }
        let item = try XCTUnwrap(owner.rootLayer.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        let fields = expected.items[stage]
        check(item.coverage, fields: fields.coverage.fields, options: fields.coverage.options)
        XCTAssertEqual(matrix(item.transform).map(\.bitPattern), fields.transform.map(\.bitPattern))
        XCTAssertEqual(item.alpha.bitPattern, fields.alpha)
        if let fields = fields.clip {
            try check(try XCTUnwrap(item.clip?.clip), fields)
            XCTAssertNil(item.clip?.next)
        } else { XCTAssertNil(item.clip) }
        return clips.first
    }

    private func checkIndependentStroke(_ source: RBDisplayList.Clip?, _ destination: RBDisplayList.Clip?,
                                        file: StaticString = #filePath, line: UInt = #line) {
        guard let first = source as? StrokeClip, let second = destination as? StrokeClip else { return }
        XCTAssertTrue(first.coverage.path.path.context === second.coverage.path.path.context, file: file, line: line)
        XCTAssertNotEqual(first.coverage.path.transform, second.coverage.path.transform, file: file, line: line)
        if !first.coverage.path.dash.isEmpty {
            XCTAssertNotEqual(first.coverage.path.dash.baseAddress, second.coverage.path.dash.baseAddress, file: file, line: line)
        }
    }

    func testReceivingAndPruningMatchTypedFieldsAfterSourceRetirement() throws {
        let records = try fixture()
        for scenario in 0..<144 {
            let input = specification(scenario)
            let source = RBDisplayList(viewport: viewport)
            source.builder.setProfile(.init(rawValue: input & 32 == 0 ? 0 : 2))
            let sourceDone = DispatchSemaphore(value: 0)
            source.builder.heap.ownResource(Completion(sourceDone))
            weak var sourceHeap = source.builder.heap
            var drawing = context(source)
            if input & 1 != 0 {
                drawing.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1.25, tx: 3, ty: -2))
            }
            drawing.clip(to: shape(scenario), style: .init(eoFill: input & 1 != 0,
                antialiased: input & 16 != 0), options: input & 8 == 0 ? [] : .inverse)
            drawing.fill(Path(viewport), with: .color(.green))
            if scenario >= 128 { drawing.storage.state.pointee.clip!.clip.flags &= ~4 }
            var original: RBMovedDisplayListContents? = source.moveContents()
            let originalClip = try check(try XCTUnwrap(original), records[scenario], stage: 0)
            let first = RBDisplayList(viewport: viewport)
            first.builder.setProfile(.init(rawValue: input & 64 == 0 ? 0 : 2))
            let firstDone = DispatchSemaphore(value: 0)
            first.builder.heap.ownResource(Completion(firstDone))
            weak var firstHeap = first.builder.heap
            var firstContext = context(first)
            firstContext.concatenate(.init(a: 1.25, b: 0, c: 0, d: 0.75, tx: 0.5, ty: 1))
            original!.draw(in: firstContext)
            var received: RBMovedDisplayListContents? = first.moveContents()
            let firstClip = try check(try XCTUnwrap(received), records[scenario], stage: 1)
            checkIndependentStroke(originalClip, firstClip)
            original = nil
            XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
            for _ in 0..<100 where sourceHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(sourceHeap)
            XCTAssertTrue(originalClip?.isRetired == true)
            let second = RBDisplayList(viewport: viewport)
            let secondDone = DispatchSemaphore(value: 0)
            second.builder.heap.ownResource(Completion(secondDone))
            weak var secondHeap = second.builder.heap
            var secondContext = context(second)
            secondContext.translateBy(x: 0.125, y: -0.25)
            received!.draw(in: secondContext)
            var last: RBMovedDisplayListContents? = second.moveContents()
            let lastClip = try check(try XCTUnwrap(last), records[scenario], stage: 2)
            checkIndependentStroke(firstClip, lastClip)
            received = nil
            XCTAssertEqual(firstDone.wait(timeout: .now() + 5), .success)
            for _ in 0..<100 where firstHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(firstHeap)
            XCTAssertTrue(firstClip == nil || firstClip!.isRetired)
            _ = try check(try XCTUnwrap(last), records[scenario], stage: 2)
            last = nil
            XCTAssertEqual(secondDone.wait(timeout: .now() + 5), .success)
            for _ in 0..<100 where secondHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(secondHeap)
            XCTAssertTrue(lastClip == nil || lastClip!.isRetired)
            withExtendedLifetime((drawing, source, originalClip, first, firstContext, firstClip,
                                  second, secondContext, lastClip)) {}
        }
    }

    func testFactoryWrapperDoesNotLeaseHeapOrRetiredPath() throws {
        let builder = RBDisplayList.Builder()
        let done = DispatchSemaphore(value: 0)
        builder.heap.ownResource(Completion(done))
        weak var heap = builder.heap
        weak var path: Path.PathBox?
        func make() -> RBDisplayList.ClipFactory {
            let shape = shape(4)
            guard case let .path(box) = shape.storage else { preconditionFailure() }
            path = box
            let command = GraphicsContext.DrawingClip(transform: .identity, contents: .path(shape, .init(), []))
            let factory = RBDisplayList.ClipFactory(heap: builder.heap, alpha: 1, mode: 0,
                transform: .identity, prepared: true, command: command)
            factory(RBCoverage.Path(path: shape, style: .init()))
            builder.heap.ownObject(factory.result!)
            return factory
        }
        let factory = make()
        XCTAssertNotNil(path)
        var contents = builder.moveContents()
        withExtendedLifetime(contents) {}
        contents = nil
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        for _ in 0..<100 where heap != nil { Thread.sleep(forTimeInterval: 0.001) }
        XCTAssertNil(heap)
        XCTAssertNil(path)
        XCTAssertTrue(factory.result!.isRetired)
        withExtendedLifetime((builder, factory)) {}
    }

    private static let records = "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"
}
