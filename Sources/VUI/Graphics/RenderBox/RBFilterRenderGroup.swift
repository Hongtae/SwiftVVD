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
                    index: Int, origin: SIMD2<Int32>, source: RBTexture,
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
        let isolatesThresholdDerivativeQuads: Bool
        private(set) var entries: [MultipassInfo] = []
        // Source filters stay in their Layer chain. A Group borrows identity
        // while it owns the renderers created by those filter calls.
        var currentFilter: Unmanaged<RBDisplayList.LayerFilter>?
        var mode: UInt8 = 0
        private var temporaryOwner: RBTexture.Owner?
        var temporaryResource: RBTexture? { temporaryOwner?.resource }

        init(params: RBRenderParams, isolatesThresholdDerivativeQuads: Bool = false) {
            self.params = params
            self.isolatesThresholdDerivativeQuads = isolatesThresholdDerivativeQuads
        }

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
            // Ordinary unary filters can reopen the backdrop through its
            // encoded/linear view pair. Other subgroup formats stay excluded.
            precondition(entries.allSatisfy {
                $0.format == nil && $0.samples == 1 && $0.sampleBase == 0 &&
                    $0.flags & ~1 == 0 && !$0.processed &&
                    ($0.colorSpace == pass.colorSpace ||
                     $0.colorSpace == .linearSRGB && pass.colorSpace == .sRGB)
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
                           payload: entry, key: UInt64(entry.colorSpace == .linearSRGB ? 1 : 17) << 2)
                current = entry.next
            }
            packer.pack()
            let originalBounds = pass.bounds
            defer { pass.bounds = originalBounds }
            var bin = packer.bins
            while let packed = bin {
                let requestedColor = (packed.items!.payload as! MultipassInfo).colorSpace
                let filteredPass: RBRenderPass
                if requestedColor == pass.colorSpace || pass.colorFormat == .r16Float {
                    // Scalar alpha has no color transfer. Keep the original
                    // pass while the temporary retains its requested space.
                    filteredPass = pass
                } else {
                    let viewFormat: PixelFormat
                    switch (pass.colorFormat, requestedColor) {
                    case (.bgra8Unorm, .linearSRGB): viewFormat = .bgra8Unorm_srgb
                    case (.rgba8Unorm, .linearSRGB): viewFormat = .rgba8Unorm_srgb
                    case (.rgba16Float, .linearSRGB): viewFormat = .rgba16Float
                    default: return false
                    }
                    guard let view = pass.device.withQueueContext({
                        pass.device.allocateSharedTextureView(pass.backdropResource,
                            format: viewFormat, colorSpace: requestedColor)
                    }) else { return false }
                    var item = packed.items
                    while let current = item {
                        let entry = current.payload as! MultipassInfo
                        pass.bounds = entry.clip
                        // Opaque normalization consumes the sampled alpha in
                        // the final blur pass, without pre/post alpha resolves.
                        if entry.flags & 1 == 0 {
                            guard pass.resolveSRGBAlpha() else { return false }
                        }
                        item = current.next
                    }
                    params.frame.flushPass(pass, final: true)
                    guard let reopened = RBRenderPass(frame: params.frame,
                        commandBuffer: params.commandBuffer, backdrop: view.resource.texture,
                        viewport: pass.viewport, deviceResources: params.deviceResources,
                        uploadBufferArena: params.uploadBufferArena, extraAttachments: .layer,
                        allocatesOptionalAttachments: false, colorSpace: requestedColor,
                        backdropResource: view.resource, encodingStatus: pass.encodingStatus,
                        recordsBackdropBounds: pass.recordsBackdropBounds) else { return false }
                    for attachment in [RBRenderPass.Attachment.coverage, .depthStencil] {
                        if let resource = pass.attachments[attachment.rawValue].owner?.resource {
                            reopened.setAttachment(attachment, texture: resource, makeAliasable: false)
                        }
                    }
                    filteredPass = reopened
                }
                defer { if filteredPass !== pass { filteredPass.finish() } }
                precondition(temporaryResource == nil)
                temporaryOwner = params.frame.allocateTaskTexture(format: filteredPass.colorFormat,
                    size: packed.size, mipLevels: 1, colorSpace: requestedColor,
                    commandBuffer: params.commandBuffer)
                var temporaryAliased = false
                defer {
                    if !temporaryAliased { temporaryResource?.makeAliasable() }
                    temporaryOwner = nil
                }
                guard let temporaryResource,
                      let temporary = RBRenderPass(frame: params.frame, commandBuffer: params.commandBuffer,
                    backdrop: temporaryResource.texture, viewport: CGRect(x: 0, y: 0,
                        width: Int(packed.size.x), height: Int(packed.size.y)),
                    deviceResources: params.deviceResources, uploadBufferArena: params.uploadBufferArena,
                    colorSpace: requestedColor,
                    backdropResource: temporaryResource, encodingStatus: pass.encodingStatus) else { return false }
                defer { temporary.finish() }
                var sourcePass = filteredPass
                var destinationPass = temporary
                var index = 0
                var pending: Bool
                repeat {
                    // Ending this encoder preserves the logical pass. Its
                    // attachment can be sampled before that pass is reopened.
                    params.frame.flushPass(sourcePass, final: true)
                    let source = sourcePass.backdropResource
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
                if filteredPass !== pass {
                    temporary.finish()
                    temporaryResource.makeAliasable()
                    temporaryAliased = true
                    var item = packed.items
                    while let current = item {
                        let entry = current.payload as! MultipassInfo
                        filteredPass.bounds = entry.clip
                        if entry.flags & 1 == 0 {
                            guard filteredPass.resolveSRGBAlpha() else { return false }
                        }
                        item = current.next
                    }
                }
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
