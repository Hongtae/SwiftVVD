import Foundation
import XCTest
import VVD
@testable import VUI

final class RBLayerClipReceivingTests: XCTestCase {
    private final class RetirementCompletion {
        let completion: DispatchSemaphore
        init(_ completion: DispatchSemaphore) { self.completion = completion }
        deinit { completion.signal() }
    }

    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
    private let basis = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func copied(_ source: RBDisplayList.LayerClip, into builder: RBDisplayList.Builder,
                        transform: CGAffineTransform) throws -> RBDisplayList.LayerClip {
        try XCTUnwrap(source.registeredValueCopy(using: .init(builder: builder, transform: transform),
                                  tail: nil, inverse: false) as? RBDisplayList.LayerClip)
    }

    func testSinglePrimitiveClipsCopyAcrossRecordingAndPreparedReceivers() throws {
        for scenario in 0..<144 {
            let profile = UInt8(scenario / 8 % 3)
            let secondProfile: UInt8 = scenario >= 72 ? 0 : profile
            let inverse = scenario & 2 != 0
            let antialiased = scenario & 4 != 0
            let transform = scenario & 1 != 0 ? basis : .identity
            let colorAlpha = [0.6, 0, 1][scenario % 72 / 24]
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: profile))
            let completion = DispatchSemaphore(value: 0)
            weak var sourceLayer: RBDisplayList.Layer?
            @inline(never)
            func prepare() throws -> RBDisplayList.Clip {
                let list = RBDisplayList(viewport: viewport)
                list.builder.heap.ownObject(RetirementCompletion(completion))
                var drawing = context(list)
                drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                    child.opacity = 0.73
                    child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                               with: .color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: colorAlpha),
                               style: .init(antialiased: antialiased))
                }
                let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                sourceLayer = source.contents.rootLayer
                let copied = try XCTUnwrap(source.registeredValueCopy(using: .init(builder: receiver, transform: transform),
                                                      tail: nil, inverse: false))
                XCTAssertFalse((copied as? RBDisplayList.LayerClip)?.contents.rootLayer === sourceLayer)
                XCTAssertEqual(source.contents.singleItem?.alpha, Float16(0.73))
                XCTAssertEqual(source.contents.singleItem?.state.transform, .identity)
                return copied
            }
            let first = try prepare()
            XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
            XCTAssertNil(sourceLayer)
            weak var secondLayer: RBDisplayList.Layer?
            let secondDone = DispatchSemaphore(value: 0)
            @inline(never)
            func checkSecond() throws {
                let secondReceiver = RBDisplayList.Builder()
                secondReceiver.heap.ownObject(RetirementCompletion(secondDone))
                secondReceiver.setProfile(.init(rawValue: secondProfile))
                let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: secondReceiver, transform: transform),
                                                     tail: nil, inverse: false))
                XCTAssertFalse(first === second)
                secondLayer = (second as? RBDisplayList.LayerClip)?.contents.rootLayer
                for (clip, expected, receivedProfile, isSecond) in [
                    (first, transform, profile, false),
                    (second, transform.concatenating(transform), secondProfile, true)
                ] {
                    XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                    if profile == 0 {
                        let clip = try XCTUnwrap(clip as? RBDisplayList.LayerClip)
                        let item = try XCTUnwrap(clip.contents.singleItem)
                        XCTAssertEqual(clip.contents.profile.rawValue, receivedProfile)
                        XCTAssertEqual(clip.command.transform, .identity)
                        XCTAssertEqual(item.state.transform, expected)
                        XCTAssertEqual(item.alpha, Float16(0.73))
                        XCTAssertEqual(clip.opacity, Float(0.61))
                        XCTAssertEqual(clip.flags, 2)
                        XCTAssertNil(item.style)
                        if case let .layer(commandContents, opacity, options) = clip.drawingCommand.contents {
                            XCTAssertTrue(commandContents.rootLayer === clip.contents.rootLayer)
                            XCTAssertEqual(Float(opacity), clip.opacity)
                            XCTAssertEqual(options.contains(.inverse), inverse)
                        } else { XCTFail("Expected independent layer command") }
                    } else {
                        let clip = try XCTUnwrap(clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
                        XCTAssertEqual(clip.transform, expected)
                        XCTAssertEqual(clip.alpha, (Float(0.61) * Float(Float16(colorAlpha))) * Float(Float16(0.73)))
                        XCTAssertEqual(clip.flags, isSecond && receivedProfile != 0 ? 4 : 0)
                        XCTAssertEqual(clip.coverage.kind, 2)
                        XCTAssertEqual(clip.coverage.mode, antialiased ? 0 : 1)
                        XCTAssertEqual(clip.drawingCommand.alpha, clip.alpha)
                        XCTAssertEqual(clip.drawingCommand.transform, expected)
                        XCTAssertEqual(clip.contains(RBRect(viewport)), inverse && colorAlpha == 0)
                        if case let .path(_, style, options) = clip.drawingCommand.contents {
                            XCTAssertEqual(style.isAntialiased, antialiased)
                            XCTAssertEqual(options.contains(.inverse), inverse)
                        } else { XCTFail("Expected primitive command") }
                    }
                    if inverse { XCTAssertEqual(clip.bounds, .infinite) }
                    else if profile != 0 && colorAlpha == 0 { XCTAssertTrue(clip.bounds.isEmpty) }
                    else {
                        let bounds = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25).applying(expected)
                        XCTAssertEqual(clip.bounds, RBRect(bounds))
                    }
                }
                if let a = first as? RBDisplayList.LayerClip, let b = second as? RBDisplayList.LayerClip {
                    XCTAssertFalse(a.contents.rootLayer === b.contents.rootLayer)
                    XCTAssertFalse(a.contents.singleItem === b.contents.singleItem)
                }
                withExtendedLifetime((secondReceiver, second)) {}
            }
            try checkSecond()
            XCTAssertEqual(secondDone.wait(timeout: .now() + 5), .success)
            XCTAssertNil(secondLayer)
            withExtendedLifetime((receiver, first)) {}
        }
    }

    func testSinglePrimitiveMatrixClipTransfersFilteredLayerOnce() throws {
        try checkSinglePrimitiveMatrixClipCopies(recordingSecond: false)
    }

    func testPreparedPrimitiveMatrixClipCopiesBackToRecording() throws {
        try checkSinglePrimitiveMatrixClipCopies(recordingSecond: true)
    }

    private func checkSinglePrimitiveMatrixClipCopies(recordingSecond: Bool) throws {
        for scenario in 0..<72 {
            let profile = UInt8(scenario / 8 % 3)
            let inverse = scenario & 2 != 0
            let antialiased = scenario & 4 != 0
            let transform = scenario & 1 != 0 ? basis : .identity
            let colorAlpha = [0.6, 0, 1][scenario / 24]
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: profile))
            let completion = DispatchSemaphore(value: 0)
            weak var sourceLayer: RBDisplayList.Layer?
            weak var sourceStyle: RBDisplayList.Style?
            @inline(never)
            func prepare() throws -> RBDisplayList.LayerClip {
                let list = RBDisplayList(viewport: viewport)
                list.builder.heap.ownObject(RetirementCompletion(completion))
                var drawing = context(list)
                drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                    var matrix = VUI.ColorMatrix()
                    matrix.a4 = 0.7
                    matrix.a5 = 0.2
                    child.addFilter(.colorMatrix(matrix))
                    child.opacity = 0.73
                    child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                               with: .color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: colorAlpha),
                               style: .init(antialiased: antialiased))
                }
                let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                sourceLayer = source.contents.rootLayer
                sourceStyle = source.contents.singleItem?.style
                let result = try copied(source, into: receiver, transform: transform)
                XCTAssertFalse(result.contents.rootLayer === sourceLayer)
                XCTAssertEqual(source.contents.singleItem?.alpha, Float16(0.73))
                XCTAssertTrue(source.contents.singleItem?.style === sourceStyle)
                XCTAssertEqual(source.contents.singleItem?.state.transform, .identity)
                return result
            }
            let first = try prepare()
            XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
            XCTAssertNil(sourceLayer)
            XCTAssertNil(sourceStyle)
            weak var secondLayer: RBDisplayList.Layer?
            let secondDone = DispatchSemaphore(value: 0)
            @inline(never)
            func checkSecond() throws {
                let secondReceiver = RBDisplayList.Builder()
                secondReceiver.heap.ownObject(RetirementCompletion(secondDone))
                secondReceiver.setProfile(.init(rawValue: recordingSecond ? 0 : profile))
                let second = try copied(first, into: secondReceiver, transform: transform)
                XCTAssertEqual(second.contents.profile.rawValue, recordingSecond ? 0 : profile)
                secondLayer = second.contents.rootLayer
                XCTAssertFalse(first.contents.rootLayer === secondLayer)
                XCTAssertFalse(first.contents.singleItem === second.contents.singleItem)
                for (clip, expected) in [(first, transform), (second, transform.concatenating(transform))] {
                    let layer = try XCTUnwrap(clip.contents.rootLayer)
                    let input = try XCTUnwrap(layer.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertEqual(clip.command.transform, .identity)
                    if case let .layer(commandContents, opacity, _) = clip.command.contents {
                        XCTAssertTrue(commandContents.rootLayer === layer)
                        XCTAssertEqual(Float(opacity), clip.opacity)
                    } else { XCTFail("Expected layer command") }
                    XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                    XCTAssertEqual(clip.opacity, profile == 0 ? Float(0.61) : Float(0.61) * Float(Float16(0.73)))
                    XCTAssertEqual(layer.flags, profile == 0 ? 0 : 130)
                    XCTAssertEqual(input.alpha, profile == 0 ? Float16(0.73) : 1)
                    XCTAssertEqual(input.state.transform, expected)
                    XCTAssertTrue(clip.contents.hasCompositableContent)
                    XCTAssertFalse(clip.contents.isEmptyAlphaMask)
                    if profile == 0 {
                        let style = try XCTUnwrap(input.style as? RBDisplayList.ColorMatrixStyle)
                        XCTAssertEqual(style.transform, expected)
                        XCTAssertNil(layer.firstFilter)
                    } else {
                        XCTAssertNil(input.style)
                        let filter = try XCTUnwrap(layer.singleOperationColorMatrixFilter)
                        XCTAssertTrue(filter.filter.function.hasAlphaOffset)
                        XCTAssertEqual(Float16(filter.filter.function.colorMatrix(options: filter.filter.options).a5), Float16(0.2))
                        XCTAssertEqual(clip.bounds, .infinite)
                        XCTAssertFalse(clip.canMakeTask(options: .init(transform: .identity,
                            pixels: .identity, opacity: 1, viewport: viewport)))
                    }
                    // A directly owned filtered layer must also survive replay
                    // into a recording receiver without losing the operation.
                    let recording = RBDisplayList(viewport: viewport)
                    clip.contents.draw(in: context(recording))
                    let replay = try XCTUnwrap(recording.items.first)
                    XCTAssertEqual(recording.items.count, 1)
                    let matrix = try XCTUnwrap(replay.style as? RBDisplayList.ColorMatrixStyle)
                    XCTAssertEqual(Float16(matrix.matrix.a5), Float16(0.2))
                }
                if profile == 0 {
                    XCTAssertFalse(first.contents.singleItem?.style === second.contents.singleItem?.style)
                } else {
                    let a = try XCTUnwrap(first.contents.rootLayer?.singleOperationColorMatrixFilter)
                    let b = try XCTUnwrap(second.contents.rootLayer?.singleOperationColorMatrixFilter)
                    XCTAssertFalse(a === b)
                    XCTAssertFalse(a.filter.function === b.filter.function)
                }
                withExtendedLifetime((secondReceiver, second)) {}
            }
            try checkSecond()
            XCTAssertEqual(secondDone.wait(timeout: .now() + 5), .success)
            XCTAssertNil(secondLayer)
            XCTAssertEqual(first.contents.items.count, 1)
            withExtendedLifetime((receiver, first)) {}
        }
    }

    func testRecordingMatrixClipCopiesOwnStylesAfterSourceRetirement() throws {
        for inverse in [false, true] {
            for transform in [CGAffineTransform.identity, basis] {
                let receiver = RBDisplayList.Builder()
                let completion = DispatchSemaphore(value: 0)
                weak var sourceLayer: RBDisplayList.Layer?
                weak var sourceStyle: RBDisplayList.Style?
                @inline(never)
                func prepare() throws -> RBDisplayList.LayerClip {
                    let list = RBDisplayList(viewport: viewport)
                    list.builder.heap.ownObject(RetirementCompletion(completion))
                    var drawing = context(list)
                    drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                        var matrix = VUI.ColorMatrix()
                        matrix.a4 = 0.7
                        matrix.a5 = 0.2
                        child.addFilter(.colorMatrix(matrix))
                        child.opacity = 0.73
                        child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)), with: .color(.red))
                        child.fill(Path(CGRect(x: 7.5, y: 6.25, width: 10.25, height: 9.5)), with: .color(.blue))
                    }
                    let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                    sourceLayer = source.contents.rootLayer
                    sourceStyle = source.contents.items.first?.style
                    let result = try copied(source, into: receiver, transform: transform)
                    XCTAssertFalse(result.contents.rootLayer === source.contents.rootLayer)
                    XCTAssertFalse(result.contents.items[0].style === sourceStyle)
                    XCTAssertEqual(source.contents.items[0].state.transform, .identity)
                    return result
                }
                let first = try prepare()
                XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
                XCTAssertNil(sourceLayer)
                XCTAssertNil(sourceStyle)
                let secondReceiver = RBDisplayList.Builder()
                let second = try copied(first, into: secondReceiver, transform: transform)
                for (clip, expected) in [(first, transform), (second, transform.concatenating(transform))] {
                    XCTAssertEqual(clip.command.transform, .identity)
                    XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                    XCTAssertEqual(clip.opacity, Float(0.61))
                    XCTAssertEqual(clip.contents.items.count, 2)
                    XCTAssertTrue(clip.contents.items[0].style === clip.contents.items[1].style)
                    let style = try XCTUnwrap(clip.contents.items[0].style as? RBDisplayList.ColorMatrixStyle)
                    XCTAssertEqual(style.transform, expected)
                    XCTAssertEqual(style.matrix.a4, 0.7)
                    XCTAssertEqual(style.matrix.a5, 0.2)
                    XCTAssertEqual(clip.contents.items.map(\.state.transform), [expected, expected])
                }
                XCTAssertFalse(first.contents.rootLayer === second.contents.rootLayer)
                XCTAssertFalse(first.contents.items[0].style === second.contents.items[0].style)
                withExtendedLifetime((receiver, secondReceiver, first, second)) {}
            }
        }
    }

    func testPreparedMatrixClipCopiesKeepFiltersAfterSourceRetirement() throws {
        for profile: UInt8 in [1, 2] {
            for inverse in [false, true] {
                for transform in [CGAffineTransform.identity, basis] {
                    let receiver = RBDisplayList.Builder()
                    receiver.setProfile(.init(rawValue: profile))
                    let completion = DispatchSemaphore(value: 0)
                    weak var sourceStyle: RBDisplayList.Style?
                    @inline(never)
                    func prepare() throws -> RBDisplayList.LayerClip {
                        let list = RBDisplayList(viewport: viewport)
                        list.builder.heap.ownObject(RetirementCompletion(completion))
                        var drawing = context(list)
                        drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                            var matrix = VUI.ColorMatrix()
                            matrix.a4 = 0.7
                            matrix.a5 = 0.2
                            child.addFilter(.colorMatrix(matrix))
                            child.opacity = 0.73
                            child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                                       with: .color(.red), style: .init(antialiased: false))
                            child.fill(Path(CGRect(x: 7.5, y: 6.25, width: 10.25, height: 9.5)),
                                       with: .color(.blue), style: .init(antialiased: false))
                        }
                        let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                        sourceStyle = source.contents.items.first?.style
                        let result = try copied(source, into: receiver, transform: transform)
                        XCTAssertFalse(result.contents.rootLayer === source.contents.rootLayer)
                        XCTAssertEqual(source.contents.items.count, 2)
                        XCTAssertTrue(source.contents.items.allSatisfy { $0.hasPrimitiveColorFilterInput })
                        return result
                    }
                    let first = try prepare()
                    XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
                    XCTAssertNil(sourceStyle)
                    let secondReceiver = RBDisplayList.Builder()
                    secondReceiver.setProfile(.init(rawValue: profile))
                    let second = try copied(first, into: secondReceiver, transform: transform)
                    for (clip, expected) in [(first, transform), (second, transform.concatenating(transform))] {
                        XCTAssertEqual(clip.command.transform, .identity)
                        XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                        XCTAssertEqual(clip.opacity, Float(0.61))
                        XCTAssertEqual(clip.bounds, .infinite)
                        XCTAssertEqual(clip.contents.rootLayer?.flags, 2)
                        XCTAssertEqual(clip.contents.items.count, 2)
                        for item in clip.contents.items {
                            let wrapper = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                            let child = try XCTUnwrap(wrapper.layer)
                            let input = try XCTUnwrap(child.singleItem)
                            let filter = try XCTUnwrap(child.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                            XCTAssertEqual(child.flags, 130)
                            XCTAssertEqual(input.state.transform, expected)
                            XCTAssertEqual(wrapper.alpha, 0.73)
                            XCTAssertEqual(input.alpha, 1)
                            XCTAssertNil(wrapper.style)
                            XCTAssertNil(input.style)
                            XCTAssertNil(filter.next)
                            XCTAssertTrue(filter.filter.function.hasAlphaOffset)
                            let matrix = filter.filter.function.colorMatrix(options: filter.filter.options)
                            XCTAssertEqual(Float16(matrix.a4), Float16(0.7))
                            XCTAssertEqual(Float16(matrix.a5), Float16(0.2))
                        }
                    }
                    XCTAssertFalse(first.contents.rootLayer === second.contents.rootLayer)
                    for (a, b) in zip(first.contents.items, second.contents.items) {
                        let a = try XCTUnwrap((a as? RBDisplayList.LayerItem)?.layer)
                        let b = try XCTUnwrap((b as? RBDisplayList.LayerItem)?.layer)
                        XCTAssertFalse(a === b)
                        XCTAssertFalse(a.singleItem === b.singleItem)
                        XCTAssertFalse(a.firstFilter === b.firstFilter)
                        let aFilter = try XCTUnwrap(a.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                        let bFilter = try XCTUnwrap(b.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                        XCTAssertFalse(aFilter.filter.function === bFilter.filter.function)
                    }
                    withExtendedLifetime((receiver, secondReceiver, first, second)) {}
                }
            }
        }
    }

    @MainActor
    func testMixedPaintClipCopiesKeepIndependentChildrenAndBitmapResource() async throws {
        try await withGraphicsTestDeviceContext { device in
            let pixels = (0..<16).flatMap { index -> [UInt8] in
                let alpha = UInt8(64 + index % 4 * 48)
                return [alpha, alpha / 2, alpha / 4, alpha]
            }
            let image = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(pixels)))
            let texture = try XCTUnwrap(image.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
            for profile: UInt8 in [0, 1, 2] {
                for inverse in [false, true] {
                    for transform in [CGAffineTransform.identity, basis] {
                        let receiver = RBDisplayList.Builder()
                        receiver.setProfile(.init(rawValue: profile))
                        let completion = DispatchSemaphore(value: 0)
                        weak var sourceLayer: RBDisplayList.Layer?
                        weak var sourceItem: RBDisplayList.Item?
                        @inline(never)
                        func prepare() throws -> RBDisplayList.LayerClip {
                            let list = RBDisplayList(viewport: viewport)
                            list.builder.heap.ownObject(RetirementCompletion(completion))
                            var drawing = context(list)
                            drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                                child.opacity = 0.73
                                child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                                           with: .color(.red), style: .init(antialiased: false))
                                var resolved = child.resolve(VUI.Image(decorative: texture, scale: 1))
                                resolved.resolved.interpolation = .none
                                child.draw(resolved,
                                           in: CGRect(x: 7.5, y: 6.25, width: 10.25, height: 9.5),
                                           style: .init(antialiased: false))
                            }
                            let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                            sourceLayer = source.contents.rootLayer
                            sourceItem = source.contents.items[1]
                            let result = try copied(source, into: receiver, transform: transform)
                            XCTAssertFalse(result.contents.rootLayer === source.contents.rootLayer)
                            XCTAssertFalse(result.contents.items[1] === sourceItem)
                            return result
                        }
                        let first = try prepare()
                        XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
                        XCTAssertNil(sourceLayer)
                        XCTAssertNil(sourceItem)
                        let secondReceiver = RBDisplayList.Builder()
                        secondReceiver.setProfile(.init(rawValue: profile))
                        let second = try copied(first, into: secondReceiver, transform: transform)
                        for (clip, expected) in [(first, transform), (second, transform.concatenating(transform))] {
                            XCTAssertEqual(clip.command.transform, .identity)
                            XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                            XCTAssertEqual(clip.opacity, Float(0.61))
                            XCTAssertEqual(clip.contents.profile.rawValue, profile)
                            XCTAssertEqual(clip.contents.rootLayer?.flags, profile == 0 ? 0 : 2)
                            XCTAssertEqual(clip.contents.items.count, 2)
                            XCTAssertEqual(clip.contents.items.map(\.state.transform), [expected, expected])
                            let color = try XCTUnwrap(clip.contents.items[0] as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                            let bitmap = try XCTUnwrap(clip.contents.items[1] as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
                            XCTAssertEqual(color.alpha, Float16(0.73))
                            XCTAssertEqual(bitmap.alpha, Float16(0.73))
                            XCTAssertTrue(bitmap.fill.image.texture === texture)
                        }
                        XCTAssertFalse(first.contents.rootLayer === second.contents.rootLayer)
                        XCTAssertFalse(first.contents.items[1] === second.contents.items[1])
                        withExtendedLifetime((receiver, secondReceiver, first, second)) {}
                    }
                }
            }
        }
    }
}
