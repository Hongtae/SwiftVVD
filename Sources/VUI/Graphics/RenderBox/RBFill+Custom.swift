//
//  File: RBFill+Custom.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBFill {
    struct Custom: RBFillTransform {
        func minScale(transform: CGAffineTransform) -> Float { 0 }

        let closure: RBCustomShader.Closure
        var transform = RBAffineTransform.identity
        var bounds: RBRect
        var flags: UInt32

        var dithersColor: Bool { flags & 1 != 0 }

        init(closure: RBCustomShader.Closure, bounds: RBRect, flags: UInt32 = 0) {
            self.closure = closure
            self.bounds = bounds
            self.flags = flags
        }

        mutating func concat(_ transform: RBAffineTransform) {
            self.transform = self.transform * transform
        }

        mutating func concat(_ transform: RBAffineTransform, in heap: RBHeap.Storage) {
            concat(transform)
        }

        func function(in pass: RBRenderPass) throws -> RBFunction {
            try pass.device.withQueueContext {
                try closure.function.function(on: pass.device, closure: closure, usage: .shapeStyle)
            }
        }

        func setCustom(function: RBFunction, arguments region: RBBufferRegion, in pass: RBRenderPass,
                       images: [Result<RBTexture, any Error>], arena: RenderUploadBufferArena) throws -> RBCustomShader.Closure.ArgumentStorage {
            let storage = try closure.marshalArguments(info: function.info, boundingRect: bounds.cgRect)
            precondition(region.size == storage.values.count)
            let destination = region.resource.contents.advanced(by: region.offset)
            storage.values.withUnsafeBytes {
                if let source = $0.baseAddress { destination.copyMemory(from: source, byteCount: $0.count) }
            }
            let pointer: RBBufferRegion
            if storage.pointers.isEmpty {
                pointer = RBBufferRegion(resource: region.resource, offset: 0, size: 0)
            } else {
                guard let allocation = arena.allocate(length: storage.pointers.count, alignment: 4) else {
                    throw ShaderLibrary.BackendError.bindingSetCreationFailed(2)
                }
                storage.pointers.withUnsafeBytes {
                    allocation.resource.contents.advanced(by: allocation.offset).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
                }
                allocation.buffer.flush()
                pointer = allocation
            }
            region.buffer.flush()
            pass.bufferBindings[3] = .init(identifier: pass.frame.bufferID(pointer.resource), offset: pointer.offset, length: pointer.size)
            let textures = try images.map { try $0.get() }
            for index in 0..<3 {
                pass.textureBindings[index] = .init(identifier: index < textures.count ? pass.frame.textureID(textures[index]) : 0, state: 0)
            }
            // Portable interfaces may require aligned or widened transport.
            // They read the bytes published into these Frame-owned regions.
            return .init(values: Data(bytes: destination, count: region.size),
                pointers: Data(bytes: pointer.resource.contents.advanced(by: pointer.offset), count: pointer.size),
                pointerRanges: storage.pointerRanges)
        }

        @discardableResult
        func setFillState(_ state: inout SIMD2<UInt32>, function: RBFunction, in pass: RBRenderPass) -> UInt32 {
            let custom = UInt32(function.info.textureCount) | ((flags & 1) << 2)
                | (pass.colorSpace.rawValue >= 16 && flags & 2 != 0 ? 8 : 0)
            state.x = (state.x & 0xffff) | (custom << 16)
            let index = pass.frame.functionID(function)
            state.y = (state.y & ~0x3fff) | (index & 0x3fff)
            return index
        }

        func resetCustom(in pass: RBRenderPass) {
            pass.bufferBindings[3] = .init()
            for index in 0..<3 { pass.textureBindings[index] = .init(identifier: 0, state: 0) }
        }

        func setCustom(passSize: SIMD2<Int32>, transform: RBAffineTransform) -> [SIMD2<Float>] {
            var inverse = self.transform * transform
            inverse.invert()
            let halfSize = SIMD2<Double>(passSize) * 0.5
            let x = inverse.x * halfSize.x
            let y = inverse.y * -halfSize.y
            let origin = SIMD2((x.x + inverse.origin.x).addingProduct(inverse.y.x, halfSize.y),
                               (x.y + inverse.origin.y).addingProduct(inverse.y.y, halfSize.y))
            return [SIMD2<Float>(x), SIMD2<Float>(y), SIMD2<Float>(origin)]
        }
    }
}
