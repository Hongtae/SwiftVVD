import Foundation
import VVD
import XCTest

@testable import VUI

private let rqSize = CGSize(width: 32, height: 24)
private let rqFull = CGRect(origin: .zero, size: rqSize)
private let rqShape = CGRect(x: 8, y: 4, width: 8, height: 8)
private let rqRed = Color(.sRGB, red: 1, green: 0, blue: 0)
private let rqBlue = Color(.sRGB, red: 0, green: 0, blue: 1)
private struct RQScene {
    var name: String
    var paint: (inout GraphicsContext) -> Void
}
private func rqTranslate(_ x: CGFloat) -> GraphicsContext.Filter {
    .projectionTransform(ProjectionTransform(CGAffineTransform(translationX: x, y: 0)))
}
private func rqFill(_ c: inout GraphicsContext, _ rect: CGRect = rqShape) {
    c.fill(Path(rect), with: .color(.white), style: FillStyle(antialiased: false))
}
private func rqScenes() -> [RQScene] {
    var scenes: [RQScene] = []
    for effect in ["shadow", "projection"] {
        for layer in [false, true] {
            scenes.append(
                RQScene(
                    name: "offscreen-\(effect)-layer\(layer)",
                    paint: { c in
                        if effect == "shadow" {
                            c.addFilter(.shadow(color: rqRed, radius: 0, x: -40, options: .shadowOnly))
                        } else {
                            c.addFilter(rqTranslate(-40))
                        }
                        let paint: (inout GraphicsContext) -> Void = {
                            rqFill(&$0, CGRect(x: 48, y: 4, width: 8, height: 8))
                        }
                        if layer { c.drawLayer(content: paint) } else { paint(&c) }
                    }))
        }
    }
    for offset: CGFloat in [10, 40] {
        scenes.append(
            RQScene(
                name: "projection-roundtrip-\(Int(offset))",
                paint: { c in
                    c.addFilter(rqTranslate(offset))
                    c.addFilter(rqTranslate(-offset))
                    rqFill(&c)
                }))
    }
    for scaleFirst in [true, false] {
        scenes.append(
            RQScene(
                name: "filterOrder-scaleFirst\(scaleFirst)",
                paint: { c in
                    let scale = GraphicsContext.Filter.projectionTransform(
                        ProjectionTransform(CGAffineTransform(scaleX: 2, y: 1)))
                    if scaleFirst {
                        c.addFilter(scale)
                        c.addFilter(rqTranslate(4))
                    } else {
                        c.addFilter(rqTranslate(4))
                        c.addFilter(scale)
                    }
                    rqFill(&c, CGRect(x: 2, y: 4, width: 4, height: 4))
                }))
    }
    for effect in ["color", "projection", "shadow"] {
        for first in [true, false] {
            scenes.append(
                RQScene(
                    name: "shadowOnly-\(effect)-first\(first)",
                    paint: { c in
                        func shadow(_ c: inout GraphicsContext) {
                            c.addFilter(.shadow(color: rqRed, radius: 0, x: 8, options: .shadowOnly))
                        }
                        func other(_ c: inout GraphicsContext) {
                            if effect == "color" { c.addFilter(.colorMultiply(rqBlue)) }
                            if effect == "projection" { c.addFilter(rqTranslate(4)) }
                            if effect == "shadow" {
                                c.addFilter(.shadow(color: rqBlue, radius: 0, x: -4, options: .shadowOnly))
                            }
                        }
                        if first {
                            shadow(&c)
                            other(&c)
                        } else {
                            other(&c)
                            shadow(&c)
                        }
                        rqFill(&c)
                    }))
        }
    }
    for option in ["group", "ungrouped", "ungroupedAbove"] {
        for first in [true, false] {
            scenes.append(
                RQScene(
                    name: "shadowColor-\(option)-first\(first)",
                    paint: { c in
                        func shadow(_ c: inout GraphicsContext) {
                            let options: GraphicsContext.ShadowOptions =
                                option == "group"
                                ? [] : option == "ungrouped" ? .disablesGroup : [.disablesGroup, .shadowAbove]
                            c.addFilter(.shadow(color: rqRed, radius: 0, x: 8, options: options))
                        }
                        if first {
                            shadow(&c)
                            c.addFilter(.colorMultiply(rqBlue))
                        } else {
                            c.addFilter(.colorMultiply(rqBlue))
                            shadow(&c)
                        }
                        rqFill(&c)
                    }))
        }
    }
    for effect in ["shadow", "projection", "blur"] {
        for before in [true, false] {
            scenes.append(
                RQScene(
                    name: "clip-\(effect)-before\(before)",
                    paint: { c in
                        func clip(_ c: inout GraphicsContext) {
                            c.clip(
                                to: Path(CGRect(x: 8, y: 4, width: 4, height: 8)), style: FillStyle(antialiased: false))
                        }
                        func filter(_ c: inout GraphicsContext) {
                            if effect == "shadow" {
                                c.addFilter(.shadow(color: rqRed, radius: 0, x: 8, options: .shadowOnly))
                            }
                            if effect == "projection" { c.addFilter(rqTranslate(8)) }
                            if effect == "blur" { c.addFilter(.blur(radius: 2)) }
                        }
                        if before {
                            clip(&c)
                            filter(&c)
                        } else {
                            filter(&c)
                            clip(&c)
                        }
                        rqFill(&c)
                    }))
        }
    }
    for shape in ["fractionalRect", "circle"] {
        for aa in [true, false] {
            scenes.append(
                RQScene(
                    name: "clipAA-\(shape)-\(aa)",
                    paint: { c in
                        let bounds = CGRect(x: 8.5, y: 4.5, width: 8, height: 8)
                        c.clip(
                            to: shape == "circle" ? Path(ellipseIn: bounds) : Path(bounds),
                            style: FillStyle(antialiased: aa))
                        rqFill(&c, rqFull)
                    }))
        }
    }
    for clear in [true, false] {
        scenes.append(
            RQScene(
                name: "clipLayer-empty-\(clear)",
                paint: { c in
                    c.clipToLayer { child in
                        if clear { child.blendMode = .clear }
                        child.fill(Path(rqShape), with: .color(clear ? .white : .clear))
                    }
                    let expected = !clear && c.recording?.builder.profile.rawValue == 0 ? rqShape : CGRect.null
                    XCTAssertEqual(c.clipBoundingRect, expected,
                        "clear=\(clear), recorded=\(c.recording != nil)")
                    rqFill(&c, rqFull)
                }))
    }
    return scenes
}

final class GraphicsContextFilterChainTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?
    override func setUpWithError() throws { device = try XCTUnwrap(makeGraphicsDeviceContext()) }
    override func tearDownWithError() throws {
        retainedDeviceResources = nil
        device = nil
    }
    private func render(_ name: String, recorded: Bool) throws -> [UInt8] {
        try render(recorded: recorded, paint: XCTUnwrap(rqScenes().first { $0.name == name }).paint)
    }
    private func render(recorded: Bool, paint: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var c = try XCTUnwrap(
            GraphicsContext(
                sceneResources: SceneResources(), environment: .init(),
                viewport: rqFull, contentOffset: .zero, contentScaleFactor: 1, resolution: rqSize,
                commandBuffer: commands))
        retainedDeviceResources = c.deviceResources
        c.clear(with: .clear)
        if recorded {
            var recorder = c.recordingContext(size: rqSize)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: c)
        } else {
            paint(&c)
        }
        let done = expectation(description: "Filter chain readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(c.backdrop, device: device)
    }
    private func assertPixel(
        _ name: String, _ point: (Int, Int), _ expected: [UInt8],
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for recorded in [false, true] {
            let bytes = try render(name, recorded: recorded)
            let offset = (point.1 * 32 + point.0) * 4
            XCTAssertEqual(
                Array(bytes[offset..<offset + 4]), expected, "\(name), recorded \(recorded)", file: file, line: line)
        }
    }
    func testFiltersExecuteFromNewestToOldest() throws {
        try assertPixel("filterOrder-scaleFirsttrue", (10, 6), [0, 0, 0, 0])
        try assertPixel("filterOrder-scaleFirsttrue", (18, 6), [255, 255, 255, 255])
        try assertPixel("filterOrder-scaleFirstfalse", (10, 6), [255, 255, 255, 255])
        try assertPixel("filterOrder-scaleFirstfalse", (18, 6), [0, 0, 0, 0])
        for group in ["group", "ungrouped", "ungroupedAbove"] {
            try assertPixel("shadowColor-\(group)-firsttrue", (18, 6), [255, 0, 0, 255])
            try assertPixel("shadowColor-\(group)-firstfalse", (18, 6), [0, 0, 0, 255])
        }
    }
    func testClipKeepsItsPositionRelativeToFilters() throws {
        try assertPixel("clip-projection-beforefalse", (18, 6), [255, 255, 255, 255])
        try assertPixel("clip-projection-beforetrue", (18, 6), [0, 0, 0, 0])
        try assertPixel("clip-shadow-beforefalse", (18, 6), [255, 0, 0, 255])
        try assertPixel("clip-shadow-beforetrue", (18, 6), [0, 0, 0, 0])
        for recorded in [false, true] {
            let pixels = try render("clip-blur-beforefalse", recorded: recorded)
            XCTAssertGreaterThan(pixels[(6 * 32 + 14) * 4 + 3], 0)
        }
    }
    func testShadowOnlyFeedsTheRemainingFilterChain() throws {
        try assertPixel("shadowOnly-shadow-firsttrue", (14, 6), [255, 0, 0, 255])
        try assertPixel("shadowOnly-shadow-firsttrue", (10, 6), [0, 0, 0, 0])
        try assertPixel("shadowOnly-shadow-firstfalse", (14, 6), [0, 0, 255, 255])
        try assertPixel("shadowOnly-color-firsttrue", (18, 6), [255, 0, 0, 255])
        try assertPixel("shadowOnly-color-firstfalse", (18, 6), [0, 0, 0, 255])
        for first in [false, true] {
            try assertPixel("shadowOnly-projection-first\(first)", (18, 6), [0, 0, 0, 0])
            try assertPixel("shadowOnly-projection-first\(first)", (22, 6), [255, 0, 0, 255])
        }
    }
    func testParentFilterRetainsOffscreenLayerInput() throws {
        for layer in [false, true] {
            try assertPixel("offscreen-projection-layer\(layer)", (10, 6), [255, 255, 255, 255])
            try assertPixel("offscreen-shadow-layer\(layer)", (10, 6), [255, 0, 0, 255])
        }
    }
    func testFilterChainPreservesIntermediateOffscreenPixels() throws {
        for offset in [10, 40] { try assertPixel("projection-roundtrip-\(offset)", (10, 6), [255, 255, 255, 255]) }
    }
    func testPathClipHonorsAntialiasing() throws {
        for recorded in [false, true] {
            for shape in ["circle", "fractionalRect"] {
                let smooth = try render("clipAA-\(shape)-true", recorded: recorded)
                let hard = try render("clipAA-\(shape)-false", recorded: recorded)
                XCTAssertTrue((0..<768).contains { smooth[$0 * 4 + 3] > 0 && smooth[$0 * 4 + 3] < 255 })
                XCTAssertTrue((0..<768).allSatisfy { hard[$0 * 4 + 3] == 0 || hard[$0 * 4 + 3] == 255 })
                XCTAssertNotEqual(smooth, hard)
            }
        }
    }
    func testEmptyClipLayerHasNullPublicBounds() throws {
        for recorded in [false, true] {
            for clear in [false, true] {
                let pixels = try render("clipLayer-empty-\(clear)", recorded: recorded)
                XCTAssertTrue(pixels.allSatisfy { $0 == 0 })
            }
        }
    }

    func testRecordedEffectsPrecedeReceiverFiltersAndClip() throws {
        for recorded in [false, true] {
            for reversed in [false, true] {
                let pixels = try render(recorded: recorded) { receiver in
                    var source = receiver.recordingContext(size: rqSize)
                    source.addFilter(reversed ? .colorMultiply(rqBlue) : .shadow(color: rqRed, radius: 0, x: 8))
                    rqFill(&source)
                    receiver.addFilter(reversed ? .shadow(color: rqRed, radius: 0, x: 8) : .colorMultiply(rqBlue))
                    source.recording!.moveContents().draw(in: receiver)
                }
                XCTAssertEqual(
                    Array(pixels[(6 * 32 + 18) * 4..<(6 * 32 + 19) * 4]), reversed ? [255, 0, 0, 255] : [0, 0, 0, 255])
            }
            for shadow in [false, true] {
                let pixels = try render(recorded: recorded) { receiver in
                    var source = receiver.recordingContext(size: rqSize)
                    source.addFilter(shadow ? .shadow(color: rqRed, radius: 2, x: 8) : rqTranslate(8))
                    source.fill(Path(rqShape), with: .color(.white))
                    receiver.clip(to: Path(CGRect(x: 16, y: 4, width: 4, height: 8)), style: FillStyle(antialiased: false))
                    source.recording!.moveContents().draw(in: receiver)
                }
                if shadow {
                    XCTAssertGreaterThan(pixels[(6 * 32 + 18) * 4], 0)
                    XCTAssertGreaterThan(pixels[(6 * 32 + 18) * 4 + 3], 0)
                } else {
                    XCTAssertEqual(Array(pixels[(6 * 32 + 18) * 4..<(6 * 32 + 19) * 4]), [255, 255, 255, 255])
                }
                XCTAssertEqual(Array(pixels[(6 * 32 + 22) * 4..<(6 * 32 + 23) * 4]), [0, 0, 0, 0])
            }
        }
    }
    func testFilterInputBoundsAndCopiesReachLayerCallbacks() throws {
        for recorded in [false, true] {
            _ = try render(recorded: recorded) { c in
                c.clip(to: Path(CGRect(x: 8, y: 4, width: 4, height: 8)))
                let sibling = c
                c.addFilter(rqTranslate(8))
                XCTAssertEqual(c.clipBoundingRect, CGRect(x: 0, y: 4, width: 4, height: 8))
                XCTAssertEqual(sibling.clipBoundingRect, CGRect(x: 8, y: 4, width: 4, height: 8))
                c.clip(to: Path(CGRect(x: 0, y: 0, width: 8, height: 8)))
                c.addFilter(.colorMultiply(.white))
                XCTAssertEqual(c.clipBoundingRect, CGRect(x: 0, y: 4, width: 4, height: 4))
                rqFill(&c, rqFull)
            }
            var calls = 0
            _ = try render(recorded: recorded) { c in
                c.addFilter(rqTranslate(-40))
                XCTAssertEqual(c.clipBoundingRect, CGRect(x: 40, y: 0, width: 32, height: 24))
                c.drawLayer { child in
                    calls += 1
                    XCTAssertEqual(child.clipBoundingRect, CGRect(x: 40, y: 0, width: 32, height: 24))
                    rqFill(&child, CGRect(x: 48, y: 4, width: 8, height: 8))
                }
            }
            XCTAssertEqual(calls, 1)
        }
    }
}
