import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextInverseLayerClipTests: XCTestCase {
    func testLayerClipWholePixelsAndReplay() throws {
        let device = try XCTUnwrap(makeGraphicsTestDeviceContext())
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_INVERSE_LAYER_CAPTURE_DIRECTORY"]
        for scene in 0..<references.count {
            let native = decode(references[scene])
            let scale: CGFloat = scene >= 29 ? 2 : 1
            var first: [UInt8]?
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(x: 0, y: 0, width: 8 * scale, height: 8 * scale),
                        contentOffset: .zero, contentScaleFactor: scale, resolution: CGSize(width: 8 * scale, height: 8 * scale),
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    var drawing = recorded ? context.recordingContext(size: CGSize(width: 8, height: 8)) : context
                    var callbacks = 0
                    if scene >= 5 {
                        var bits = scene - 5
                        let ellipse = bits % 2 == 1
                        bits /= 2
                        let inverse = bits % 2 == 1
                        bits /= 2
                        let alphaIndex = bits % 3
                        bits /= 3
                        let translucentPaint = bits % 2 == 0
                        drawing.translateBy(x: 0.375, y: -0.625)
                        drawing.clipToLayer(opacity: [0.125, 0.37, 0.75][alphaIndex], options: inverse ? .inverse : []) { mask in
                            callbacks += 1
                            mask.opacity = translucentPaint ? 0.5 : 1
                            let rect = CGRect(x: 2, y: 2, width: 4, height: 3)
                            mask.fill(ellipse ? Path(ellipseIn: rect) : Path(rect),
                                      with: .color(.white.opacity(translucentPaint ? 0.37 : 1)))
                        }
                        drawing.fill(Path(CGRect(x: -1, y: -1, width: 10, height: 10)), with: .color(.red))
                    } else {
                        if scene == 2 { drawing.clip(to: Path(CGRect(x: 3, y: 1, width: 4, height: 5))) }
                        drawing.clipToLayer(opacity: scene < 2 ? 0.5 : 1,
                                            options: scene == 1 ? .inverse : []) { mask in
                            callbacks += 1
                            mask.opacity = scene == 3 ? 0.5 : scene == 4 ? 0 : 1
                            mask.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 3)), with: .color(.white))
                        }
                        drawing.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), with: .color(.red))
                    }
                    if recorded { drawing.recording!.moveContents().draw(in: context) }
                    XCTAssertEqual(callbacks, 1)
                    let done = expectation(description: "layer clip readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("vui-\(scene)-\(msaa)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(pixels.count, native.count)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), MSAA \(msaa), recorded \(recorded)")
                    if let first { XCTAssertEqual(pixels, first) }
                    else { first = pixels }
                    withExtendedLifetime(retainedDeviceResources) {}
                }
            }
        }
    }

    private func decode(_ value: String) -> [UInt8] {
        let bytes = Array(Data(base64Encoded: value)!)
        var output: [UInt8] = []
        for offset in stride(from: 0, to: bytes.count, by: 6) {
            let count = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            for _ in 0..<count { output.append(contentsOf: bytes[(offset + 2)..<(offset + 6)]) }
        }
        return output
    }

    private let references = [
        "EgAAAAAABACAHB6ABAAAAAAABACAHB6ABAAAAAAABACAHB6AGgAAAAAA",
        "CQD/ODz/AQDrNDfrBAD/ODz/AQDrNDfrAwD/ODz/BACAHB6ABAD/ODz/BACAHB6ABAD/ODz/BACAHB6AGgD/ODz/",
        "EwAAAAAAAwD/ODz/BQAAAAAAAwD/ODz/BQAAAAAAAwD/ODz/GgAAAAAA",
        "EgAAAAAABACAHB6ABAAAAAAABACAHB6ABAAAAAAABACAHB6AGgAAAAAA",
        "QAAAAAAA",
        "CgAAAAAABAAEAQEEAQACAQECAwAAAAAAAQAEAQEEAwAGAQEGAQACAAACAwAAAAAAAQAEAQEEAwAGAQEGAQACAAACAwAAAAAABAACAAACAQACAQECGQAAAAAA",
        "CwAAAAAAAQADAQEDAQAEAQEEAQACAAACBAAAAAAAAQADAQEDAwAGAQEGAQACAAACAwAAAAAAAQACAQECAwAGAQEGAQABAAABBAAAAAAAAQABAAABAQACAAACAQABAAABGgAAAAAA",
        "CgD/ODz/BAD7Nzv7AQD9Nzv9AwD/ODz/AQD7Nzv7AwD5Nzv5AQD9ODz9AwD/ODz/AQD7Nzv7AwD5Nzv5AQD9ODz9AwD/ODz/BAD9ODz9AQD9Nzv9GQD/ODz/",
        "CwD/ODz/AQD8Nzv8AQD7Nzv7AQD9ODz9BAD/ODz/AQD8Nzv8AwD5Nzv5AQD+ODz+AwD/ODz/AQD9Nzv9AwD5Nzv5AQD+ODz+BAD/ODz/AQD+ODz+AQD9ODz9AQD+ODz+GgD/ODz/",
        "CgAAAAAABAAMAwMMAQAHAgIHAwAAAAAAAQAMAwMMAwARBAQRAQAGAQEGAwAAAAAAAQANAwMNAwARBAQRAQAGAQEGAwAAAAAABAAGAQEGAQAHAgIHGQAAAAAA",
        "CgAAAAAAAQABAAABAQAIAgIIAQALAgMLAQAGAQEGBAAAAAAAAQAKAgIKAwARBAQRAQAEAQEEAwAAAAAAAQAHAgIHAwARBAQRAQACAQECBAAAAAAAAQAEAQEEAQAGAQEGAQACAAACGgAAAAAA",
        "CgD/ODz/BADzNTnzAQD4Nzr4AwD/ODz/AQDzNTnzAwDuNDjuAQD6Nzv6AwD/ODz/AQDyNTnyAwDuNDjuAQD6Nzv6AwD/ODz/BAD6Nzv6AQD4Njr4GQD/ODz/",
        "CgD/ODz/AQD+ODz+AQD3Njr3AQD0Njn0AQD5Nzv5BAD/ODz/AQD1Njr1AwDuNDjuAQD7Nzv7AwD/ODz/AQD4Njr4AwDuNDjuAQD9Nzv9BAD/ODz/AQD7Nzv7AQD5Nzv5AQD9ODz9GgD/ODz/",
        "CgAAAAAABAAYBQYYAQAOAwMOAwAAAAAAAQAYBQYYAwAjCAgjAQALAgMLAwAAAAAAAQAaBgYaAwAjCAgjAQALAgMLAwAAAAAABAALAgMLAQAOAwMOGQAAAAAA",
        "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",
        "JQD/ODz/CAD+ODz+BwD/ODz/AQD+ODz+BwD5Nzv5AQD7Nzv7BwD/ODz/AQD+ODz+BwD5Nzv5AQD6Nzv6BwD/ODz/AQD+ODz+BwD5Nzv5AQD6Nzv6BwD/ODz/AQD+ODz+BwD5Nzv5AQD6Nzv6BwD/ODz/AQD+ODz+BwD5Nzv5AQD6Nzv6BwD/ODz/AQD+ODz+AQD7Nzv7BgD6Nzv6AQD7Nzv7cwD/ODz/",
        "KAD/ODz/AgD+ODz+CwD/ODz/AQD+ODz+AQD7Nzv7AwD5Nzv5AQD6Nzv6AQD8Nzv8CQD/ODz/AQD6Nzv6BgD5Nzv5AQD9ODv9BwD/ODz/AQD+ODz+BwD5Nzv5AQD7Nzv7BwD/ODz/AQD+ODz+BwD5Nzv5AQD7Nzv7CAD/ODz/AQD8Nzv8BQD5Nzv5AQD6Nzv6AQD+ODz+CQD/ODz/AQD+ODz+AQD7Nzv7AQD6Nzv6AQD7Nzv7AQD8Nzv8dQD/ODz/",
        "JQAAAAAACAADAQEDBwAAAAAAAQADAQEDBwARBAQRAQANAwMNBwAAAAAAAQADAQEDBwARBAQRAQAPAwMPBwAAAAAAAQADAQEDBwARBAQRAQAPAwMPBwAAAAAAAQADAQEDBwARBAQRAQAPAwMPBwAAAAAAAQADAQEDBwARBAQRAQAPAwMPBwAAAAAAAQADAQEDAQANAwMNBgAPAwMPAQAMAwMMcwAAAAAA",
        "JwAAAAAAAQACAAACAQADAQEDAQACAAACCwAAAAAAAQADAQEDAQANAwMNAwARBAQRAQAQAwQQAQAIAgIICQAAAAAAAQAPAwQPBgARBAQRAQAHAQIHBwAAAAAAAQAEAQEEBwARBAQRAQANAwMNBwAAAAAAAQADAQEDBwARBAQRAQALAgMLCAAAAAAAAQAJAgIJBQARBAQRAQAPAwQPAQACAAACCQAAAAAAAQAEAQEEAQALAgMLAQAOAwMOAQANAwMNAQAIAgIIAQABAAABdAAAAAAA",
        "JQD/ODz/CAD8Nzv8BwD/ODz/AQD8Nzv8BwDuNDjuAQDyNTnyBwD/ODz/AQD8Nzv8BwDuNDjuAQDwNTnwBwD/ODz/AQD8Nzv8BwDuNDjuAQDwNTnwBwD/ODz/AQD8Nzv8BwDuNDjuAQDwNTnwBwD/ODz/AQD8Nzv8BwDuNDjuAQDwNTnwBwD/ODz/AQD8Nzv8AQDyNTnyBgDwNTnwAQDzNTnzcwD/ODz/",
        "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",
    ]
}
