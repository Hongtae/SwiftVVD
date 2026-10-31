import Foundation
import XCTest
@testable import VVD

#if ENABLE_METAL
import Metal
#endif
#if ENABLE_VULKAN
import Vulkan
#endif

final class TextureHeapRequirementsTests: XCTestCase {
    @MainActor
    private func withDevice(_ body: (GraphicsDevice) throws -> Void) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var taskIDs: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        var failure: Error?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            XCTAssertFalse(taskIDs.isEmpty)
#endif
            do { try body(context.device) } catch { failure = error }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (releasedDevice != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs)) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedDevice)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
        if let failure { throw failure }
    }

    private var shapes: [TextureDescriptor] {
        [
            .init(textureType: .type1D, pixelFormat: .rgba8Unorm, width: 16, height: 1,
                  arrayLength: 3, usage: [.sampled, .copySource, .copyDestination]),
            .init(textureType: .type2D, pixelFormat: .rgba8Unorm, width: 16, height: 8,
                  arrayLength: 3, usage: [.sampled, .copySource, .copyDestination]),
            .init(textureType: .type3D, pixelFormat: .rgba8Unorm, width: 16, height: 8,
                  depth: 4, usage: [.sampled, .copySource, .copyDestination]),
            .init(textureType: .typeCube, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                  usage: [.sampled, .copySource, .copyDestination]),
            .init(textureType: .typeCube, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                  arrayLength: 2, usage: [.sampled, .copySource, .copyDestination]),
        ]
    }

    @MainActor
    func testTransientAttachmentMemoryIsSeparateFromHeapAllocation() async throws {
        try await withDevice { device in
            let transientMemory = GraphicsDeviceFeatures(rawValue: 0x4)
            let advertised = device.features.contains(transientMemory)
            var observation: [String: Any] = ["device": device.name,
                "transientAttachmentMemory": advertised]
#if ENABLE_METAL
            if let metal = device as? MetalGraphicsDevice {
                XCTAssertEqual(advertised, metal.device.supportsFamily(.apple1))
                observation["nativeAppleFamily"] = metal.device.supportsFamily(.apple1)
            }
#endif
#if ENABLE_VULKAN
            if let vulkan = device as? VulkanGraphicsDevice {
                let lazy = VkMemoryPropertyFlags(VK_MEMORY_PROPERTY_LAZILY_ALLOCATED_BIT.rawValue)
                let protected = VkMemoryPropertyFlags(VK_MEMORY_PROPERTY_PROTECTED_BIT.rawValue)
                XCTAssertEqual(advertised, vulkan.deviceMemoryTypes.contains {
                    $0.propertyFlags & (lazy | protected) == lazy
                })
                observation["nativeMemoryTypeFlags"] = vulkan.deviceMemoryTypes.map(\.propertyFlags)
            }
#endif
            var attachments: [[String: Any]] = []
            for format: PixelFormat in [.rg16Float, .stencil8, .depth32Float, .depth32Float_stencil8] {
                let texture = try XCTUnwrap(device.makeTransientRenderTarget(type: .type2D,
                    pixelFormat: format, width: 16, height: 16, depth: 1))
                XCTAssertEqual(texture.pixelFormat, format)
                XCTAssertEqual(texture.width, 16)
                XCTAssertEqual(texture.height, 16)
                XCTAssertEqual(device.features.contains(transientMemory), advertised)
                var entry: [String: Any] = ["format": String(describing: format),
                    "transient": texture.isTransient, "allocatedBytes": texture.allocatedSize]
#if ENABLE_METAL
                if let texture = texture as? MetalTexture {
                    entry["nativeStorageMode"] = texture.texture.storageMode.rawValue
                }
#endif
#if ENABLE_VULKAN
                if let texture = texture as? VulkanImageView {
                    let flags = try XCTUnwrap(texture.image?.allocation?.block.propertyFlags)
                    entry["nativeMemoryFlags"] = flags
                    if !advertised {
                        XCTAssertEqual(flags & UInt32(VK_MEMORY_PROPERTY_LAZILY_ALLOCATED_BIT.rawValue), 0)
                    }
                }
#endif
                attachments.append(entry)
            }
            // Private texture heaps remain usable when specialized attachment
            // memory is absent. Each request has its own compatibility result.
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                usage: [.sampled, .renderTarget])))
            XCTAssertTrue(requirements.supportsHeapAllocation)
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size,
                                                          requirements: requirements))
            let texture = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            XCTAssertFalse(texture.isTransient)
            XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
            XCTAssertEqual(device.features.contains(transientMemory), advertised)
            observation["attachments"] = attachments
            observation["heapSupported"] = requirements.supportsHeapAllocation
            observation["heapTextureTransient"] = texture.isTransient
            let data = try JSONSerialization.data(withJSONObject: observation, options: [.sortedKeys])
            print("TRANSIENT_ATTACHMENT_MEMORY " + String(decoding: data, as: UTF8.self))
        }
    }

    @MainActor
    func testTextureAllocationSizeSurvivesViewOwnership() async throws {
        try await withDevice { device in
            var texture: Texture? = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 31, height: 17,
                usage: [.sampled, .renderTarget, .pixelFormatView])))
            XCTAssertGreaterThanOrEqual(texture!.allocatedSize, 31 * 17 * 4)
            let view = try XCTUnwrap(texture!.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
            let bytes = view.allocatedSize
            XCTAssertGreaterThanOrEqual(bytes, 31 * 17 * 4)
            texture = nil
            XCTAssertEqual(view.allocatedSize, bytes)
            XCTAssertEqual(view.width, 31)
            XCTAssertEqual(view.height, 17)
        }
    }

    @MainActor
    func testHeapTextureAllocationSizeDoesNotCountTheEntireHeap() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 31, height: 17,
                usage: [.sampled, .renderTarget, .pixelFormatView])))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size * 8,
                                                          requirements: requirements))
            let first = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            let second = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            for texture in [first, second] {
                XCTAssertGreaterThanOrEqual(texture.allocatedSize, 31 * 17 * 4)
                XCTAssertLessThanOrEqual(texture.allocatedSize, requirements.size)
                XCTAssertLessThan(texture.allocatedSize, heap.size)
            }
            XCTAssertLessThan(first.allocatedSize + second.allocatedSize, heap.size)
            let view = try XCTUnwrap(first.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
            XCTAssertEqual(view.allocatedSize, first.allocatedSize)
            let bytes = first.allocatedSize
            first.makeAliasable()
            XCTAssertEqual(first.allocatedSize, bytes, "Aliasing releases a range, not the texture's backing lease")
            XCTAssertEqual(view.allocatedSize, bytes)
        }
    }

    @MainActor
    func testTextureFactoryPreservesDescriptorShapes() async throws {
        try await withDevice { device in
            for descriptor in shapes {
                let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
                XCTAssertEqual(texture.type, descriptor.textureType)
                XCTAssertEqual(texture.arrayLength, descriptor.arrayLength)
                XCTAssertEqual(texture.width, descriptor.width)
                XCTAssertEqual(texture.height, descriptor.height)
                XCTAssertEqual(texture.depth, descriptor.depth)
                let view = try XCTUnwrap(texture.makeTextureView(pixelFormat: descriptor.pixelFormat))
                XCTAssertEqual(view.type, descriptor.textureType)
                XCTAssertEqual(view.arrayLength, descriptor.arrayLength)
            }
        }
    }
    @MainActor
    func testHeapRequirementsFitNativeAllocations() async throws {
        let descriptors = shapes + [
            TextureDescriptor(textureType: .type2D, pixelFormat: .bgra8Unorm,
                width: 103, height: 91, usage: [.renderTarget, .sampled, .copySource]),
            TextureDescriptor(textureType: .type2D, pixelFormat: .r16Float,
                width: 115, height: 101, usage: [.renderTarget, .sampled]),
            TextureDescriptor(textureType: .type2D, pixelFormat: .rgba16Float,
                width: 64, height: 32, mipmapLevels: 4, usage: [.sampled, .storage]),
            TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
                width: 32, height: 16, sampleCount: 4, usage: [.renderTarget]),
        ]
        try await withDevice { device in
            for descriptor in descriptors {
                let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
                XCTAssertTrue(requirements.device as AnyObject === device as AnyObject)
                XCTAssertEqual(requirements.descriptor.width, descriptor.width)
                XCTAssertEqual(requirements.descriptor.usage, descriptor.usage)
                XCTAssertGreaterThan(requirements.size, 0)
                XCTAssertTrue(requirements.alignment.isPowerOfTwo)
                XCTAssertTrue(requirements.supportsHeapAllocation)
                let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
                XCTAssertEqual(texture.type, descriptor.textureType)
                XCTAssertEqual(texture.arrayLength, descriptor.arrayLength)
                XCTAssertEqual(texture.mipmapCount, descriptor.mipmapLevels)
                XCTAssertEqual(texture.sampleCount, descriptor.sampleCount)
#if ENABLE_METAL
                let nativeDevice = try XCTUnwrap(device as? MetalGraphicsDevice).device
                let original = try XCTUnwrap(texture as? MetalTexture).texture
                // Reconstruct from the actual ordinary allocation, independently
                // of the descriptor conversion used by the requirements query.
                let native = MTLTextureDescriptor()
                native.textureType = original.textureType
                native.pixelFormat = original.pixelFormat
                native.width = original.width
                native.height = original.height
                native.depth = original.depth
                native.mipmapLevelCount = original.mipmapLevelCount
                native.arrayLength = original.arrayLength
                native.sampleCount = original.sampleCount
                native.usage = original.usage
                native.storageMode = .private
                native.cpuCacheMode = .defaultCache
                native.allowGPUOptimizedContents = true
                let measured = nativeDevice.heapTextureSizeAndAlign(descriptor: native)
                XCTAssertEqual(requirements.size, measured.size)
                XCTAssertEqual(requirements.alignment, measured.align)
                let heapDescriptor = MTLHeapDescriptor()
                heapDescriptor.type = .placement
                heapDescriptor.storageMode = .private
                heapDescriptor.size = requirements.size + requirements.alignment
                let heap = try XCTUnwrap(nativeDevice.makeHeap(descriptor: heapDescriptor))
                let allocated = try XCTUnwrap(heap.makeTexture(descriptor: native,
                    offset: requirements.alignment))
                XCTAssertEqual(allocated.heapOffset, requirements.alignment)
                XCTAssertLessThanOrEqual(allocated.allocatedSize, requirements.size)
                XCTAssertTrue(allocated.heap === heap)
#endif
#if ENABLE_VULKAN
                let nativeDevice = try XCTUnwrap(device as? VulkanGraphicsDevice)
                let original = try XCTUnwrap((texture as? VulkanImageView)?.image)
                var info = VkImageCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
                info.flags = original.createFlags | UInt32(VK_IMAGE_CREATE_ALIAS_BIT.rawValue)
                info.imageType = original.imageType
                info.format = original.format
                info.extent = original.extent
                info.mipLevels = original.mipLevels
                info.arrayLayers = original.arrayLayers
                info.samples = try XCTUnwrap(VkSampleCountFlagBits(from: texture.sampleCount))
                info.tiling = VK_IMAGE_TILING_OPTIMAL
                info.usage = original.usage
                info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
                info.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED
                var image: VkImage?
                var memory: VkDeviceMemory?
                defer {
                    if let image { vkDestroyImage(nativeDevice.device, image, nativeDevice.allocationCallbacks) }
                    if let memory { vkFreeMemory(nativeDevice.device, memory, nativeDevice.allocationCallbacks) }
                }
                XCTAssertEqual(vkCreateImage(nativeDevice.device, &info, nativeDevice.allocationCallbacks, &image), VK_SUCCESS)
                let handle = try XCTUnwrap(image)
                var dedicated = VkMemoryDedicatedRequirements()
                dedicated.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS
                var measured = VkMemoryRequirements2()
                measured.sType = VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2
                withUnsafeMutablePointer(to: &dedicated) {
                    measured.pNext = UnsafeMutableRawPointer($0)
                    var input = VkImageMemoryRequirementsInfo2()
                    input.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2
                    input.image = handle
                    vkGetImageMemoryRequirements2(nativeDevice.device, &input, &measured)
                }
                let actual = measured.memoryRequirements
                XCTAssertEqual(UInt64(requirements.size), actual.size)
                XCTAssertEqual(UInt64(requirements.alignment), actual.alignment)
                let recorded = try XCTUnwrap(requirements as? VulkanTextureHeapRequirements)
                XCTAssertEqual(recorded.requirements.memoryTypeBits, actual.memoryTypeBits)
                XCTAssertEqual(recorded.requirements.requiresDedicatedAllocation, dedicated.requiresDedicatedAllocation != 0)
                XCTAssertEqual(recorded.requirements.prefersDedicatedAllocation, dedicated.prefersDedicatedAllocation != 0)
                let index = try XCTUnwrap(nativeDevice.deviceMemoryTypes.indices.first { index in
                    actual.memoryTypeBits & (UInt32(1) << index) != 0 &&
                        nativeDevice.deviceMemoryTypes[index].propertyFlags &
                        UInt32(VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT.rawValue) != 0
                })
                XCTAssertNotEqual(recorded.heapMemoryTypeBits & (1 << index), 0)
                var allocation = VkMemoryAllocateInfo()
                allocation.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
                allocation.allocationSize = UInt64(requirements.size + requirements.alignment)
                allocation.memoryTypeIndex = UInt32(index)
                XCTAssertEqual(vkAllocateMemory(nativeDevice.device, &allocation, nativeDevice.allocationCallbacks, &memory), VK_SUCCESS)
                XCTAssertEqual(vkBindImageMemory(nativeDevice.device, handle, try XCTUnwrap(memory),
                    UInt64(requirements.alignment)), VK_SUCCESS)
#endif
            }
        }
    }

    @MainActor
    func testInvalidShapesAreRejectedBeforeNativeAllocation() async throws {
        let base = TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
            width: 16, height: 16, usage: [.sampled])
        let mutations: [(inout TextureDescriptor) -> Void] = [
            { $0.textureType = .unknown }, { $0.width = 0 }, { $0.width = -1 },
            { $0.width = Int.max }, { $0.height = 0 }, { $0.depth = 0 },
            { $0.arrayLength = 0 }, { $0.arrayLength = -1 }, { $0.arrayLength = Int.max },
            { $0.mipmapLevels = 0 }, { $0.mipmapLevels = 6 },
            { $0.sampleCount = 0 }, { $0.sampleCount = 3 },
            {
                $0.sampleCount = 4
                $0.mipmapLevels = 2
            },
            {
                $0.textureType = .typeCube
                $0.height = 8
            },
            {
                $0.textureType = .type3D
                $0.arrayLength = 2
            },
            { $0.textureType = .type1D },
        ]
        try await withDevice { device in
            for change in mutations {
                var descriptor = base
                change(&descriptor)
                XCTAssertNil(device.textureHeapRequirements(descriptor: descriptor))
                XCTAssertNil(device.makeTexture(descriptor: descriptor))
            }
        }
    }

    @MainActor
    func testRequirementsKeepOriginalInputAfterCallerMutation() async throws {
        try await withDevice { device in
            var descriptor = TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
                width: 32, height: 16, usage: [.renderTarget, .sampled])
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let size = requirements.size
            let alignment = requirements.alignment
            descriptor.width = 128
            descriptor.pixelFormat = .r16Float
            descriptor.usage = [.storage]
            XCTAssertEqual(requirements.descriptor.width, 32)
            XCTAssertEqual(requirements.descriptor.pixelFormat, .rgba8Unorm)
            XCTAssertEqual(requirements.descriptor.usage, [.renderTarget, .sampled])
            XCTAssertEqual(requirements.size, size)
            XCTAssertEqual(requirements.alignment, alignment)
        }
    }

    @MainActor
    func testRequirementsKeepTheirDeviceAliveUntilReleased() async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var taskIDs: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        var requirements: TextureHeapRequirements?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            XCTAssertFalse(taskIDs.isEmpty)
#endif
            requirements = try XCTUnwrap(context.device.textureHeapRequirements(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                usage: [.sampled, .renderTarget])))
        }
        withExtendedLifetime(requirements) { XCTAssertNotNil(releasedDevice) }
        requirements = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (releasedDevice != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs)) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedDevice)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
    }

}
