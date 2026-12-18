import Foundation
import XCTest
import VVD
@testable import VUI

final class RBImageOwnershipTests: XCTestCase {
    private final class TestTexture: Texture {
        private let currentRevision = TestTextureRevision()
        var revision: Revision { currentRevision.value }
        func markContentChanged() { currentRevision.advance() }

        let allocatedSize = 0
        let width = 4
        let height = 4
        let depth = 1
        let mipmapCount = 1
        let arrayLength = 1
        let sampleCount = 1
        let type = TextureType.type2D
        let pixelFormat = PixelFormat.rgba8Unorm
        let isTransient = false
        let completion: DispatchSemaphore?
        var device: GraphicsDevice { fatalError("This resource ownership fixture has no GPU operations") }
        init(completion: DispatchSemaphore? = nil) { self.completion = completion }
        func makeTextureView(pixelFormat: PixelFormat) -> Texture? { nil }
        deinit { completion?.signal() }
    }

    private final class WeakTexture {
        weak var value: TestTexture?
    }

    private final class WeakItem {
        weak var value: RBDisplayList.Item?
    }

    private final class RetirementCompletion {
        let signal: DispatchSemaphore
        init(_ signal: DispatchSemaphore) { self.signal = signal }
        deinit { signal.signal() }
    }

