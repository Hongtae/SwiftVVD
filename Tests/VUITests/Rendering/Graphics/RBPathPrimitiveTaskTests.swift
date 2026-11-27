import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPathPrimitiveTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?

    func testCopiedPrimitiveFieldsAndSourceRetirement() throws {
        for mode in [UInt8(0), 1] { for line in [false, true] {
            var path = Path()
            if line {
                path.move(to: CGPoint(x: 3, y: 4))
                path.addLine(to: CGPoint(x: 17, y: 4))
            } else { path = Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)) }
            var source: RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>? = .init(
                coverage: .init(path: path.strokedPath(.init(lineWidth: line ? 4 : 2, lineCap: .round)),
                                style: .init(antialiased: mode == 0)),
                fill: .init(value: .init(SIMD4(0.3, 0.5, 0.7, 0.8), colorSpace: .sRGB)),
                transform: .init(translationX: 5, y: 7), clip: nil)
            source!.alpha = 0.73
            source!.blendMode = .multiply
            weak let retainedPath = source!.coverage.path.context
            let plain = RBDisplayList.Builder()
            XCTAssertTrue(source!.copy(using: plain) is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>)
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let copy = try XCTUnwrap(source!.copy(using: builder)
                as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(copy.coverage.kind, line ? 7 : 2)
            XCTAssertEqual(copy.coverage.rect, RBRect(line ? CGRect(x: 3, y: 4, width: 14, height: 0)
                : CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)))
            XCTAssertEqual(copy.coverage.strokeWidth, line ? 4 : 2)
            XCTAssertEqual(copy.coverage.mode, mode)
            XCTAssertEqual(copy.coverage.flags, 0)
            XCTAssertEqual(copy.coverage.cornerRadii, .zero)
            XCTAssertEqual(copy.coverage.aspect, 1)
            XCTAssertEqual(copy.alpha, source!.alpha)
            XCTAssertEqual(copy.blendMode, source!.blendMode)
            XCTAssertEqual(copy.fill.value.components, source!.fill.value.components)
            XCTAssertEqual(copy.fill.value.colorSpace, source!.fill.value.colorSpace)
            XCTAssertEqual(copy.transform, source!.transform)
            XCTAssertEqual(copy.headerFlags & 0x80, 0x80)
            XCTAssertEqual(source!.headerFlags, 0)
            let second = try XCTUnwrap(copy.copy(using: builder)
                as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(second.coverage, copy.coverage)
            source = nil
            XCTAssertNil(retainedPath)
            XCTAssertEqual(second.bounds(flags: []), copy.bounds(flags: []))
        } }
    }

    func testPrimitiveCopiesAndPublicCallsRenderCompleteNativeImages() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_primitive_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid complete primitive references")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 64 * 16384)
        for scene in 0..<64 { for transport in 0..<3 {
            let recorded = transport == 1
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 64, height: 64)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            var receiver = recorded ? context.recordingContext(size: size) : context
            if transport == 2 { try drawTyped(&receiver, scene: scene) }
            else { mapScene(&receiver, scene: scene) }
            let contents = receiver.recording?.moveContents()
            contents?.draw(in: context)
            context.finish()
            let done = expectation(description: "Primitive completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 15)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = reference.subdata(in: scene * 16384..<(scene + 1) * 16384)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
            if scene % 8 != 7 {
                XCTAssertTrue(commands.encoders.contains { $0.indexDraws.contains([1, 0, 2, 3]) },
                    "Primitive indexed task scene \(scene), transport \(transport)")
            }
            if let folder = ProcessInfo.processInfo.environment["VUI_PATH_PRIMITIVE_TASK_CAPTURE_DIRECTORY"] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(scene)-\(transport).rgba"))
            }
            withExtendedLifetime(contents) {}
        } }
    }
}

