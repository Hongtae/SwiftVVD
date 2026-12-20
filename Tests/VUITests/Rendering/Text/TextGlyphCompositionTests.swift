import Foundation
import XCTest
import VVD
@testable import VUI

final class TextGlyphCompositionTests: XCTestCase {
    func testNumericExitStaysCenteredWhenInterrupted() throws {
        guard let device = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let resources = SceneResources()
        for vector in [false, true] {
            for scale: CGFloat in [1, 2] {
                var environment = EnvironmentValues()
                environment.defaultFontRenderingMode = vector ? .vector() : .bitmap()
                environment._contentScaleFactor = scale
                environment.displayScale = scale
                environment.font = .system(size: 48, weight: .bold, design: .rounded)

                func endpoint(_ number: Int) throws -> DisplayList {
                    let source = try XCTUnwrap(Text(verbatim: String(number))._resolve(
                        context: GraphTextResolutionContext(environment: environment, sceneResources: resources),
                        referenceDate: Date(timeIntervalSince1970: 0)))
                    let styled = ResolvedStyledText.StringDrawing(resolvedText: source)
                    let size = source.measure()
                    let frame = styled.frame(in: size, renderer: nil).offsetBy(
                        dx: 64 - size.width / 2, dy: 64 - size.height / 2)
                    var list = DisplayList()
                    list.appendTextItem(
                        StyledTextContentView(text: styled, renderer: nil),
                        size: size,
                        foreground: .color(.black),
                        bounds: frame,
                        seed: DisplayList.Seed(decodedValue: UInt16(number))
                    )
                    list.numericValue = Float(number)
                    return list
                }

                let middle = try endpoint(17)
                let first = RBDisplayListInterpolator(
                    from: try endpoint(0),
                    to: middle,
                    options: [.transition: ContentTransition.numericText(value: 17).rbTransition,
                              .animation: Animation.spring(duration: 1.2, bounce: 0.2).rbAnimation])
                let current = first.copyContents(withProgress: 0.21)
                let second = RBDisplayListInterpolator(
                    from: current.materializingInterpolationContents(),
                    to: try endpoint(34),
                    options: [.transition: ContentTransition.numericText(value: 34).rbTransition,
                              .animation: Animation.spring(duration: 1.2, bounce: 0.2).rbAnimation],
                    numericSource: middle
                )
                let sample = second.copyContents(withProgress: 0.11)
                let exits = sample.items.filter(\.isTransitionRemoval)
                XCTAssertEqual(exits.count, 3)
                for (index, item) in exits.enumerated() {
                    var single = DisplayList()
                    single.items = [item]
                    single.interpolationBounds = item.command.bounds
                    let label = "vector=\(vector) scale=\(scale) exit=\(index)"
                    func pixels(replay: Bool) throws -> [UInt8] {
                        try render(single,
                                   device: device,
                                   resources: resources,
                                   environment: environment,
                                   replay: replay)
                    }
                    let bytes = try pixels(replay: false)
                    compare(try pixels(replay: true), bytes, label: label)

                    // Render each exit alone so a bright incoming digit cannot
                    // conceal ink that has moved outside its reported bounds.
                    let width = Int(128 * scale)
                    var mass = 0
                    var sx = 0
                    var sy = 0
                    for i in 0..<(width * width) {
                        let alpha = Int(bytes[4 * i + 3])
                        mass += alpha
                        sx += alpha * (i % width)
                        sy += alpha * (i / width)
                    }
                    XCTAssertGreaterThan(mass, 0, label)
                    guard mass > 0 else { continue }
                    let x = (CGFloat(sx) / CGFloat(mass) + 0.5) / scale
                    let y = (CGFloat(sy) / CGFloat(mass) + 0.5) / scale
                    let rect = try XCTUnwrap(item.command.bounds)
                    // The digits have asymmetric ink. Their centers of mass
                    // should still lie within the central half of each layer.
                    XCTAssertEqual(x, rect.midX, accuracy: rect.width / 4, label)
                    XCTAssertEqual(y, rect.midY, accuracy: rect.height / 4, label)
                }
            }
        }
    }

