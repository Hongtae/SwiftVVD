import Foundation
import XCTest
import VVD
@testable import VUI

final class RBRenderTaskTests: XCTestCase {
    private final class Task: RBRenderTask {
        let identifier: Int
        var observe: ((Task, RBRenderPass) -> Void)?
        var color = SIMD4<Float>(0, 0, 1, 1)

        init(_ identifier: Int, heap: RBHeap.Storage, size: SIMD2<Int32>, format: PixelFormat = .rgba8Unorm,
             mipLevels: UInt32 = 1, colorSpace: RBColorSpace = .sRGB) {
            self.identifier = identifier
            super.init(heap: heap, size: size, format: format, colorSpace: colorSpace, mipLevels: mipLevels)
        }

        override func makeTexture(size: SIMD2<Int32>, mipLevels: UInt32,
                                  state: RBDisplayList.RenderState) -> RBRenderTaskTexture {
            RBDisplayList.RenderState.PackedTexture(heap: state.heap, format: format, colorSpace: colorSpace,
                                                    size: size, mipLevels: mipLevels)
        }

        override func render(in pass: RBRenderPass, state: RBDisplayList.RenderState) -> Bool {
            observe?(self, pass)
            pass.bounds = RBBounds(origin: origin, size: size)
            return pass.fill(color, bounds: pass.bounds)
        }
    }

