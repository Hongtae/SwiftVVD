//
//  File: RBClipFactory.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList {
    final class ClipFactory: RBShapeDataVisitor {
        unowned let heap: RBHeap.Storage
        let alpha: Float
        let mode: UInt8
        let transform: CGAffineTransform
        let prepared: Bool
        private var recordingCommand: GraphicsContext.DrawingClip?
        fileprivate(set) var result: Clip?

        init(heap: RBHeap.Storage, alpha: Float, mode: UInt8, transform: CGAffineTransform,
             prepared: Bool, command: GraphicsContext.DrawingClip) {
            self.heap = heap
            self.alpha = alpha
            self.mode = mode
            self.transform = transform
            self.prepared = prepared
            recordingCommand = command
        }

        func callAsFunction<Coverage: RBClipCoverageValue>(_ coverage: Coverage) {
            precondition(result == nil, "A shape factory publishes one Clip result.")
            // The execution adapter belongs to the resulting Clip. A surviving
            // factory wrapper must not extend its recorded Path lifetime.
            defer { recordingCommand = nil }
            if prepared, Coverage.supportsClipSimplification {
                coverage.simplify(using: Visitor<Coverage>(factory: self))
            }
            if result == nil { receive(coverage) }
            if prepared { result!.flags |= 4 }
        }

        fileprivate func receive<Coverage: RBClipCoverageValue>(_ coverage: Coverage) {
            guard let command = recordingCommand else {
                preconditionFailure("The shape factory has finished receiving coverage.")
            }
            result = GenericClip(heap: heap, coverage: coverage, transform: transform,
                                 alpha: alpha, mode: mode, command: command)
        }

        final class Visitor<Coverage: RBClipCoverageValue>: RBCoverage.Visitor {
            unowned let factory: ClipFactory

            init(factory: ClipFactory) { self.factory = factory }

            override func visit(_ coverage: RBCoverage.Primitive) { factory.receive(coverage) }
            override func visit(_ coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>) { factory.receive(coverage) }
        }
    }

    final class GenericClipCopyVisitor<Coverage: RBClipCoverageValue>: RBCoverage.Visitor {
        unowned let heap: RBHeap.Storage
        unowned let source: GenericClip<Coverage>
        let mode: UInt8
        let transform: CGAffineTransform
        private(set) var result: Clip?

        init(source: GenericClip<Coverage>, heap: RBHeap.Storage, mode: UInt8, transform: CGAffineTransform) {
            self.source = source
            self.heap = heap
            self.mode = mode
            self.transform = transform
        }

        override func visit(_ coverage: RBCoverage.Primitive) { receive(coverage) }
        override func visit(_ coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>) { receive(coverage) }

        private func receive<Value: RBClipCoverageValue>(_ coverage: Value) {
            let command = GraphicsContext.DrawingClip(transform: transform, contents: source.command.contents)
            result = GenericClip(heap: heap, coverage: coverage, transform: transform,
                                 alpha: source.alpha, mode: mode, command: command)
        }
    }
}
