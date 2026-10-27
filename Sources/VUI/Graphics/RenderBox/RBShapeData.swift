//
//  File: RBShapeData.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Swift constraints for the callable objects used by source-data templates.
protocol RBShapeDataVisitor {
    func callAsFunction(_ coverage: RBCoverage.Primitive)
    func callAsFunction(_ coverage: RBCoverage.Path)
    func callAsFunction(_ coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>)
}

struct RBDestroyAny: RBShapeDataVisitor {
    func callAsFunction<Coverage: RBCoverageValue>(_ coverage: Coverage) {
        var value = coverage
        value.destroy()
    }
}

// The source owns geometry separately from both scratch metadata allocations
// and the receiving Item. Additional payload families keep their own receivers.
enum RBShapeData {
    case none
    case primitive(RBCoverage.Primitive)
    case path(RBCoverage.Path)
    case stroke(RBCoverage.Stroke<RBCoverage.StrokeablePath>)

    var type: Int32 {
        switch self {
        case .none: 0
        case .primitive: 1
        case .path: 2
        case .stroke: 3
        }
    }

    mutating func destroy() {
        apply(RBDestroyAny())
        self = .none
    }

    mutating func setRenderingMode(_ mode: UInt32) {
        switch self {
        case .none: break
        case .primitive(var value):
            value.mode = UInt8(truncatingIfNeeded: mode)
            if (2...4).contains(mode) { value.flags &= ~4 }
            self = .primitive(value)
        case .path(var value):
            value.mode = UInt8(truncatingIfNeeded: mode)
            self = .path(value)
        case .stroke(var value):
            value.mode = mode == 1 ? 1 : 0
            self = .stroke(value)
        }
    }

    func apply<Visitor: RBShapeDataVisitor>(_ factory: Visitor) {
        switch self {
        case .none: break
        case let .primitive(value): factory(value)
        case let .path(value): factory(value)
        case let .stroke(value): factory(value)
        }
    }
}
