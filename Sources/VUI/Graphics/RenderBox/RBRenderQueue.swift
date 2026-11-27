//
//  File: RBRenderQueue.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBRenderQueue {
    // A pipeline lookup can fail after commands have already been recorded.
    // Stop this queue while preserving the commands encoded before that point.
    enum EncodingFailure: Error {
        case unavailablePipeline
    }

    struct EncoderState {
        unowned let device: RBDevice.Device
        let renderPass: RenderCommandPass?
        let buffers: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot?
        let functions: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot?
        let textures: RBSharedVector<UInt>.Snapshot?

        init(device: RBDevice.Device, renderPass: RenderCommandPass? = nil,
             buffers: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot? = nil,
             functions: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot? = nil,
             textures: RBSharedVector<UInt>.Snapshot? = nil) {
            self.device = device
            self.renderPass = renderPass
            self.buffers = buffers
            self.functions = functions
            self.textures = textures
        }

        func buffer(at index: UInt32) -> RBBuffer? {
            guard let buffers else {
                preconditionFailure("Buffer operands require a captured frame table.")
            }
            return buffers[Int(index)]?.takeUnretainedValue()
        }

        func function(at index: UInt32) -> RBFunction? {
            guard let functions else {
                preconditionFailure("Function operands require a captured frame table.")
            }
            return functions[Int(index)]?.takeUnretainedValue()
        }

        func texture(at index: UInt32) -> RBTexture? {
            guard let textures else {
                preconditionFailure("Texture operands require a captured frame table.")
            }
            guard let pointer = UnsafeRawPointer(bitPattern: textures[Int(index)] & ~1) else { return nil }
            return Unmanaged<RBTexture>.fromOpaque(pointer).takeUnretainedValue()
        }
    }

    struct Operation {
        struct BufferOperand {
            var identifier: UInt32 = 0
            var offset: Int = 0
            var length: Int = 0
        }

        struct TextureOperand {
            let identifier: UInt32
            let state: UInt8
        }

        let bounds: CGRect
        let state: SIMD2<UInt32>
        let scissor: SIMD4<UInt32>?
        let indexBufferID: UInt32
        let buffers: [BufferOperand]
        var bufferIDs: [UInt32] { buffers.map(\.identifier) }
        var read: UInt8
        var write: UInt8
        var flags: UInt8 = 0
        var stencil: RBStencilState = .none
        var stencilReference: UInt8 = 0
        var textures: [TextureOperand] = []
        let encode: (EncoderState) throws -> Void

        init(bounds: CGRect, state: SIMD2<UInt32>, scissor: SIMD4<UInt32>?, indexBufferID: UInt32,
             bufferIDs: [UInt32] = [], buffers: [BufferOperand]? = nil, read: UInt8, write: UInt8,
             flags: UInt8 = 0, stencil: RBStencilState = .none, stencilReference: UInt8 = 0,
             textures: [TextureOperand] = [], encode: @escaping (EncoderState) throws -> Void) {
            self.bounds = bounds
            self.state = state
            self.scissor = scissor
            self.indexBufferID = indexBufferID
            self.buffers = buffers ?? bufferIDs.map { BufferOperand(identifier: $0) }
            self.read = read
            self.write = write
            self.flags = flags
            self.stencil = stencil
            self.stencilReference = stencilReference
            self.textures = textures
            self.encode = encode
        }
    }

    struct Note {
        let operation: Int
        let hash: UInt32
        var dependency: Int
        let read: UInt8
        let write: UInt8
    }

    var operations: [Operation] = []
    var encoderData: RBRenderFrame.EncoderData?

    static func hash(_ operation: Operation) -> UInt32 {
        let prime: UInt32 = 0x01000193
        var value: UInt32 = 0x050c5d1f
        if let scissor = operation.scissor {
            for i in 0..<4 { value = (value ^ scissor[i]) &* prime }
        }
        let depthStencil = (UInt32(operation.flags & 15) << 16)
            | (UInt32(operation.stencilReference) << 8)
            | UInt32(operation.stencil.rawValue)
        value = ((value ^ depthStencil) &* prime) ^ operation.indexBufferID
        for buffer in operation.buffers { value = (value &* prime) ^ buffer.identifier }
        for texture in operation.textures {
            value = (value &* prime) ^ (texture.identifier &* 33 &+ UInt32(texture.state))
        }
        value = (value &* prime) ^ operation.state.y
        return (value &* prime) ^ operation.state.x
    }

    func scheduled(depthEnabled: Bool = true) -> [Int] {
        var depth: [Note] = [], notes: [Note] = []
        for index in operations.indices {
            var operation = operations[index]
            operation.flags &= ~0x20
            if depthEnabled && operation.read == 0 && operation.write == 2 {
                operation.read = 0x20
                operation.write = 0x22
                operation.flags = (operation.flags & ~15) | 0x22
            } else if depthEnabled && operation.flags & 15 == 0 {
                operation.flags |= 1
                operation.read |= 0x20
            }
            let isDepth = depthEnabled && operation.flags & 0x20 != 0
            let note = Note(
                operation: index, hash: Self.hash(operation),
                dependency: isDepth ? -index : index, read: operation.read,
                write: operation.write)
            if isDepth { depth.append(note) } else { notes.append(note) }
        }
        // The depth prefix uses the opposite order. Regular commands use a
        // bounded forward dependency window and retain payloads individually.
        depth.reverse()
        var start = 0
        while start < notes.count {
            let end = notes.count - start > 80 ? start + 64 : notes.count
            notes[start].dependency = start
            if start + 1 < end {
                for index in (start + 1)..<end {
                    var current = notes[index]
                    let operation = operations[current.operation]
                    var dependency = start
                    for previousIndex in stride(
                        from: index - 1, through: start, by: -1)
                    {
                        let previous = notes[previousIndex]
                        guard
                            Self.overlaps(
                                operation.bounds,
                                operations[previous.operation].bounds)
                        else { continue }
                        if (current.read | current.write) & previous.write != 0
                        {
                            dependency = previous.dependency + 1
                            break
                        }
                        if (previous.read | previous.write) & current.write != 0
                        {
                            dependency = previous.dependency + 1
                            if previousIndex > start {
                                for earlierIndex in stride(
                                    from: previousIndex - 1, through: start,
                                    by: -1)
                                {
                                    let earlier = notes[earlierIndex]
                                    if earlier.write
                                        & (current.read | current.write) != 0
                                        && Self.overlaps(
                                            operation.bounds,
                                            operations[earlier.operation].bounds
                                        ) && dependency <= earlier.dependency
                                    {
                                        dependency = earlier.dependency + 1
                                        break
                                    }
                                }
                            }
                            break
                        }
                    }
                    current.dependency = dependency
                    var insertion = index
                    while insertion > start
                        && notes[insertion - 1].dependency > dependency
                    {
                        notes[insertion] = notes[insertion - 1]
                        insertion -= 1
                    }
                    while insertion > start
                        && notes[insertion - 1].dependency == dependency
                        && current.hash > notes[insertion - 1].hash
                    {
                        notes[insertion] = notes[insertion - 1]
                        insertion -= 1
                    }
                    notes[insertion] = current
                }
            }
            start = end
        }
        return (depth + notes).map(\.operation)
    }

    static func overlaps(_ first: CGRect, _ second: CGRect) -> Bool {
        second.minX < first.maxX && second.minY < first.maxY
            && first.minX < second.maxX && first.minY < second.maxY
    }

    @discardableResult
    func encode(_ state: EncoderState, depthEnabled: Bool = true,
                trackingBackdrop status: RBRenderPass.EncodingStatus? = nil) -> Bool {
        var backdrop = CGRect.null
        defer {
            if !backdrop.isNull { status?.includeBackdrop(backdrop) }
            operations.removeAll(keepingCapacity: true)
        }
        do {
            for index in scheduled(depthEnabled: depthEnabled) {
                let operation = operations[index]
                try operation.encode(state)
                // The scheduling mask assigns bit 1 to the backdrop. Other
                // attachments can contain intermediate geometry in the same pass.
                if status != nil, operation.write & 2 != 0 {
                    backdrop = backdrop.union(operation.bounds)
                }
            }
            return true
        } catch EncodingFailure.unavailablePipeline {
            return false
        } catch {
            preconditionFailure("Unexpected render queue encoding failure: \(error)")
        }
    }
}
