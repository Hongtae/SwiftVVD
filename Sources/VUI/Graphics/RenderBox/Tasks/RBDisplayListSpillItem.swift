//
//  File: RBDisplayListSpillItem.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList {
    // Prepared references borrow either a recording object or a trivial arena
    // value. Neither case retains its pointee. The source Layer and RenderState
    // Heap provide their distinct lifetimes; a temporary child task does not.
    enum ItemReference {
        case recorded(Unmanaged<Item>)
        case spill(UnsafeMutablePointer<SpillItem>)

        init(_ item: Item) { self = .recorded(.passUnretained(item)) }

        var recordedItem: Item? {
            if case let .recorded(item) = self { return item.takeUnretainedValue() }
            return nil
        }

        var identity: UInt {
            switch self {
            case let .recorded(item): UInt(bitPattern: item.toOpaque())
            case let .spill(item): UInt(bitPattern: item)
            }
        }

        var clip: ClipNode? {
            switch self {
            case let .recorded(item): item.takeUnretainedValue().clip
            case let .spill(item): item.pointee.clip?.takeUnretainedValue()
            }
        }

        var blend: RBBlendFunction {
            switch self {
            case let .recorded(item): RBBlendFunction(blendMode: item.takeUnretainedValue().blendMode)!
            case let .spill(item): item.pointee.blend
            }
        }

        func bounds(flags: BoundsFlags) -> RBRect {
            switch self {
            case let .recorded(item): item.takeUnretainedValue().bounds(flags: flags)
            case let .spill(item): item.pointee.bounds.rect
            }
        }

        func prepare(_ state: RenderState) -> Bool {
            switch self {
            case let .recorded(item): item.takeUnretainedValue().prepare(state)
            case .spill: true
            }
        }

        func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>,
                    masked: Bool, blend: RBBlendFunction) -> Bool {
            switch self {
            case let .recorded(item):
                item.takeUnretainedValue().render(state, in: pass, offset: offset,
                                                  masked: masked, blend: blend)
            case let .spill(item):
                item.pointee.render(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
        }
    }

    // Prepared-only storage: no ARC fields, recording links or Heap object
    // registration. The arena reclaims these values with its allocation pages.
    struct SpillItem {
        let starts: Bool
        let flags: UInt32
        let alpha: Float16
        let blend: RBBlendFunction
        let bounds: RBBounds
        var clip: Unmanaged<ClipNode>?
        let filter: Unmanaged<LayerFilter>?
        let isolatesThresholdDerivativeQuads: Bool
        let snapsEllipseCoverage: Bool
        let tracksThresholdPredecessors: Bool

        func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>,
                    masked: Bool, blend: RBBlendFunction) -> Bool {
            precondition(blend == self.blend && flags & 0x201 == 0 && (!starts || !masked),
                         "This spill requires its connected paint and filter consumers.")
            guard let context = state.context else {
                preconditionFailure("A spill requires the receiving task context.")
            }
            if starts {
                precondition(self.blend.rawValue == 6 && pass.outputAttachment == 0)
                pass.pushLayer(tracksThresholdPredecessors: tracksThresholdPredecessors,
                               snapsEllipseCoverage: snapsEllipseCoverage)
                context.pointee.bounds.intersect(bounds)
                return true
            }
            precondition((blend == .normal || blend.isPublicColorBlend) && pass.outputAttachment == 2)
            if let filter {
                guard let params = state.params else {
                    preconditionFailure("An inline filter requires receiving parameters.")
                }
                let group = RBFilter.RenderGroup(params: params,
                    isolatesThresholdDerivativeQuads: isolatesThresholdDerivativeQuads)
                defer { group.destroy() }
                var current: LayerFilter? = filter.takeUnretainedValue()
                while let value = current {
                    precondition(value.canRenderInline)
                    guard value.prepare(state), value.render(state, in: pass, group: group, offset: offset)
                    else { return false }
                    precondition(group.entries.isEmpty, "An inline filter cannot defer multipass work.")
                    current = value.next
                }
            }
            pass.popLayer()
            defer { context.pointee.bounds = context.pointee.rootBounds }
            guard let scissor = pass.scissor else { return true }
            let rectangle = RBBounds(origin: bounds.origin &+ offset, size: bounds.size).rect.cgRect
            let blendBits = blend.function << 16 | (masked ? 1 << 14 : 0)
            let factors = blend.colorBlendState(partialCoverage: masked)
            let shader: _Shader
            if factors == nil {
                shader = masked ? .layerSpillBlendMasked : .layerSpillBlend
            } else {
                shader = masked ? .layerSpillMasked : .layerSpill
            }
            let constants = factors == nil ? withUnsafeBytes(of: blend.function) { Data($0) } : nil
            return pass.append(shader: shader,
                vertices: pass.planeVertices(rectangle, transform: pass.pixelToClip,
                                             color: SIMD4(repeating: Float(alpha))),
                blend: factors ?? .opaque, constants: constants, state: SIMD2(35, blendBits),
                bounds: rectangle, scissor: scissor,
                read: masked ? 7 : blend.function == 0 ? 4 : 6, write: 2)
        }
    }
}
