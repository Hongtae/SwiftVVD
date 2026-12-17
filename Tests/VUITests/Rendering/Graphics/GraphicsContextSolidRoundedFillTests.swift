import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextSolidRoundedFillTests: XCTestCase {
    private final class Calls: @unchecked Sendable { var count = 0 }
    private struct WatchedStyle: ShapeStyle {
        let calls: Calls
        func _apply(to shape: inout _ShapeStyle_Shape) {
            calls.count += 1
            shape.resolvedShading = .color(.red.opacity(0.37))
        }
    }
    private var path: Path {
        Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
    }
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         msaa: Bool = true, size: CGSize = CGSize(width: 32, height: 32)) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: .zero, size: size * scale), contentOffset: .zero,
            contentScaleFactor: scale, resolution: size * scale, commandBuffer: buffer))
    }

    func testSolidRoundedFillResolvesPaintOnceAcrossRecordingAndReplay() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for msaa in [false, true] {
            let context = try context(try XCTUnwrap(queue.makeCommandBuffer()), msaa: msaa)
            let calls = Calls()
            let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
            context.fill(path, with: shading)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)
            let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
            recording.fill(path, with: shading)
            XCTAssertEqual(recording.recording?.items.count, 1)
            XCTAssertEqual(calls.count, 2)
            recording.recording!.moveContents().draw(in: context)
            XCTAssertEqual(calls.count, 2)
        }
    }

    func testRoundedFillSourceSelectionAndColorRange() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scene in 0..<12 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(buffer)
            var path = self.path
            var shading = GraphicsContext.Shading.color(.red.opacity(0.37))
            switch scene {
            case 0: path = Path(roundedRect: path.boundingBoxOfPath, cornerRadius: 3.5, style: .continuous)
            case 1: path.addEllipse(in: CGRect(x: 8, y: 8, width: 6, height: 6))
            case 2: context.blendMode = .copy
            case 3: context.addFilter(.blur(radius: 2))
            case 4:
                shading = .linearGradient(Gradient(colors: [.red, .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 32))
            case 5: context.opacity = .infinity
            case 6: context.opacity = -1
            case 7: context.opacity = .nan
            case 8: shading = .color(.sRGBLinear, red: 2, green: 0, blue: 0, opacity: 1)
            case 9: shading = .color(.sRGBLinear, red: .nan, green: 0, blue: 0, opacity: 1)
            case 10: context.scaleBy(x: 0, y: 1)
            default: path = Path(ellipseIn: path.boundingBoxOfPath)
            }
            context.fill(path, with: shading)
            let stencil = buffer.descriptors.map { $0.depthStencilAttachment.renderTarget != nil }
            let formats = buffer.descriptors.compactMap { $0.colorAttachments.first?.renderTarget?.pixelFormat }
            switch scene {
            case 8:
                // Both color targets are promoted before the stencil source is encoded.
                XCTAssertEqual(formats, [.rgba16Float, .rgba16Float, .rgba16Float])
                XCTAssertEqual(stencil, [false, false, true])
            case 9:
                // A nonfinite component alone does not extend the destination range.
                XCTAssertEqual(formats, [.rgba8Unorm, .rgba8Unorm])
                XCTAssertEqual(stencil, [false, false])
            default:
                XCTAssertEqual(stencil.first, true, "scene \(scene)")
            }
        }
    }

    private func render(_ device: GraphicsDeviceContext, queue: any CommandQueue,
                        scene: Int, color: VUI.Color, scale: CGFloat, msaa: Bool,
                        recorded: Bool, clearPaint: Bool, cullingOnly: Bool) throws -> [UInt8] {
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try context(buffer, scale: scale, msaa: msaa,
            size: scene % 2 == 0 ? CGSize(width: 32, height: 32) : CGSize(width: 31, height: 29))
        context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: scene == 0 ? 0 : 0.65))
        var path = self.path
        var style = FillStyle()
        switch scene {
        case 1: context.opacity = 0.5
        case 2: context.clip(to: Path(CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 3: context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 4:
            context.clipToLayer { $0.fill(Path(ellipseIn: CGRect(x: 5, y: 3, width: 22, height: 25)), with: .color(.white.opacity(0.37))) }
        case 5: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
        case 6: context.concatenate(CGAffineTransform(a: -1, b: 0.125, c: 0.25, d: 0.8, tx: 30, ty: 1.5))
        case 7: style = FillStyle(eoFill: true)
        case 8 where cullingOnly: context.clipBoundingRect = CGRect(x: 24, y: 24, width: 4, height: 4)
        case 9:
            path = Path(roundedRect: CGRect(x: -6.25, y: 8.75, width: 45.5, height: 8.25),
                        cornerSize: CGSize(width: 5.25, height: 2.5))
        case 10: path = Path(roundedRect: CGRect(x: 12.1, y: 9.2, width: 1.3, height: 1.4), cornerRadius: 0.4)
        case 11:
            context.viewTransform = context.viewTransform.concatenating(
                CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
        default: break
        }
        let transform = context.transform
        let visible = path.boundingBoxOfPath.applying(transform).intersectionBounds(context.deviceClipBoundingRect)
        let bounds = visible.isNull ? CGRect.null : visible.applying(transform.inverted())
        if recorded {
            let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
            recording.fill(path, with: .color(color), style: style)
            let list = try XCTUnwrap(recording.recording)
            if clearPaint {
                XCTAssertEqual(list.builder.profile.rawValue, 0)
                XCTAssertEqual(list.items.count, 1)
                XCTAssertTrue(try XCTUnwrap(list.items.first).hasNoEffect())
            }
            list.moveContents().draw(in: context)
        } else {
            context.fill(path, with: .color(color), style: style)
        }
        // Replay omits the recorded transparent source-over paint. Immediate mode
        // retains the measured geometry even when the source is transparent.
        XCTAssertEqual(context.contentBoundingRect, recorded && clearPaint ? .null : bounds,
                       "scene \(scene), scale \(scale), recorded \(recorded)")
        if cullingOnly { XCTAssertTrue(context.contentBoundingRect.isNull) }
        if scene != 0 {
            // Exercise subsequent source reuse and target exchange.
            context.fill(Path(ellipseIn: CGRect(x: 18.25, y: 2.5, width: 10.5, height: 13.75)),
                         with: .color(.green.opacity(0.51)))
        }
        let done = expectation(description: "GPU completed")
        buffer.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [done], timeout: 10)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        let pixels = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()),
            count: context.backdrop.width * context.backdrop.height * 4))
        return pixels
    }

    private func references() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rounded_fill_receiving", withExtension: "zst"))
        let output = OutputStream.toMemory()
        let input = try XCTUnwrap(InputStream(url: url))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
    }

    private func check(_ device: GraphicsDeviceContext, queue: any CommandQueue,
                       scene: Int, color: VUI.Color, scale: CGFloat, msaa: Bool, clearPaint: Bool,
                       key: String, reference: Data, offset: inout Int) throws {
        // Two independent full images per input, in matrix then alpha order.
        let count = (scene.isMultiple(of: 2) ? 32 * 32 : 31 * 29) * Int(scale * scale) * 4
        guard offset + 2 * count <= reference.count else { return XCTFail("Truncated fixture \(key)") }
        func draw(_ recorded: Bool, cullingOnly: Bool = false) throws -> [UInt8] {
            let pixels = try render(device, queue: queue, scene: scene, color: color,
                                    scale: scale, msaa: msaa, recorded: recorded,
                                    clearPaint: clearPaint, cullingOnly: cullingOnly)
            if let path = ProcessInfo.processInfo.environment["VUI_ROUNDED_FILL_CAPTURE_DIRECTORY"] {
                let suffix = cullingOnly ? "cull-" : ""
                let file = "\(key)-\(suffix)\(recorded ? 2 : 1).rgba"
                try Data(pixels).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
            }
            return pixels
        }
        let direct = try draw(false)
        let replay = try draw(true)
        XCTAssertTrue(replay == direct, "\(key) replay")
        XCTAssertEqual(direct.count, count, key)
        for build in 0..<2 {
            let expected = reference[offset..<(offset + count)]
            offset += count
            let maximum = zip(direct, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "\(key) build \(build)")
        }
        if scene == 8 {
            // A private culling rectangle limits measured bounds. It does not
            // mask the source or the subsequent drawing on the reused target.
            for recorded in [false, true] {
                let culled = try draw(recorded, cullingOnly: true)
                XCTAssertTrue(culled == direct, "\(key) culling, recorded \(recorded)")
            }
        }
    }

    func testSolidRoundedFillPreservesWholeTargetPixelsAndBounds() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let colors: [VUI.Color] = [.white, .red.opacity(0.37), .blue.opacity(0.28),
            Color(red: 0.45490193, green: 0.45490193, blue: 0.5019608, opacity: 0.08)]
        let reference = try references()
        var offset = 0
        for scene in 0..<12 {
            for (index, color) in colors.enumerated() {
                for scale: CGFloat in [1, 2] {
                    for msaa in [false, true] {
                        let key = "rounded-matrix-\(scene)-\(index)-\(Int(scale))-\(msaa)"
                        try check(device, queue: queue, scene: scene, color: color, scale: scale,
                                  msaa: msaa, clearPaint: false, key: key, reference: reference, offset: &offset)
                    }
                }
            }
        }
        XCTAssertEqual(offset, Self.matrixByteCount)
    }

    // Six pairs of logical sizes, four colors, two MSAA settings, 1x
    // and 2x, RGBA8, and two builds for the matrix before the alpha sweep.
    private static let matrixByteCount = 6 * (32 * 32 + 31 * 29) * 4 * 2 * 5 * 4 * 2

    func testSolidRoundedFillPreservesColorQuantizationAcrossAllAlphaBytes() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let reference = try references()
        var offset = Self.matrixByteCount
        for alpha in 0...255 {
            let color = VUI.Color(.sRGB,
                red: Double((alpha * 73) % 256) / 255,
                green: Double((alpha * 151 + 31) % 256) / 255,
                blue: Double((alpha * 199 + 127) % 256) / 255,
                opacity: Double(alpha) / 255)
            for msaa in [false, true] {
                let scene = alpha % 12
                let scale: CGFloat = alpha.isMultiple(of: 2) ? 1 : 2
                try check(device, queue: queue, scene: scene, color: color, scale: scale,
                          msaa: msaa, clearPaint: alpha == 0, key: "rounded-alpha-\(alpha)-\(msaa)",
                          reference: reference, offset: &offset)
            }
        }
        XCTAssertEqual(offset, reference.count)
    }
}
