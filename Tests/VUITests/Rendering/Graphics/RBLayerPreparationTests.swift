import Foundation
import VVD
import XCTest
@testable import VUI

final class RBLayerPreparationTests: GraphicsDeviceTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 31, height: 29)
    private let input = RBBounds(origin: SIMD2(0, -2), size: SIMD2(33, 33))

    private final class Visits {
        var tags: [Int] = []
        var call: (Int, RBDisplayList.RenderState) -> Bool = { _, _ in true }
    }

    private struct Value: RBLayerFilterValue {
        let tag: Int
        let visits: Visits
        var commutesWithClip: Bool { true }
        var commutesWithScale: Bool { true }
        func canDiscardColor(_ remove: inout Bool) -> Bool {
            preconditionFailure("Metadata preparation must not discard color.")
        }
        func copy() -> Self { self }
        mutating func append(_ other: Self) -> Bool { false }
        mutating func applyTransform(_ transform: RBDisplayList.CachedTransform) {}
        func dod(_ bounds: inout RBRect) {}
        func adjustROI(_ bounds: inout RBRect) {}
        func roi(_ bounds: inout RBRect) {}
        func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            visits.tags.append(tag)
            return visits.call(tag, state)
        }
        func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                    group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
            preconditionFailure("The metadata fixture cannot encode a filter.")
        }
        func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
            preconditionFailure("Preparation must not construct an execution style.")
        }
    }

    private final class Item: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        var onPrepare: (RBDisplayList.RenderState) -> Bool = { _ in true }
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool { onPrepare(state) }
    }

    private final class ImageItem: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> {
        var onPrepare: (RBDisplayList.RenderState) -> Bool = { _ in true }
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool { onPrepare(state) }
    }

    private func item() throws -> Item {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 4, width: 8, height: 9))))
        return Item(coverage: coverage,
                    fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
                    transform: .identity, clip: nil)
    }

    private func withState(_ body: (RBDisplayList.RenderState, RBDisplayList.RenderingOptions,
                                    RenderPassCountingCommandBuffer) throws -> Void) throws {
        let device = try XCTUnwrap(self.device)
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
        // Metadata preparation needs a logical owner and receiving parameters,
        // but does not compile shaders or construct a render pipeline.
        let sampler = try XCTUnwrap(device.device.makeSamplerState(descriptor: SamplerDescriptor()))
        let texture = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r8Unorm, width: 1, height: 1, usage: .sampled)))
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: 16, storageMode: .shared,
                                                           cpuCacheMode: .defaultCache))
        let resources = RenderDeviceResources(device: device.device, shaderFunctions: [:],
            bindingLayout1: .init(bindings: []), bindingLayout2: .init(bindings: []),
            defaultSampler: sampler, pixelSampler: sampler, nearestSampler: sampler,
            defaultMaskTexture: texture, gradientNoiseBuffer: buffer)
        defer { withExtendedLifetime(resources) {} }
        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
        let state = RBDisplayList.RenderState(frame: frame)
        state.params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
            format: .bgra8Unorm, size: SIMD2(31, 29))
        defer {
            state.params = nil
            XCTAssertTrue(state.finish())
        }
        try body(state, .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport), commands)
    }

    func testForwardPrepareInstallsHeadAfterFreshScope() throws {
        try withState { state, options, commands in
            let visits = Visits()
            let source = try item()
            let layer = RBDisplayList.Layer(taking: [source])
            let first = RBDisplayList.GenericFilter(Value(tag: 0, visits: visits))
            let second = RBDisplayList.GenericFilter(Value(tag: 1, visits: visits))
            layer.appendFilter(first)
            layer.appendFilter(second)
            defer {
                source.onPrepare = { _ in true }
                visits.call = { _, _ in true }
            }
            source.onPrepare = { state in
                let context = state.context!.pointee
                XCTAssertTrue(context.task.layer === layer)
                XCTAssertNil(context.task.pendingFilter)
                XCTAssertTrue(context.task.clearsRegion)
                // Item-local bounds do not become the filter preparation scope.
                state.context!.pointee.bounds = RBBounds(origin: .zero, size: .zero)
                return true
            }
            visits.call = { _, state in
                let context = state.context!.pointee
                XCTAssertTrue(context.task.layer === layer)
                XCTAssertNil(context.previous)
                XCTAssertNil(context.task.pendingFilter)
                XCTAssertEqual(context.rootBounds.origin, self.input.origin)
                XCTAssertEqual(context.rootBounds.size, self.input.size)
                XCTAssertEqual(context.bounds.origin, self.input.origin)
                XCTAssertEqual(context.bounds.size, self.input.size)
                XCTAssertNil(context.opaque)
                return true
            }
            let count = commands.descriptors.count
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertEqual(visits.tags, [0, 1])
            XCTAssertTrue(task.pendingFilter === first)
            XCTAssertTrue(layer.firstFilter === first)
            XCTAssertTrue(first.next === second)
            XCTAssertNil(state.context)
            XCTAssertEqual(commands.descriptors.count, count)
            source.onPrepare = { _ in true }
            visits.call = { _, _ in true }
        }
    }

    func testNestedPreparationRestoresTheIncomingContext() throws {
        try withState { state, options, _ in
            let parentSource = try item()
            let parent = RBDisplayList.Layer(taking: [parentSource])
            let child = RBDisplayList.Layer(taking: [try item()])
            let visits = Visits()
            let filter = RBDisplayList.GenericFilter(Value(tag: 0, visits: visits))
            child.appendFilter(filter)
            let childInput = RBBounds(origin: SIMD2(-2, -2), size: SIMD2(45, 43))
            let padded = RBBounds(origin: SIMD2(-3, -3), size: SIMD2(47, 45))
            defer {
                parentSource.onPrepare = { _ in true }
                visits.call = { _, _ in true }
            }
            parentSource.onPrepare = { state in
                let incoming = state.context!
                visits.call = { _, state in
                    let context = state.context!.pointee
                    XCTAssertEqual(context.previous, incoming)
                    XCTAssertTrue(context.previous!.pointee.task.layer === parent)
                    XCTAssertTrue(context.task.layer === child)
                    XCTAssertEqual(context.rootBounds.origin, padded.origin)
                    XCTAssertEqual(context.rootBounds.size, padded.size)
                    XCTAssertEqual(context.bounds.origin, padded.origin)
                    XCTAssertEqual(context.bounds.size, padded.size)
                    XCTAssertNil(context.task.pendingFilter)
                    return true
                }
                let task = child.makeTask(state, input: childInput, output: childInput,
                    flags: .outsetInput, scale: 1, options: options)
                XCTAssertNotNil(task)
                XCTAssertTrue(task?.pendingFilter === filter)
                XCTAssertEqual(state.context, incoming)
                return true
            }
            XCTAssertNotNil(parent.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertEqual(visits.tags, [0])
            XCTAssertNil(state.context)
            parentSource.onPrepare = { _ in true }
            visits.call = { _, _ in true }
        }
    }

    func testRejectedPreparationStopsBeforeHeadPublication() throws {
        try withState { state, options, _ in
            let owner = RBDisplayList.Layer(taking: [try item()])
            let sentinel = try XCTUnwrap(RBDisplayList.LayerTask(heap: state.heap, layer: owner,
                options: options, bounds: input))
            var outer = RBDisplayList.RenderState.TaskContext(previous: nil, task: sentinel,
                                                             rootBounds: input, bounds: input)
            let visits = Visits()
            let source = RBDisplayList.Layer(taking: [try item()])
            for tag in 0..<3 { source.appendFilter(RBDisplayList.GenericFilter(Value(tag: tag, visits: visits))) }
            withUnsafeMutablePointer(to: &outer) { incoming in
                state.context = incoming
                visits.call = { tag, state in
                    XCTAssertEqual(state.context!.pointee.previous, incoming)
                    XCTAssertNil(state.context!.pointee.task.pendingFilter)
                    return tag != 1
                }
                XCTAssertNil(source.makeTask(state, input: input, output: input,
                    flags: [], scale: 1, options: options))
                XCTAssertEqual(visits.tags, [0, 1])
                XCTAssertEqual(state.context, incoming)
                state.context = nil
            }
            visits.call = { _, _ in true }
        }
    }

    func testConcreteFiltersPrepareWithoutEncoding() throws {
        try withState { state, options, commands in
            let layer = RBDisplayList.Layer(taking: [try item()])
            let gaussian = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 2, options: []))
            let matrix = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: ColorMatrix()))))
            layer.appendFilter(gaussian)
            layer.appendFilter(matrix)
            let count = commands.descriptors.count
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertTrue(task.pendingFilter === gaussian)
            XCTAssertTrue(gaussian.next === matrix)
            XCTAssertEqual(commands.descriptors.count, count)
            XCTAssertNil(state.context)
        }
    }

    func testPreparationBuildsAnIndependentOrderedItemChain() throws {
        try withState { state, options, commands in
            let first = try item()
            let second = try item()
            let layer = RBDisplayList.Layer(taking: [first, second])
            first.onPrepare = { state in
                XCTAssertTrue(Array(state.context!.pointee.task.items).isEmpty)
                return true
            }
            second.onPrepare = { state in
                let previous = Array(state.context!.pointee.task.items)
                XCTAssertEqual(previous.count, 1)
                XCTAssertTrue(previous.first?.recordedItem === first)
                return true
            }
            defer {
                first.onPrepare = { _ in true }
                second.onPrepare = { _ in true }
            }
            let count = commands.descriptors.count
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            let prepared = Array(task.items)
            XCTAssertEqual(prepared.count, 2)
            XCTAssertTrue(prepared[0].recordedItem === first && prepared[1].recordedItem === second)
            XCTAssertTrue(first.next === second)
            XCTAssertNil(second.next)
            let late = try item()
            layer.appendItem(late)
            XCTAssertEqual(layer.items.count, 3)
            XCTAssertEqual(Array(task.items).count, 2)
            XCTAssertTrue(second.next === late)
            XCTAssertEqual(commands.descriptors.count, count)
        }
    }

    func testPreparedNodesBorrowItemsFromTheirSourceOwner() throws {
        try withState { state, options, _ in
            var source: Item? = try item()
            weak let observed = source
            let layer = RBDisplayList.Layer(taking: [source!])
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            source = nil
            XCTAssertNotNil(observed)
            // Retire the source without reading its now-invalid prepared keys.
            // The list nodes must not introduce another Item/resource owner.
            layer.destroy()
            XCTAssertNil(observed)
            withExtendedLifetime(task) {}
        }
    }

    func testClipRangesExistBeforeEachItemPrepareAndKeepSourceOrder() throws {
        try withState { state, options, commands in
            let first = try item(), gap = try item(), second = try item()
            let path = Path(ellipseIn: CGRect(x: 4, y: 5, width: 6, height: 7))
            let head = RBDisplayList.ClipNode(clip: .make(
                .init(transform: .identity, contents: .path(path, .init(), []))), next: nil)
            first.clip = head
            second.clip = head
            let layer = RBDisplayList.Layer(taking: [first, gap, second])
            var visits: [Int] = []
            for (index, source) in [(0, first), (2, second)] {
                source.onPrepare = { current in
                    visits.append(index)
                    let context = current.context!.pointee
                    let task = context.task
                    XCTAssertEqual(Array(task.items).count, index)
                    XCTAssertEqual(task.clipInfos.count, 1)
                    let info = task.clipInfos[0]
                    XCTAssertTrue(info.head === head)
                    XCTAssertEqual(info.first, 0)
                    XCTAssertEqual(info.last, Int32(index))
                    XCTAssertEqual(info.serial, 0)
                    XCTAssertEqual(info.mask, ~UInt64(1))
                    XCTAssertEqual(info.continuous, index == 0)
                    XCTAssertEqual(info.bounds.origin, SIMD2(4, 5))
                    XCTAssertEqual(info.bounds.size, SIMD2(6, 7))
                    XCTAssertEqual(context.bounds.origin, info.bounds.origin)
                    XCTAssertEqual(context.bounds.size, info.bounds.size)
                    return true
                }
            }
            defer {
                first.onPrepare = { _ in true }
                second.onPrepare = { _ in true }
            }
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertEqual(visits, [0, 2])
            XCTAssertEqual(task.findClipIndex(first), 0)
            XCTAssertEqual(task.findClipIndex(second), 0)
            XCTAssertNil(task.findClipIndex(gap))
            XCTAssertEqual(task.clipInfos[0].serial, 1)
            XCTAssertEqual(state.frame.clipSerial, 1)
            XCTAssertEqual(Array(task.items).map { ObjectIdentifier($0.recordedItem!) }, [first, gap, second].map(ObjectIdentifier.init))
            XCTAssertTrue(first.next === gap && gap.next === second)
            XCTAssertNil(second.next)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testEmptyClipSkipsPreparationAndDoesNotConsumeAnItemIndex() throws {
        try withState { state, options, commands in
            let outside = try item(), accepted = try item()
            outside.clip = RBDisplayList.ClipNode(clip: .make(.init(transform: .identity,
                contents: .path(Path(CGRect(x: 80, y: 90, width: 3, height: 4)), .init(), []))), next: nil)
            accepted.clip = RBDisplayList.ClipNode(clip: .make(.init(transform: .identity,
                contents: .path(Path(ellipseIn: CGRect(x: 4, y: 5, width: 6, height: 7)), .init(), []))), next: nil)
            var called = false
            outside.onPrepare = { _ in
                called = true
                return true
            }
            defer { outside.onPrepare = { _ in true } }
            let layer = RBDisplayList.Layer(taking: [outside, accepted])
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertFalse(called)
            XCTAssertEqual(Array(task.items).count, 1)
            XCTAssertTrue(Array(task.items).first?.recordedItem === accepted)
            XCTAssertEqual(task.clipInfos[0].first, 0)
            XCTAssertEqual(task.clipInfos[0].last, 0)
            XCTAssertNil(task.findClipIndex(outside))
            XCTAssertTrue(outside.next === accepted)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testOnlyRequiredItemClipsPrepareInTheirAssignedBounds() throws {
        try withState { state, options, commands in
            for skipped in [false, true] {
                let texture = try XCTUnwrap(state.params!.deviceResources.device.makeTexture(descriptor:
                    TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
                                      width: 2, height: 2, usage: .sampled)))
                let rect = skipped ? CGRect(x: 20, y: 20, width: 2, height: 2)
                                   : CGRect(x: 4, y: 5, width: 6, height: 7)
                let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
                let image = ImageItem(coverage: coverage, fill: RBFill.Image(
                    image: GraphicsImage(texture: texture, scale: 1), transform: .identity,
                    tint: SIMD4(repeating: 1), usesImageAlpha: true), transform: .identity, clip: nil)
                let clip = RBDisplayList.ItemClip(item: image, alpha: 1, mode: 1)
                let tail = RBDisplayList.ClipNode(clip: clip, next: nil)
                let ellipse = RBDisplayList.Clip.make(.init(transform: .identity,
                    contents: .path(Path(ellipseIn: CGRect(x: 4, y: 5, width: 6, height: 7)), .init(), [])))
                let source = try item()
                source.clip = RBDisplayList.ClipNode(clip: ellipse, next: tail)
                let layer = RBDisplayList.Layer(taking: [source])
                var calls = 0
                image.onPrepare = { current in
                    calls += 1
                    let context = current.context!.pointee
                    let info = context.task.clipInfos[0]
                    XCTAssertNotEqual(info.serial, 0)
                    XCTAssertEqual(Array(context.task.items).count, 1)
                    XCTAssertEqual(context.bounds.origin, info.bounds.origin)
                    XCTAssertEqual(context.bounds.size, info.bounds.size)
                    return true
                }
                defer { image.onPrepare = { _ in true } }
                let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                    flags: [], scale: 1, options: options))
                XCTAssertEqual(calls, skipped ? 0 : 1)
                XCTAssertEqual(task.clipInfos[0].mask & 2 != 0, skipped)
                XCTAssertTrue(commands.descriptors.isEmpty)
            }
        }
    }

    func testClipPreparationAssignsOneRecordAtATimeAndRestoresFailureScope() throws {
        try withState { state, options, commands in
            let texture = try XCTUnwrap(state.params!.deviceResources.device.makeTexture(descriptor:
                TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
                                  width: 2, height: 2, usage: .sampled)))
            let first = try item(), second = try item()
            var sources: [ImageItem] = []
            for source in [first, second] {
                let coverage = try XCTUnwrap(RBCoverage.Primitive(path:
                    Path(CGRect(x: 4, y: 5, width: 6, height: 7))))
                let image = ImageItem(coverage: coverage, fill: RBFill.Image(
                    image: GraphicsImage(texture: texture, scale: 1), transform: .identity,
                    tint: SIMD4(repeating: 1), usesImageAlpha: true), transform: .identity, clip: nil)
                sources.append(image)
                source.clip = RBDisplayList.ClipNode(clip:
                    RBDisplayList.ItemClip(item: image, alpha: 1, mode: 0), next: nil)
            }
            defer { for source in sources { source.onPrepare = { _ in true } } }
            var calls: [Int] = []
            weak var receivedTask: RBDisplayList.LayerTask?
            sources[0].onPrepare = { current in
                calls.append(0)
                let task = current.context!.pointee.task
                receivedTask = task
                XCTAssertEqual(Array(task.items).count, 2)
                XCTAssertEqual(task.clipInfos.map(\.serial), [1, 0])
                return false
            }
            sources[1].onPrepare = { _ in
                calls.append(1)
                return true
            }
            let incoming = state.params
            let layer = RBDisplayList.Layer(taking: [first, second])
            XCTAssertNil(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            XCTAssertEqual(calls, [0])
            XCTAssertNil(receivedTask)
            XCTAssertNil(state.context)
            XCTAssertTrue(state.params?.frame === incoming?.frame)
            XCTAssertEqual(state.frame.clipSerial, 1)
            XCTAssertTrue(first.next === second)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testClipSerialAssignmentPreservesAlreadyPreparedRecords() throws {
        try withState { state, options, _ in
            let source = try item()
            source.clip = RBDisplayList.ClipNode(clip: .make(.init(transform: .identity,
                contents: .path(Path(ellipseIn: CGRect(x: 4, y: 5, width: 6, height: 7)), .init(), []))), next: nil)
            let layer = RBDisplayList.Layer(taking: [source])
            let task = try XCTUnwrap(layer.makeTask(state, input: input, output: input,
                flags: [], scale: 1, options: options))
            let serial = task.clipInfos[0].serial
            XCTAssertEqual(serial, 1)
            var calls = 0
            XCTAssertTrue(task.prepareClips(frame: state.frame) { _ in
                calls += 1
                return true
            })
            XCTAssertEqual(calls, 0)
            XCTAssertEqual(state.frame.clipSerial, 2)
            XCTAssertEqual(task.clipInfos[0].serial, serial)
            XCTAssertEqual(task.findClipIndex(source), 0)
        }
    }

    func testColorChildrenPublishItemKeysAndPreservePreparationScopes() throws {
        try withState { state, options, commands in
            let first = try item(), second = try item()
            let a = RBDisplayList.LayerItem(layer: .init(taking: [first], identifier: 7, scale: 1), profile: .init(rawValue: 0))
            let b = RBDisplayList.LayerItem(layer: .init(taking: [second], identifier: 7, scale: 1), profile: .init(rawValue: 0))
            let root = RBDisplayList.Layer(taking: [a, b])
            var contexts: [RBDisplayList.LayerTask] = []
            first.onPrepare = { current in
                let child = current.context!.pointee.task
                contexts.append(child)
                XCTAssertTrue(current.context!.pointee.previous!.pointee.task.layer === root)
                XCTAssertTrue(child.layer === a.layer)
                XCTAssertNil(child.texture)
                return true
            }
            second.onPrepare = { current in
                contexts.append(current.context!.pointee.task)
                return true
            }
            defer {
                first.onPrepare = { _ in true }
                second.onPrepare = { _ in true }
            }
            let incoming = state.params
            let task = try XCTUnwrap(root.makeTask(state, input: input, output: input,
                flags: .root, scale: 1, options: options))
            XCTAssertNil(state.context)
            XCTAssertTrue(state.params?.frame === incoming?.frame)
            XCTAssertEqual(contexts.count, 2)
            for (item, child) in zip([a, b], contexts) {
                let key = UInt(bitPattern: Unmanaged.passUnretained(item).toOpaque())
                XCTAssertTrue(task.findTask(key: key, serial: 0) === child)
                XCTAssertNil(task.findTask(key: key, serial: 1))
                XCTAssertNil(task.findTask(key: RBDisplayList.Layer.taskKey(item.layer!), serial: 0))
                XCTAssertTrue(child.parent === task)
                XCTAssertEqual(child.level, 1)
                XCTAssertEqual(child.scale, task.scale)
                XCTAssertTrue(child.heap === task.heap)
            }
            XCTAssertTrue(task.children?.task === contexts[1])
            XCTAssertTrue(task.children?.next?.task === contexts[0])
            XCTAssertEqual(Array(task.items).map { ObjectIdentifier($0.recordedItem!) }, [a, b].map(ObjectIdentifier.init))
            XCTAssertTrue(a.next === b)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testNestedColorChildFailureDrainsDependenciesAndRestoresScope() throws {
        try withState { state, options, commands in
            let first = try item(), rejected = try item()
            let firstLayer = RBDisplayList.Layer(taking: [first], scale: 1)
            let secondLayer = RBDisplayList.Layer(taking: [rejected], scale: 1)
            let root = RBDisplayList.Layer(taking: [
                RBDisplayList.LayerItem(layer: firstLayer, profile: .init(rawValue: 0)),
                RBDisplayList.LayerItem(layer: secondLayer, profile: .init(rawValue: 0))])
            weak var prepared: RBDisplayList.LayerTask?
            first.onPrepare = { current in
                prepared = current.context!.pointee.task
                return true
            }
            rejected.onPrepare = { _ in false }
            defer {
                first.onPrepare = { _ in true }
                rejected.onPrepare = { _ in true }
            }
            XCTAssertNil(root.makeTask(state, input: input, output: input,
                flags: .root, scale: 1, options: options))
            XCTAssertNil(prepared)
            XCTAssertNil(state.context)
            XCTAssertTrue(Array(firstLayer.items).first === first)
            XCTAssertTrue(Array(secondLayer.items).first === rejected)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testZeroScaleChildRejectsBeforePreparationInsteadOfForcingATarget() throws {
        try withState { state, options, commands in
            let source = try item()
            source.coverage.blurDistance = 1
            var visited = false
            source.onPrepare = { _ in
                visited = true
                return true
            }
            defer { source.onPrepare = { _ in true } }
            let child = RBDisplayList.Layer(taking: [source])
            let root = RBDisplayList.Layer(taking: [RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))])
            XCTAssertNil(root.makeTask(state, input: input, output: input,
                flags: .root, scale: 1, options: options))
            XCTAssertFalse(visited)
            XCTAssertNil(state.context)
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testReceivingQueueReentryKeepsLogicalDevicesDistinct() throws {
        // The queue reentry mechanism is a portable adapter. The receiving
        // contract still requires the particular Frame's logical Device.
        try withState { state, _, _ in
            let first = state.frame.device
            let second = RBDevice.Device(device: first.graphicsDevice)
            XCTAssertTrue(first !== second)
            XCTAssertTrue(first.graphicsDevice as AnyObject === second.graphicsDevice as AnyObject)
            let value = first.withQueueContext {
                dispatchPrecondition(condition: .onQueue(first.queue))
                let result = first.withQueueContext { 7 }
                second.withQueueContext {
                    dispatchPrecondition(condition: .onQueue(second.queue))
                }
                dispatchPrecondition(condition: .onQueue(first.queue))
                return result
            }
            XCTAssertEqual(value, 7)
        }
    }

    func testArenaChainKeepsSharedTailsAndReleasesWithoutRecursiveLinks() throws {
        let source = try item()
        var heap: RBHeap.Storage? = .make(inlineCapacity: 512)
        weak let observedHeap = heap
        var head: RBListNode<Unmanaged<Item>>?
        var tail: RBListNode<Unmanaged<Item>>?
        for _ in 0..<32_768 {
            let node = RBListNode(value: Unmanaged.passUnretained(source), next: nil, heap: heap!)
            if let tail { tail.next = node }
            else { head = node }
            tail = node
        }
        var shared = head!.next
        head = nil
        tail = nil
        heap = nil
        XCTAssertNotNil(observedHeap)
        var count = 0
        do {
            var cursor = shared
            while let node = cursor {
                XCTAssertTrue(node.value.takeUnretainedValue() === source)
                count += 1
                cursor = node.next
            }
        }
        XCTAssertEqual(count, 32_767)
        shared = nil
        XCTAssertNil(observedHeap)
        withExtendedLifetime(source) {}
    }
}
