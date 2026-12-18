import Foundation
import XCTest
@testable import VUI

final class RBPathViewTests: XCTestCase {
    func testStandaloneShapesEmitTheSameElementsAsBorrowedCommands() {
        let radii = RectangleCornerRadii(topLeading: 1.2, bottomLeading: 11,
                                         bottomTrailing: 0, topTrailing: 18.125)
        let size = CGSize(width: 3.75, height: 1.1)
        for width: CGFloat in [17.125, -17.125] {
            for height: CGFloat in [9.25, -9.25] {
                let rect = CGRect(x: 0.1, y: -3.2, width: width, height: height)
                var paths = [Path(rect), Path(ellipseIn: rect)]
                for style in [RoundedCornerStyle.circular, .continuous] {
                    paths.append(Path(roundedRect: rect, cornerRadius: 2.1, style: style))
                    paths.append(Path(roundedRect: rect, cornerSize: size, style: style))
                    paths.append(Path(roundedRect: rect, cornerRadii: radii, style: style))
                }
                for path in paths {
                    var emitted: [Path.Element] = []
                    var mapped: [Path.Element] = []
                    path.forEach { emitted.append($0) }
                    path.withRBPath { source in
                        source.forEach { mapped.append($0) }
                    }
                    XCTAssertFalse(mapped.isEmpty)
                    XCTAssertEqual(emitted, mapped)
                }
            }
        }
    }

    func testSingleElementEllipseOwnsPrimitiveArgumentsAndSharesCallbacks() throws {
        let empty = RBPath.ellipse(.null)
        XCTAssertNil(empty.context)
        XCTAssertNil(empty.singleCommand)
        let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
        var source = RBPath.ellipse(rect)
        weak var owner = source.context
        XCTAssertTrue(owner is RBPath.SingleElementPath<RBPath.EllipseArgs>.Info)
        var copy = source
        let other = RBPath.ellipse(CGRect(x: 8, y: 10, width: 32, height: 28))
        XCTAssertTrue(source.callbacks === other.callbacks)
        XCTAssertFalse(source.context === other.context)
        var commands: [Path.PathData.Command] = []
        source.applyCommands { commands.append($0); return true }
        XCTAssertEqual(commands, [.primitive(kind: 7, arguments: [4,5,16,14], matrix: nil)])
        source.release()
        XCTAssertNotNil(owner)
        XCTAssertEqual(copy.boundingRect, rect)
        var elements: [Path.Element] = []
        copy.forEach { elements.append($0) }
        var expected: [Path.Element] = []
        Path(ellipseIn: rect).forEach { expected.append($0) }
        XCTAssertEqual(elements, expected)
        copy.release()
        XCTAssertNil(owner)
    }