    private struct Child: Decodable {
        let task: Int
        let flags: UInt64
    }
    private struct Node: Decodable {
        let task: Int
        let format: Int
        let color: Int
        let size: [Int32]
        let origin: [Int32]
        let texture: Int?
        let mipLevels: UInt32
        let dependencies: UInt32
        let children: [Child]
        let continuation: Int?
    }
    private struct Rendered: Decodable {
        let task: Int
        let level: UInt32
        let origin: [Int32]
        let texture: Int
        let textureSize: [Int32]
    }
    private struct Reference: Decodable {
        let scene: Int
        let roots: [Int]
        let nodes: [Node]
        let maximum: [Int32]
        let rendered: [Rendered]
    }
    private func references() throws -> [Reference] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records, options: .ignoreUnknownCharacters)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    func testInitializedGraphsKeepLevelsPackingAndTextureListOrder() throws {
        let references = try references()
        XCTAssertEqual(references.count, 128)
        XCTAssertEqual(references.reduce(0) { $0 + $1.nodes.count }, 288)
        for reference in references {
            let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice))
            defer { XCTAssertTrue(state.finish()) }
            var tasks: [Int: Task] = [:]
            var textures: [Int: RBRenderTaskTexture] = [:]
            for node in reference.nodes {
                let format: PixelFormat
                switch node.format {
                case 25: format = .r16Float
                case 70: format = .rgba8Unorm
                case 80: format = .bgra8Unorm
                case 81: format = .bgra8Unorm_srgb
                case 115: format = .rgba16Float
                default: return XCTFail("Unexpected native format \(node.format)")
                }
                XCTAssertTrue([1, 17].contains(node.color))
                tasks[node.task] = Task(node.task, heap: state.heap, size: SIMD2(node.size[0], node.size[1]),
                                        format: format, mipLevels: node.mipLevels,
                                        colorSpace: node.color == 17 ? .sRGB : .linearSRGB)
            }
            for node in reference.nodes {
                let task = try XCTUnwrap(tasks[node.task])
                for child in node.children.reversed() {
                    task.addChild(.init(task: try XCTUnwrap(tasks[child.task])),
                                  flags: .init(rawValue: child.flags))
                }
                if let continuation = node.continuation {
                    try XCTUnwrap(tasks[continuation]).setContinuation(task)
                }
                if let identifier = node.texture {
                    let texture = textures[identifier] ?? RBRenderTaskTexture(heap: state.heap)
                    textures[identifier] = texture
                    task.assign(to: texture, origin: SIMD2(node.origin[0], node.origin[1]))
                }
            }
            for node in reference.nodes {
                XCTAssertEqual(tasks[node.task]?.level, node.dependencies)
            }
            RBRenderTask.schedule(try reference.roots.map { try XCTUnwrap(tasks[$0]) },
                maximum: SIMD2(reference.maximum[0], reference.maximum[1]), state: state)
            for expected in reference.rendered {
                let task = try XCTUnwrap(tasks[expected.task])
                XCTAssertEqual(task.level, expected.level, "scene \(reference.scene)")
                XCTAssertEqual([task.origin.x, task.origin.y], expected.origin)
                let texture = try XCTUnwrap(task.texture)
                if let previous = textures[expected.texture] {
                    XCTAssertTrue(previous === texture)
                } else {
                    textures[expected.texture] = texture
                }
                if let packed = texture as? RBDisplayList.RenderState.PackedTexture {
                    XCTAssertEqual([packed.size.x, packed.size.y], expected.textureSize)
                    XCTAssertEqual(packed.format, task.format)
                    XCTAssertEqual(packed.mipLevels, task.mipLevels)
                    XCTAssertNil(packed.texture, "Scheduling does not allocate GPU storage")
                }
            }
            XCTAssertEqual(Set(textures.values.map(ObjectIdentifier.init)).count, textures.count)
            for (identifier, texture) in textures {
                var task = texture.tasks
                var identifiers: [Int] = []
                while let current = task {
                    identifiers.append(try XCTUnwrap(current as? Task).identifier)
                    task = current.nextTextureTask
                }
                XCTAssertEqual(identifiers, reference.rendered.filter { $0.texture == identifier }.map(\.task))
            }
            withExtendedLifetime(tasks) {}
        }
    }

    func testChildFlagsContinuationAssignmentAndMipPartitions() throws {
        let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice))
        defer { XCTAssertTrue(state.finish()) }
        let root = Task(0, heap: state.heap, size: SIMD2(32, 32))
        let originalParent = Task(1, heap: state.heap, size: SIMD2(32, 32))
        let shared = Task(2, heap: state.heap, size: SIMD2(9, 11))
        originalParent.addChild(.init(task: shared))
        root.addChild(.init(task: shared), flags: [.tagged, .preserveParent])
        XCTAssertTrue(shared.parent === originalParent)
        XCTAssertEqual(shared.level, 2)
        XCTAssertEqual(root.children?.flags, .tagged)
        let preceding = Task(3, heap: state.heap, size: SIMD2(32, 32))
        let next = Task(4, heap: state.heap, size: SIMD2(32, 32))
        let texture = RBRenderTaskTexture(heap: state.heap)
        next.assign(to: texture, origin: SIMD2(7, 9))
        next.setContinuation(preceding)
        XCTAssertTrue(preceding.continuation === next)
        XCTAssertEqual(next.baseFlags, 1)
        XCTAssertEqual(next.level, 1)
        XCTAssertTrue(preceding.texture === texture)
        XCTAssertEqual(preceding.origin, SIMD2(7, 9))
        let replacement = RBRenderTaskTexture(heap: state.heap)
        preceding.assign(to: replacement, origin: SIMD2(11, 13))
        for task in [preceding, next] {
            XCTAssertTrue(task.texture === replacement)
            XCTAssertEqual(task.origin, SIMD2(11, 13))
        }
        let a = Task(5, heap: state.heap, size: SIMD2(9, 11), mipLevels: 2)
        let b = Task(6, heap: state.heap, size: SIMD2(9, 11), mipLevels: 3)
        let c = Task(7, heap: state.heap, size: SIMD2(9, 11))
        let d = Task(8, heap: state.heap, size: SIMD2(9, 11), format: .r16Float)
        RBRenderTask.schedule([a, b, c, d], maximum: SIMD2(1024, 1024), state: state)
        XCTAssertTrue(a.texture === b.texture)
        XCTAssertFalse(a.texture === c.texture)
        XCTAssertFalse(c.texture === d.texture)
        XCTAssertEqual((a.texture as? RBDisplayList.RenderState.PackedTexture)?.mipLevels, 3)
        XCTAssertEqual(a.origin.x & 1, 0)
        XCTAssertEqual(b.origin.x & 3, 0)
    }

    func testMovingChildrenPreservesSharedParentsTagsAndIncomingEdges() throws {
        let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice))
        defer { XCTAssertTrue(state.finish()) }
        let source = Task(0, heap: state.heap, size: SIMD2(32, 32))
        let destination = Task(1, heap: state.heap, size: SIMD2(32, 32))
        let other = Task(2, heap: state.heap, size: SIMD2(32, 32))
        let existing = Task(3, heap: state.heap, size: SIMD2(7, 5))
        let owned = Task(4, heap: state.heap, size: SIMD2(7, 5))
        let shared = Task(5, heap: state.heap, size: SIMD2(7, 5))
        destination.addChild(.init(task: existing))
        source.addChild(.init(task: owned))
        other.addChild(.init(task: shared))
        source.addChild(.init(task: shared), flags: [.tagged, .preserveParent])
        destination.moveChildren(from: source)
        XCTAssertNil(source.children)
        XCTAssertTrue(destination.children?.task === owned)
        XCTAssertTrue(destination.children?.next?.task === shared)
        XCTAssertTrue(destination.children?.next?.next?.task === existing)
        XCTAssertNil(destination.children?.next?.next?.next)
        XCTAssertEqual(destination.children?.flags, [])
        XCTAssertEqual(destination.children?.next?.flags, .tagged)
        XCTAssertTrue(owned.parent === destination)
        XCTAssertTrue(shared.parent === other)
        XCTAssertEqual(owned.level, 1)
        XCTAssertEqual(shared.level, 2)
        XCTAssertEqual(existing.level, 1)
        RBRenderTask.schedule([destination, other], maximum: SIMD2(1024, 1024), state: state)
        for child in [owned, shared, existing] {
            XCTAssertEqual(child.level, 1)
            XCTAssertNotNil(child.texture)
        }
    }

    func testMovedDependencyOutlivesTheSourceTask() throws {
        let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice))
        defer { XCTAssertTrue(state.finish()) }
        var source: Task? = Task(0, heap: state.heap, size: SIMD2(32, 32))
        let destination = Task(1, heap: state.heap, size: SIMD2(32, 32))
        weak var observedSource = source
        weak var observedChild: Task?
        do {
            let child = Task(2, heap: state.heap, size: SIMD2(7, 5))
            observedChild = child
            source!.addChild(.init(task: child), flags: .tagged)
        }
        destination.moveChildren(from: source!)
        source = nil
        XCTAssertNil(observedSource)
        XCTAssertNotNil(observedChild)
        XCTAssertTrue(observedChild?.parent === destination)
        XCTAssertEqual(observedChild?.level, 1)
        destination.removeAllChildren()
        XCTAssertNil(observedChild)
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "task texture execution after scoped ownership")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    @MainActor
    func testSharedDependencyRendersOnceBeforeSiblingBatchAndReleasesOwners() async throws {
        try await withGraphicsTestDeviceContext { device in
            let commands = RenderPassCountingCommandBuffer(
                try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
            let size = CGSize(width: 32, height: 32)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            context.finish()
            let passCount = commands.descriptors.count
            let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
            let params = RBRenderParams(frame: state.frame, commandBuffer: commands,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                format: context.backdrop.pixelFormat, size: SIMD2(32, 32))
            var calls: [Int] = [], acquisitions = 0
            var retained: [(Texture, SIMD2<Int32>, SIMD4<Float>)] = []
            weak var rootOwner: RBRenderTaskTexture?
            weak var childOwner: RBRenderTaskTexture?
            weak var sharedOwner: RBRenderTaskTexture?
            do {
                let root = Task(0, heap: state.heap, size: SIMD2(32, 32), format: params.format)
                let a = Task(1, heap: state.heap, size: SIMD2(9, 11)), b = Task(2, heap: state.heap, size: SIMD2(9, 11))
                let shared = Task(3, heap: state.heap, size: SIMD2(7, 5))
                a.color = SIMD4(1, 0, 0, 1)
                b.color = SIMD4(0, 1, 0, 1)
                root.addChild(.init(task: a))
                root.addChild(.init(task: b))
                weak var preparingTask: Task?
                do {
                    let preparing = Task(4, heap: state.heap, size: SIMD2(9, 11))
                    preparingTask = preparing
                    preparing.addChild(.init(task: shared))
                    a.moveChildren(from: preparing)
                    XCTAssertNil(preparing.children)
                }
                XCTAssertNil(preparingTask)
                XCTAssertTrue(shared.parent === a)
                XCTAssertEqual(shared.level, 1)
                b.addChild(.init(task: shared), flags: .preserveParent)
                let texture = RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params, factory: {
                    acquisitions += 1
                    return context.backdrop
                }, initialState: .clear)
                root.assign(to: texture, origin: .zero)
                for task in [root, a, b, shared] {
                    task.observe = { task, _ in
                        calls.append(task.identifier)
                        XCTAssertNotNil(state.params)
                        XCTAssertNotNil(task.texture?.texture)
                        XCTAssertTrue(task.texture?.tasks === task || task.identifier == 1)
                        if task.identifier != 0, let target = task.texture?.texture {
                            retained.append((target, task.origin, task.color))
                        }
                    }
                }
                RBRenderTask.schedule([root], maximum: SIMD2(1024, 1024), state: state)
                XCTAssertTrue(a.texture === b.texture)
                XCTAssertFalse(a.texture === shared.texture)
                rootOwner = texture
                childOwner = a.texture
                sharedOwner = shared.texture
                XCTAssertNil(a.texture?.texture)
                XCTAssertTrue(texture.render(in: state))
                XCTAssertEqual(calls, [3, 2, 1, 0])
                XCTAssertEqual(acquisitions, 1)
                XCTAssertEqual(commands.descriptors.count - passCount, 3)
                XCTAssertNil(state.params)
                XCTAssertNil(texture.tasks)
                XCTAssertNil(a.texture?.tasks)
                XCTAssertNil(shared.texture?.tasks)
                XCTAssertNil(root.children?.task)
                XCTAssertNil(a.children?.task)
                XCTAssertNil(b.children?.task)
                XCTAssertTrue(texture.render(in: state))
                XCTAssertEqual(commands.descriptors.count - passCount, 3, "Consumed lists do not open another pass")
                XCTAssertEqual(acquisitions, 1)
            }
            XCTAssertNil(rootOwner)
            XCTAssertNil(childOwner)
            XCTAssertNil(sharedOwner)
            XCTAssertTrue(state.finish())
            complete(commands)
            XCTAssertEqual(retained.count, 3)
            for (texture, origin, color) in retained {
                let bytes = try readGraphicsRGBA8(texture, device: device)
                let index = (Int(origin.y) * texture.width + Int(origin.x)) * 4
                XCTAssertEqual(Array(bytes[index..<index + 4]),
                    [UInt8(color.x * 255), UInt8(color.y * 255), UInt8(color.z * 255), 255])
            }
        }
    }

    @MainActor
    func testContinuationMinimumLevelLeavesPrecedingTaskForLaterPass() async throws {
        try await withGraphicsTestDeviceContext { device in
            let commands = RenderPassCountingCommandBuffer(
                try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
            let size = CGSize(width: 32, height: 32)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            context.finish()
            let count = commands.descriptors.count
            let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
            let params = RBRenderParams(frame: state.frame, commandBuffer: commands,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                format: context.backdrop.pixelFormat, size: SIMD2(32, 32))
            let preceding = Task(0, heap: state.heap, size: SIMD2(32, 32), format: params.format)
            let next = Task(1, heap: state.heap, size: SIMD2(32, 32), format: params.format)
            let child = Task(2, heap: state.heap, size: SIMD2(7, 5))
            next.setContinuation(preceding)
            next.addChild(.init(task: child))
            var acquisitions = 0, calls: [Int] = []
            let texture = RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params, factory: {
                acquisitions += 1
                return context.backdrop
            }, initialState: .preserve)
            preceding.assign(to: texture, origin: .zero)
            for task in [preceding, next, child] { task.observe = { task, _ in calls.append(task.identifier) } }
            RBRenderTask.schedule([preceding], maximum: SIMD2(1024, 1024), state: state)
            XCTAssertEqual([preceding.level, next.level, child.level], [0, 1, 2])
            XCTAssertTrue(texture.render(in: state, minimumLevel: 1))
            XCTAssertEqual(calls, [2, 1])
            XCTAssertTrue(texture.tasks === preceding)
            XCTAssertEqual(commands.descriptors.count - count, 2)
            XCTAssertTrue(texture.render(in: state, minimumLevel: 0))
            XCTAssertEqual(calls, [2, 1, 0])
            XCTAssertEqual(commands.descriptors.count - count, 3)
            XCTAssertEqual(acquisitions, 1)
            XCTAssertNil(texture.tasks)
            XCTAssertTrue(state.finish())
            complete(commands)
        }
    }

    @MainActor
    func testPackedTextureInitializesOnceAndPreservesOtherTaskRegions() async throws {
        try await withGraphicsTestDeviceContext { device in
            let commands = RenderPassCountingCommandBuffer(
                try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
            let size = CGSize(width: 4, height: 4)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            context.finish()
            let count = commands.descriptors.count
            let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
            state.params = RBRenderParams(frame: state.frame, commandBuffer: commands,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                format: .rgba8Unorm, size: SIMD2(4, 4))
            let packed = RBDisplayList.RenderState.PackedTexture(heap: state.heap, format: .rgba8Unorm,
                colorSpace: .sRGB, size: SIMD2(4, 4), mipLevels: 1)
            let first = Task(0, heap: state.heap, size: SIMD2(1, 1))
            first.color = SIMD4(1, 0, 0, 1)
            first.assign(to: packed, origin: .zero)
            RBRenderTask.schedule([first], maximum: SIMD2(4, 4), state: state)
            XCTAssertTrue(packed.render(in: state))
            let target = try XCTUnwrap(packed.texture)
            let resource = try XCTUnwrap(packed.resource)
            XCTAssertEqual(resource.colorSpace, .sRGB)
            XCTAssertTrue(resource.texture === target)
            let second = Task(1, heap: state.heap, size: SIMD2(1, 1))
            second.color = SIMD4(0, 1, 0, 1)
            second.assign(to: packed, origin: SIMD2(2, 2))
            RBRenderTask.schedule([second], maximum: SIMD2(4, 4), state: state)
            XCTAssertTrue(packed.render(in: state))
            XCTAssertTrue(packed.texture === target)
            XCTAssertTrue(packed.resource === resource)
            XCTAssertTrue(packed.render(in: state))
            XCTAssertEqual(commands.descriptors.count - count, 2)
            XCTAssertEqual(commands.descriptors[count].colorAttachments[0].loadAction, .clear)
            XCTAssertEqual(commands.descriptors[count].colorAttachments[0].clearColor, .clear)
            XCTAssertEqual(commands.descriptors[count + 1].colorAttachments[0].loadAction, .load)
            state.params = nil
            XCTAssertTrue(state.finish())
            complete(commands)
            let pixels = try readGraphicsRGBA8(target, device: device)
            var expected = [UInt8](repeating: 0, count: 4 * 4 * 4)
            expected.replaceSubrange(0..<4, with: [255, 0, 0, 255])
            expected.replaceSubrange(40..<44, with: [0, 255, 0, 255])
            XCTAssertEqual(pixels, expected)
        }
    }

    private let records = """
    KLUv/aDTIwEAzSUA5iJZH2Bp0wCIu0Brazf0Oh3LUGSSRQe4N2XaLb8mMgIAOC5jAFIARQAJJSFArASxrMSyDFbCjg9bKOtgARgkCjuK0lgOW02D
    gbAYdpA7ZzhsSQaShrGD4M9vOGwlJAs76sMaRmEQdtIPYxwUDSNg535YweLAMIWVYBY7yNpw2ILBMI2dO2wtC7EwBUM/OutRfNr/x5quuXf07/0S
    et64P14teu5VHqlCW5UV3gsX8PswJbGaxg5y0M+GwxQNRYJwUNhBFu6wxcBBufTxHG/XZ2FhEsahsSSMBTEctqwmXqf30mrVmymhhOnJl9SqJtKE
    FCHFG+mhH9+d2lO0nahUQog/vh//GP1+fLTx0Ku8a83kRcf//l2t2rYmZEXrrT4rXUwOiOad6UZ34n3nXa06nRD6ts9KVzOdM8+ZKfH8c+Y5M8+5
    qjJTJaVQKSuldnU37eKu91apqqYmRb3+iD+3qsrUTInSmM+BUqgRWXVAQiBoSBLhlQAAgTHgyNh2AiAECAIGwjAARwAgBA4AEAgAQUKAAAjFEQAE
    DANhKMOzfZMggYHwkEgsOdu4jyAk35g2tWvj/4okkvICi7Zco2xa1xZ9I9EIDoTgwWxAm9C18U+enQoHiaCSPwlK8piJU7k2/vtQHlvwC1USp3Gt
    7scTrEkAoVppJ3At8pNHqsI/cqgENAQlwVSLU7d2f045Xz4rOG1rVf8k+QQNmQDCcVK1ay0Sh+lCU1REwHsk3/A6QiSF9QBJvGlSi9YOmSxbaj4k
    +PespQ6KrUjmcdm0AZQ1a6lCO8t2EfhH8OCctJqyFlkegnKkpgDwkq1ldGDiww2MkjvYlk3HADAHkhHTAKYBd8jlwLNSkKAjyPikA++kFEzLRnHA
    D4JiBD0A64A4CP6ApBQk2xBgfPyBsN74wHhEGUExYo7gwfmBVgKF4rsyi2Fx7kF4BFuCDP8HAoiP/oHvyETJ0l9qWMumOdAdyYFAGDFC8ODogCqB
    /DRHoCzZ2pgGOnKLtCObXA6SR5SvAFKPaKfTtcwBxQEHIiUp1MuNnQtACSoBFEFImE/fV1ZuM7xYy35ZPpHBnD4C/MAD+MN2IJmdc1VSJaojCMkp
    oTkpSX6dUp+cAYEBwQOgdOS2Rlmj1XsNEl0ZFHYqH6T5CCSwEYTk0lFuHqAx/oiZfeWdCy2brcnjbonVz3jbSR/B97W+EMDiFTISRG+Dja5HNHWr
    mJxHfAQBCB5wnFhV4B/Vr5T98xhF/5HTHDG/RGt5NdARYqQd+bkOkTwyvzpJPVKujtaSD8gHHIiTpFBSbnYOACVVCaADIQE+LbhSc83wbC30y/k8
    pnNBoiPwQfCg9EnICrPO6J7USOlHNEIQEqbUMtcjT7Lhi0eiUltuRwoieNA64GCUWDCXUGwBRXHWkZEVpH9Zn18UNXHvo7Wyn0TcoGTKMzTcTzoP
    dMTARZ0VNIugQcoH5RvlU8SlTqGV/LhRV9/CciEUpSXipEKC0HQ79NVGSRgZpcZAojtOs4lV6qZRfnocqA/02IH4G9s0Sv5C3s7EluWR6G/G9X7B
    F5sr6BUCwEi2r0Ib/PBN+incMaQLGBKiZ+4Hs05hcopYDI8ugD0ln8EFgJ8H
    """
}
