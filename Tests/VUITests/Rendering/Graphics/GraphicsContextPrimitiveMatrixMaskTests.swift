import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPrimitiveMatrixMaskTests: XCTestCase {
    func testPrimitiveMatrixMaskOutputsAcrossReceivingAndMSAA() throws {
        let device = try makeGraphicsTestDeviceContext()
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_MATRIX_MASK_CAPTURE"]
        let selected = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_MATRIX_MASK_SCENE"].flatMap(Int.init)
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try XCTUnwrap(Data(base64Encoded: references,
            options: .ignoreUnknownCharacters))), output: stream, algorithm: .zstd) else {
            return XCTFail("Could not decode mask reference images")
        }
        let references = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(references.count, 655360)
        var offset = 0
        for scene in 0..<64 {
            let density: CGFloat = scene & 16 == 0 ? 1 : 2
            let length = Int(32 * 32 * 4 * density * density)
            let native = Array(references[offset..<(offset + length)])
            offset += length
            if let selected, selected != scene { continue }
            for msaa in [false, true] {
                for route in 0..<3 {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    let size = CGSize(width: 32, height: 32)
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size * density),
                        contentOffset: .zero, contentScaleFactor: density, resolution: size * density,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if route == 0 {
                        context.concatenate(matrixMaskBasis(scene))
                        context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                        matrixMaskScene(&context, scene: scene)
                    } else {
                        var source = context.recordingContext(size: size)
                        source.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                        matrixMaskScene(&source, scene: scene)
                        let contents = try XCTUnwrap(source.recording).moveContents()
                        if route == 1 {
                            context.concatenate(matrixMaskBasis(scene))
                            contents.draw(in: context)
                        } else {
                            var receiver = context.recordingContext(size: size)
                            receiver.concatenate(matrixMaskBasis(scene))
                            contents.draw(in: receiver)
                            try XCTUnwrap(receiver.recording).moveContents().draw(in: context)
                        }
                    }
                    let done = expectation(description: "matrix mask GPU completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("scene-\(scene)-msaa-\(msaa)-route-\(route).rgba"))
                    }
                    XCTAssertEqual(pixels.count, native.count)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), MSAA \(msaa), route \(route), maximum \(maximum)")
                    withExtendedLifetime(context.deviceResources) {}
                }
            }
        }
        withExtendedLifetime(retainedDeviceResources) {}
    }

    private func matrixMaskBasis(_ scene: Int) -> CGAffineTransform {
        scene & 8 == 0 ? .identity : .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
    }

    private func matrixMaskScene(_ context: inout GraphicsContext, scene: Int) {
        let aa = scene & 2 != 0
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(.sRGB, red: 0.15, green: 0.4, blue: 0.7, opacity: 0.8),
                     style: .init(antialiased: false))
        var clipped = context
        clipped.clipToLayer(opacity: 0.61, options: scene & 4 != 0 ? .inverse : []) { child in
            var matrix = ColorMatrix()
            matrix.r1 = 1
            matrix.g2 = 1
            matrix.b3 = 1
            matrix.a4 = 0.7
            matrix.a5 = 0.2
            child.addFilter(.colorMatrix(matrix), options: scene & 32 == 0 ? [] : .linearColor)
            child.opacity = 0.73
            child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                       with: .color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: 0.6),
                       style: .init(antialiased: aa))
            if scene & 1 != 0 {
                child.fill(Path(ellipseIn: CGRect(x: 7.5, y: 6.25, width: 10.25, height: 9.5)),
                           with: .color(.sRGB, red: 0.1, green: 0.3, blue: 1, opacity: 0.4),
                           style: .init(antialiased: aa))
            }
        }
        clipped.fill(Path(CGRect(x: 1, y: 2, width: 28, height: 27)),
                     with: .color(.sRGB, red: 0.2, green: 0.9, blue: 0.5, opacity: 0.8),
                     style: .init(antialiased: false))
    }

    private let references = """
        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
        """
}