    func testGlyphPartitionsPreserveOpaqueOrderAndTranslucentCoverage() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let font = root.appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        let output = ProcessInfo.processInfo.environment["VUI_TEXT_GLYPH_COMPOSITION_OUTPUT"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for (backend, rendering) in [("bitmap", VUI.Font.DefaultRenderingMode.bitmap()),
                                      ("vector", VUI.Font.DefaultRenderingMode.vector())] {
            for scale: CGFloat in [1, 2] {
                for sample in ["single", "collapsed", "overlap", "mixed"] {
                    var images: [String: [UInt8]] = [:]
                    let modes = ["line", "run", "slice"] + (["collapsed", "overlap"].contains(sample)
                        ? (0..<7).map { "glyph\($0)" } : [])
                    for flavor in ["opaque", "color-half", "context-half"] {
                        let alpha = flavor == "color-half" ? 0.5 : 1.0
                        let first = Text(verbatim: sample == "single" ? "A" : sample == "overlap" ? "" : "AAA")
                            .font(.file(font, size: 23)).foregroundColor(.red.opacity(alpha)).kerning(-16)
                        let text = ["mixed", "overlap"].contains(sample)
                            ? first + Text(verbatim: "BBB BBB").font(.file(font, size: 31))
                                .foregroundColor(.blue.opacity(alpha)).kerning(-16)
                            : first
                        for mode in modes {
                            let value = text.textRenderer(GlyphCompositionRenderer(mode: mode,
                                opacity: flavor == "context-half" ? 0.5 : 1))
                                .lineLimit(1).minimumScaleFactor(1)
                                .padding(.top, 16).padding(.leading, 16)
                                .frame(width: 128, height: 128, alignment: .topLeading)
                            var environment = EnvironmentValues()
                            environment.defaultFontRenderingMode = rendering
                            environment.displayScale = scale
                            environment._contentScaleFactor = scale
                            let rendererHost = TestViewRendererHost()
                            let host = ViewGraph(rootViewType: AnyView.self, content: AnyView(value),
                                rendererHost: rendererHost, initialEnvironment: environment)
                            rendererHost.storage = host
                            host.setSize(CGSize(width: 128, height: 128))
                            host.updateOutputs(at: .zero)
                            let list = try host.data.withCurrent { try XCTUnwrap(host.displayList()) }
                            let label = "\(backend)-\(Int(scale))-\(sample)-\(flavor)-\(mode)"
                            let direct = try render(list, device: device, resources: rendererHost.sceneResources,
                                environment: environment, replay: false)
                            let replay = try render(list, device: device, resources: rendererHost.sceneResources,
                                environment: environment, replay: true)
                            compare(direct, replay, label: "replay " + label)
                            images[flavor + "-" + mode] = direct
                            if let output { try Data(direct).write(to: output.appendingPathComponent(label + ".rgba")) }
                        }
                    }
                    let label = "\(backend) scale=\(scale) \(sample)"
                    for flavor in ["opaque", "color-half", "context-half"] {
                        let line = images[flavor + "-line"]!
                        XCTAssertTrue(stride(from: 3, to: line.count, by: 4).contains { line[$0] > 0 },
                                      "visible line \(flavor) " + label)
                        compare(line, images[flavor + "-run"]!, label: "line/run \(flavor) " + label)
                    }
                    compare(images["opaque-line"]!, images["opaque-slice"]!, label: "opaque line/slice " + label)
                    for mode in modes {
                        compare(images["color-half-" + mode]!, images["context-half-" + mode]!, label: "opacity \(mode) " + label)
                    }
                    if sample != "single" {
                        XCTAssertTrue(images["color-half-line"]! != images["color-half-slice"]!, "opacity belongs to each submitted group: " + label)
                    }
                    if ["collapsed", "overlap"].contains(sample) {
                        for flavor in ["color-half", "context-half"] {
                            let whole = images[flavor + "-line"]!
                            let slices = (0..<7).map { images[flavor + "-glyph\($0)"]! }
                            let maximum = whole.indices.map { index in slices.map { $0[index] }.max()! }
                            if backend == "bitmap" {
                                compare(whole, maximum, label: "mask maximum \(flavor) " + label)
                            }
                            let wholeAlpha = stride(from: 3, to: whole.count, by: 4).map { whole[$0] }
                            let individual = images[flavor + "-slice"]!
                            let individualAlpha = stride(from: 3, to: individual.count, by: 4).map { individual[$0] }
                            XCTAssertLessThanOrEqual(wholeAlpha.max()!, 128, label)
                            XCTAssertGreaterThan(individualAlpha.max()!, 128, label)
                        }
                    }
                }
            }
        }
    }

