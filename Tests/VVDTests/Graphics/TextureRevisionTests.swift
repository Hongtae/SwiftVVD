import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import VVD

final class TextureRevisionTests: XCTestCase {
    // Wait for the device service to stop before XCTest unloads the Vulkan
    // validation layer, even if a fixture failed to initialize.
    @MainActor
    private func withDevice(_ body: (GraphicsDevice) throws -> Void) async throws {
        let existing = Set(detachedServiceTasks.keys)
        var taskIDs: Set<Foundation.UUID> = []
        weak var device: AnyObject?
        let result: Result<Void, Error>
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            device = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).isSubset(of: existing) &&
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            taskIDs = Set(detachedServiceTasks.keys).subtracting(existing)
            XCTAssertFalse(taskIDs.isEmpty)
#endif
            result = Result { try body(context.device) }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (device != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs)) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(device)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
        try result.get()
    }

    private func makeTexture(_ device: GraphicsDevice, format: PixelFormat = .rgba8Unorm) throws -> Texture {
        try XCTUnwrap(device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: format, width: 64, height: 8,
            usage: [.sampled, .pixelFormatView, .copyDestination])))
    }

    func testRevisionEqualityIncludesTextureIdentityAndGeneration() {
        let id = TextureID()
        let copy = id
        let other = TextureID()
        XCTAssertEqual(id, copy)
        XCTAssertNotEqual(id, other)

        let first = Texture.Revision(textureID: id)
        let next = first.nextRevision()
        XCTAssertEqual(first.textureID, id)
        XCTAssertEqual(next.textureID, first.textureID)
        XCTAssertEqual(first, TextureRevision(textureID: copy))
        XCTAssertNotEqual(first, next)
        XCTAssertEqual(next, first.nextRevision())
        XCTAssertNotEqual(next, next.nextRevision())
        XCTAssertNotEqual(first, TextureRevision(textureID: other))
        XCTAssertNotEqual(next, TextureRevision(textureID: other).nextRevision())
    }

    func testSharingGenerationCopiesASnapshotUnderTheViewIdentity() {
        let id = TextureID()
        let viewID = TextureID()
        var source = TextureRevision(textureID: id).nextRevision()
        let view = TextureRevision(textureID: viewID, sharingGenerationOf: source)
        XCTAssertEqual(view.textureID, viewID)
        XCTAssertNotEqual(view.textureID, source.textureID)
        XCTAssertNotEqual(view, source)
        XCTAssertEqual(view, TextureRevision(textureID: viewID).nextRevision())
        XCTAssertEqual(TextureRevision(textureID: id, sharingGenerationOf: view), source)

        source = source.nextRevision()
        let updated = TextureRevision(textureID: viewID, sharingGenerationOf: source)
        XCTAssertNotEqual(updated, view)
        XCTAssertEqual(updated, view.nextRevision())
    }

    func testConcurrentIdentityAllocationProducesDistinctSnapshots() {
        let count = 1024
        let collected = Mutex<[TextureID]>([])
        DispatchQueue.concurrentPerform(iterations: count) { _ in
            let revision = TextureRevision(textureID: TextureID())
            collected.withLock { $0.append(revision.textureID) }
        }
        let ids = collected.withLock { $0 }
        XCTAssertEqual(ids.count, count)
        for index in ids.indices {
            XCTAssertFalse(ids[..<index].contains(ids[index]))
        }
    }

    @MainActor
    func testSnapshotsSurviveTextureReplacementWithoutRetainingTheOwner() async throws {
        try await withDevice { device in
            var texture: Texture? = try makeTexture(device)
            weak let original = texture
            let first = try XCTUnwrap(texture?.revision)
            XCTAssertEqual(texture?.revision, first)
            texture = nil
            XCTAssertNil(original)

            texture = try makeTexture(device)
            let second = try XCTUnwrap(texture?.revision)
            XCTAssertNotEqual(first.textureID, second.textureID)
            XCTAssertNotEqual(first, second)
            texture = nil
            XCTAssertNotEqual(first, second)
        }
    }

    @MainActor
    func testViewsShareChangesButHaveDistinctRevisions() async throws {
        try await withDevice { device in
            let root = try makeTexture(device)
            let other = try makeTexture(device)
            let unchanged = other.revision
            let format = try XCTUnwrap(root.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
            let sampled = try XCTUnwrap(format.makeSampledTextureView(pixelFormat: .rgba8Unorm,
                swizzle: .init(red: .blue, green: .green, blue: .red, alpha: .one)))
            let views = [root, format, sampled]

            for publisher in views {
                let before = views.map(\.revision)
                XCTAssertEqual(before, views.map(\.revision))
                XCTAssertNotEqual(before[0].textureID, before[1].textureID)
                XCTAssertNotEqual(before[0].textureID, before[2].textureID)
                XCTAssertNotEqual(before[1].textureID, before[2].textureID)
                publisher.markContentChanged()
                for (index, view) in views.enumerated() {
                    XCTAssertEqual(view.revision, before[index].nextRevision())
                }
                XCTAssertEqual(other.revision, unchanged)
            }

            let lateView = try XCTUnwrap(root.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
            let lateID = lateView.revision.textureID
            XCTAssertFalse(views.contains { $0.revision.textureID == lateID })
            XCTAssertEqual(lateView.revision, TextureRevision(textureID: lateID,
                                                            sharingGenerationOf: root.revision))
        }
    }

    private func checkConcurrentChanges(_ textures: [Texture]) {
        let initial = textures.map(\.revision)
        let iterations = 1024
        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            textures[index % textures.count].markContentChanged()
        }
        for (texture, first) in zip(textures, initial) {
            let expected = (0..<iterations).reduce(first) { previous, _ in previous.nextRevision() }
            XCTAssertEqual(texture.revision, expected)
            XCTAssertEqual(texture.revision.textureID, first.textureID)
        }
    }

    @MainActor
    func testConcurrentPublicationThroughScalarSampledViews() async throws {
        try await withDevice { device in
            let root = try makeTexture(device, format: .r8Unorm)
            let sampled = try XCTUnwrap(root.makeSampledTextureView(pixelFormat: .r8Unorm_srgb))
            XCTAssertNotEqual(root.revision.textureID, sampled.revision.textureID)
            checkConcurrentChanges([root, sampled])
            XCTAssertNotEqual(sampled.revision, root.revision)
        }
    }

    @MainActor
    func testBufferTexturesShareChangesAcrossSeparateMakeTextureCalls() async throws {
        try await withDevice { device in
            let buffer = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .rgba8Unorm, width: 64, height: 8))
            let texture = try XCTUnwrap(buffer.makeTexture())
            let sibling = try XCTUnwrap(buffer.makeTexture())
            let view = try XCTUnwrap(sibling.makeSampledTextureView(pixelFormat: .rgba8Unorm_srgb))
            let textures = [texture, sibling, view]
            let initial = textures.map(\.revision)
            XCTAssertNotEqual(initial[0].textureID, initial[1].textureID)
            XCTAssertNotEqual(initial[1].textureID, initial[2].textureID)
            XCTAssertNotEqual(initial[0].textureID, initial[2].textureID)
            try XCTUnwrap(buffer.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
            buffer.flush()
            XCTAssertEqual(textures.map(\.revision), initial)
            texture.markContentChanged()
            let published = initial.map { $0.nextRevision() }
            XCTAssertEqual(textures.map(\.revision), published)
            view.markContentChanged()
            XCTAssertEqual(textures.map(\.revision), published.map { $0.nextRevision() })
            let late = try XCTUnwrap(buffer.makeTexture())
            let id = late.revision.textureID
            XCTAssertFalse(initial.contains { $0.textureID == id })
            XCTAssertEqual(late.revision, TextureRevision(textureID: id,
                                                        sharingGenerationOf: texture.revision))
            checkConcurrentChanges(textures + [late])
        }
    }
}
