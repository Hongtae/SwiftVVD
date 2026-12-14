import Foundation
import VVD
import XCTest
@testable import VUI

final class SymbolLayerValueTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() { retainedDeviceResources = nil }

    private let inputs: [Double?] = [nil, -1, 0, Double(Float.leastNonzeroMagnitude),
        0.1, 0.2, Double(Float(0.34).nextDown), Double(Float(0.34)),
        0.5, Double(Float(0.68).nextDown), Double(Float(0.68)), 0.8, 1, 2,
        .infinity, -.infinity, .nan, Double(Float(0.2).nextDown),
        Double(Float(0.65).nextDown), Double(Float(0.65)), 0.9]

    // Each entry is the number of fully visible bars in the original input.
    // Omitted and nonfinite values leave all three layers fully visible.
    private let visibleCounts = [3,0,0,1,1,2,2,2,2,3,3,3,3,3,3,3,3,1,2,3,3]

    func testResolvedSymbolEqualityKeepsOwnerAndCapturedInputs() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        let context = GraphicsContext(recording: RBDisplayList(viewport: .zero), environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: .zero, contentScaleFactor: 1,
                          resourceCommandQueue: nil))
        let source = Image("layerBars", variableValue: 0.1, bundle: fixture.bundle)
        let first = context.resolve(source).resolved
        let copied = first
        let fresh = context.resolve(source).resolved
        XCTAssertEqual(first, copied)
        XCTAssertNotEqual(first, fresh)
        let nan = context.resolve(Image("layerBars", variableValue: .nan, bundle: fixture.bundle)).resolved
        let copiedNaN = nan
        XCTAssertEqual(nan, copiedNaN)

        let catalog = SymbolAssetCatalog(bundle: fixture.bundle)
        let key = NamedImage.VectorKey(name: "layerBars", location: .bundle(fixture.bundle), in: environment)
        let glyph = try XCTUnwrap(catalog.glyph(for: key))
        var inputs = ImageResolutionContext(environment: environment)
        let original = SymbolImageContents(glyph: glyph, variableValue: 0.1, catalog: catalog,
                                           location: key.location, resolutionContext: inputs)
        let animator = try XCTUnwrap(original.animator)
        inputs.symbolAnimator = animator
        let neighbor = SymbolImageContents(glyph: glyph, variableValue: 0.15, catalog: catalog,
                                           location: key.location, resolutionContext: inputs)
        XCTAssertTrue(neighbor.animator === animator)
        XCTAssertEqual(original.animatorVersion, neighbor.animatorVersion)
        XCTAssertEqual(original, neighbor)

        inputs.environment.layoutDirection = .rightToLeft
        let opposite = SymbolImageContents(glyph: glyph, variableValue: 0.15, catalog: catalog,
                                           location: key.location, resolutionContext: inputs)
        XCTAssertEqual(opposite.animatorVersion, neighbor.animatorVersion)
        XCTAssertEqual(opposite.flipsRightToLeft, neighbor.flipsRightToLeft)
        XCTAssertNotEqual(neighbor, opposite)
        let held = opposite
        inputs.environment.symbolRenderingMode = .palette
        let changed = SymbolImageContents(glyph: glyph, variableValue: 0.15, catalog: catalog,
                                         location: key.location, resolutionContext: inputs)
        XCTAssertTrue(changed.animator === animator)
        XCTAssertNotEqual(changed.animatorVersion, held.animatorVersion)
        XCTAssertNotEqual(changed, held)
        XCTAssertEqual(held, opposite)
        XCTAssertNotEqual(neighbor, opposite)
        XCTAssertEqual(neighbor.layoutDirection, .leftToRight)
        XCTAssertEqual(opposite.layoutDirection, .rightToLeft)
        let differentLocation = SymbolImageContents(glyph: glyph, variableValue: 0.15, catalog: catalog,
            location: .system, resolutionContext: inputs)
        XCTAssertEqual(changed.animatorVersion, differentLocation.animatorVersion)
        XCTAssertNotEqual(changed, differentLocation)
        let sameLocation = SymbolImageContents(glyph: glyph, variableValue: 0.15, catalog: catalog,
            location: .bundle(fixture.bundle), resolutionContext: inputs)
        XCTAssertEqual(changed, sameLocation)
        let raw = SymbolImageContents(symbol: glyph.symbol)
        XCTAssertEqual(raw, SymbolImageContents(symbol: glyph.symbol))
        XCTAssertNotEqual(raw, changed)
    }

    func testRenderingModeProviderPreservesNestedPrecedence() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        environment.symbolRenderingMode = .hierarchical
        let context = GraphicsContext(recording: RBDisplayList(viewport: .zero), environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: .zero, contentScaleFactor: 1,
                          resourceCommandQueue: nil))
        let source = Image("layerBars", variableValue: 0.1, bundle: fixture.bundle)
        let inputs = [source, source.symbolRenderingMode(.monochrome),
            source.symbolRenderingMode(.palette).symbolRenderingMode(.monochrome),
            source.symbolRenderingMode(.palette).symbolRenderingMode(nil),
            source.symbolRenderingMode(nil).symbolRenderingMode(.palette)]
        let expected: [UInt32] = [3,1,4,4,3]
        for (image, mode) in zip(inputs, expected) {
            guard case let .vectorGlyph(contents) = context.resolve(image).resolved.contents else {
                return XCTFail("Expected configured vector contents")
            }
            XCTAssertEqual(contents.animator?.renderingMode, mode)
        }
        var optionEnvironment = environment
        optionEnvironment.symbolVariableValueMode = .color
        optionEnvironment.symbolColorRenderingMode = .flat
        var optionContext = context
        optionContext.environment = optionEnvironment
        let optionInputs = [source,
            source.symbolVariableValueMode(.draw).symbolColorRenderingMode(.gradient),
            source.symbolVariableValueMode(.draw).symbolVariableValueMode(.color)
                .symbolColorRenderingMode(.gradient).symbolColorRenderingMode(.flat),
            source.symbolVariableValueMode(nil).symbolVariableValueMode(.draw)
                .symbolColorRenderingMode(nil).symbolColorRenderingMode(.gradient)]
        for (image, flags) in zip(optionInputs, [UInt8(18),33,33,18]) {
            guard case let .vectorGlyph(contents) = optionContext.resolve(image).resolved.contents else {
                return XCTFail("Expected configured vector contents")
            }
            XCTAssertEqual(contents.animator?.renderingOptions, flags)
        }
        XCTAssertEqual(environment.symbolRenderingMode?.storage, .hierarchical)
    }

    func testModeAndValueMutationsPreserveHeldPresentations() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        let catalog = SymbolAssetCatalog(bundle: fixture.bundle)
        let key = NamedImage.VectorKey(name: "layerBars", location: .bundle(fixture.bundle), in: environment)
        let glyph = try XCTUnwrap(catalog.glyph(for: key))
        let animator = RBSymbolAnimator(glyph: glyph, flipsRightToLeft: false, variableValue: 0.1)
        let first = try XCTUnwrap(animator.presentation.symbols.first)
        XCTAssertEqual(first.model.alpha(3), Float(46)*(1/255))
        XCTAssertEqual(first.model.alpha(4), Float(46)*(1/255))
        XCTAssertEqual(first.model.alpha(255), Float(46)*(1/255))
        let version = animator.version
        animator.setVariableValue(0.15)
        XCTAssertEqual(animator.variableValue, 0.15)
        XCTAssertEqual(animator.version, version)
        XCTAssertTrue(animator.presentation.symbols[0].model === first.model)
        animator.setVariableValue(0.2)
        let second = animator.presentation.symbols[0]
        XCTAssertEqual(animator.version, version + 1)
        XCTAssertFalse(second.model === first.model)
        XCTAssertTrue(second.model.glyphInfo === first.model.glyphInfo)
        XCTAssertEqual(first.layers.map(\.alpha), [1,0.3,0.3])
        XCTAssertEqual(second.layers.map(\.alpha), [1,1,0.3])
        animator.setRenderingMode(3)
        let hierarchy = animator.presentation.symbols[0]
        XCTAssertEqual(hierarchy.model.glyphVersion, first.model.glyphVersion + 1)
        XCTAssertEqual(hierarchy.model.glyphInfo.renderingMode, 3)
        XCTAssertEqual(hierarchy.layers.map(\.alpha), [1,1,Float(63)*(1/255)])
        XCTAssertEqual(first.model.renderingMode, 0)
        let hierarchyVersion = animator.version
        animator.setRenderingMode(3)
        XCTAssertEqual(animator.version, hierarchyVersion)
        animator.setRenderingOptions(33)
        let options = animator.presentation.symbols[0]
        XCTAssertFalse(options.model === hierarchy.model)
        XCTAssertTrue(options.model.glyphInfo === hierarchy.model.glyphInfo)
        XCTAssertEqual(options.model.glyphVersion, hierarchy.model.glyphVersion)
        XCTAssertEqual(hierarchy.model.renderingOptions, 0)
        XCTAssertEqual(options.model.renderingOptions, 33)
        animator.setRenderingOptions(256)
        let truncatedVersion = animator.version
        animator.setRenderingOptions(256)
        XCTAssertEqual(animator.renderingOptions, 0)
        XCTAssertEqual(animator.version, truncatedVersion + 1)
        animator.setVariableValue(.nan)
        let nanVersion = animator.version
        animator.setVariableValue(.nan)
        XCTAssertEqual(animator.version, nanVersion + 1)
        animator.setVariableValue(.infinity)
        let infinityVersion = animator.version
        animator.setVariableValue(.infinity)
        XCTAssertEqual(animator.version, infinityVersion)
        XCTAssertEqual(animator.presentation.symbols[0].layers.map(\.alpha),
            [1,Float(127)*(1/255),Float(63)*(1/255)])
    }

    func testImageViewReusesAnimatorAndResolvesChangedModeDependencies() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let graph = _AGGraph()
        try _AGGraph.withCurrent(graph) {
            var environment = EnvironmentValues()
            environment.font = .system(size: 40)
            environment.symbolRenderingMode = .hierarchical
            let source = graph.makeInput(value: Image("layerBars", variableValue: 0.1, bundle: fixture.bundle))
            let values = graph.makeInput(value: environment)
            let child: Attribute<ImageViewChild.Value> = graph.makeStatefulRule(ImageViewChild(view: source,
                backendSource: graph.makeInput(value: Optional<VUI.Image>.none),
                backendImage: graph.makeInput(value: Optional<ImageDrawing>.none), environment: values,
                transaction: graph.makeInput(value: Transaction()), time: graph.makeInput(value: Time(seconds: 0))))
            func resolvedAnimator() throws -> RBSymbolAnimator {
                let image = try XCTUnwrap(child.value.image)
                XCTAssertEqual(image.size, CGSize(width: 23, height: 23))
                guard case let .vectorGlyph(contents) = image.image.contents else {
                    throw NSError(domain: "SymbolLayerValueTests", code: 1)
                }
                return try XCTUnwrap(contents.animator)
            }
            let animator = try resolvedAnimator()
            let originalImage = try XCTUnwrap(child.value.image).image
            XCTAssertEqual(animator.renderingMode, 3)
            let first = animator.presentation.symbols[0]
            environment.symbolRenderingMode = .palette
            values.setValue(environment)
            XCTAssertTrue(try resolvedAnimator() === animator)
            XCTAssertEqual(animator.renderingMode, 4)
            XCTAssertNotEqual(originalImage, try XCTUnwrap(child.value.image).image)
            XCTAssertEqual(first.model.renderingMode, 3)
            let version = animator.version
            source.setValue(Image("layerBars", variableValue: 0.15, bundle: fixture.bundle))
            XCTAssertTrue(try resolvedAnimator() === animator)
            XCTAssertEqual(animator.variableValue, 0.15)
            XCTAssertEqual(animator.version, version)
            source.setValue(Image("layerBars", variableValue: 0.2, bundle: fixture.bundle)
                .symbolRenderingMode(.monochrome).symbolRenderingMode(.palette))
            XCTAssertTrue(try resolvedAnimator() === animator)
            XCTAssertEqual(animator.renderingMode, 1)
            XCTAssertEqual(animator.presentation.symbols[0].layers.map(\.alpha), [1,1,0.3])
            // Explicit mode shadows the environment key and its dependency.
            let held = animator.presentation.symbols[0].model
            let heldVersion = animator.version
            environment.symbolRenderingMode = .multicolor
            values.setValue(environment)
            XCTAssertTrue(try resolvedAnimator() === animator)
            XCTAssertTrue(animator.presentation.symbols[0].model === held)
            XCTAssertEqual(animator.version, heldVersion)
        }
    }

    func testRenderingFamiliesReachImmediateAndRecordedCanvasOutput() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let fixture = try Fixture()
        defer { fixture.remove() }
        let frame = CGRect(x: 0, y: 0, width: 96, height: 96)
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        let colors: [[UInt8]] = [[255,56,60], [52,199,89], [0,136,255]]
        let styles = colors.map { Color(.sRGB, red: Double($0[0])/255,
            green: Double($0[1])/255, blue: Double($0[2])/255) }
        environment.foregroundStyleLevels = .init(primary: AnyShapeStyle(styles[0]),
            secondary: AnyShapeStyle(styles[1]), tertiary: AnyShapeStyle(styles[2]))
        let modes: [SymbolRenderingMode?] = [nil, .monochrome, .multicolor, .hierarchical, .palette]
        let artworkColors: [[UInt8]] = [[192,64,32], [32,128,192], [96,160,48]]
        for name in ["layerBars", "fixedBars"] {
            for (modeIndex, mode) in modes.enumerated() {
                for index in inputs.indices {
                    var immediate: [UInt8] = []
                    for recorded in [false, true] {
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: frame, contentOffset: .zero,
                            contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                        retainedDeviceResources = context.deviceResources
                        context.clear(with: .clear)
                        func paint(_ drawing: inout GraphicsContext) {
                            let source = Image(name, variableValue: inputs[index], bundle: fixture.bundle)
                                .symbolRenderingMode(mode)
                            drawing.draw(drawing.resolve(source), at: CGPoint(x: 48, y: 48))
                        }
                        if recorded {
                            var recorder = context.recordingContext(size: frame.size)
                            paint(&recorder)
                            try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                        } else { paint(&context) }
                        let completed = expectation(description: "rendering family output")
                        commands.addCompletedHandler { _ in completed.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [completed], timeout: 10)
                        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                        let label = "\(name), mode \(modeIndex), input \(index), recorded \(recorded)"
                        for (bar, position) in [(39,53), (48,51), (56,48)].enumerated() {
                            let alpha: UInt8
                            if name == "layerBars", let input = inputs[index], input.isFinite {
                                alpha = bar < visibleCounts[index] ? 255 : (modeIndex == 3 ? 63 : 77)
                            } else { alpha = modeIndex == 3 ? [255,127,63][bar] : 255 }
                            let rgb = modeIndex == 2 ? artworkColors[bar] : colors[(modeIndex == 0 || modeIndex == 4) ? bar : 0]
                            let expected = rgb.map { UInt8((Double($0)*Double(alpha)/255).rounded()) } + [alpha]
                            let offset = (position.1*96+position.0)*4
                            for channel in 0..<4 {
                                XCTAssertLessThanOrEqual(abs(Int(pixels[offset+channel])-Int(expected[channel])),
                                    channel == 3 ? 0 : 1, label)
                            }
                        }
                        if recorded { XCTAssertTrue(pixels == immediate, label) }
                        else { immediate = pixels }
                        if let path = ProcessInfo.processInfo.environment["VUI_SYMBOL_MODE_CAPTURE"] {
                            let directory = URL(fileURLWithPath: path, isDirectory: true)
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            try Data(pixels).write(to: directory.appendingPathComponent(
                                "\(name)-\(modeIndex)-\(index)-\(recorded ? "recorded" : "immediate").rgba"))
                        }
                    }
                }
            }
        }
    }

    func testLayerValuesKeepSeparateModelsAndShareOnlyGlyphGeometry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let catalog = SymbolAssetCatalog(bundle: fixture.bundle)
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        let key = NamedImage.VectorKey(name: "layerBars", location: .bundle(fixture.bundle), in: environment)
        let glyph = try XCTUnwrap(catalog.glyph(for: key))
        var models: [RBSymbol.Model] = []
        for index in inputs.indices {
            let raw = inputs[index].map(Float.init) ?? .infinity
            let model = RBSymbol.Model(glyph: glyph, renderingMode: 0, flipsRightToLeft: false, variableValue: raw)
            models.append(model)
            if raw.isFinite { XCTAssertEqual(model.valueIndex, Float(visibleCounts[index])) }
            else { XCTAssertTrue(model.valueIndex.isNaN) }
            XCTAssertEqual(model.glyphInfo.layers.map(\.valueIndex), [1,2,3])
            XCTAssertEqual(model.glyphInfo.layers.map(\.valueThreshold), [0,0.2,0.65])
            XCTAssertTrue(model.glyphInfo === models[0].glyphInfo)
        }
        XCTAssertEqual(models[2].valueIndex, 0)
        XCTAssertEqual(models[5].valueIndex, 2)
        XCTAssertEqual(models[19].valueIndex, 3)
    }

    func testVariableLayerRastersKeepNaturalAndResizedCacheValuesSeparate() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let fixture = try Fixture()
        defer { fixture.remove() }
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        let frame = CGRect(x: 0, y: 0, width: 96, height: 96)
        let context = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: queue))
        for size in [CGSize(width: 23, height: 23), CGSize(width: 46, height: 46)] {
            var pixels: [[UInt8]] = []
            for input in [0.0, 0.1, 0.2, 0.65] {
                let resolved = context.resolve(Image("layerBars", variableValue: input, bundle: fixture.bundle)).resolved
                let resource = try XCTUnwrap(resolved.render(at: size, prefersMask: false, in: context))
                if size == CGSize(width: 23, height: 23) {
                    XCTAssertTrue(resource === resolved.render(at: size, prefersMask: false, in: context))
                }
                RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let completed = expectation(description: "variable raster production")
                commands.addCompletedHandler { _ in completed.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [completed], timeout: 10)
                let bytes = try readGraphicsRGBA8(XCTUnwrap(resource.texture), device: device)
                pixels.append(bytes)
                let scale = Int(size.width/23)
                for (bar, position) in [(2,17), (11,14), (19,11)].enumerated() {
                    let offset = ((position.1*scale)*Int(size.width)+position.0*scale)*4
                    XCTAssertEqual(bytes[offset+3], bar < pixels.count-1 ? 255 : 77)
                }
            }
            XCTAssertEqual(Set(pixels.map(Data.init)).count, 4)
        }
    }

    func testAuthoredVariableLayersReachImmediateAndRecordedCanvasOutput() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let fixture = try Fixture()
        defer { fixture.remove() }
        let frame = CGRect(x: 0, y: 0, width: 96, height: 96)
        var environment = EnvironmentValues()
        environment.font = .system(size: 40)
        for name in ["layerBars", "fixedBars"] {
            var immediate: [[UInt8]] = []
            for recorded in [false, true] {
                for index in inputs.indices {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: frame, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    func paint(_ drawing: inout GraphicsContext) {
                        var resolved = drawing.resolve(Image(name, variableValue: inputs[index], bundle: fixture.bundle))
                        XCTAssertEqual(resolved.size, CGSize(width: 23, height: 23))
                        XCTAssertEqual(resolved.baseline, 30)
                        resolved.shading = .color(.white)
                        drawing.draw(resolved, at: CGPoint(x: 48, y: 48))
                    }
                    if recorded {
                        var recorder = context.recordingContext(size: frame.size)
                        paint(&recorder)
                        try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                    } else { paint(&context) }
                    let completed = expectation(description: "variable layer output")
                    commands.addCompletedHandler { _ in completed.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [completed], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    let label = "\(name), input \(index), recorded \(recorded)"
                    for (bar, position) in [(39,53), (48,51), (56,48)].enumerated() {
                        let alpha = name == "fixedBars" || bar < visibleCounts[index] ? 255 : 77
                        let offset = (position.1*96+position.0)*4
                        XCTAssertEqual(Array(pixels[offset..<offset+4]), [UInt8](repeating: UInt8(alpha), count: 4), label)
                    }
                    if recorded { XCTAssertTrue(pixels == immediate[index], label) }
                    else { immediate.append(pixels) }
                    if let path = ProcessInfo.processInfo.environment["VUI_SYMBOL_LAYER_CAPTURE"] {
                        let directory = URL(fileURLWithPath: path, isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent(
                            "\(name)-\(index)-\(recorded ? "recorded" : "immediate").rgba"))
                    }
                }
            }
            if name == "layerBars" {
                XCTAssertTrue(immediate[2] != immediate[3])
                XCTAssertTrue(immediate[3] != immediate[5])
                XCTAssertTrue(immediate[5] != immediate[19])
                XCTAssertTrue(immediate[0] == immediate[14])
                XCTAssertTrue(immediate[0] == immediate[16])
            } else {
                XCTAssertTrue(immediate.allSatisfy { $0 == immediate[0] })
            }
        }
    }

    private struct Fixture {
        let directory: URL
        let bundle: Bundle

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("SymbolLayerValue-\(UUID().uuidString).bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "org.vvd.SymbolLayerValue.\(UUID().uuidString)",
                        "CFBundleName": "SymbolLayerValue", "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: directory.appendingPathComponent("Info.plist"))
            let paths = ["M0 3.64912L1.82456 3.64912L1.82456 7.29824L0 7.29824Z",
                         "M2.73684 1.82456L4.5614 1.82456L4.5614 7.29824L2.73684 7.29824Z",
                         "M5.47368 0L7.29824 0L7.29824 7.29824L5.47368 7.29824Z"]
            let svg = "<svg viewBox=\"0 0 7.29825 7.29825\">" +
                paths.map { "<path d=\"\($0)\"/>" }.joined() + "</svg>"
            for name in ["layerBars", "fixedBars"] {
                var metadata: [String: Any] = ["semanticLevels":[0,0,0], "effectLevels":[0,0,0],
                    "renditions":["referencePointSize":13, "variants":[[
                        "imageScale":"medium", "weight":0, "canvasSize":[7.29825,7.29825],
                        "baselineOffset":-2.2807016372680664, "capHeight":9.122806549072266,
                        "alignmentInsets":[0.888671875,0.6842105388641357,0.888671875,1.1403508186340332],
                        "paths":paths]]]]
                if name == "layerBars" { metadata["valueThresholds"] = [0,0.2,0.65] }
                let colors: [[Double]] = [[192/255.0,64/255.0,32/255.0,1],
                    [32/255.0,128/255.0,192/255.0,1], [96/255.0,160/255.0,48/255.0,1]]
                metadata["renderingLayers"] = (2...4).map { mode in
                    ["mode": mode, "layers": paths.indices.map { index -> [String: Any] in
                        var layer: [String: Any] = ["path": paths[index], "hierarchyLevel": index]
                        if mode == 2 { layer["color"] = colors[index] }
                        if name == "layerBars" { layer["valueThreshold"] = [0,0.2,0.65][index] }
                        return layer
                    }] as [String: Any]
                }
                try Data(svg.utf8).write(to: directory.appendingPathComponent("\(name).svg"))
                try JSONSerialization.data(withJSONObject: metadata)
                    .write(to: directory.appendingPathComponent("\(name).layers.json"))
            }
            bundle = try XCTUnwrap(Bundle(url: directory))
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
