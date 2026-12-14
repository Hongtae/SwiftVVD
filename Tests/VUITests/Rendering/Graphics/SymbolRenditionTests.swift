import Foundation
import VVD
import XCTest
@testable import VUI

final class SymbolRenditionTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() { retainedDeviceResources = nil }
    func testAuthoredRenditionKeepsCanvasMetricsSeparateFromOutlineBounds() throws {
        guard let device = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let asset = try Fixture()
        defer { asset.remove() }
        let image = Image("metricMedium", variableValue: nil, bundle: asset.bundle)
        let cases: [(point: CGFloat, display: CGFloat, width: CGFloat, height: CGFloat, baseline: CGFloat)] = [
            (13, 1, 7, 8, 10), (13, 2, 6.5, 7.5, 9.5),
            (12.5, 1, 6, 8, 10), (12.5, 2, 6, 7.5, 9.5),
            (100, 1, 48, 57, 73), (100, 2, 47.5, 56.5, 72.5),
            (12.5, 1.5, 6, 7.333333492279053, 9.333333492279053),
        ]
        for value in cases {
            var environment = EnvironmentValues()
            environment.font = .system(size: value.point)
            environment.displayScale = value.display
            let context = makeContext(environment: environment, queue: queue)
            let resolved = context.resolve(image)
            XCTAssertEqual(resolved.size.width, value.width, accuracy: 1e-12, "\(value)")
            XCTAssertEqual(resolved.size.height, value.height, accuracy: 1e-12, "\(value)")
            XCTAssertEqual(resolved.baseline, value.baseline, accuracy: 1e-12, "\(value)")
        }
    }

    func testAuthoredRenditionsAcrossWeightsSizesAndRecordedDrawing() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let asset = try Fixture()
        defer { asset.remove() }
        let weights: [VUI.Font.Weight] = [.ultraLight, .thin, .light, .regular, .medium,
                                     .semibold, .bold, .heavy, .black]
        let scales: [VUI.Image.Scale] = [.small, .medium, .large]
        let frame = CGRect(x: 0, y: 0, width: 560, height: 140)
        for (start, name, point, display, scale, results) in SymbolRenditionFixtures.groups {
            let expected = results.split(separator: ";").map {
                $0.split(separator: ",").map { Double($0)! }
            }
            for (weight, row) in expected.enumerated() {
                var environment = EnvironmentValues()
                environment.font = .system(size: point, weight: weights[weight])
                environment.displayScale = display
                environment.imageScale = scales[scale]
                let input = Image(name, variableValue: nil, bundle: asset.bundle)
                let label = "\(name) point=\(point) display=\(display) scale=\(scale) weight=\(weight)"
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                        viewport: frame, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: frame.size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    func paint(_ drawing: inout GraphicsContext) throws {
                        var resolved = drawing.resolve(input)
                        XCTAssertEqual(resolved.size.width, row[0], label)
                        XCTAssertEqual(resolved.size.height, row[1], label)
                        XCTAssertEqual(resolved.baseline, row[2], label)
                        resolved.shading = .color(.white)
                        drawing.draw(resolved, at: CGPoint(x: 70, y: 70))
                        if row[3] < 0 {
                            XCTAssertNil(resolved.resolved.contents, label)
                            return
                        }
                        drawing.draw(resolved, in: CGRect(x: 150, y: 20, width: 110, height: 100))
                        var parser = SVGPathDataParser(SymbolRenditionFixtures.referencePaths[Int(row[3])])
                        let path = try XCTUnwrap(parser.parse())
                        for rect in [CGRect(x: 70-row[0]/2, y: 70-row[1]/2, width: row[0], height: row[1]),
                                     CGRect(x: 150, y: 20, width: 110, height: 100)] {
                            var reference = drawing
                            reference.translateBy(x: rect.minX+280, y: rect.minY)
                            reference.scaleBy(x: point/13*rect.width/row[0], y: point/13*rect.height/row[1])
                            reference.fill(path, with: .color(.white))
                        }
                    }
                    if recorded {
                        var recorder = context.recordingContext(size: frame.size)
                        try paint(&recorder)
                        try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                    } else { try paint(&context) }
                    let done = expectation(description: "rendition readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    var maximumDifference = 0
                    for y in 0..<140 {
                        for x in 0..<(280*4) {
                            maximumDifference = max(maximumDifference,
                                abs(Int(pixels[y*560*4+x])-Int(pixels[(y*560+280)*4+x])))
                        }
                    }
                    XCTAssertLessThanOrEqual(maximumDifference, 1, label)
                    if recorded { XCTAssertTrue(pixels == immediate, label) }
                    else { immediate = pixels }
                    if let output = ProcessInfo.processInfo.environment["VUI_SYMBOL_RENDITION_CAPTURE"] {
                        let directory = URL(fileURLWithPath: output, isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let id = String(format: "%04d", start+weight)
                        try Data(pixels).write(to: directory.appendingPathComponent(
                            "\(id)-\(recorded ? "recorded" : "immediate").rgba"))
                    }
                }
            }
        }
    }

    func testRenderingGlyphCacheReleasesItsLastModelReference() throws {
        let asset = try Fixture()
        defer { asset.remove() }
        let catalog = SymbolAssetCatalog(bundle: asset.bundle)
        var environment = EnvironmentValues()
        environment.font = .system(size: 13)
        let key = NamedImage.VectorKey(name: "metricMedium", location: .bundle(asset.bundle), in: environment)
        let glyph = try XCTUnwrap(catalog.glyph(for: key))
        let otherGlyph = try XCTUnwrap(catalog.glyph(for: key))
        weak var retained: RBSymbol.Glyph?
        do {
            let first = RBSymbol.Model(glyph: glyph, renderingMode: 0, flipsRightToLeft: false)
            let second = RBSymbol.Model(glyph: otherGlyph, renderingMode: 0, flipsRightToLeft: false)
            retained = first.glyphInfo
            XCTAssertTrue(first.glyphInfo === second.glyphInfo)
            let flipped = RBSymbol.Model(glyph: glyph, renderingMode: 0, flipsRightToLeft: true)
            XCTAssertFalse(first.glyphInfo === flipped.glyphInfo)
        }
        XCTAssertNil(retained)
    }

    func testNaturalCatalogRasterKeepsTheAuthoredPointTransform() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let asset = try Fixture()
        defer { asset.remove() }
        for (point, scale) in [(13.0, 1.0), (13.0, 2.0), (12.5, 2.0)] {
            var environment = EnvironmentValues()
            environment.font = .system(size: point)
            environment.displayScale = scale
            let context = makeContext(environment: environment, queue: queue)
            let image = context.resolve(Image("metricMedium", variableValue: nil, bundle: asset.bundle)).resolved
            let actual = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: context))
            XCTAssertTrue(actual === image.render(at: image.size, prefersMask: false, in: context))
            XCTAssertEqual(actual.pixelSize, image.size * scale)
            var parser = SVGPathDataParser(SymbolRenditionFixtures.referencePaths[3])
            let path = try XCTUnwrap(parser.parse())
            let expected = try XCTUnwrap(context.rasterizeImage(size: image.size, imageScale: scale,
                prefersMask: false) { drawing in
                    var drawing = drawing
                    drawing.scaleBy(x: point/13, y: point/13)
                    drawing.fill(path, with: .color(.black))
                })
            RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let done = expectation(description: "catalog raster readback")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            XCTAssertEqual(try readGraphicsRGBA8(XCTUnwrap(actual.texture), device: device),
                           try readGraphicsRGBA8(XCTUnwrap(expected.texture), device: device))
        }
    }

    private func makeContext(environment: EnvironmentValues, queue: CommandQueue) -> GraphicsContext {
        let frame = CGRect(x: 0, y: 0, width: 280, height: 140)
        return GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: queue))
    }

    private struct Fixture {
        let bundle: Bundle
        let directory: URL

        init() throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("SymbolRendition-\(UUID().uuidString).bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "org.vvd.SymbolRenditionFixture.\(UUID().uuidString)",
                        "CFBundleName": "SymbolRenditionFixture", "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: directory.appendingPathComponent("Info.plist"))
            // These original contours have distinct outline and layout extents.
            let path = "M-4.440892098500626e-16 -4.440892098500626e-16L1.5964899999999997 -4.440892098500626e-16L1.5964899999999997 5.701749999999999L6.157889999999998 5.701749999999999L6.157889999999998 7.29824L-4.440892098500626e-16 7.29824Z"
            let svg = "<svg viewBox=\"0 0 6.15789 7.29825\"><path d=\"\(path)\"/></svg>"
            for (name, metadata) in SymbolRenditionFixtures.assets {
                try Data(svg.utf8).write(to: directory.appendingPathComponent("\(name).svg"))
                try Data(metadata.utf8).write(to: directory.appendingPathComponent("\(name).layers.json"))
            }
            self.directory = directory
            self.bundle = try XCTUnwrap(Bundle(url: directory))
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
