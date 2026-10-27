import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextAffineDrawingTests: XCTestCase {
    private let size = CGSize(width: 32, height: 24)

    private func finish(_ commands: any CommandBuffer) {
        let done = expectation(description: "Affine drawing GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func context(_ commands: any CommandBuffer) throws -> GraphicsContext {
        try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
    }

    private func render(_ device: GraphicsDeviceContext,
                        paint: (inout GraphicsContext) throws -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try context(commands)
        context.clear(with: .clear)
        try paint(&context)
        finish(commands)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 32 * 24 * 4))
    }

    private func coverage(_ pixels: [UInt8]) -> CGRect {
        var result = CGRect.null
        for i in 0..<(pixels.count / 4) where pixels[i * 4 + 3] > 0 {
            result = result.union(CGRect(x: i % 32, y: i / 32, width: 1, height: 1))
        }
        return result
    }

    func testClipLayerTransformsAndBoundsSurviveLiveRecordedAndRerecordedDrawing() throws {
        let device = try makeGraphicsTestDeviceContext()
        let references = [
            "KLUv/WAAC70AADAA/zg8/wAFAN3DD50HpgK60nUZasAV",
            "KLUv/WAAC6UAACj/ODz/AAQA/cMPfQemAnani7lE",
            "KLUv/WAAC70AADAA/zg8/wAFAN3DD50HpgK60nUZasAV",
            "KLUv/WAAC70AADAA/zg8/wAFAN3DD50HpgK60nUZasAV",
            "KLUv/WAAC/UAADD/ODz/AAAHAFxwfXAMFBS0AxVcd43Bo4Ld6WIuEQ==",
            "KLUv/WAAC70AADAA/zg8/wAFAN3DD50HpgK60nUZasAV",
        ]
        func capture(_ bytes: [UInt8], _ key: String) throws {
            if let directory = ProcessInfo.processInfo.environment["VUI_AFFINE_CLIP_CAPTURE_DIRECTORY"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try Data(bytes).write(to: URL(fileURLWithPath: directory).appendingPathComponent(key + ".rgba"))
            }
        }
        for compound in [false, true] {
            for mode in 0..<3 {
                func paint(_ context: inout GraphicsContext) {
                    context.translateBy(x: 8, y: 0)
                    context.clipToLayer { mask in
                        XCTAssertEqual(mask.transform, CGAffineTransform(translationX: 8, y: 0))
                        if mode == 1 { mask.transform = .identity }
                        mask.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: .color(.white))
                        if mode == 2 { mask.transform = .identity }
                    }
                    let origin = mode == 1 ? 0 : 8
                    XCTAssertEqual(context.clipBoundingRect, CGRect(x: origin - 8, y: 0, width: 8, height: 8))
                    context.transform = .identity
                    XCTAssertEqual(context.clipBoundingRect, CGRect(x: origin, y: 0, width: 8, height: 8))
                    var path = Path(CGRect(origin: .zero, size: size))
                    if compound { path.addRect(CGRect(x: 4, y: 2, width: 4, height: 4)) }
                    context.fill(path, with: .color(.red), style: FillStyle(eoFill: compound))
                }
                let direct = try render(device, paint: paint)
                let compressed = try XCTUnwrap(Data(base64Encoded: references[(compound ? 3 : 0) + mode]))
                let output = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed), output: output, algorithm: .zstd) else {
                    XCTFail("Invalid complete clip reference")
                    return
                }
                let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                XCTAssertEqual(direct, native, "compound \(compound), mode \(mode)")
                try capture(direct, "vui-\(compound)-\(mode)-direct")
                XCTAssertEqual(coverage(direct), CGRect(x: mode == 1 ? 0 : 8, y: 0, width: 8, height: 8))
                for rerecord in [false, true] {
                    for offset in [CGPoint.zero, CGPoint(x: 3, y: 4)] {
                        let replayed = try render(device) { context in
                            var recording = context.recordingContext(size: size)
                            paint(&recording)
                            let contents = try XCTUnwrap(recording.recording).moveContents()
                            if rerecord {
                                var receiver = context.recordingContext(size: size)
                                receiver.translateBy(x: offset.x, y: offset.y)
                                contents.draw(in: receiver)
                                try XCTUnwrap(receiver.recording).moveContents().draw(in: context)
                            } else {
                                context.translateBy(x: offset.x, y: offset.y)
                                contents.draw(in: context)
                            }
                        }
                        try capture(replayed, "vui-\(compound)-\(mode)-\(rerecord)-\(Int(offset.x))")
                        var expected = [UInt8](repeating: 0, count: native.count)
                        for y in 0..<(24 - Int(offset.y)) {
                            for x in 0..<(32 - Int(offset.x)) {
                                for c in 0..<4 {
                                    expected[((y + Int(offset.y)) * 32 + x + Int(offset.x)) * 4 + c] = native[(y * 32 + x) * 4 + c]
                                }
                            }
                        }
                        XCTAssertTrue(replayed == expected, "mode \(mode), rerecord \(rerecord), offset \(offset)")
                    }
                }
            }
        }
    }

    private var gradients: [GraphicsContext.Shading] {
        let gradient = Gradient(colors: [.red, .blue])
        return [
            .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 8, y: 0)),
            .radialGradient(gradient, center: CGPoint(x: 4, y: 4), startRadius: 0, endRadius: 4),
            .conicGradient(gradient, center: CGPoint(x: 4, y: 4))
        ]
    }

    func testGradientsMoveWithContextTranslation() throws {
        let device = try makeGraphicsTestDeviceContext()
        for shading in gradients {
            let reference = try render(device) { context in
                context.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: shading)
            }
            for recorded in [false, true] {
                let translated = try render(device) { context in
                    func paint(_ context: inout GraphicsContext) {
                        context.translateBy(x: 16, y: 0)
                        context.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: shading)
                    }
                    if recorded {
                        var recording = context.recordingContext(size: size)
                        paint(&recording)
                        try XCTUnwrap(recording.recording).moveContents().draw(in: context)
                    } else {
                        paint(&context)
                    }
                }
                var maximum = 0
                for y in 0..<24 {
                    for x in 0..<8 {
                        for c in 0..<4 {
                            maximum = max(maximum, abs(Int(reference[(y * 32 + x) * 4 + c]) - Int(translated[(y * 32 + x + 16) * 4 + c])))
                        }
                    }
                }
                XCTAssertEqual(coverage(reference), CGRect(x: 0, y: 0, width: 8, height: 8))
                XCTAssertEqual(coverage(translated), CGRect(x: 16, y: 0, width: 8, height: 8))
                XCTAssertLessThanOrEqual(maximum, 3, "Gradient colors must follow user space, recorded \(recorded)")
            }
        }
    }

    func testGradientUserTransformAgreesWithEquivalentViewportMapping() throws {
        let device = try makeGraphicsTestDeviceContext()
        let transforms = [
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 16, ty: 4),
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 16, ty: 4),
            CGAffineTransform(a: 1.5, b: 0, c: 0.25, d: 0.75, tx: 4, ty: 4)
        ]
        let references = [
            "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",
        ]
        for (paintIndex, shading) in gradients.enumerated() {
            for (transformIndex, transform) in transforms.enumerated() {
                let expected = try render(device) { context in
                    context.viewTransform = transform.concatenating(context.viewTransform)
                    context.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: shading)
                }
                let actual = try render(device) { context in
                    context.transform = transform
                    context.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: shading)
                }
                let compressed = try XCTUnwrap(Data(base64Encoded: references[paintIndex * 3 + transformIndex]))
                let output = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed), output: output, algorithm: .zstd) else {
                    XCTFail("Invalid complete affine gradient reference")
                    return
                }
                let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                XCTAssertEqual(actual.count, native.count)
                let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "paint \(paintIndex), affine \(transformIndex)")
                if let directory = ProcessInfo.processInfo.environment["VUI_AFFINE_CLIP_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data(actual).write(to: folder.appendingPathComponent("gradient-\(paintIndex)-\(transformIndex)-actual.rgba"))
                    try Data(expected).write(to: folder.appendingPathComponent("gradient-\(paintIndex)-\(transformIndex)-equivalent.rgba"))
                }
                XCTAssertFalse(coverage(actual).isNull)
                XCTAssertTrue(actual == expected, "Equivalent affine maps must produce identical pixels")
            }
        }
    }
}
