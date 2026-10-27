import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLineCapTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() {
        retainedDeviceResources = nil
        super.tearDown()
    }

    @MainActor
    func testDirectLineCapsCompleteRasterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: lineCapReferences,
                                                options: .ignoreUnknownCharacters))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: stream, algorithm: .zstd) else {
                XCTFail("Invalid line cap references")
                return
            }
            let references = Array(try XCTUnwrap(stream.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 4_147_200)
            let resources = SceneResources()
            var scene = 0
            var offset = 0
            for density: CGFloat in [1, 2] {
                let pixels = Int(24 * density)
                let count = pixels * pixels * 4
                for opacity in [1.0, 0.375] {
                    for cap in [CGLineCap.butt, .square, .round] {
                        for width: CGFloat in [0.25, 0.5, 0.75, 1, 3, 6] {
                            for profile in 0..<10 {
                                let reference = Array(references[offset..<offset + count])
                                var immediate: [UInt8]?
                                for recorded in [false, true] {
                                    let actual = try render(scene: scene, density: density,
                                        recorded: recorded, device: device, resources: resources) {
                                        self.draw(&$0, cap: cap, width: width,
                                                  opacity: opacity, profile: profile)
                                    }
                                    let maximum = zip(actual, reference)
                                        .map { abs(Int($0) - Int($1)) }.max()!
                                    XCTAssertLessThanOrEqual(maximum, 2,
                                        "line cap scene \(scene), recorded \(recorded), maximum \(maximum)")
                                    if recorded {
                                        XCTAssertEqual(actual, immediate, "line cap scene \(scene), replay differs")
                                    } else {
                                        immediate = actual
                                    }
                                }
                                scene += 1
                                offset += count
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(scene, 720)
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(scene: Int, density: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext, resources: SceneResources,
                        draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let resolution = CGSize(width: 24 * density, height: 24 * density)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: resources, environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: density, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        let done = expectation(description: "line cap readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_LINE_CAP_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(bytes).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return bytes
    }

    private func draw(_ context: inout GraphicsContext, cap: CGLineCap,
                      width: CGFloat, opacity: Double, profile: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        var start = CGPoint(x: 6, y: 12)
        var end = CGPoint(x: 18, y: 12)
        switch profile {
        case 1:
            start = CGPoint(x: 12, y: 6)
            end = CGPoint(x: 12, y: 18)
        case 2:
            start = CGPoint(x: 6, y: 6)
            end = CGPoint(x: 18, y: 18)
        case 3:
            swap(&start, &end)
        case 4:
            context.concatenate(.init(translationX: 0.25, y: -0.375))
        case 5:
            context.concatenate(.init(a: 0.75, b: 0, c: 0, d: 0.75, tx: 3, ty: 3))
        case 6:
            context.concatenate(.init(a: 0.75, b: 0, c: 0, d: 1.25, tx: 3, ty: -3))
        case 7:
            context.concatenate(.init(a: 0.8, b: 0.2, c: -0.15, d: 0.9, tx: 3, ty: 1))
        case 8:
            context.concatenate(.init(a: -1, b: 0, c: 0, d: 1, tx: 24, ty: 0))
        case 9:
            start = CGPoint(x: 6.125, y: 5.875)
            end = CGPoint(x: 17.625, y: 18.375)
        default: break
        }
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(.white.opacity(opacity)),
                       style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let lineCapReferences = """
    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
    uHaJ/NyQ0hOTd5rFYL3O7JscDZQ17s9wj3LDrTaaR7UhIi/u0xAWqRjhWWFCY4NWrOHvaHu7WNq7v9L9OkAb6Ywmlcenlua6kohu
    KElvKYkUQudmnDlSfKFmAW0MAANEBHJ3d3ciIiJ3dyJydyJ3d3IBgQOokYcHMQeVGRIYABLAE0gEAoFD8ACBQCAQBAQAAc8wDASC
    yETgAeErdaBdaYoYIoGXwpUGxoDXSwHJmCI1OXF1zmXeIe6u7nTn7kzdHXMYz+uD1QrxZGQvmsakaml/BpXl6wCNtYzVDuHR3qQf
    byTq/y8pvC4d5z0yPevw75rfHXWY+fnsvT3dG29Vb6IpuSFWc3NLVKf2q9L/szdtgst1jXXW+t5zldcmqKWL72yj3XKKH917OPT+
    W53b6cnQ5oS4gtlRBgGyF6fE+Ow9rAw9LhV9OMwNskJuYEEx1rBlB9gn/HQlXOPaAxaEQk1BitVeA9Ut7UPdPS0Y2pmsv6N0w7BP
    NekKKIpT9YWf50wNdO4YDmUAI+fZnLFoRBMJYpLAxSUEz6nNiZxMzMUJMDABsolKm5AVE19YAgwTwGaiZCbiMmEXTsDQBNBKKM1E
    lkzs4gkwmACyiaSZkIuJXziRBY9jp9pE001I5lI590sbPUnfIQM7UCU=
    """