    func testOrdinaryTextPreservesFontRunGroupsWithTheSameFill() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let font = root.appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        for (backend, rendering) in [("bitmap", VUI.Font.DefaultRenderingMode.bitmap()),
                                      ("vector", VUI.Font.DefaultRenderingMode.vector())] {
            for scale: CGFloat in [1, 2] {
                for sameColor in [false, true] {
                    for alpha in [1.0, 0.5] {
                        let text = Text(verbatim: "AAA").font(.file(font, size: 23))
                            .foregroundColor(.red.opacity(alpha)).kerning(-16)
                            + Text(verbatim: "BBB BBB").font(.file(font, size: 31))
                                .foregroundColor((sameColor ? Color.red : Color.blue).opacity(alpha)).kerning(-16)
                        var images: [String: [UInt8]] = [:]
                        for mode in ["ordinary", "line", "run", "slice"] {
                            let child = mode == "ordinary" ? AnyView(text)
                                : AnyView(text.textRenderer(GlyphCompositionRenderer(mode: mode, opacity: 1)))
                            let value = child.lineLimit(1).minimumScaleFactor(1)
                                .padding(.top, 16).padding(.leading, 16)
                                .frame(width: 128, height: 128, alignment: .topLeading)
                            var environment = EnvironmentValues()
                            environment.defaultFontRenderingMode = rendering
                            environment.displayScale = scale
                            environment._contentScaleFactor = scale
                            let rendererHost = TestViewRendererHost()
                            let host = ViewGraph(rootViewType: AnyView.self, content: AnyView(value),
                                rendererHost: rendererHost, initialEnvironment: environment)
                            rendererHost.storage = host
                            host.setSize(CGSize(width: 128, height: 128))
                            host.updateOutputs(at: .zero)
                            let list = try host.data.withCurrent { try XCTUnwrap(host.displayList()) }
                            let label = "\(backend) scale=\(scale) sameColor=\(sameColor) alpha=\(alpha) \(mode)"
                            let direct = try render(list, device: device, resources: rendererHost.sceneResources,
                                environment: environment, replay: false)
                            let replay = try render(list, device: device, resources: rendererHost.sceneResources,
                                environment: environment, replay: true)
                            compare(direct, replay, label: "replay " + label)
                            images[mode] = direct
                        }
                        let label = "\(backend) scale=\(scale) sameColor=\(sameColor) alpha=\(alpha)"
                        compare(images["ordinary"]!, images["line"]!, label: "ordinary/line " + label)
                        compare(images["line"]!, images["run"]!, label: "line/run " + label)
                        if alpha == 1 {
                            compare(images["line"]!, images["slice"]!, label: "opaque line/slice " + label)
                        } else {
                            XCTAssertTrue(images["line"]! != images["slice"]!, "separate translucent submissions: " + label)
                            let whole = images["ordinary"]!
                            let maximum = stride(from: 3, to: whole.count, by: 4).map { whole[$0] }.max()!
                            XCTAssertGreaterThan(maximum, 128, "font runs own separate coverage groups: " + label)
                            XCTAssertLessThanOrEqual(maximum, 192, label)
                        }
                    }
                }
            }
        }
    }

    func testRegisteredSourcesRetainOpaqueBitmapGroups() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        for scale: CGFloat in [1, 2] {
            for alpha in [1.0, 0.5] {
                let text = Text(verbatim: "AAA").font(.custom("Roboto-Regular", size: 23))
                    .foregroundColor(.red.opacity(alpha)).kerning(-16)
                    + Text(verbatim: "BBB BBB").font(.custom("Roboto-Regular", size: 31))
                        .foregroundColor(.red.opacity(alpha)).kerning(-16)
                var images: [String: [UInt8]] = [:]
                for mode in ["ordinary", "line", "run", "slice"] {
                    let child = mode == "ordinary" ? AnyView(text)
                        : AnyView(text.textRenderer(GlyphCompositionRenderer(mode: mode, opacity: 1)))
                    let value = child.lineLimit(1).minimumScaleFactor(1)
                        .padding(.top, 16).padding(.leading, 16)
                        .frame(width: 128, height: 128, alignment: .topLeading)
                    var environment = EnvironmentValues()
                    environment.defaultFontRenderingMode = .bitmap()
                    environment.displayScale = scale
                    environment._contentScaleFactor = scale
                    let rendererHost = TestViewRendererHost()
                    let host = ViewGraph(rootViewType: AnyView.self, content: AnyView(value),
                        rendererHost: rendererHost, initialEnvironment: environment)
                    rendererHost.storage = host
                    host.setSize(CGSize(width: 128, height: 128))
                    host.updateOutputs(at: .zero)
                    let list = try host.data.withCurrent { try XCTUnwrap(host.displayList()) }
                    let label = "registered scale=\(scale) alpha=\(alpha) \(mode)"
                    let direct = try render(list, device: device, resources: rendererHost.sceneResources,
                                            environment: environment, replay: false)
                    let replay = try render(list, device: device, resources: rendererHost.sceneResources,
                                            environment: environment, replay: true)
                    compare(direct, replay, label: label)
                    images[mode] = direct
                }
                let label = "registered scale=\(scale) alpha=\(alpha)"
                compare(images["ordinary"]!, images["line"]!, label: label)
                compare(images["line"]!, images["run"]!, label: label)
                XCTAssertNotEqual(images["line"]!, images["slice"]!, label)
                XCTAssertTrue(stride(from: 3, to: images["line"]!.count, by: 4)
                    .contains { images["line"]![$0] != 0 }, label)
            }
        }
    }

    private func compare(_ actual: [UInt8], _ expected: [UInt8], label: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        let pairs = zip(actual, expected)
        let count = pairs.filter { $0 != $1 }.count
        let delta = pairs.map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertTrue(count == 0 && actual.count == expected.count,
                      "\(label): changedBytes=\(count), maxDelta=\(delta)", file: file, line: line)
    }

    private func render(_ list: DisplayList, device: GraphicsDeviceContext, resources: SceneResources,
                        environment: EnvironmentValues, replay: Bool) throws -> [UInt8] {
        let scale = environment._contentScaleFactor
        let extent = CGSize(width: 128, height: 128) * scale
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: environment,
            viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
            contentScaleFactor: scale, resolution: extent, commandBuffer: commands))
        context.clear(with: .clear)
        if replay {
            let recording = context.recordingContext(size: CGSize(width: 128, height: 128))
            list.draw(in: recording)
            try XCTUnwrap(recording.recording).draw(in: context)
        } else {
            list.draw(in: context)
        }
        let done = expectation(description: "Glyph composition readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: Int(extent.width * extent.height) * 4))
    }
}

private struct GlyphCompositionRenderer: TextRenderer {
    let mode: String
    let opacity: Double
    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        CGSize(width: 80, height: text.sizeThatFits(proposal).height)
    }
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        context.opacity = opacity
        if mode.hasPrefix("glyph") {
            let index = Int(mode.dropFirst(5))!
            let glyphs = layout.flatMap { $0.flatMap { Array($0) } }
            if index < glyphs.count { context.draw(glyphs[index]) }
            return
        }
        for line in layout {
            if mode == "run" { for run in line { context.draw(run) } }
            else if mode == "slice" { for run in line { for glyph in run { context.draw(glyph) } } }
            else { context.draw(line) }
        }
    }
}