    func testBitmapClipPreparedZeroAlphaReceiving() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let rectangle = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scenario in 0..<432 where scenario / 8 % 3 != 0 {
            let variant = scenario / 48
            let childOpacity = [0.73, 0, 1][variant % 3]
            let clipOpacity = [0.61, 0, 1][variant / 3]
            let inverse = scenario & 2 != 0
            let basis: VUI.CGAffineTransform = scenario & 1 != 0 ? affine : .identity
            let texture = TestTexture()
            let resource = Unmanaged.passUnretained(texture).toOpaque()
            let list = RBDisplayList(viewport: viewport)
            var drawing = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1),
                                                    decorative: true))
            drawing.clipToLayer(opacity: clipOpacity, options: inverse ? .inverse : []) { child in
                child.opacity = childOpacity
                child.draw(image, in: rectangle, style: .init(antialiased: scenario & 4 != 0))
            }
            let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: UInt8(scenario / 8 % 3)))
            let first = source.registeredValueCopy(using: .init(builder: receiver, transform: basis), tail: nil, inverse: false)
            let secondReceiver = RBDisplayList.Builder()
            secondReceiver.setProfile(.init(rawValue: UInt8(scenario % 48 >= 24 ? 0 : scenario / 8 % 3)))
            let second = first?.registeredValueCopy(using: .init(builder: secondReceiver, transform: basis), tail: nil, inverse: false)
            for (step, clip, builder) in [(1, first, receiver), (2, second, secondReceiver)] {
                if clipOpacity == 0 || (childOpacity == 0 && inverse) {
                    XCTAssertNil(clip, "scenario \(scenario), step \(step)")
                } else if childOpacity == 0 {
                    let empty = try XCTUnwrap(clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                                             "scenario \(scenario), step \(step)")
                    XCTAssertEqual(empty.coverage, RBCoverage.Primitive())
                    XCTAssertEqual(empty.alpha, 1)
                    XCTAssertEqual(empty.mode, 0)
                    XCTAssertEqual(empty.bounds, RBRect(.zero))
                    XCTAssertEqual(empty.flags, step == 2 && builder.profile.rawValue != 0 ? 5 : 1)
                    XCTAssertEqual(empty.transform, step == 1 ? .identity : basis)
                    XCTAssertEqual(empty.drawingCommand.transform, empty.transform)
                } else {
                    let item = try XCTUnwrap((clip as? RBDisplayList.ItemClip)?.item,
                                            "scenario \(scenario), step \(step)")
                    XCTAssertEqual(item.alpha, Float16(Float(Float16(childOpacity)) * Float(clipOpacity)))
                    XCTAssertEqual(clip?.mode, inverse ? 1 : 0)
                    XCTAssertEqual(item.state.transform, step == 1 ? basis : basis.concatenating(basis))
                }
                let ownsResource = clipOpacity != 0 && (step == 1 || childOpacity != 0)
                XCTAssertEqual(resources(builder.heap), ownsResource ? [resource] : [],
                               "scenario \(scenario), step \(step)")
            }
            XCTAssertEqual(source.contents.rootLayer?.items.count, 1)
            XCTAssertEqual(source.contents.singleItem?.alpha, Float16(childOpacity))
            XCTAssertEqual(source.opacity, Float(clipOpacity))
            withExtendedLifetime((list, receiver, secondReceiver, first, second)) {}
        }
    }

    func testPreparedBitmapChildClipsTransferCoverageAndRetainInverseLayers() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let imageRect = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
        let clipRect = CGRect(x: 5.25, y: 5.5, width: 7.5, height: 5.25)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        let compensated = VUI.CGAffineTransform(
            a: 11.789473533630371, b: -1.4736841917037964,
            c: 1.1578947305679321, d: 8.105262756347656,
            tx: 1.6491228342056274, ty: 5.543859481811523)
        for scenario in 0..<384 where scenario / 8 % 3 != 0 {
            let variant = scenario / 48
            let inverse = scenario & 2 != 0
            let childInverse = variant % 4 >= 2
            let retainsLayer = inverse && childInverse
            let antialiased = scenario & 4 != 0
            let basis: VUI.CGAffineTransform = scenario & 1 != 0 ? affine : .identity
            let childBasis: VUI.CGAffineTransform = variant >= 4 ? affine : .identity
            let path = variant % 2 == 0 ? Path(clipRect) : Path(ellipseIn: clipRect)
            let texture = TestTexture()
            let resource = Unmanaged.passUnretained(texture).toOpaque()
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1), decorative: true))
            context.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                child.opacity = 0.73
                child.transform = childBasis
                child.clip(to: path, style: .init(antialiased: antialiased),
                           options: childInverse ? .inverse : [])
                child.transform = .identity
                child.draw(image, in: imageRect, style: .init(antialiased: antialiased))
            }
            let source = try XCTUnwrap(context.storage.state.pointee.clip)
            let sourceLayer = try XCTUnwrap((source.clip as? RBDisplayList.LayerClip)?.contents.rootLayer)
            let original = try XCTUnwrap(sourceLayer.singleItem as?
                RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: UInt8(scenario / 8 % 3)))
            let first = try XCTUnwrap(RBDisplayList.CachedTransform(builder: receiver, transform: basis).transformClip(source))
            let secondReceiver = RBDisplayList.Builder()
            secondReceiver.setProfile(.init(rawValue: UInt8(scenario % 48 >= 24 ? 0 : scenario / 8 % 3)))
            let second = try XCTUnwrap(RBDisplayList.CachedTransform(builder: secondReceiver, transform: basis).transformClip(first))
            var prior: RBDisplayList.Item = original
            for (step, node, receiving, matrix) in [(1, first, receiver, basis),
                (2, second, secondReceiver, basis.concatenating(basis))] {
                var clips: [RBDisplayList.Clip] = []
                var current: RBDisplayList.ClipNode? = node
                while let value = current { clips.append(value.clip); current = value.next }
                let expectedCount = childInverse && !inverse ? 2 : 1
                guard clips.count == expectedCount else {
                    return XCTFail("scenario \(scenario), step \(step): expected \(expectedCount) clips, got \(clips.count)")
                }
                let outer = try XCTUnwrap(clips.last)
                let item: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>
                let child: RBDisplayList.GenericClip<RBCoverage.Primitive>?
                if retainsLayer {
                    let layerClip = try XCTUnwrap(outer as? RBDisplayList.LayerClip)
                    XCTAssertFalse(layerClip.contents.rootLayer === sourceLayer)
                    XCTAssertEqual(layerClip.contents.rootLayer?.flags, 2)
                    XCTAssertEqual(layerClip.opacity, Float(0.61))
                    item = try XCTUnwrap(layerClip.contents.singleItem as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
                    child = try XCTUnwrap(item.clip?.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
                    XCTAssertNil(item.clip?.next)
                } else {
                    item = try XCTUnwrap((outer as? RBDisplayList.ItemClip)?.item as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
                    XCTAssertNil(item.clip)
                    child = childInverse ? try XCTUnwrap(clips.first as? RBDisplayList.GenericClip<RBCoverage.Primitive>) : nil
                }
                XCTAssertFalse(item === prior)
                prior = item
                XCTAssertEqual(item.alpha.bitPattern, retainsLayer ? 14807 : 14112)
                XCTAssertEqual(outer.mode, inverse ? 1 : 0)
                XCTAssertEqual(outer.flags, retainsLayer ? 2 : 0)
                let expectedTransform = childInverse ? matrix : childBasis.concatenating(matrix)
                XCTAssertEqual(item.transform, expectedTransform)
                XCTAssertEqual(item.state.transform, expectedTransform)
                var geometry = try XCTUnwrap(RBCoverage.Primitive(path: childInverse ? Path(imageRect) : path))
                geometry.mode = antialiased ? 0 : 1
                XCTAssertEqual(item.coverage, geometry)
                XCTAssertEqual(item.fill.transform, !childInverse && variant >= 4 ? compensated :
                    .init(a: 10.5, b: 0, c: 0, d: 8.25, tx: 3.25, ty: 4.5))
                if let child {
                    XCTAssertEqual(child.mode, 1)
                    XCTAssertEqual(child.alpha, 1)
                    XCTAssertEqual(child.flags, 4)
                    XCTAssertEqual(child.transform, childBasis.concatenating(matrix))
                } else {
                    guard case let .fill(recordedPath, shading, style) = item.contents,
                          case let .resolved(.fillImage(paint)) = shading.storage else {
                        return XCTFail("Transferred image coverage requires matching command paint")
                    }
                    XCTAssertEqual(recordedPath, path)
                    XCTAssertEqual(style.isAntialiased, antialiased)
                    XCTAssertEqual(paint.transform, item.fill.transform)
                    XCTAssertEqual(item.geometryBounds, item.coverage.bounds(transform: .identity).cgRect)
                }
                XCTAssertEqual(resources(receiving.heap), [resource])
            }
            XCTAssertEqual(original.coverage.rect.cgRect, imageRect)
            XCTAssertEqual(original.transform, .identity)
            XCTAssertNotNil(original.clip)
            withExtendedLifetime((list, receiver, secondReceiver, first, second)) {}
        }
    }

    private final class DestructionItem: RBDisplayList.Item {
        var destructions = 0
        override func destroy() { destructions += 1 }
    }

    func testPreparedTransparentItemDiscardUsesBlendPredicate() {
        let preservingModes: Set<Int32> = [16, 17, 18, 19, 22, 24]
        for profile in UInt8(0)...2 {
            for mode in Int32(0)...27 {
                for alpha: Float16 in [0, 0.5] {
                    let builder = RBDisplayList.Builder()
                    builder.setProfile(.init(rawValue: profile))
                    let layer = RBDisplayList.Layer(flags: 0x100)
                    let item = DestructionItem()
                    item.alpha = alpha
                    item.blendMode = .init(rawValue: mode)
                    builder.draw(item, in: layer)
                    let discarded = profile != 0 && alpha == 0 && !preservingModes.contains(mode)
                    XCTAssertEqual(layer.items.count, discarded ? 0 : 1)
                    XCTAssertEqual(item.destructions, discarded ? 1 : 0)
                    layer.destroy()
                    XCTAssertEqual(item.destructions, 1)
                }
            }
        }
    }

    func testRecordingBitmapLayerClipCopiesRetireIndependentOwners() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let rectangle = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scenario in 0..<72 {
            let childOpacity = [0.73, 0, 1][scenario / 8 % 3]
            let clipOpacity = [0.61, 0, 1][scenario / 24]
            let inverse = scenario & 2 != 0
            let antialiased = scenario & 4 != 0
            let basis: VUI.CGAffineTransform = scenario & 1 != 0 ? affine : .identity
            let receiver = RBDisplayList.Builder()
            let texture = TestTexture()
            let resource = Unmanaged.passUnretained(texture).toOpaque()
            let retired = DispatchSemaphore(value: 0)
            weak var originalHeap: RBHeap.Storage?
            weak var originalLayer: RBDisplayList.Layer?
            weak var originalItem: RBDisplayList.Item?
            @inline(never)
            func prepare() throws -> RBDisplayList.LayerClip? {
                let list = RBDisplayList(viewport: viewport)
                list.builder.heap.ownObject(RetirementCompletion(retired))
                originalHeap = list.builder.heap
                var drawing = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1),
                                                        decorative: true))
                drawing.clipToLayer(opacity: clipOpacity, options: inverse ? .inverse : []) { child in
                    child.opacity = childOpacity
                    child.draw(image, in: rectangle, style: .init(antialiased: antialiased))
                }
                let source = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                originalLayer = source.contents.rootLayer
                originalItem = source.contents.singleItem
                let first = try XCTUnwrap(source.registeredValueCopy(using: .init(builder: receiver, transform: basis),
                                                     tail: nil, inverse: false) as? RBDisplayList.LayerClip)
                guard first.contents.rootLayer !== source.contents.rootLayer else {
                    XCTFail("A recording receiver borrowed the source bitmap Layer, scenario \(scenario)")
                    return nil
                }
                XCTAssertFalse(first.contents.singleItem === source.contents.singleItem)
                return first
            }
            guard let first = try prepare() else { return }
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(originalHeap)
            XCTAssertNil(originalLayer)
            XCTAssertNil(originalItem)
            let secondReceiver = RBDisplayList.Builder()
            let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: secondReceiver, transform: basis),
                                                 tail: nil, inverse: false) as? RBDisplayList.LayerClip)
            XCTAssertFalse(first.contents.rootLayer === second.contents.rootLayer)
            XCTAssertFalse(first.contents.singleItem === second.contents.singleItem)
            for (clip, transform, builder) in [(first, basis, receiver),
                                               (second, basis.concatenating(basis), secondReceiver)] {
                let item = try XCTUnwrap(clip.contents.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
                XCTAssertEqual(item.alpha, Float16(childOpacity))
                XCTAssertEqual(item.transform, transform)
                XCTAssertEqual(item.state.transform, transform)
                XCTAssertEqual(item.coverage.rect.cgRect, rectangle)
                XCTAssertEqual(item.coverage.mode, antialiased ? 0 : 1)
                XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                XCTAssertEqual(clip.flags, 2)
                XCTAssertEqual(clip.opacity, Float(clipOpacity))
                XCTAssertEqual(clip.bounds, inverse ? .infinite : RBRect(rectangle).applying(transform))
                XCTAssertEqual(clip.command.transform, .identity)
                guard case let .layer(contents, opacity, options) = clip.command.contents else {
                    return XCTFail("The command must use the receiving Layer")
                }
                XCTAssertTrue(contents.rootLayer === clip.contents.rootLayer)
                XCTAssertEqual(opacity, Double(Float(clipOpacity)))
                XCTAssertEqual(options.contains(.inverse), inverse)
                XCTAssertEqual(resources(builder.heap), [resource])
            }
            withExtendedLifetime((receiver, secondReceiver, first, second)) {}
        }
    }

    func testRecordingBitmapChildClipsCopyAndShareTheReceivingCache() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let rectangle = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
        let clipRectangle = CGRect(x: 5.25, y: 5.5, width: 7.5, height: 5.25)
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scenario in 0..<64 {
            let variant = scenario / 8
            let inverse = scenario & 2 != 0
            let childInverse = variant % 4 >= 2
            let antialiased = scenario & 4 != 0
            let basis: VUI.CGAffineTransform = scenario & 1 != 0 ? affine : .identity
            let childBasis: VUI.CGAffineTransform = variant >= 4 ? affine : .identity
            let path = variant % 2 == 0 ? Path(clipRectangle) : Path(ellipseIn: clipRectangle)
            let receiver = RBDisplayList.Builder()
            let texture = TestTexture()
            let resource = Unmanaged.passUnretained(texture).toOpaque()
            let retired = DispatchSemaphore(value: 0)
            weak var originalLayer: RBDisplayList.Layer?
            weak var originalItem: RBDisplayList.Item?
            weak var originalClip: RBDisplayList.Clip?
            @inline(never)
            func prepare() throws -> RBDisplayList.LayerClip? {
                let list = RBDisplayList(viewport: viewport)
                list.builder.heap.ownObject(RetirementCompletion(retired))
                var drawing = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1),
                                                        decorative: true))
                drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                    child.opacity = 0.73
                    child.transform = childBasis
                    child.clip(to: path, style: .init(antialiased: antialiased),
                               options: childInverse ? .inverse : [])
                    child.transform = .identity
                    child.draw(image, in: rectangle, style: .init(antialiased: antialiased))
                }
                let sourceNode = try XCTUnwrap(drawing.storage.state.pointee.clip)
                let source = try XCTUnwrap(sourceNode.clip as? RBDisplayList.LayerClip)
                let child = try XCTUnwrap(source.contents.singleItem?.clip)
                originalLayer = source.contents.rootLayer
                originalItem = source.contents.singleItem
                originalClip = child.clip
                let cache = RBDisplayList.CachedTransform(builder: receiver, transform: basis)
                let copied = try XCTUnwrap(cache.transformClip(sourceNode))
                XCTAssertTrue(copied === cache.transformClip(sourceNode))
                let first = try XCTUnwrap(copied.clip as? RBDisplayList.LayerClip)
                guard first.contents.rootLayer !== source.contents.rootLayer else {
                    XCTFail("The receiver borrowed the clipped bitmap Layer, scenario \(scenario)")
                    return nil
                }
                XCTAssertFalse(first.contents.singleItem === source.contents.singleItem)
                XCTAssertFalse(first.contents.singleItem?.clip?.clip === child.clip)
                XCTAssertTrue(first.contents.singleItem?.clip?.clip ===
                              cache.transformClip(child, includeOuter: false)?.clip)
                XCTAssertEqual(child.clip.bounds, childInverse ? .infinite :
                               RBRect(clipRectangle).applying(childBasis))
                return first
            }
            guard let first = try prepare() else { return }
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            let deadline = Date().addingTimeInterval(5)
            while originalLayer != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(originalLayer)
            XCTAssertNil(originalItem)
            XCTAssertNil(originalClip)
            let secondReceiver = RBDisplayList.Builder()
            let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: secondReceiver, transform: basis),
                                                 tail: nil, inverse: false) as? RBDisplayList.LayerClip)
            XCTAssertFalse(first.contents.rootLayer === second.contents.rootLayer)
            XCTAssertFalse(first.contents.singleItem === second.contents.singleItem)
            XCTAssertFalse(first.contents.singleItem?.clip?.clip === second.contents.singleItem?.clip?.clip)
            for (clip, transform, builder) in [(first, basis, receiver),
                                               (second, basis.concatenating(basis), secondReceiver)] {
                let item = try XCTUnwrap(clip.contents.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
                let child = try XCTUnwrap(item.clip?.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
                XCTAssertNil(item.clip?.next)
                XCTAssertEqual(item.alpha.bitPattern, 14807)
                XCTAssertEqual(item.transform, transform)
                XCTAssertEqual(item.state.transform, transform)
                XCTAssertEqual(item.coverage.rect.cgRect, rectangle)
                XCTAssertEqual(item.coverage.mode, antialiased ? 0 : 1)
                XCTAssertEqual(item.fill.transform, RBFill.Image.imageTransform(item.fill.image, in: rectangle))
                XCTAssertEqual(child.transform, childBasis.concatenating(transform))
                var coverage = try XCTUnwrap(RBCoverage.Primitive(path: path))
                coverage.mode = antialiased ? 0 : 1
                XCTAssertEqual(child.coverage, coverage)
                XCTAssertEqual(child.alpha, 1)
                XCTAssertEqual(child.mode, childInverse ? 1 : 0)
                XCTAssertEqual(child.bounds, childInverse ? .infinite :
                               RBRect(clipRectangle).applying(childBasis.concatenating(transform)))
                XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                XCTAssertEqual(clip.flags, 2)
                XCTAssertEqual(clip.opacity, Float(0.61))
                XCTAssertEqual(clip.contents.rootLayer?.flags, 0)
                XCTAssertEqual(clip.command.transform, .identity)
                guard case let .layer(contents, opacity, options) = clip.command.contents else {
                    return XCTFail("The command must use the receiving Layer")
                }
                XCTAssertTrue(contents.rootLayer === clip.contents.rootLayer)
                XCTAssertEqual(opacity, Double(Float(0.61)))
                XCTAssertEqual(options.contains(.inverse), inverse)
                XCTAssertEqual(resources(builder.heap), [resource])
            }
            withExtendedLifetime((receiver, secondReceiver, first, second)) {}
        }
    }

    @inline(never)
    private func copyRecordedImageClip(builder: RBDisplayList.Builder, mode: UInt8,
                                       basis: VUI.CGAffineTransform, original: WeakItem,
                                       retired: DispatchSemaphore? = nil) throws -> RBDisplayList.ItemClip {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let list = RBDisplayList(viewport: viewport)
        if let retired { list.builder.heap.ownObject(RetirementCompletion(retired)) }
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.opacity = 0.73
        let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: TestTexture(), scale: 1),
                                                decorative: true))
        context.draw(image, in: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25),
                     style: .init(antialiased: false))
        let layer = try XCTUnwrap(list.builder.contents?.rootLayer)
        let item = try XCTUnwrap(list.builder.mergeLayerItem(layer, inverse: mode == 1))
        XCTAssertTrue(layer.isEmpty)
        original.value = item
        let source = try XCTUnwrap(item.registeredClip(using: list.builder, alpha: 0.61, mode: mode) as? RBDisplayList.ItemClip)
        return try XCTUnwrap(source.registeredValueCopy(using: .init(builder: builder, transform: basis),
                                        tail: nil, inverse: false) as? RBDisplayList.ItemClip)
    }

    private func checkCommand(_ clip: RBDisplayList.ItemClip, basis: VUI.CGAffineTransform,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(clip.item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
        XCTAssertEqual(item.transform, basis, file: file, line: line)
        XCTAssertEqual(item.alpha.bitPattern, 14112, file: file, line: line)
        let command = clip.drawingCommand
        guard case let .item(owner) = command.contents else {
            return XCTFail("A recorded bitmap clip requires its retained command", file: file, line: line)
        }
        XCTAssertTrue(owner === clip, file: file, line: line)
        XCTAssertTrue(owner.item === item, file: file, line: line)
        XCTAssertEqual(command.transform, .identity, file: file, line: line)
        XCTAssertEqual(owner.item?.state.transform, basis, file: file, line: line)
        XCTAssertTrue(RBDisplayList.Clip.make(command) === clip, file: file, line: line)
        XCTAssertEqual(command.sampledInputMinimumScale, 1, file: file, line: line)
    }

    func testCopiedImageClipCommandOwnsTheReceivedItemAfterSourceRetirement() throws {
        let affine = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for mode: UInt8 in [0, 1] {
            for basis in [VUI.CGAffineTransform.identity, affine] {
                let builder = RBDisplayList.Builder()
                let original = WeakItem()
                let retired = DispatchSemaphore(value: 0)
                let clip = try copyRecordedImageClip(builder: builder, mode: mode, basis: basis, original: original, retired: retired)
                XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
                withExtendedLifetime((builder, clip)) {
                    XCTAssertNil(original.value, "The copied command must not keep the original Item")
                }
                try checkCommand(clip, basis: basis)
                XCTAssertEqual(resources(builder.heap).count, 1)
            }
        }
    }

    @inline(never)
    private func repeatedImageClipCopy(builder: RBDisplayList.Builder, basis: VUI.CGAffineTransform,
                                       original: WeakItem, firstItem: WeakItem) throws -> RBDisplayList.ItemClip {
        let sourceDone = DispatchSemaphore(value: 0)
        let firstDone = DispatchSemaphore(value: 0)
        let firstBuilder = RBDisplayList.Builder()
        firstBuilder.heap.ownObject(RetirementCompletion(firstDone))
        let first = try copyRecordedImageClip(builder: firstBuilder, mode: 0, basis: basis,
                                              original: original, retired: sourceDone)
        XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
        firstItem.value = first.item
        let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: builder, transform: basis),
                                                       tail: nil, inverse: false) as? RBDisplayList.ItemClip)
        var owner = firstBuilder.moveContents()
        withExtendedLifetime(owner) {}
        owner = nil
        XCTAssertEqual(firstDone.wait(timeout: .now() + 5), .success)
        return second
    }

    func testRepeatedImageClipCopiesReleaseEarlierItemsAndApplyEachBasisOnce() throws {
        let basis = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        let builder = RBDisplayList.Builder()
        let original = WeakItem()
        let firstItem = WeakItem()
        let clip = try repeatedImageClipCopy(builder: builder, basis: basis, original: original, firstItem: firstItem)
        withExtendedLifetime((builder, clip)) {
            XCTAssertNil(original.value)
            XCTAssertNil(firstItem.value)
        }
        try checkCommand(clip, basis: basis.concatenating(basis))
        XCTAssertEqual(resources(builder.heap).count, 1)
    }

    private func paint(_ texture: Texture) -> RBFill.Image {
        .init(image: GraphicsImage(texture: texture, scale: 1), transform: .identity,
              tint: SIMD4(0.25, 0.5, 0.75, 0.875), usesImageAlpha: false)
    }

    private func resources(_ heap: RBHeap.Storage) -> [UnsafeMutableRawPointer] {
        heap.withUnsafeMutablePointerToHeader {
            var values: [UnsafeMutableRawPointer] = []
            var current = $0.pointee.head
            while let entry = current {
                if entry.pointee.kind == .resource { values.append(entry.pointee.value) }
                current = entry.pointee.next
            }
            return values
        }
    }

    func testImageCopiesRegisterCanonicalSourceInIndependentContents() throws {
        let texture = TestTexture()
        let expected = Unmanaged.passUnretained(texture).toOpaque()
        var coverage = RBCoverage.Primitive()
        coverage.rect = RBRect(CGRect(x: 1, y: 2, width: 12, height: 10))
        let source = RBDisplayList.GenericItem(coverage: coverage, fill: paint(texture),
            transform: .identity, clip: nil)
        let first = RBDisplayList.Builder()
        let second = RBDisplayList.Builder()
        let a = try XCTUnwrap(source.copy(using: first) as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
        let b = try XCTUnwrap(source.copy(using: second) as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>)
        XCTAssertFalse(a === b)
        XCTAssertEqual(resources(first.heap), [expected])
        XCTAssertEqual(resources(second.heap), [expected])
        XCTAssertFalse(first.heap === second.heap)
        let alternate = RBDisplayList.GenericItem(coverage: coverage, fill: paint(texture),
            transform: .identity, clip: nil)
        if case let .texture(firstWrapper) = source.fill.image.contents,
           case let .texture(secondWrapper) = alternate.fill.image.contents {
            XCTAssertFalse(firstWrapper === secondWrapper)
            XCTAssertTrue(firstWrapper.texture === secondWrapper.texture)
        } else { XCTFail("Missing source wrappers") }
        let c = alternate.copy(using: first)
        XCTAssertEqual(resources(first.heap), [expected], "Different image wrappers share a backing source")
        withExtendedLifetime((a, b, c)) {}
    }

    func testRecordingRetainsImageSourceForTypedAndStyledCommands() {
        let texture = TestTexture()
        let expected = Unmanaged.passUnretained(texture).toOpaque()
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        for styled in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if styled { context.addFilter(.blur(radius: 2)) }
            let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1),
                                                    decorative: true))
            context.draw(image, in: CGRect(x: 1, y: 2, width: 12, height: 10))
            context.draw(image, in: CGRect(x: 2, y: 3, width: 12, height: 10))
            XCTAssertEqual(list.items.count, 2)
            XCTAssertEqual(resources(list.builder.heap), [expected], "styled=\(styled)")
            let moved = list.moveContents()
            XCTAssertEqual(resources(moved.contents!.heap), [expected])
            withExtendedLifetime((context, moved)) {}
        }
    }

    func testColorOperationsReturnTheHeapRetainingCopiedImages() throws {
        let texture = TestTexture()
        let expected = Unmanaged.passUnretained(texture).toOpaque()
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        for styled in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if styled { context.addFilter(.blur(radius: 2)) }
            let image = ImageDrawing(Image.Resolved(image: GraphicsImage(texture: texture, scale: 1),
                                                    decorative: true))
            context.draw(image, in: CGRect(x: 10, y: 10, width: 12, height: 10))
            let source = list.moveContents()
            let selected = try XCTUnwrap(RBDisplayListPredicate().copyFilteredDisplayList(source)
                as? RBMovedDisplayListContents)
            let changed = try XCTUnwrap(RBDisplayListTransform().copyApplyingToDisplayList(selected)
                as? RBMovedDisplayListContents)
            let owners = try [source, selected, changed].map { try XCTUnwrap($0.contents) }
            for owner in owners { XCTAssertEqual(resources(owner.heap), [expected]) }
            XCTAssertFalse(owners[0].heap === owners[1].heap)
            XCTAssertFalse(owners[1].heap === owners[2].heap)
        }
    }

    @inline(never)
    private func installImageThenColor(in fill: RBFill, weakTexture: WeakTexture,
                                      completion: DispatchSemaphore) {
        let texture = TestTexture(completion: completion)
        weakTexture.value = texture
        fill.setImage(paint(texture))
        fill.setColor(.init(Color.Resolved(colorSpace: .sRGB, red: 0, green: 0, blue: 0, opacity: 1)))
    }

    @inline(never)
    private func colorScope(_ weakTexture: WeakTexture, completion: DispatchSemaphore) {
        let fill = RBFill()
        installImageThenColor(in: fill, weakTexture: weakTexture, completion: completion)
        withExtendedLifetime(fill) {
            XCTAssertNotNil(weakTexture.value)
            XCTAssertEqual(completion.wait(timeout: .now()), .timedOut)
        }
    }

    func testColorReplacementKeepsPriorImageUntilFillRetires() {
        let completion = DispatchSemaphore(value: 0)
        let weakTexture = WeakTexture()
        colorScope(weakTexture, completion: completion)
        XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
        XCTAssertNil(weakTexture.value)
    }

    private struct PaintStep: Decodable {
        let `case`: Int
        let step: Int
        let action: String
        let resources: [Int]
    }

    private func gradient() -> ResolvedGradient {
        .init(stops: (0..<12).map {
            .init(color: .init(colorSpace: .sRGB, red: Float($0) / 11,
                               green: 0.5, blue: 0.25, opacity: 1), location: CGFloat($0) / 11)
        }, colorSpace: .device, headroom: nil)
    }

    func testNativePaintTransitionsRetainAndReplaceResourceEntries() throws {
        let rows = try JSONDecoder().decode([PaintStep].self, from: Data(paintSteps.utf8))
        XCTAssertEqual(rows.count, 30)
        let textures = [TestTexture(), TestTexture()]
        var fill = RBFill()
        var current = -1
        for row in rows {
            if current != row.case {
                fill = RBFill()
                current = row.case
            }
            let source = row.action.hasSuffix("1") ? 1 : 0
            switch row.action.first {
            case "I", "N":
                var value = paint(textures[source])
                value.transform.tx = CGFloat(row.step) * 0.25
                value.transform.ty = CGFloat(row.step) * 0.5
                if row.action.first == "N" {
                    value.image.resizingInfo = .init(
                        capInsets: .init(top: 1, leading: 1, bottom: 1, trailing: 1),
                        mode: row.step.isMultiple(of: 2) ? .stretch : .tile)
                    value.destinationRect = CGRect(x: 1, y: 2, width: 12, height: 10)
                }
                fill.setImage(value)
                if case let .fillImage(stored) = fill.contents {
                    XCTAssertEqual(stored.transform, value.transform)
                    XCTAssertEqual(stored.destinationRect, value.destinationRect)
                } else { XCTFail("Missing image paint") }
            case "T":
                fill.contents = .tiledImage(GraphicsImage(texture: textures[source], scale: 1),
                    CGPoint(x: CGFloat(row.step) * 0.25, y: 0),
                    CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.5), 1)
            case "C":
                fill.setColor(.init(Color.Resolved(colorSpace: .sRGB, red: 0.25, green: 0.5,
                                                  blue: 0.75, opacity: 0.875)))
            case "G":
                fill.setGradient(gradient(), geometry: .axial(.zero, CGPoint(x: 12, y: 10)), options: [])
            case "X":
                // Skip the invalidation case because this API cannot trigger it.
                continue
            default: XCTFail("Unknown paint action")
            }
            let expected = row.resources.map { Unmanaged.passUnretained(textures[$0]).toOpaque() }
            XCTAssertEqual(resources(fill.heap), expected, "case=\(row.case), step=\(row.step)")
        }
    }

    @inline(never)
    private func gradientScope(_ weakTexture: WeakTexture, completion: DispatchSemaphore) {
        let fill = RBFill()
        installImageThenColor(in: fill, weakTexture: weakTexture, completion: completion)
        XCTAssertNotNil(weakTexture.value)
        fill.setGradient(gradient(), geometry: .axial(.zero, CGPoint(x: 12, y: 10)), options: [])
        withExtendedLifetime(fill) {
            XCTAssertNil(weakTexture.value)
            XCTAssertEqual(completion.wait(timeout: .now()), .success)
        }
    }

    func testGradientReplacementReleasesPriorImageWhileFillIsAlive() {
        gradientScope(WeakTexture(), completion: DispatchSemaphore(value: 0))
    }

    @inline(never)
    private func makeUnlinkedCopy(in builder: RBDisplayList.Builder, weakTexture: WeakTexture,
                                  completion: DispatchSemaphore) {
        let texture = TestTexture(completion: completion)
        weakTexture.value = texture
        var coverage = RBCoverage.Primitive()
        coverage.rect = RBRect(CGRect(x: 0, y: 0, width: 4, height: 4))
        let source = RBDisplayList.GenericItem(coverage: coverage, fill: paint(texture),
            transform: .identity, clip: nil)
        let copy = source.copy(using: builder)
        withExtendedLifetime(copy) {}
    }

    @inline(never)
    private func movedCopyScope(_ weakTexture: WeakTexture, completion: DispatchSemaphore) {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        makeUnlinkedCopy(in: list.builder, weakTexture: weakTexture, completion: completion)
        let moved = list.moveContents()
        XCTAssertTrue(moved.isEmpty)
        withExtendedLifetime(moved) {
            XCTAssertNotNil(weakTexture.value)
            XCTAssertEqual(completion.wait(timeout: .now()), .timedOut)
        }
    }

    func testCopiedImageResourceOutlivesItsItemUntilMovedContentsRetires() {
        let completion = DispatchSemaphore(value: 0)
        let weakTexture = WeakTexture()
        movedCopyScope(weakTexture, completion: completion)
        XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
        XCTAssertNil(weakTexture.value)
    }

    func testImageCopiesUseRecentEightAllEntrySearch() {
        let texture = TestTexture()
        var coverage = RBCoverage.Primitive()
        coverage.rect = RBRect(CGRect(x: 0, y: 0, width: 4, height: 4))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: paint(texture),
            transform: .identity, clip: nil)
        let builder = RBDisplayList.Builder()
        _ = item.copy(using: builder)
        for _ in 0..<7 { builder.heap.ownObject(NSObject()) }
        _ = item.copy(using: builder)
        XCTAssertEqual(resources(builder.heap).count, 1)
        builder.heap.ownObject(NSObject())
        _ = item.copy(using: builder)
        XCTAssertEqual(resources(builder.heap).count, 2)
    }

    private let paintSteps = #"""
    [{"case":0,"step":0,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":0,"step":1,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":0,"step":2,"action":"T0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":0,"step":3,"action":"T0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":0,"step":4,"action":"I1","kind":4,"entries":[2],"resources":[1],"registrations":1,"resets":1},{"case":0,"step":5,"action":"C","kind":1,"entries":[2],"resources":[1],"registrations":0,"resets":0},{"case":0,"step":6,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":0,"step":7,"action":"X","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":0,"step":8,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":1,"step":0,"action":"N0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":1,"step":1,"action":"N0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":1,"step":2,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":1,"step":3,"action":"N0","kind":4,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":1,"step":4,"action":"N1","kind":4,"entries":[2],"resources":[1],"registrations":1,"resets":1},{"case":1,"step":5,"action":"C","kind":1,"entries":[2],"resources":[1],"registrations":0,"resets":0},{"case":2,"step":0,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":2,"step":1,"action":"G","kind":2,"entries":[0],"resources":[],"registrations":0,"resets":1},{"case":2,"step":2,"action":"G","kind":2,"entries":[0],"resources":[],"registrations":0,"resets":1},{"case":2,"step":3,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":2,"step":4,"action":"T1","kind":4,"entries":[2],"resources":[1],"registrations":1,"resets":1},{"case":2,"step":5,"action":"G","kind":2,"entries":[0],"resources":[],"registrations":0,"resets":1},{"case":2,"step":6,"action":"C","kind":1,"entries":[0],"resources":[],"registrations":0,"resets":0},{"case":2,"step":7,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":3,"step":0,"action":"C","kind":1,"entries":[],"resources":[],"registrations":0,"resets":0},{"case":3,"step":1,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":3,"step":2,"action":"C","kind":1,"entries":[2],"resources":[0],"registrations":0,"resets":0},{"case":3,"step":3,"action":"I0","kind":4,"entries":[2],"resources":[0],"registrations":1,"resets":1},{"case":3,"step":4,"action":"I1","kind":4,"entries":[2],"resources":[1],"registrations":1,"resets":1},{"case":3,"step":5,"action":"I1","kind":4,"entries":[2],"resources":[1],"registrations":0,"resets":0},{"case":3,"step":6,"action":"C","kind":1,"entries":[2],"resources":[1],"registrations":0,"resets":0}]
    """#

}
