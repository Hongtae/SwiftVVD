//
//  File: GraphicsContext+BlendMode.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {

    public struct BlendMode: RawRepresentable, Equatable, Sendable {
        public let rawValue: Int32
        public init(rawValue: Int32) { self.rawValue = rawValue }

        public static var normal: BlendMode             { .init(rawValue: 0) }
        public static var multiply: BlendMode           { .init(rawValue: 1) }
        public static var screen: BlendMode             { .init(rawValue: 2) }
        public static var overlay: BlendMode            { .init(rawValue: 3) }
        public static var darken: BlendMode             { .init(rawValue: 4) }
        public static var lighten: BlendMode            { .init(rawValue: 5) }
        public static var colorDodge: BlendMode         { .init(rawValue: 6) }
        public static var colorBurn: BlendMode          { .init(rawValue: 7) }
        public static var softLight: BlendMode          { .init(rawValue: 8) }
        public static var hardLight: BlendMode          { .init(rawValue: 9) }
        public static var difference: BlendMode         { .init(rawValue: 10) }
        public static var exclusion: BlendMode          { .init(rawValue: 11) }
        public static var hue: BlendMode                { .init(rawValue: 12) }
        public static var saturation: BlendMode         { .init(rawValue: 13) }
        public static var color: BlendMode              { .init(rawValue: 14) }
        public static var luminosity: BlendMode         { .init(rawValue: 15) }
        public static var clear: BlendMode              { .init(rawValue: 16) }
        public static var copy: BlendMode               { .init(rawValue: 17) }
        public static var sourceIn: BlendMode           { .init(rawValue: 18) }
        public static var sourceOut: BlendMode          { .init(rawValue: 19) }
        public static var sourceAtop: BlendMode         { .init(rawValue: 20) }
        public static var destinationOver: BlendMode    { .init(rawValue: 21) }
        public static var destinationIn: BlendMode      { .init(rawValue: 22) }
        public static var destinationOut: BlendMode     { .init(rawValue: 23) }
        public static var destinationAtop: BlendMode    { .init(rawValue: 24) }
        public static var xor: BlendMode                { .init(rawValue: 25) }
        public static var plusDarker: BlendMode         { .init(rawValue: 26) }
        public static var plusLighter: BlendMode        { .init(rawValue: 27) }

        var requiresSourceCoverage: Bool {
            switch self {
            case .clear, .copy, .sourceIn, .sourceOut, .destinationIn, .destinationAtop: true
            default: false
            }
        }

        var mayDiscardAlpha: Bool {
            switch self {
            case .clear, .copy, .sourceIn, .sourceOut, .destinationIn, .destinationAtop: false
            default: true
            }
        }

        var blendingIntoZero: Self {
            switch self {
            case .clear, .sourceIn, .sourceAtop, .destinationIn, .destinationOut:
                .clear
            case .normal, .multiply, .screen, .overlay, .darken, .lighten,
                 .colorDodge, .colorBurn, .softLight, .hardLight, .difference,
                 .exclusion, .hue, .saturation, .color, .luminosity, .copy,
                 .sourceOut, .destinationOver, .destinationAtop, .xor,
                 .plusDarker, .plusLighter:
                .normal
            default:
                .clear
            }
        }
    }

    // Blend modes define how source and destination color components are combined.
    // references:
    //  https://developer.apple.com/documentation/coregraphics/cgblendmode/
    //  https://www.w3.org/TR/compositing/#blending
    //  https://www.w3.org/TR/compositing/#advancedcompositing

    @discardableResult
    func applyBlendMode(
        blendMode: BlendMode? = nil,
        opacity: Double? = nil,
        applyMask: Bool,
        coverage: Texture? = nil,
        sourceIsMasked: Bool = false,
        preservesZeroAlphaColor: Bool = false,
        normalizesSource: Bool = false
    ) -> Bool {
        let blendMode = blendMode ?? self.blendMode

        var coverage = coverage
        if blendMode.requiresSourceCoverage {
            if coverage == nil { coverage = makeSourceCoverage(.viewport) }
            guard let coverage else { return false }
            if applyMask && !self.applyMask(to: coverage, scissor: true) {
                return false
            }
        }

        if applyMask && !sourceIsMasked && !self.applyMaskToSource() {
            Log.error("GraphicsContext.applyMaskToSource failed.")
            return false
        }

        return drawingBackend.compose(viewport: viewport, blendMode: blendMode,
            opacity: opacity ?? self.opacity, coverage: coverage,
            preservesZeroAlphaColor: preservesZeroAlphaColor,
            normalizesSource: normalizesSource)
    }
}
