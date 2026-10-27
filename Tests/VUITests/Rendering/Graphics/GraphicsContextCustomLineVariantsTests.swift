import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextCustomLineVariantsTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    @MainActor
    func testCompleteCustomLineProgramResourceDitherOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: customLineVariantReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid custom line variant references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 2_211_840)
            let resources = SceneResources()
            let image = Image(size: CGSize(width: 4, height: 4)) { target in
                target.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 4)),
                            with: .color(.white), style: .init(antialiased: false))
                target.fill(Path(CGRect(x: 2, y: 0, width: 2, height: 4)),
                            with: .color(.red), style: .init(antialiased: false))
            }
            let bytes: [UInt8] = (0..<33).map { (index: Int) -> UInt8 in
                UInt8((index * 37 + 11) % 256)
            }
            let data = Data(bytes)
            let values: [Float] = (0..<257).map { (index: Int) -> Float in
                Float(index % 13 + 1) / 16
            }
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            var offset = 0
            var scene = 0
            for program in 0..<4 { for dither in [false, true] { for density: CGFloat in [1, 2] {
                for cap in [CGLineCap.butt, .round] {
                    for width: CGFloat in [0.25, 6] { for profile in 0..<6 {
                        let arguments: [VUI.Shader.Argument]
                        if program < 2 {
                            arguments = [.float4(0.75, 0.125, 0.375, 1)]
                        } else if program == 2 {
                            arguments = [.image(image), .data(data), .floatArray(values),
                                         .color(.green.opacity(0.75)), .float(0.75)]
                        } else {
                            arguments = [.floatArray(values), .color(.green.opacity(0.75)),
                                         .data(data), .image(image), .float(0.75)]
                        }
                        let name = ["custom_shading_output_range", "custom_line_position",
                                    "custom_mixed_paint_a", "custom_mixed_paint_b"][program]
                        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                                          withExtension: "spv", subdirectory: "SPIRV"))
                        var shader = VUI.Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
                                            arguments: arguments)
                        shader.dithersColor = dither
                        let count = Int(24 * density) * Int(24 * density) * 4
                        let reference = Array(references[offset..<offset + count])
                        var immediate: [UInt8]?
                        for recorded in [false, true] {
                            let actual = try render(density: density, recorded: recorded,
                                device: device, resources: resources) {
                                self.draw(&$0, shading: .shader(shader), cap: cap,
                                          width: width, profile: profile)
                            }
                            if let directory = ProcessInfo.processInfo.environment["VUI_CUSTOM_LINE_VARIANTS_CAPTURE_DIRECTORY"] {
                                let folder = URL(fileURLWithPath: directory)
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                try Data(actual).write(to: folder.appendingPathComponent("\(scene)-\(recorded).rgba"))
                            }
                            let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                            XCTAssertLessThanOrEqual(maximum, 2,
                                "custom line variant \(scene), program \(program), dither \(dither), profile \(profile), recorded \(recorded), max \(maximum)")
                            if recorded {
                                XCTAssertEqual(actual, immediate, "custom line variant \(scene), replay differs")
                            } else { immediate = actual }
                        }
                        scene += 1
                        offset += count
                    }}
                }
            }}}
            XCTAssertEqual(scene, 384)
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(density: CGFloat, recorded: Bool,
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
        } else { draw(&context) }
        context.finish()
        let done = expectation(description: "custom line variant readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    private func draw(_ context: inout GraphicsContext, shading: GraphicsContext.Shading,
                      cap: CGLineCap, width: CGFloat, profile: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        switch profile {
        case 1:
            context.concatenate(.init(a: 0.8, b: 0.2, c: -0.15, d: 0.9, tx: 3, ty: 1))
        case 2:
            context.clip(to: Path(CGRect(x: 8.25, y: 10.125, width: 8, height: 3.5)),
                         style: .init(antialiased: false))
        case 3: context.addFilter(.blur(radius: 0.75))
        case 4: context.blendMode = .copy
        case 5: context.opacity = 0.375
        default: break
        }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let customLineVariantReferences = """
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
Hn0pT/60B3/q053qwx0sePMlPzEeQlLNrVwV4GXIFyIgrFzVPIoS7kt+gg8DAv3rF3SvH9C/fj2vAncOBtR5FQg8WND3sCDvYTr3
xYL1x3TmjwnjjwnfkwlzJ9u5vWwn52Y8NzfjofElPzLepMgmBh0z3xIk5sO3BJFZAQrGoyThjkaUfzaU32QYtUsEq92iKu0OfdFt
kBfd+lDnlmc6tzrSuQVG5dYHldvdM25tZ9zSzbiVmXD7LuE2p4TZW3LnSpndbo6y220is90bY7abRKzWQzSPdG51onILhMpt70kz
4yR3G2V2tznK7raJzG6ZxuzWhpjdGsPqFgmsbo2qdFv0RbdCXnQLRJ1bn+nc7khnVicqs0CozPaeMbtzxqzdjNmZCbPxEmZfJczm
ki97Q74sTsskZrc2wurWCFa3SNW6LaJ1ZNZmxuy8hNlYCbNv8mVvxzeq7G6fyOy2acxmmcRsVimsZo1gNXtUpVmjL5ol8qJZIerM
Ak1ntkc6sztRmQ1CZfb3jNmeM2Z3zXitmfA6L+E1VsLrm3zXHPJdc45MxmrNHn3RrJEXzRJRaVZouiP34vddc7p0KxSZzT6N2SwO
MZtdCqtZJbCaLVZp9uiLXode9EpEndeg6bz+SOe1JyqvQqi8Bp/x+nPGK68ZrzcTXuslvM5KeI2T76pDvivuqJPJ6YIas1knMXvF
EVavS2D1qlSt1+IXvR550euQSq9E03kNks7rT1ReeaDyKnzKa9AZ85jxei9hmVoJy8zJVwZGvjK64yuD69LJ5HDpZG4A+Il88ALi
S5gitufQXunBHst6RQuQLkOw+HBduKp5GotToWLxNAVonkaVAIqrVSFgdeJrVia+5sIVib+gg4DTYAHbZYgMFJz4ClEMHIpS7mfE
+UyM6HcwnM/EKD4TI/hMjHRvQsT9jHj7GRHnZ0c3PzuqcQ+OaBwNacbRkGQcrcjAnRRh3EnRxZ0YAxD8yGv17N34dtxIjoIb0Vk9
obkIfgTaixq5OhJdFVRqwY/kJviRquj058KHER1HooPSuLQ3wwfj1J+LU38tjNx63AiOx5HcA8fSUUVt7vVjYQS3Q4IjoZL6qEcg
OFZ0euS2A4nVs3RT0h7V9+JePhskOAqwclNTL98LLJyOZ+GuclJSXg1qT8apPQa0clJTXo0aeMzcIFPDDhI4XCCCmGM0rImpUVQT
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
/zkQAkwAAAgAAQD8/zkQAk0AAAgcAQD8vzkQAg==
"""