    private func curve() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1))
        path.addCurve(to: CGPoint(x: 5, y: 18), control1: CGPoint(x: 22, y: 7),
                      control2: CGPoint(x: 4, y: 21))
        path.closeSubpath()
        return path
    }

    private let interior: [Path.Element] = [
        .move(to: CGPoint(x: 2, y: 3)),
        .quadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1)),
        .curve(to: CGPoint(x: 5, y: 18), control1: CGPoint(x: 22, y: 7),
               control2: CGPoint(x: 4, y: 21)),
        .closeSubpath
    ]

    func testNestedViewsRetainCompleteSourceAndShareCallbackMetadata() throws {
        let bases: [CGAffineTransform] = [.identity,
            .init(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: -3),
            .init(a: 0, b: 2, c: -2, d: 0, tx: 2, ty: 3)]
        var tables: [Int: RBPath.Callbacks] = [:]
        for basis in bases {
            for count in [0, 3, 1025, 4101] {
                var source = curve()
                weak var original: Path.PathBox?
                if case .path(let box) = source.storage { original = box }
                var path = source.strokedPath(.init(lineWidth: 3,
                    dash: (0..<count).map { $0.isMultiple(of: 2) ? 2.125 : 3.5 }))
                    .applying(basis)
                source = Path()
                XCTAssertNil(original)
                var coverage = RBCoverage.Path(path: path, style: .init())
                weak var owner = coverage.path.context
                let commands = try XCTUnwrap(owner as? Path.PathBox).data.commands
                let depth = basis.isIdentity ? 1 : 2
                var nested = coverage.path.nested()
                if depth == 2 { nested = nested.nested() }
                XCTAssertTrue(nested.context === owner)
                XCTAssertEqual((nested.context as? Path.PathBox)?.data.commands, commands)
                let table = try XCTUnwrap(nested.callbacks as? RBPath.NestedCallbacks)
                XCTAssertEqual(table.depth, depth)
                XCTAssertTrue(table.base === coverage.path.callbacks)
                if let previous = tables[depth] { XCTAssertTrue(table === previous) }
                tables[depth] = table
                var received: [Path.Element] = []
                nested.forEach { received.append($0) }
                XCTAssertEqual(received, interior)
                path.addLine(to: CGPoint(x: 80, y: 90))
                if case .path(let copy) = path.storage { XCTAssertFalse(copy === owner) }
                XCTAssertEqual((nested.context as? Path.PathBox)?.data.commands, commands)
                path = Path()
                coverage.destroy()
                XCTAssertNotNil(owner)
                nested.release()
                XCTAssertNil(owner)
            }
        }
        XCTAssertEqual(tables.count, 2)
    }

    func testBorrowedStorageUsesSeparateNestedTablesAndSynchronousMap() throws {
        let path = curve().strokedPath(.init(lineWidth: 3))
            .applying(.init(a: 2, b: 0, c: 0, d: 2, tx: 1, ty: -3))
        let retained = RBCoverage.Path(path: path, style: .init()).path.nested().nested()
        let box = try XCTUnwrap(retained.context as? Path.PathBox)
        RBPath.withStorage(box.data) { borrowed in
            XCTAssertNil(borrowed.context)
            let nested = borrowed.nested().nested()
            XCTAssertFalse(nested.callbacks === retained.callbacks)
            let consumer = Consumer()
            nested.map(to: consumer)
            XCTAssertEqual(consumer.elements, interior)
            XCTAssertEqual(consumer.finishes, 1)
            XCTAssertEqual(box.data.commands.count, 8)
        }
        // Selecting the affine's interior retains the deeper stroke scope.
        let original = curve().strokedPath(.init(lineWidth: 3))
        var expected: [Path.Element] = []
        original.forEach { expected.append($0) }
        var received: [Path.Element] = []
        RBCoverage.Path(path: path, style: .init()).path.nested().forEach { received.append($0) }
        XCTAssertEqual(received, expected)
    }

    func testItemCopiesReleaseSourceBeforeHeapRetirement() throws {
        // This checks Path coverage retirement; typed Stroke ownership has its
        // own receiving-Heap contract and is not asserted by this guard.
        var path = curve().strokedPath(.init(lineWidth: 3))
        let source = RBDisplayList.GenericItem(coverage: RBCoverage.Path(path: path, style: .init()),
            fill: RBFill.Color(value: .init(SIMD4(0.3, 0.5, 0.7, 0.8), colorSpace: .sRGB)),
            transform: .identity, clip: nil)
        weak var owner = source.coverage.path.context
        path = Path()
        let builder = RBDisplayList.Builder()
        let copy = try XCTUnwrap(source.copy(using: builder) as?
            RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>)
        XCTAssertTrue(copy.coverage.path.context === owner)
        let expected = copy.bounds(flags: [])
        source.destroy()
        XCTAssertNil(source.coverage.path.context)
        XCTAssertNotNil(owner)
        XCTAssertEqual(copy.bounds(flags: []), expected)
        let retired = expectation(description: "Heap retirement follows source release")
        builder.heap.ownObject(Retirement {
            XCTAssertNil(owner)
            retired.fulfill()
        })
        var contents = builder.moveContents(taking: [copy])
        XCTAssertNotNil(contents)
        contents = nil
        wait(for: [retired], timeout: 5)
        XCTAssertNil(copy.coverage.path.context)
        copy.destroy()
        withExtendedLifetime([source, copy]) {}
    }

    private final class Retirement: RBHeapObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        func registerHeapObject(in heap: RBHeap.Storage) {}
        func destroyHeapObject() { action() }
    }

    private final class Consumer: RBPathConsumer {
        var elements: [Path.Element] = []
        var finishes = 0
        private func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }
        func endpath() { finishes += 1 }
        func closepath() { elements.append(.closeSubpath) }
        func moveto(_ p: SIMD2<Double>) { elements.append(.move(to: point(p))) }
        func lineto(_ p: SIMD2<Double>) { elements.append(.line(to: point(p))) }
        func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) {
            elements.append(.quadCurve(to: point(p), control: point(c)))
        }
        func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
            elements.append(.curve(to: point(p), control1: point(a), control2: point(b)))
        }
    }
}