private func mapScene(_ context: inout GraphicsContext, scene: Int) {
    let index = scene % 8
    let mode = scene / 8 % 2
    let basis = scene / 16
    context.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 64)),
        with: .color(.init(.sRGB, red: 0.1, green: 0.2, blue: 0.6)),
        style: FillStyle(antialiased: false))
    let transforms: [CGAffineTransform] = [.identity,
        .init(translationX: 3.25, y: 2.5),
        .init(a: 0.75, b: 0, c: 0, d: 1.25, tx: 3, ty: 2),
        .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 4, ty: 2)]
    context.concatenate(transforms[basis])
    var path = Path()
    let width: CGFloat
    let cap: CGLineCap
    if index < 2 || index == 7 {
        path = Path(CGRect(x: 13.25, y: 14.5, width: 10.5, height: 8.25))
        width = index == 0 ? 2 : index == 1 ? 12 : 0
        cap = .butt
    } else {
        path.move(to: CGPoint(x: 13, y: 18))
        path.addLine(to: index == 6 ? CGPoint(x: 13, y: 18) :
            index == 5 ? CGPoint(x: 30.5, y: 32.25) : CGPoint(x: 30, y: 18))
        width = index == 5 ? 0.5 : index == 6 ? 6 : 4
        cap = index == 2 ? .butt : index == 4 ? .square : .round
    }
    context.opacity = 0.73
    context.fill(path.strokedPath(StrokeStyle(lineWidth: width, lineCap: cap)),
        with: .color(.init(.sRGB, red: 0.3, green: 0.7, blue: 0.5, opacity: 0.8)),
        style: FillStyle(antialiased: mode == 0))
}

private func drawTyped(_ context: inout GraphicsContext, scene: Int) throws {
    let index = scene % 8
    let mode = scene / 8 % 2
    let basis = scene / 16
    context.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 64)),
        with: .color(.init(.sRGB, red: 0.1, green: 0.2, blue: 0.6)),
        style: FillStyle(antialiased: false))
    let transforms: [CGAffineTransform] = [.identity,
        .init(translationX: 3.25, y: 2.5),
        .init(a: 0.75, b: 0, c: 0, d: 1.25, tx: 3, ty: 2),
        .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 4, ty: 2)]
    context.concatenate(transforms[basis])
    var path = Path()
    let width: CGFloat
    let cap: CGLineCap
    if index < 2 || index == 7 {
        path = Path(CGRect(x: 13.25, y: 14.5, width: 10.5, height: 8.25))
        width = index == 0 ? 2 : index == 1 ? 12 : 0
        cap = .butt
    } else {
        path.move(to: CGPoint(x: 13, y: 18))
        path.addLine(to: index == 6 ? CGPoint(x: 13, y: 18) :
            index == 5 ? CGPoint(x: 30.5, y: 32.25) : CGPoint(x: 30, y: 18))
        width = index == 5 ? 0.5 : index == 6 ? 6 : 4
        cap = index == 2 ? .butt : index == 4 ? .square : .round
    }
    let source = RBDisplayList.GenericItem(coverage: RBCoverage.Path(
        path: path.strokedPath(StrokeStyle(lineWidth: width, lineCap: cap)),
        style: .init(antialiased: mode == 0)),
        fill: RBFill.Color(value: .init(SIMD4(0.3, 0.7, 0.5, 0.8), colorSpace: .sRGB)),
        transform: .identity, clip: nil)
    source.alpha = 0.73
    let builder = RBDisplayList.Builder()
    builder.setProfile(.init(rawValue: 2))
    let item = try XCTUnwrap(source.copy(using: builder)
        as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
    XCTAssertEqual(item.coverage.kind, index == 7 ? 0 : index < 2 ? 2 : index == 2 ? 6 : index == 4 ? 8 : 7)
    let layer = RBDisplayList.Layer(flags: 0x100)
    layer.appendItem(item)
    XCTAssertEqual(context.drawPreparedRoot(layer, recordsContentBounds: false), .rendered)
    withExtendedLifetime(builder) {}
}
