import Foundation
import XCTest
import VVD
@testable import VUI

final class RBPathClipOwnershipTests: XCTestCase {
    private typealias PathClip = RBDisplayList.GenericClip<RBCoverage.Path>
    private struct Fields: Decodable {
        let bounds: [UInt32]
        let transform: [Double]
        let flags, mode: UInt8
        let alpha: UInt32
    }
    private final class Completion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)

    private func fixture() throws -> [[Fields]] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: Self.records)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([[Fields]].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func check(_ clip: PathClip, _ expected: Fields, scenario: Int,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual([clip.bounds.origin.x, clip.bounds.origin.y, clip.bounds.size.x, clip.bounds.size.y]
            .map(\.bitPattern), expected.bounds, "case \(scenario)", file: file, line: line)
        let basis = clip.transform
        XCTAssertEqual([basis.a, basis.b, basis.c, basis.d, basis.tx, basis.ty].map { Double($0).bitPattern },
            expected.transform.map(\.bitPattern), file: file, line: line)
        XCTAssertEqual(clip.flags, expected.flags, file: file, line: line)
        XCTAssertEqual(clip.mode, expected.mode, file: file, line: line)
        XCTAssertEqual(clip.alpha.bitPattern, expected.alpha, file: file, line: line)
        XCTAssertEqual(clip.coverage.rule, scenario & 2 == 0 ? 0 : 1, file: file, line: line)
        XCTAssertEqual(clip.coverage.mode, scenario & 4 == 0 ? 1 : 0, file: file, line: line)
        XCTAssertEqual(clip.coverage.scalar, 0, file: file, line: line)
        XCTAssertNil(clip.coverage.transform, file: file, line: line)
        XCTAssertEqual(clip.minScale(), scenario & 4 == 0 ? 1 : 0, file: file, line: line)
        XCTAssertFalse(clip.ownsScopedPayload, file: file, line: line)
    }

    private func shape(_ scenario: Int) -> Path {
        var curve = Path()
        curve.move(to: CGPoint(x: 2, y: 3))
        curve.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1))
        curve.addCurve(to: CGPoint(x: 5, y: 18), control1: CGPoint(x: 22, y: 7), control2: CGPoint(x: 4, y: 21))
        curve.closeSubpath()
        if scenario & 8 != 0 {
            curve.move(to: CGPoint(x: 6, y: 7))
            curve.addCurve(to: CGPoint(x: 13, y: 12), control1: CGPoint(x: 16, y: 4), control2: CGPoint(x: 5, y: 15))
            curve.closeSubpath()
            return curve.applying(.init(a: 1.25, b: 0, c: 0, d: 0.75, tx: 0.5, ty: 1))
        }
        return curve
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testPublicPathClipSelectsTypedCoverage() throws {
        let records = try fixture()
        XCTAssertEqual(records.count, 64)
        for scenario in 0..<64 {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: scenario & 16 == 0 ? 0 : 2))
            var drawing = context(list)
            if scenario & 2 != 0 {
                drawing.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1.25, tx: 3, ty: -2))
            }
            drawing.clip(to: shape(scenario), style: .init(eoFill: scenario & 2 != 0,
                antialiased: scenario & 4 != 0), options: scenario & 1 == 0 ? [] : .inverse)
            let clip = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip)
            XCTAssertEqual(String(reflecting: type(of: clip)),
                "VUI.RBDisplayList.GenericClip<VUI.RBCoverage.Path>", "case \(scenario)")
            let original = try XCTUnwrap(clip as? PathClip)
            check(original, records[scenario][0], scenario: scenario)
            let first = RBDisplayList.Builder()
            first.setProfile(.init(rawValue: scenario & 32 == 0 ? 0 : 2))
            let firstCache = RBDisplayList.CachedTransform(builder: first,
                transform: .init(a: 1.25, b: 0, c: 0, d: 0.75, tx: 0.5, ty: 1))
            let firstClip = try XCTUnwrap(original.registeredValueCopy(using: firstCache, tail: nil, inverse: false) as? PathClip)
            check(firstClip, records[scenario][1], scenario: scenario)
            let second = RBDisplayList.Builder()
            let secondCache = RBDisplayList.CachedTransform(builder: second,
                transform: .init(translationX: 0.125, y: -0.25))
            let secondClip = try XCTUnwrap(firstClip.registeredValueCopy(using: secondCache, tail: nil, inverse: false) as? PathClip)
            check(secondClip, records[scenario][2], scenario: scenario)
            check(original, records[scenario][0], scenario: scenario)
            XCTAssertFalse(original === firstClip)
            XCTAssertFalse(firstClip === secondClip)
            XCTAssertTrue(original.coverage.path.context === firstClip.coverage.path.context)
            XCTAssertTrue(firstClip.coverage.path.context === secondClip.coverage.path.context)
            withExtendedLifetime((drawing, list, first, firstCache, second, secondCache)) {}
        }
    }

    func testReceivingOwnsPathAfterSourceContentsRetirement() throws {
        for prepared in [false, true] {
            let source = RBDisplayList(viewport: viewport)
            source.builder.setProfile(.init(rawValue: prepared ? 2 : 0))
            let sourceDone = DispatchSemaphore(value: 0)
            source.builder.heap.ownResource(Completion(sourceDone))
            weak var sourceHeap = source.builder.heap
            var drawing = context(source)
            drawing.clip(to: shape(8), style: .init(eoFill: true, antialiased: false))
            // Replace source scratch as in the original owner input. Only the
            // receiving Clip and State should retain the Path after this fill.
            drawing.fill(Path(viewport), with: .color(.clear))
            let original = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? PathClip)
            weak var path = original.coverage.path.context
            let destination = RBDisplayList.Builder()
            let destinationDone = DispatchSemaphore(value: 0)
            destination.heap.ownResource(Completion(destinationDone))
            weak var destinationHeap = destination.heap
            let cache = RBDisplayList.CachedTransform(builder: destination,
                transform: .init(a: 1.25, b: 0, c: 0, d: 0.75, tx: 0.5, ty: 1))
            let received = try XCTUnwrap(original.registeredValueCopy(using: cache, tail: nil, inverse: false) as? PathClip)
            let bounds = received.bounds
            var contents: RBMovedDisplayListContents? = source.moveContents()
            withExtendedLifetime(contents) {}
            contents = nil
            XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
            for _ in 0..<100 where sourceHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(sourceHeap)
            XCTAssertTrue(original.isRetired)
            XCTAssertFalse(received.isRetired)
            XCTAssertNotNil(path)
            XCTAssertTrue(received.coverage.path.context === path)
            XCTAssertEqual(received.coverage.bounds(transform: received.transform, flags: []), bounds)
            XCTAssertEqual(received.coverage.rule, 1)
            XCTAssertEqual(received.minScale(), 1)
            var receivingContents = destination.moveContents()
            withExtendedLifetime(receivingContents) {}
            receivingContents = nil
            XCTAssertEqual(destinationDone.wait(timeout: .now() + 5), .success)
            for _ in 0..<100 where destinationHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(destinationHeap)
            XCTAssertTrue(received.isRetired)
            XCTAssertNil(path, "Surviving Clip/cache/State wrappers must not retain retired Path payloads")
            withExtendedLifetime((drawing, source, original, destination, cache, received)) {}
        }
    }

    private static let records = "KLUv/WABaj0PAOaYPBtgiTBtDFagLQIWf7T++V5LSpKWcuevy+6+CxVEAC8AMABXFsxDRWX1AVEMGDQUAQsHAVJ6QB4CigYDKYmWJgQHDsajQHGAgJTEVa3Gw6zLVB2iXV0+6B9djTggj0VBggMAUUAgAq6NryN17OptdbVNrWySp+S185KoMUvL+8yvHV0qaalrqaFm7R+0mmx9g2nEsVEGeENzDhoOHvmnmyKT0dm5lw2eXKMr0nstVvJqqaMs1tq0myxlFd5uimMggzHpZYswibZt////////7SjnNUV+vvK+1cduOFN5d8NOnr18m8prVVIeZR1LdTYa3ZADcqAhTURmSrcioQMgBQYIJREArTpY9RjAn7fqm+ShoqRWE6363arKS9VJlZJKmZaF70ubpHjTylRf2gBFgelt+aukTFAyKCqoJykZKAaUAxQD1AbKAaasCTrRBv1rcgdjMhubuWaQcRbNjLmVfNQosAy4Jy00UWvJ7Gy7yJmwzuq/4xm1RsrLaXVL6cPSMW5NqSRAEbFWTU9UIWR84yFMpYd7lWd25uyy0VpPCovo0mHAN3CJTgWYc2a+7JRQq5ASxxHOA6457fHqYb4gg7Apjo0uggvyDWu0wocGaj0QW0AEU4TJPkP4aNw/8d5+GVO3kQ8="
}
