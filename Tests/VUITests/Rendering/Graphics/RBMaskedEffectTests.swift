import Foundation
import VVD
import XCTest
@testable import VUI

final class RBMaskedEffectTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)

    func drawMaskedEffect(_ scene: Int, context: inout GraphicsContext) {
        context.opacity = 0.625
        context.addFilter(.alphaThreshold(min: 0.25, max: scene < 6 ? 0.75 : .infinity,
                                         color: Color(red: 0.7, green: 0.2, blue: 0.4, opacity: 0.8)))
        context.addFilter(.shadow(color: .green.opacity(0.5), radius: 0.5,
                                 x: 1, y: 1, options: .shadowOnly))
        context.drawLayer { child in
            child.fill(Path(CGRect(x: 3, y: 1, width: 11, height: 10)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            child.fill(Path(CGRect(x: 7, y: 5, width: 6, height: 7)),
                       with: .color(.white.opacity(0.3)), style: .init(antialiased: false))
        }
    }

    func configureOuterClip(_ context: inout GraphicsContext, scene: Int) {
        switch scene / 2 % 3 {
        case 1:
            context.clip(to: Path(ellipseIn: CGRect(x: 5, y: 6, width: 13, height: 13)))
        case 2:
            let basis = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            context.concatenate(basis)
            context.clip(to: Path(CGRect(x: 5, y: 6, width: 13, height: 13)), style: .init(antialiased: false))
            context.concatenate(basis.inverted())
        default: break
        }
    }

    private func discardCommands(_ item: RBDisplayList.Item) {
        item.recording = nil
        if let layer = (item as? RBDisplayList.LayerItem)?.layer {
            for child in layer.items { discardCommands(child) }
        }
    }

    func testMaskedEffectAndReplay() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "masked_effect", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 12 * 2304)
        for scene in 0..<12 {
            var outputs: [[UInt8]] = []
            for transport in 0..<3 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                configureOuterClip(&context, scene: scene)
                if transport == 0 {
                    drawMaskedEffect(scene, context: &context)
                } else {
                    var recorder = context.recordingContext(size: viewport.size)
                    drawMaskedEffect(scene, context: &recorder)
                    let contents = recorder.recording!.moveContents()
                    let root = try XCTUnwrap(contents.rootLayer)
                    if transport == 2 {
                        for item in root.items { discardCommands(item) }
                        XCTAssertEqual(context.drawPreparedRoot(root, recordsContentBounds: false), .rendered, "typed scene \(scene)")
                    } else { contents.draw(in: context) }
                    withExtendedLifetime(contents) {}
                }
                context.finish()
                let done = expectation(description: "Outer clip child GPU completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                print("MASKED_EFFECT scene=\(scene) transport=\(transport) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_MASKED_EFFECT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            for output in outputs.dropFirst() { XCTAssertEqual(outputs[0], output, "transport scene \(scene)") }
        }
    }
}
