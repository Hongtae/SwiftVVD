import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPreparedChildClipTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testPreparedChildImageAndMaskAcrossDrawingRoutes() throws {
        for mask in [false, true] {
            for route in 0..<4 {
                defer { retainedDeviceResources = nil }
                do {
                    try check(mask: mask, route: route)
                } catch let skip as XCTSkip {
                    throw skip
                } catch {
                    XCTFail("mask \(mask), route \(route): \(error)")
                }
            }
        }
    }

    private func check(mask: Bool, route: Int) throws {
        let device = try XCTUnwrap(makeGraphicsTestDeviceContext())
        let queue = try XCTUnwrap(device.renderQueue())
        let bytes = (0..<16).flatMap { index -> [UInt8] in
            let alpha = UInt8(64 + index % 4 * 48)
            return [alpha, alpha / 2, alpha / 4, alpha]
        }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
        let native = try referencePixels()
        let selected = ProcessInfo.processInfo.environment["VUI_PREPARED_CHILD_SCENE"].flatMap(Int.init)
        for scenario in 0..<64 where (mask || scenario & 2 == 0) && (selected == nil || selected == scenario) {
            let pixels = try render(scenario, mask: mask, route: route, image: image, device: device)
            let index = mask ? 32 + scenario : scenario / 4 * 2 + scenario % 2
            let reference = native[(index * 3072)..<((index + 1) * 3072)]
            let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2,
                "mask \(mask), scenario \(scenario), route \(route), native max \(maximum)")
        }
    }

    private func render(_ scenario: Int, mask: Bool, route: Int, image: VUI.Image,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let size = CGSize(width: 32, height: 24)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        // Copy receiving exercises the command executor. Each route is
        // checked against the independently captured complete reference.
        if route == 0 || route == 2 { context.blendMode = .copy }
        if scenario & 1 != 0 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
        if route == 0 || route == 3 {
            draw(&context, scenario: scenario, mask: mask, image: image)
        } else {
            var recorder = context.recordingContext(size: size)
            recorder.transform = .identity
            recorder.blendMode = .normal
            draw(&recorder, scenario: scenario, mask: mask, image: image)
            let owner = recorder.recording!.moveContents()
            let layer = try XCTUnwrap(owner.contents?.rootLayer)
            let builder = context.storage.destinationList.builder
            if route == 2 {
                XCTAssertFalse(context.drawPreparedRoot(layer), "Copy receiving must use command replay")
            }
            builder.draw(layer, in: context)
            withExtendedLifetime(owner) {}
        }
        context.finish()
        let done = expectation(description: "prepared child readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let output = ProcessInfo.processInfo.environment["VUI_PREPARED_CHILD_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(pixels).write(to: folder.appendingPathComponent("\(mask)-\(scenario)-\(route).rgba"))
        }
        return pixels
    }

    private func draw(_ context: inout GraphicsContext, scenario: Int, mask: Bool, image: VUI.Image) {
        let variant = scenario / 8
        let bounds = CGRect(x: 5.25, y: 5.5, width: 7.5, height: 5.25)
        let path = variant % 2 == 0 ? Path(bounds) : Path(ellipseIn: bounds)
        let style = FillStyle(antialiased: scenario & 4 != 0)
        func drawImage(_ child: inout GraphicsContext) {
            child.opacity = 0.73
            let original = child.transform
            if variant >= 4 {
                child.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
            }
            child.clip(to: path, style: style, options: variant % 4 >= 2 ? .inverse : [])
            child.transform = original
            child.draw(image, in: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25), style: style)
        }
        if mask {
            context.clipToLayer(opacity: 0.61, options: scenario & 2 != 0 ? .inverse : [], content: drawImage)
            context.fill(Path(CGRect(origin: .zero, size: CGSize(width: 32, height: 24))),
                         with: .color(.white), style: .init(antialiased: false))
        } else { drawImage(&context) }
    }

    private func referencePixels() throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: references))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
            throw NSError(domain: "PreparedChildReference", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 96 * 3072)
        return Array(data)
    }

    private let references = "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"
}
