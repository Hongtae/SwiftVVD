import Foundation
import VVD
import XCTest
@testable import VUI

final class RBTextureTests: XCTestCase {
    private var device: GraphicsDeviceContext!

    override func setUpWithError() throws {
        device = try makeGraphicsTestDeviceContext()
    }

    override func tearDownWithError() throws { device = nil }

    private func texture() throws -> Texture {
        try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm,
            width: 1, height: 1, usage: [.sampled, .copyDestination])))
    }

    func testSameGPUHasIndependentLogicalTextureCachesAndFrameStamps() throws {
        let source = try texture()
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        let frames = owners.map { RBRenderFrame(device: $0.rbDevice) }
        let resources = try owners.enumerated().map { index, owner in
            try owner.rbDevice.queue.sync {
                XCTAssertNil(owner.rbDevice.textureCache(source, create: false))
                let cache = try XCTUnwrap(owner.rbDevice.textureCache(source, create: true))
                XCTAssertTrue(cache === owner.rbDevice.textureCache(source, create: true))
                let resource = try XCTUnwrap(cache.resource)
                XCTAssertTrue(resource.texture === source)
                XCTAssertEqual(frames[index].textureID(nil), 0)
                XCTAssertEqual(frames[index].textureID(resource), 1)
                XCTAssertEqual(frames[index].textureID(resource), 1)
                XCTAssertEqual(frames[index].textureSnapshot.count, 2)
                XCTAssertEqual(frames[index].textureSnapshot[1] & 1, 1)
                return resource
            }
        }
        XCTAssertFalse(resources[0] === resources[1])
        XCTAssertEqual(resources.map(\.frameID), [1, 1])
        let next = RBRenderFrame(device: owners[0].rbDevice)
        owners[0].rbDevice.queue.sync {
            XCTAssertEqual(next.textureID(resources[0]), 1)
        }
        XCTAssertEqual(resources.map(\.frameID), [2, 1])
        withExtendedLifetime((owners, frames, next)) {}
    }

    func testTextureSnapshotKeepsItsPrefixAndFrameOwnsEntriesAfterCacheRemoval() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        let cache = RBTextureCache(source: source)
        weak var resource = cache.resource
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
        owner.rbDevice.queue.sync { XCTAssertEqual(frame!.textureID(cache.resource), 1) }
        let snapshot = frame!.textureSnapshot
        for _ in 0..<32 {
            let added = RBTexture(texture: try texture())
            owner.rbDevice.queue.sync { _ = frame!.textureID(added) }
        }
        XCTAssertEqual(snapshot.count, 2)
        XCTAssertEqual(frame!.textureSnapshot.count, 34)
        let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: snapshot)
        XCTAssertNil(state.texture(at: 0))
        XCTAssertTrue(state.texture(at: 1) === resource)
        var next = UInt32.max
        XCTAssertTrue(cache.prune(completed: frame!.frameID, recent: frame!.age,
                                 expired: 0, nextCollection: &next))
        XCTAssertNil(cache.resource)
        XCTAssertNotNil(resource)
        XCTAssertTrue(state.texture(at: 1)?.texture === source)
        frame = nil
        XCTAssertNil(resource, "An unowned snapshot must not extend the Frame's resource ownership")
        withExtendedLifetime(owner) {}
    }

    func testPruningSeparatesCompletionFromRecentUseAndAllowsRepreparation() throws {
        let source = try texture()
        let cache = RBTextureCache(source: source)
        weak var resource = cache.resource
        cache.resource!.setFrameID(7, age: 1000)
        var next = UInt32.max
        XCTAssertFalse(cache.prune(completed: 6, recent: 2000, expired: 1500, nextCollection: &next))
        XCTAssertEqual(next, .max, "A still-busy entry does not schedule age-based retirement")
        XCTAssertFalse(cache.prune(completed: 7, recent: 990, expired: 420, nextCollection: &next))
        XCTAssertEqual(next, 10)
        XCTAssertNotNil(resource)
        XCTAssertTrue(cache.prune(completed: 7, recent: 1000, expired: 430, nextCollection: &next))
        XCTAssertNil(resource)
        XCTAssertTrue(cache.source === source)
        XCTAssertTrue(RBTextureCache(source: source).resource!.texture === source)
        let wrapped = RBTextureCache(source: source)
        wrapped.resource!.setFrameID(1, age: 1)
        next = .max
        XCTAssertFalse(wrapped.prune(completed: .max, recent: 200, expired: 100, nextCollection: &next))
        XCTAssertTrue(wrapped.prune(completed: 1, recent: 200, expired: 100, nextCollection: &next))
    }

    func testActualCompletionCollectsOnlyItsLogicalDevicePreparedEntries() throws {
        let source = try texture()
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        for owner in owners {
            owner.rbDevice.queue.sync { _ = owner.rbDevice.textureCache(source, create: true) }
        }
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owners[0].rbDevice, commandBuffer: commands)
        try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
        let done = expectation(description: "actual command buffer completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 10)
        owners[0].rbDevice.queue.sync {
            XCTAssertNil(owners[0].rbDevice.textureCache(source, create: false))
        }
        owners[1].rbDevice.queue.sync {
            XCTAssertNotNil(owners[1].rbDevice.textureCache(source, create: false))
        }
        withExtendedLifetime((owners, frame)) {}
    }

    func testAbandonedCommandBufferOwnsDeviceButNotWrapperOrFrame() throws {
        // Portable command buffers keep their handlers until disposal, also
        // when never submitted. A collection timer must not add another owner.
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let logical = owner!.rbDevice
        weak let wrapper = owner
        var commands = device.renderQueue()?.makeCommandBuffer()
        XCTAssertNotNil(commands)
        var frame: RBRenderFrame? = RBRenderFrame(device: owner!.rbDevice, commandBuffer: commands)
        weak let observedFrame = frame
        frame = nil
        owner = nil
        XCTAssertNil(wrapper)
        XCTAssertNil(observedFrame)
        XCTAssertNotNil(logical)
        commands = nil
        XCTAssertNil(logical)
    }

    func testTimedCollectionRemovesCacheBeforeFrameReleasesItsTexture() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
        weak var resource: RBTexture?
        owner.rbDevice.queue.sync {
            let cache = owner.rbDevice.textureCache(source, create: true)!
            resource = cache.resource
            XCTAssertEqual(frame!.textureID(resource), 1)
        }
        let done = expectation(description: "GPU completion schedules collection")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 10)
        let retired = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            owner.rbDevice.queue.sync { owner.rbDevice.textureCaches.isEmpty }
        }, object: nil)
        // This is a test timeout, not a latency guarantee of the collection API.
        wait(for: [retired], timeout: 5)
        XCTAssertNotNil(resource, "The owning Frame entry survives cache retirement")
        let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: frame!.textureSnapshot)
        XCTAssertTrue(state.texture(at: 1)?.texture === source)
        frame = nil
        XCTAssertNil(resource)
        withExtendedLifetime(owner) {}
    }

    func testOlderCompletionDoesNotMoveLogicalDeviceBackwards() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        for completion: UInt32 in [2, 1, 2] {
            owner.rbDevice.queue.sync {
                let cache = owner.rbDevice.textureCache(source, create: true)!
                cache.resource!.setFrameID(2, age: 0)
            }
            owner.rbDevice.completeFrame(completion)
            owner.rbDevice.queue.sync { XCTAssertTrue(owner.rbDevice.textureCaches.isEmpty) }
        }
    }
}
