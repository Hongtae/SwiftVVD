import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextCustomLineTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testStrokeOutputWrapperPreservesUserInterfaces() throws {
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                .replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let names = ["custom_shading_output_range", "custom_line_position", "custom_shading_coordinates",
                     "custom_shading_variable_color", "custom_mixed_paint_a", "custom_shape"]
        for name in names {
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv",
                                              subdirectory: "SPIRV"))
            let data = try Data(contentsOf: url)
            let original = try XCTUnwrap(VVD.SPIRVModule(data: data))
            let entry = try XCTUnwrap(original.functions.map(\.name).first)
            for dither in [false, true] {
                let paint = dither
                    ? try ShaderFragmentOutput.dithering(original.spirvData, entryPoint: entry)
                    : original.spirvData
                for kind: UInt32 in 1...11 {
                    let covered = try ShaderFragmentOutput.primitiveCoverage(paint, entryPoint: entry, kind: kind)
                    let wrapped = try XCTUnwrap(VVD.SPIRVModule(words: covered))
                    XCTAssertTrue(wrapped.validate())
                    let preserved = try ShaderFragmentOutput.primitiveCoverage(
                        paint, entryPoint: entry, kind: kind, preservesHalf: true)
                    XCTAssertTrue(try XCTUnwrap(VVD.SPIRVModule(words: preserved)).validate())
                    if kind == 2 || kind == 3 {
                        // The destination input belongs to the output wrapper;
                        // user bindings and arguments keep their original layout.
                        for masked in kind == 3 ? [false, true] : [false] {
                            for blend: UInt32 in 0...(kind == 2 ? 1 : 0) {
                                let composed = try ShaderFragmentOutput.primitiveCoverage(
                                    paint, entryPoint: entry, kind: kind, masked: masked,
                                    preservesHalf: true, blend: blend)
                                let module = try XCTUnwrap(VVD.SPIRVModule(words: composed))
                                XCTAssertTrue(module.validate())
                                XCTAssertEqual(module.attachmentInputs.count, masked ? 2 : 1)
                                let destination = try XCTUnwrap(module.attachmentInputs.first {
                                    $0.attachmentIndex == 0
                                })
                                XCTAssertEqual(destination.set, 3)
                                XCTAssertEqual(destination.binding, 4)
                                if masked {
                                    let coverage = try XCTUnwrap(module.attachmentInputs.first {
                                        $0.attachmentIndex == 1
                                    })
                                    XCTAssertEqual(coverage.set, 3)
                                    XCTAssertEqual(coverage.binding, 2)
                                }
                                let user = module.descriptors.filter { $0.set == 0 || $0.set == 2 }
                                XCTAssertEqual(user.map(\.binding), original.descriptors.map(\.binding))
                                XCTAssertEqual(user.map(\.type), original.descriptors.map(\.type))
                                XCTAssertEqual(user.map(\.count), original.descriptors.map(\.count))
                                XCTAssertEqual(module.pushConstantLayouts.map(\.size),
                                               original.pushConstantLayouts.map(\.size))
                                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_LINE_CAPTURE_DIRECTORY"] {
                                    let filename = kind == 2 ? "\(name)-\(dither)-blend\(blend).frag.spv"
                                        : "\(name)-\(dither)-kind\(kind)\(masked ? "-masked" : "")-blend\(blend).frag.spv"
                                    let url = URL(fileURLWithPath: folder).appendingPathComponent(filename)
                                    try composed.map(\.littleEndian).withUnsafeBytes { Data($0) }.write(to: url)
                                }
                            }
                        }
                    }
                    XCTAssertEqual(wrapped.functions.map(\.name), original.functions.map(\.name))
                    XCTAssertEqual(wrapped.pushConstantLayouts.map(\.size), original.pushConstantLayouts.map(\.size))
                    XCTAssertEqual(wrapped.pushConstantLayouts.map(\.offset), original.pushConstantLayouts.map(\.offset))
                    let resources = wrapped.descriptors.filter { $0.set == 0 || $0.set == 2 }
                    XCTAssertEqual(resources.map(\.set), original.descriptors.map(\.set))
                    XCTAssertEqual(resources.map(\.binding), original.descriptors.map(\.binding))
                    XCTAssertEqual(resources.map(\.type), original.descriptors.map(\.type))
                    XCTAssertEqual(resources.map(\.count), original.descriptors.map(\.count))
                    let shape = wrapped.descriptors.filter { $0.set == 3 }
                    XCTAssertEqual(shape.count, 1)
                    XCTAssertEqual(shape.first?.binding, 1)
                    XCTAssertEqual(shape.first?.type, .storageBuffer)
                    let position = wrapped.inputAttributes.first { $0.location == 3 }
                    XCTAssertEqual(position?.type, .float2)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_LINE_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try covered.map(\.littleEndian).withUnsafeBytes { Data($0) }
                            .write(to: directory.appendingPathComponent("\(name)-\(dither)-\(kind).frag.spv"))
                    }
                }
            }
        }
        let capsule = try XCTUnwrap(bundle.url(forResource: "custom_line_position.frag", withExtension: "spv",
                                             subdirectory: "SPIRV"))
        let module = try XCTUnwrap(VVD.SPIRVModule(data: Data(contentsOf: capsule)))
        let entry = try XCTUnwrap(module.functions.first?.name)
        XCTAssertThrowsError(try ShaderFragmentOutput.primitiveCoverage(
            module.spirvData, entryPoint: entry, kind: 3, preservesHalf: true, blend: 1))
        XCTAssertThrowsError(try ShaderFragmentOutput.primitiveCoverage(
            module.spirvData, entryPoint: entry, kind: 2, masked: true, preservesHalf: true, blend: 0))
        XCTAssertThrowsError(try ShaderFragmentOutput.primitiveCoverage([], entryPoint: "missing", kind: 2))
    }

    @MainActor
    func testConstantCustomLineCompleteRasterOutput() async throws {
        try await checkCustomLines(positionSensitive: false)
    }

    @MainActor
    func testPositionSensitiveCustomLineCompleteRasterOutput() async throws {
        try await checkCustomLines(positionSensitive: true)
    }

    @MainActor
    private func checkCustomLines(positionSensitive: Bool) async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: positionSensitive ? positionLineReferences : constantLineReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid custom line references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 622_080)
            let name = positionSensitive ? "custom_line_position" : "custom_shading_output_range"
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                              withExtension: "spv", subdirectory: "SPIRV"))
            let function = ShaderFunction(library: ShaderLibrary(url: url), name: name)
            var shader = Shader(function: function,
                                arguments: [.float4(0.75, 0.125, 0.375, 1)])
            shader.dithersColor = false
            let shading = GraphicsContext.Shading.shader(shader)
            let resources = SceneResources()
            var scene = 0
            var offset = 0
            for density: CGFloat in [1, 2] {
                let count = Int(24 * density) * Int(24 * density) * 4
                for cap in [CGLineCap.butt, .square, .round] {
                    for width: CGFloat in [0.25, 1, 6] {
                        for profile in 0..<6 {
                            let reference = Array(references[offset..<offset + count])
                            var immediate: [UInt8]?
                            for recorded in [false, true] {
                                let actual = try render(density: density, recorded: recorded,
                                    device: device, resources: resources) {
                                    self.draw(&$0, shading: shading, cap: cap,
                                              width: width, profile: profile)
                                }
                                if let directory = ProcessInfo.processInfo.environment["VUI_CUSTOM_LINE_CAPTURE_DIRECTORY"] {
                                    let folder = URL(fileURLWithPath: directory)
                                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                    try Data(actual).write(to: folder.appendingPathComponent("vui-\(positionSensitive)-\(scene)-\(recorded).rgba"))
                                }
                                let maximum = zip(actual, reference)
                                    .map { abs(Int($0) - Int($1)) }.max()!
                                XCTAssertLessThanOrEqual(maximum, 2,
                                    "custom line scene \(scene), recorded \(recorded), maximum \(maximum)")
                                if recorded {
                                    XCTAssertEqual(actual, immediate,
                                                   "custom line scene \(scene), replay differs")
                                } else { immediate = actual }
                            }
                            scene += 1
                            offset += count
                        }
                    }
                }
            }
            XCTAssertEqual(scene, 108)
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
        let done = expectation(description: "custom line readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(bytes.count, Int(24 * density) * Int(24 * density) * 4)
        return bytes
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
        context.stroke(path, with: shading,
                       style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let constantLineReferences = """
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
MEtr8Sx7fDH1kw9DVJ7XxOgDEfawl8Zj6dxVymNEZccPRkT9a94auPTaz09JHXLIbg9f45xmQobfQ8chSEMA97GyAmbDZNtpCIvy
m/l+8B5AWBzsH+KmK6mvZPfB6ichlPRQVpk/Nw/zrPzQ0HvvDQ3/3FBZH7Tq2tPX0fcceVBoN3Wg0N4dG/v32wYHIFLD/eePTwn3
Zo4rn9HYsd+HhzTivA61aYF6/4PwsGEcf/WG9ZwAMocBRJcyxGkmpwdDuZYuXt6mrl8D9WDIPpMK1mZd1AL8HBwyMzhMZm9obL3h
MHtDYJQb1n5uKJvc8OFJhifaLgSlVmu10Mn3FiEjVwjFQG8LcvWqoN5bgUavBKr39p/Sq3+m3vJTe8VPldt89l7lU3JrT94re3bq
suka3pr0Lqp4ovZk7d2rr9sCw57G6t3Zm0YvZ73A9YDbMxTXR8kNP7030aC3Gtq9bdDM0+8M+J7l5d783vvsS+6Zj+Da1SmCfh26
+mFTkHW6yLO8EKfF8pvtDWOZ9v23+ihtJzkdrScApByG/Yf+hv0FhQ2B9P8MgfQJg/cJg/cMgfQKg/cGhfr/D4Dz/xt56v8jdeIg
d+ToHXjnJHXiG3nqA4b9HXjn/zNt1UdhxP9DZMf/QGbK/z5my8tDZERjxx145wP7/xB/8f8oct3/R2LF/15Vsf9lUqz/YVSuXFWy
XFWyYVSuXlWxKHLdBIX7Aob8hv0Ehg2B9Q0JhPgJg/cLBob9gPT/FXzuIXbk/yZz3yZz3/8iduP/H3fl/x545h545iJ24yF25BV8
7v0Ig/j/E33vNGzU/0Flyf9KYMH/UVy8/1RauUxfwEbFTF/ASmDBNGzUE33vE33vRWLF/19UsP9xS6H/e0aZ/4FClP+EQJH/gkKT
/31El/96RZn/eUaamn1El4RAkXtGmV9UsCly3YX8I3Xi/0Vjxv9rTqb/iD6NojB4/6Yudf+nLXSkL3b/oi8veJk1f2tOpiN14gOF
FH3u/zNs1P9fVbH/iD6O/6Qwd/+xKGz/tiVn/7gkZmX/tyRmtiVnpDB3X1WxFH3u+D9myv9vS6P/mTR/ur0iYrEobG9Loxl66uf/
RGPG/3ZInf+gMXr/tiZo/7wiYrwiYqAxekRjxsX/eEec/6IweXlGAIFQqHESUgFAQEBEgAChBQYIJQQCAwC0GhKAURkGAwgQCCFA
GIAgIQAIAIAgAQAAAQgQACGgEIojmWQxYInE1DMsJ6XPLKI3BBB/fpFwbXWrd+iWhmEQ+DFr/FDKMYwoKfcHCJXb/YMeG5DCATGn
geDhIAAo480zk/SGAALuDdszPj2GY7lbJFc5qUomIWQKViSXiAxHYtZ2naah9t4YcqqRaj6jBbGy1w4oDf8L0yJWbsgIkNowvx3D
9IZGEhwOUW8I5PWG7dcbqkduuBO5IeY2jAcdTIT6gz2AcjiASMZH5+Pqr0/PdShrgLoMEUp8Qu3CdIjlhsjGmyL8CYnjqKlnWdsb
rqHwYKIhF0mHp7vWWO+qYm9WUOr+n5IdTJTgg9KD6WeCv5c93xC8BJr2971vP01Jz/r788FLhNhdpB6+7kZn0VXIUUAeq39SdPsE
mR4CyuURwYXmEPTGRh8sByjRlx80vyYgo/vIn6HYP3EgbxcyMB2U3DD0g3WAkjzKB6FvRsH9B9YR/XwMyjiMCAFl+vSot7mTGN/6
oS9aeJZC/lCv3MaKxlvutNCX7spv6DClDD7tsofNAsPe6sGEKD5Qc6T0kHQeQEQvSYEUdns3ypJvWqfSzk8dyUJ017UmNZFK7KQa
SZMXwxorFCMSJlJGaKIpCpekkRReRKMpuORikBLwBCMRSaFpsf1CEr6ZRuv66pmQk57n3kkpcIFGV04SXDhiEhaRqsDlSoQ3y3GR
gHxRkzBUChA5TvTffbk46K3tDTqxASk0qLnlhrgIzrBGanOrH19tL2VkBkUVEJ6lN8TrDYvOpDERCwYrdV9M3Ke0Mvq9Bic2BDLm
0c83bA/BofrpDXfIDXFgH4b/MF9MH9QDT/45hCb1R/4cSrn5jMX5L3xlyCeaR82B4UKyvqen6m64yI8RuldB7PZ1Fr2qijwfjqCe
Ul950uBAodmDqs0N5MS6wMnOTU+k+ynM/c9q1geKlq7QWZtXEwZst/a61diulcsPzq1wjtVJRBrIl94Ql8SB8ysXYbaft9jUT0LT
q87RKKe+okXRWFSASLvx8j3PnrAUps9H
"""

private let positionLineReferences = """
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
AlHTOVYgNcSkAVhKghUGi4KkMI3jAg==
"""
