import Foundation
import VVD
import XCTest
@testable import VUI

final class SymbolDirectionTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() { retainedDeviceResources = nil }

    func testDirectionalLookupAdjustsLayoutAndSelectsAuthoredVariant() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let catalog = NamedImage.sharedCache.catalog(for: fixture.bundle)
        for name in ["fixed", "entryLTR", "entryRTL", "paired"] {
            for rtl in [false, true] {
                var environment = EnvironmentValues()
                environment.font = .system(size: 13)
                environment.imageScale = .small
                environment.layoutDirection = rtl ? .rightToLeft : .leftToRight
                let key = NamedImage.VectorKey(name: name, location: .bundle(fixture.bundle), in: environment)
                let info = try XCTUnwrap(NamedImage.sharedCache[key, catalog])
                let flip = name == "entryLTR" && rtl || name == "entryRTL" && !rtl
                XCTAssertEqual(info.flipsRightToLeft, flip, "\(name) rtl=\(rtl)")
                XCTAssertEqual(info.layoutMetrics?.alignmentOrigin.x, flip ? 2 : 1, "\(name) rtl=\(rtl)")
                var parser = SVGPathDataParser(SymbolDirectionFixtures.paths[name == "paired" && rtl ? 6 : 0])
                XCTAssertEqual(info.glyph.symbol.layers.first?.path.boundingRect, parser.parse()?.boundingRect)
                let path = try XCTUnwrap(info.glyph.symbol.layers.first?.path)
                // Equal extents cannot distinguish the two independently authored contours.
                XCTAssertEqual(path.contains(CGPoint(x: 5, y: 1)), name == "paired" && rtl)
                XCTAssertEqual(path.contains(CGPoint(x: 5, y: 6.5)), !(name == "paired" && rtl))
            }
        }
    }

    func testDirectionalDrawingKeepsRawRastersSeparateFromPresentation() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let fixture = try Fixture()
        defer { fixture.remove() }
        let scales: [VUI.Image.Scale] = [.small, .medium, .large]
        let weights: [VUI.Font.Weight] = [.regular, .bold]
        let frame = CGRect(x: 0, y: 0, width: 560, height: 140)
        var firstNamedRasters: [Int: ImageTexture] = [:]
        for (nameIndex, name) in ["fixed", "entryLTR", "entryRTL", "paired"].enumerated() {
            for (caseIndex, value) in SymbolDirectionFixtures.cases.enumerated() {
                var previousRaw: ImageTexture?
                var previousImage: GraphicsImage?
                var previousPixels: [UInt8] = []
                for rtl in [false, true] {
                    let flip = name == "entryLTR" && rtl || name == "entryRTL" && !rtl
                    let alternate = name == "paired" && rtl
                    let label = "\(name) \(caseIndex) rtl=\(rtl)"
                    let id = String(format: "%04d", nameIndex*72+caseIndex*2+(rtl ? 1 : 0))
                    var environment = EnvironmentValues()
                    environment.font = .system(size: value.point, weight: weights[value.weight])
                    environment.displayScale = value.display
                    environment.imageScale = scales[value.scale]
                    environment.layoutDirection = rtl ? .rightToLeft : .leftToRight
                    let input = Image(name, variableValue: nil, bundle: fixture.bundle)
                    var parser = SVGPathDataParser(SymbolDirectionFixtures.paths[
                        value.scale*2+value.weight+(alternate ? 6 : 0)])
                    let path = try XCTUnwrap(parser.parse())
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
                            XCTAssertEqual(resolved.size, CGSize(width: value.values[0], height: value.values[1]), label)
                            XCTAssertEqual(resolved.baseline, value.values[2], label)
                            let metrics = try XCTUnwrap(input.provider.resolveImage(in: drawing).layoutMetrics)
                            XCTAssertEqual(metrics.alignmentOrigin,
                                CGPoint(x: value.values[flip ? 5 : 3], y: value.values[flip ? 6 : 4]), label)
                            resolved.shading = .color(.white)
                            drawing.draw(resolved, at: CGPoint(x: 70, y: 70))
                            drawing.draw(resolved, in: CGRect(x: 150, y: 20, width: 110, height: 100))
                            for rect in [CGRect(x: 70-resolved.size.width/2, y: 70-resolved.size.height/2,
                                                width: resolved.size.width, height: resolved.size.height),
                                         CGRect(x: 150, y: 20, width: 110, height: 100)] {
                                var reference = drawing
                                reference.translateBy(x: rect.minX+280+(flip ? rect.width : 0), y: rect.minY)
                                reference.scaleBy(x: (flip ? -1 : 1)*value.point/13*rect.width/resolved.size.width,
                                                  y: value.point/13*rect.height/resolved.size.height)
                                reference.fill(path, with: .color(.white))
                            }
                        }
                        if recorded {
                            var recorder = context.recordingContext(size: frame.size)
                            try paint(&recorder)
                            try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                        } else { try paint(&context) }
                        try waitForCommands(commands)
                        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                        var maximum = 0
                        for y in 0..<140 {
                            for x in 0..<1120 {
                                maximum = max(maximum, abs(Int(pixels[y*2240+x])-Int(pixels[y*2240+x+1120])))
                            }
                        }
                        XCTAssertLessThanOrEqual(maximum, 1, label)
                        if recorded { XCTAssertTrue(pixels == immediate, label) }
                        else { immediate = pixels }
                        if let output = ProcessInfo.processInfo.environment["VUI_SYMBOL_DIRECTION_CAPTURE"] {
                            let directory = URL(fileURLWithPath: output, isDirectory: true)
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            try Data(pixels).write(to: directory.appendingPathComponent(
                                "\(id)-\(recorded ? "recorded" : "immediate").rgba"))
                        }
                        if recorded { continue }
                        let image = context.resolve(input).resolved
                        let raw = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: context))
                        let reference = try XCTUnwrap(context.rasterizeImage(size: image.size,
                            imageScale: value.display, prefersMask: false) { drawing in
                                var drawing = drawing
                                drawing.scaleBy(x: value.point/13, y: value.point/13)
                                drawing.fill(path, with: .color(.black))
                            })
                        try waitForCommands(XCTUnwrap(queue.makeCommandBuffer()))
                        let rawPixels = try readGraphicsRGBA8(XCTUnwrap(raw.texture), device: device)
                        let referencePixels = try readGraphicsRGBA8(XCTUnwrap(reference.texture), device: device)
                        XCTAssertTrue(rawPixels == referencePixels, label)
                        if rtl {
                            XCTAssertEqual(raw === previousRaw, name != "paired", label)
                            XCTAssertEqual(rawPixels == previousPixels, name != "paired", label)
                            if name != "fixed" { XCTAssertNotEqual(image, previousImage, label) }
                        }
                        previousRaw = raw
                        previousPixels = rawPixels
                        previousImage = image
                        if !rtl {
                            if name == "fixed" { firstNamedRasters[caseIndex] = raw }
                            else { XCTAssertFalse(raw === firstNamedRasters[caseIndex], label) }
                        }
                    }
                }
            }
        }
    }

    private func waitForCommands(_ commands: CommandBuffer) throws {
        let complete = expectation(description: "directional raster completion")
        commands.addCompletedHandler { _ in complete.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [complete], timeout: 10)
    }

    private struct Fixture {
        let directory: URL
        let bundle: Bundle

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("SymbolDirection-\(UUID().uuidString).bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "org.vvd.SymbolDirection.\(UUID().uuidString)",
                        "CFBundleName": "SymbolDirection", "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: directory.appendingPathComponent("Info.plist"))
            let original = try XCTUnwrap(SymbolRenditionFixtures.assets["metricShape"])
            let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(original.utf8)) as? [String: Any])
            var alternate = metadata
            var renditions = try XCTUnwrap(alternate["renditions"] as? [String: Any])
            var variants = try XCTUnwrap(renditions["variants"] as? [[String: Any]])
            let alternatePaths = [
                "M0 0L5.47368 0L5.47368 0.91228L0.91228 0.91228L0.91228 6.84210L0 6.84210Z",
                SymbolDirectionFixtures.paths[6],
                "M0 0L7.29824 0L7.29824 2.73684L2.73684 2.73684L2.73684 8.21052L0 8.21052Z",
            ]
            for index in variants.indices { variants[index]["paths"] = [alternatePaths[index]] }
            renditions["variants"] = variants
            alternate["renditions"] = renditions
            for name in ["original", "alternate", "fixed", "entryLTR", "entryRTL", "paired"] {
                var value = name == "alternate" ? alternate : metadata
                switch name {
                case "entryLTR":
                    value["directionalVariants"] = [["direction": "leftToRight", "resource": "original"]]
                case "entryRTL":
                    value["directionalVariants"] = [["direction": "rightToLeft", "resource": "original"]]
                case "paired":
                    value["directionalVariants"] = [["direction": "leftToRight", "resource": "original"],
                                                    ["direction": "rightToLeft", "resource": "alternate"]]
                default: break
                }
                try JSONSerialization.data(withJSONObject: value)
                    .write(to: directory.appendingPathComponent(name+".layers.json"))
                let path = name == "alternate" ? alternatePaths[1] : SymbolDirectionFixtures.paths[0]
                let svg = "<svg viewBox=\"0 0 6.15789 7.29825\"><path d=\"\(path)\"/></svg>"
                try Data(svg.utf8).write(to: directory.appendingPathComponent(name+".svg"))
            }
            bundle = try XCTUnwrap(Bundle(url: directory))
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
