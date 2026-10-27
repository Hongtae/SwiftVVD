import Foundation
import VVD
import XCTest
@testable import VUI

final class RBRoundedStrokeOwnerTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    private let rect = CGRect(x: 4, y: 5, width: 16, height: 14)

    func testRoundedElementKeepsOriginalArgumentsAndFamilyCallbacks() throws {
        for continuous in [false, true] {
            var source = RBPath.roundedRectElement(rect, cornerSize: CGSize(width: 3, height: 3),
                                                   continuous: continuous)
            weak var owner = source.context
            XCTAssertTrue(owner is RBPath.SingleElementPath<RBPath.RoundedRectArgs>.Info)
            var copy = source
            let other = RBPath.roundedRectElement(rect.offsetBy(dx: 32, dy: 32),
                cornerSize: CGSize(width: 5, height: 5), continuous: continuous)
            XCTAssertTrue(source.callbacks === other.callbacks)
            XCTAssertFalse(source.context === other.context)
            XCTAssertEqual(source.singleCommand,
                .primitive(kind: continuous ? 9 : 8, arguments: [4, 5, 16, 14, 3, 3], matrix: nil))
            source.release()
            XCTAssertNotNil(owner)
            var actual: [Path.Element] = []
            copy.forEach { actual.append($0) }
            var expected: [Path.Element] = []
            Path(roundedRect: rect, cornerRadius: 3, style: continuous ? .continuous : .circular)
                .forEach { expected.append($0) }
            XCTAssertEqual(actual, expected)
            copy.release()
            XCTAssertNil(owner)
        }
    }

    func testStrokeCopiesOwnMetadataAfterSourceHeapRetires() throws {
        for count in [2, 80] {
            var sourceHeap: RBHeap.Storage? = .make(inlineCapacity: 256)
            let itemHeap = RBHeap.Storage.make(inlineCapacity: 256)
            let frameHeap = RBHeap.Storage.make(inlineCapacity: 256)
            let pattern = Array(repeating: [CGFloat(2), CGFloat(3)], count: count / 2).flatMap { $0 }
            var source = try XCTUnwrap(RBCoverage.Stroke<RBCoverage.StrokeablePath>(
                path: Path(roundedRect: rect, cornerRadius: 3),
                style: .init(lineWidth: 3, dash: pattern, dashPhase: 1), mode: 1, heap: sourceHeap!))
            weak var owner = source.path.path.context
            XCTAssertTrue(owner is RBPath.SingleElementPath<RBPath.RoundedRectArgs>.Info)
            XCTAssertEqual(sourceHeap!.header.entryCount, count == 2 ? 0 : 1)
            var item = source.copy(in: itemHeap)
            XCTAssertTrue(item.path.path.context === owner)
            XCTAssertNotEqual(item.path.dash.baseAddress, source.path.dash.baseAddress)
            source.destroy()
            sourceHeap = nil
            XCTAssertNotNil(owner)
            XCTAssertEqual(Array(item.path.dash), pattern.map(Float.init))
            var frame = item.copy(in: frameHeap)
            XCTAssertTrue(frame.path.path.context === owner)
            XCTAssertNotEqual(frame.path.dash.baseAddress, item.path.dash.baseAddress)
            item.destroy()
            XCTAssertEqual(Array(frame.path.dash), pattern.map(Float.init))
            XCTAssertEqual(frame.path.width, 3)
            XCTAssertEqual(frame.path.phase, 1)
            XCTAssertNil(frame.path.transform)
            frame.destroy()
            XCTAssertNil(owner)
        }
    }

    func testRecordedDashedRoundedCoverageKeepsTheSharedSourceFamilyAcrossPaints() throws {
        for paint in 0..<3 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 24, height: 24))
            var drawing = GraphicsContext(recording: list, environment: .init(), inputs: .init(
                sceneResources: SceneResources(), viewport: CGRect(x: 0, y: 0, width: 24, height: 24),
                contentScaleFactor: 1, resourceCommandQueue: nil))
            drawing.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)), style: .init(antialiased: false))
            let shading: GraphicsContext.Shading
            switch paint {
            case 0: shading = .color(.red)
            case 1: shading = .linearGradient(Gradient(colors: [.red, .blue]), startPoint: .zero,
                                              endPoint: CGPoint(x: 24, y: 24))
            default:
                shading = .shader(Shader(function: ShaderFunction(library: ShaderLibrary(data: Data()), name: "source"),
                                         arguments: [.float4(1, 0, 0, 1)]))
            }
            drawing.stroke(Path(roundedRect: rect, cornerRadius: 3), with: shading,
                           style: .init(lineWidth: 3, dash: [2, 3], dashPhase: 1))
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.singleItem)
            let owner: AnyObject?
            if let value = item as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
                owner = value.coverage.path.path.context
            } else if let value = item as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
                owner = value.coverage.path.path.context
            } else if let value = item as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> {
                owner = value.coverage.path.path.context
            } else { return XCTFail("Missing retained rounded Stroke coverage for paint \(paint)") }
            XCTAssertTrue(owner is RBPath.SingleElementPath<RBPath.RoundedRectArgs>.Info)
            withExtendedLifetime(contents) {}
        }
    }

    @MainActor
    func testCompleteOwnerInputsAcrossReplacementRetirementAndReplay() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rounded_stroke_owner", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid rounded stroke owner reference")
        }
        let original = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(original.count, 24 * 2304)
        let base = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: base.deletingLastPathComponent()
            .appendingPathComponent(base.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        let library = ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
                            arguments: [.float4(1, 0, 0, 1)])
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 0..<24 {
                var expected: [UInt8]?
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                    retainedResources = drawing.deviceResources
                    drawing.clear(with: .clear)
                    func draw(_ context: inout GraphicsContext) {
                        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)), style: .init(antialiased: false))
                        let shading: GraphicsContext.Shading
                        switch scene / 8 {
                        case 0: shading = .color(.red)
                        case 1: shading = .linearGradient(Gradient(colors: [.red, .blue]), startPoint: .zero,
                                                         endPoint: CGPoint(x: 24, y: 24))
                        default: shading = .shader(shader)
                        }
                        let pattern = Array(repeating: [CGFloat(2), CGFloat(3)], count: scene % 8 / 4 == 0 ? 1 : 40).flatMap { $0 }
                        context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: shading,
                                       style: .init(lineWidth: 3, dash: pattern, dashPhase: 1))
                        if scene % 4 / 2 == 1 {
                            context.stroke(Path(roundedRect: CGRect(x: 32, y: 32, width: 16, height: 14), cornerRadius: 5),
                                with: shading, style: .init(lineWidth: 7, dash: [5, 1], dashPhase: 2))
                        }
                    }
                    var retainedSource: GraphicsContext?
                    if recorded {
                        let contents: RBMovedDisplayListContents
                        do {
                            var source = drawing.recordingContext(size: CGSize(width: 24, height: 24))
                            draw(&source)
                            contents = source.recording!.moveContents()
                            if scene % 2 == 0 { retainedSource = source }
                        }
                        contents.draw(in: drawing)
                    } else { draw(&drawing) }
                    drawing.finish()
                    let done = expectation(description: "Rounded stroke owner")
                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device, clampsRGBToAlpha: false)
                    let reference = original[scene*2304..<(scene+1)*2304]
                    let maximum = zip(pixels, reference).map { abs(Int($0)-Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene) recorded=\(recorded)")
                    if let expected { XCTAssertEqual(pixels, expected) }
                    else { expected = pixels }
                    if let directory = ProcessInfo.processInfo.environment["VUI_ROUNDED_OWNER_EXPORT"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: folder.appendingPathComponent("\(scene)-\(recorded).rgba"))
                    }
                    withExtendedLifetime((drawing, retainedSource)) {}
                }
            }
        }
    }
}
