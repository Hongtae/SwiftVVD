//
//  File: RBFilterRenderGroup.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFilter {
    // Completion and encoding failure are independent. A successful pass can
    // leave work for the next axis; nil terminates encoding without replay.
    protocol MultipassRenderer: AnyObject {
        func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                    index: Int, origin: SIMD2<Int32>, source: Texture,
                    sourceOrigin: SIMD2<Int32>, flags: UInt32) -> Bool?
    }

    final class RenderGroup {
        final class MultipassInfo {
            var next: MultipassInfo?
            let source: Unmanaged<RBDisplayList.LayerFilter>?
            var renderer: (any MultipassRenderer)?
            var context: RBDisplayList.RenderState.TaskContext
            let origin: SIMD2<Int32>
            let clip: RBBounds
            let size: SIMD2<Int32>
            let format: PixelFormat?
            let samples: UInt32
            let sampleBase: UInt32
            let colorSpace: RBColorSpace
            let flags: UInt8
            var processed = false

            init(source: Unmanaged<RBDisplayList.LayerFilter>?, renderer: any MultipassRenderer,
                 context: RBDisplayList.RenderState.TaskContext, origin: SIMD2<Int32>,
                 clip: RBBounds, size: SIMD2<Int32>, format: PixelFormat?,
                 samples: UInt32, sampleBase: UInt32, colorSpace: RBColorSpace, flags: UInt8) {
                self.source = source
                self.renderer = renderer
                // The caller's previous stack link is not part of the copied
                // context. Each invocation installs its own incoming link.
                self.context = .init(previous: nil, task: context.task,
                    rootBounds: context.rootBounds, bounds: context.bounds, opaque: context.opaque)
                self.origin = origin
                self.clip = clip
                self.size = size
                self.format = format
                self.samples = samples
                self.sampleBase = sampleBase
                self.colorSpace = colorSpace
                self.flags = flags
            }
        }

        let params: RBRenderParams
        private(set) var entries: [MultipassInfo] = []
        // Source filters stay in their Layer chain. A Group borrows identity
        // while it owns the renderers created by those filter calls.
        var currentFilter: Unmanaged<RBDisplayList.LayerFilter>?
        var mode: UInt8 = 0

        init(params: RBRenderParams) { self.params = params }

        func addMultipassRenderer(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                                  renderer: any MultipassRenderer, origin: SIMD2<Int32>,
                                  size: SIMD2<Int32>, format: PixelFormat? = nil,
                                  samples: UInt32 = 1, sampleBase: UInt32 = 0,
                                  colorSpace: RBColorSpace, flags: UInt8 = 0) {
            precondition(state.frame === params.frame && pass.frame === params.frame &&
                         size.x > 0 && size.y > 0)
            guard let context = state.context else {
                preconditionFailure("A multipass filter requires its source task context.")
            }
            entries.append(MultipassInfo(source: currentFilter, renderer: renderer,
                context: context.pointee, origin: origin, clip: pass.bounds, size: size,
                format: format, samples: samples, sampleBase: sampleBase,
                colorSpace: colorSpace, flags: flags))
        }

        func resolve(in pass: RBRenderPass, state: RBDisplayList.RenderState) -> Bool {
            precondition(pass.frame === params.frame && state.frame === params.frame)
            precondition(currentFilter == nil)
            precondition(mode == 0)
            guard !entries.isEmpty else { return true }
            // Only ordinary unary, single-sample filters have an executor.
            // Other subgroup formats and color conversion require their own
            // preparation and resource contracts before admission.
            precondition(entries.allSatisfy {
                $0.format == nil && $0.samples == 1 && $0.sampleBase == 0 &&
                    $0.flags == 0 && $0.colorSpace == pass.colorSpace && !$0.processed
            })
            var head: MultipassInfo?
            for entry in entries {
                entry.next = head
                head = entry
            }
            return resolveUnarySubgroup(head!, in: pass, state: state)
        }

        private func resolveUnarySubgroup(_ head: MultipassInfo, in pass: RBRenderPass,
                                          state: RBDisplayList.RenderState) -> Bool {
            let maximum = SIMD2(max(Int32(pass.viewport.width), 1024),
                                max(Int32(pass.viewport.height), 1024))
            let packer = RBBinPacker(maximum: maximum)
            var current: MultipassInfo? = head
            while let entry = current {
                packer.add(size: entry.size, alignmentMask: entry.sampleBase,
                           payload: entry, key: UInt64(entry.colorSpace.rawValue) << 2)
                current = entry.next
            }
            packer.pack()
            let originalBounds = pass.bounds
            defer { pass.bounds = originalBounds }
            var bin = packer.bins
            while let packed = bin {
                guard let texture = params.frame.allocateTaskTexture(format: pass.colorFormat,
                    size: packed.size, mipLevels: 1, commandBuffer: params.commandBuffer),
                      let temporary = RBRenderPass(frame: params.frame, commandBuffer: params.commandBuffer,
                    backdrop: texture, viewport: CGRect(x: 0, y: 0,
                        width: Int(packed.size.x), height: Int(packed.size.y)),
                    deviceResources: params.deviceResources, uploadBufferArena: params.uploadBufferArena,
                    usesDepth: true, colorSpace: pass.colorSpace) else { return false }
                defer { temporary.finish() }
                var sourcePass = pass
                var destinationPass = temporary
                var index = 0
                var pending: Bool
                repeat {
                    // Ending this encoder preserves the logical pass. Its
                    // attachment can be sampled before that pass is reopened.
                    params.frame.flushPass(sourcePass, final: true)
                    guard let source = sourcePass.descriptor.value.colorAttachments[0].renderTarget
                    else { return false }
                    pending = false
                    var item = packed.items
                    while let packedItem = item {
                        let entry = packedItem.payload as! MultipassInfo
                        if !entry.processed {
                            let inTemporary = destinationPass === temporary
                            let origin = inTemporary ? packedItem.origin : entry.origin
                            let sourceOrigin = inTemporary ? entry.origin : packedItem.origin
                            destinationPass.bounds = inTemporary
                                ? RBBounds(origin: origin, size: entry.size) : entry.clip
                            let incoming = state.context
                            entry.context = .init(previous: incoming, task: entry.context.task,
                                rootBounds: entry.context.rootBounds, bounds: entry.context.bounds,
                                opaque: entry.context.opaque)
                            let completed: Bool? = withUnsafeMutablePointer(to: &entry.context) { context in
                                state.context = context
                                defer { state.context = incoming }
                                return entry.renderer!.render(state, in: destinationPass, index: index,
                                    origin: origin, source: source, sourceOrigin: sourceOrigin, flags: 0)
                            }
                            guard let completed else { return false }
                            entry.processed = completed
                            destinationPass.depth += 1
                            pending = pending || !completed
                        }
                        item = packedItem.next
                    }
                    swap(&sourcePass, &destinationPass)
                    index += 1
                } while pending
                bin = packed.next
            }
            return true
        }

        // Called at the end of the CPU encoding scope, independently of GPU
        // completion. Recorded commands must retain only copied operands.
        func destroy() {
            for entry in entries {
                entry.renderer = nil
                entry.next = nil
            }
            entries.removeAll()
            currentFilter = nil
        }
    }
}
