//
//  File: RBPath.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

// A path view retains its source, while its callbacks select how that source is
// read. Nested views share the complete buffer; they do not materialize geometry.
struct RBPath {
    class Callbacks: @unchecked Sendable {
        fileprivate init() {}
        fileprivate var depth: Int { 0 }

        fileprivate func apply(_ path: RBPath, _ body: (Path.PathData.Command) -> Bool) -> Bool {
            if let context = path.context as? Path.PathBox {
                return context.data.applyCommands(atDepth: depth, body)
            }
            if let storage = path.storage {
                return storage.pointee.applyCommands(atDepth: depth, body)
            }
            return true
        }
    }

    final class NestedCallbacks: Callbacks, @unchecked Sendable {
        let base: Callbacks
        override var depth: Int { selectedDepth }
        private let selectedDepth: Int

        private struct Key: Hashable {
            let base: ObjectIdentifier
            let depth: Int
        }
        private static let tables = Mutex<[Key: NestedCallbacks]>([:])

        private init(base: Callbacks, depth: Int) {
            self.base = base
            selectedDepth = depth
        }

        static func get(base: Callbacks, depth: Int) -> NestedCallbacks {
            precondition(!(base is NestedCallbacks) && depth > 0)
            let key = Key(base: ObjectIdentifier(base), depth: depth)
            return tables.withLock {
                if let value = $0[key] { return value }
                let value = NestedCallbacks(base: base, depth: depth)
                $0[key] = value
                return value
            }
        }
    }

    protocol SingleElementArguments {
        var command: Path.PathData.Command { get }
    }

    struct RectArgs: SingleElementArguments {
        let rect: CGRect
        var command: Path.PathData.Command {
            .primitive(kind: 5,
                       arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height],
                       matrix: nil)
        }
    }

    struct EllipseArgs: SingleElementArguments {
        let rect: CGRect
        var command: Path.PathData.Command {
            .primitive(kind: 7,
                       arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height],
                       matrix: nil)
        }
    }

    struct RoundedRectArgs: SingleElementArguments {
        let rect: CGRect
        let cornerSize: CGSize
        let continuous: Bool

        var command: Path.PathData.Command {
            .primitive(kind: continuous ? 9 : 8,
                       arguments: [rect.origin.x, rect.origin.y, rect.size.width,
                                   rect.size.height, cornerSize.width, cornerSize.height],
                       matrix: nil)
        }
    }

    enum SingleElementPath<Arguments: SingleElementArguments> {
        final class Info {
            let arguments: Arguments
            init(_ arguments: Arguments) { self.arguments = arguments }
        }

        final class ElementCallbacks: Callbacks, @unchecked Sendable {
            override func apply(_ path: RBPath, _ body: (Path.PathData.Command) -> Bool) -> Bool {
                guard let context = path.context as? Info else { return true }
                return body(context.arguments.command)
            }
        }

        static var callbacks: Callbacks {
            singleElementCallbacks.withLock {
                let key = ObjectIdentifier(Arguments.self)
                if let value = $0[key] { return value }
                let value = ElementCallbacks()
                $0[key] = value
                return value
            }
        }
    }

    private static let singleElementCallbacks = Mutex<[ObjectIdentifier: Callbacks]>([:])

    static func rect(_ rect: CGRect) -> Self {
        if rect.isNull { return Self(context: nil, callbacks: emptyCallbacks) }
        let context = SingleElementPath<RectArgs>.Info(RectArgs(rect: rect))
        return Self(context: context, callbacks: SingleElementPath<RectArgs>.callbacks)
    }

    static func ellipse(_ rect: CGRect) -> Self {
        if rect.isNull { return Self(context: nil, callbacks: emptyCallbacks) }
        let context = SingleElementPath<EllipseArgs>.Info(EllipseArgs(rect: rect))
        return Self(context: context, callbacks: SingleElementPath<EllipseArgs>.callbacks)
    }

    // The retained rounded family receives nonzero corner arguments. Zero
    // radii have already selected rectangle storage before this constructor.
    static func roundedRectElement(_ rect: CGRect, cornerSize: CGSize, continuous: Bool) -> Self {
        precondition(cornerSize != .zero)
        if rect.isNull { return Self(context: nil, callbacks: emptyCallbacks) }
        let arguments = RoundedRectArgs(rect: rect, cornerSize: cornerSize, continuous: continuous)
        let context = SingleElementPath<RoundedRectArgs>.Info(arguments)
        return Self(context: context, callbacks: SingleElementPath<RoundedRectArgs>.callbacks)
    }

    private static let emptyCallbacks = Callbacks()
    private static let bufferCallbacks = Callbacks()
    private static let storageCallbacks = Callbacks()
    private(set) var context: AnyObject?
    private let storage: UnsafePointer<Path.PathData>?
    private(set) var callbacks: Callbacks

    private init(context: AnyObject?, callbacks: Callbacks) {
        self.context = context
        storage = nil
        self.callbacks = callbacks
    }

    init(_ context: Path.PathBox) {
        self.context = context
        storage = nil
        callbacks = Self.bufferCallbacks
    }

    // The borrowed storage and all derived views must stay within this call.
    static func withStorage<Result>(_ data: Path.PathData,
                                    _ body: (RBPath) throws -> Result) rethrows -> Result {
        try withUnsafePointer(to: data) { storage in
            try body(RBPath(storage: storage))
        }
    }

    private init(storage: UnsafePointer<Path.PathData>) {
        context = nil
        self.storage = storage
        callbacks = Self.storageCallbacks
    }

    func nested() -> Self {
        var result = self
        if let nested = callbacks as? NestedCallbacks {
            result.callbacks = NestedCallbacks.get(base: nested.base, depth: nested.depth + 1)
        } else {
            result.callbacks = NestedCallbacks.get(base: callbacks, depth: 1)
        }
        return result
    }

    mutating func release() {
        precondition(storage == nil, "A borrowed path has no owned context to release.")
        context = nil
    }

    @discardableResult
    func applyCommands(_ body: (Path.PathData.Command) -> Bool) -> Bool {
        callbacks.apply(self, body)
    }

    var singleCommand: Path.PathData.Command? {
        var first: Path.PathData.Command?
        var depth = 0
        var count = 0
        var openPoint = false
        applyCommands { command in
            if first == nil { first = command }
            switch command {
            case .pushAffine, .pushStroke:
                if depth == 0 {
                    count += 1
                    openPoint = true
                }
                depth += 1
            case .pop: depth -= 1
            case .element(let element) where depth == 0:
                if case .closeSubpath = element {
                    if openPoint {
                        count += 1
                        openPoint = false
                    }
                } else {
                    count += 1
                    openPoint = true
                }
            case .primitive where depth == 0: count += 1
            default: break
            }
            return count <= 1
        }
        return count == 1 ? first : nil
    }

    var isSingleLine: Bool {
        var count = 0
        let complete = applyCommands { command in
            switch command {
            case .element(.move) where count <= 1:
                // Until a segment starts, a move replaces the pending
                // start. A move after the line starts a second contour.
                count = 1
            case .element(.line) where count == 1:
                count = 2
            default:
                return false
            }
            return true
        }
        return complete && count == 2
    }

    var boundingRect: CGRect {
        if callbacks.depth == 0, let context = context as? Path.PathBox { return context.boundingRect }
        var consumer = RBPathBoundingRect()
        forEach { consumer.append($0) }
        return consumer.rect
    }

    func map(to consumer: any RBPathConsumer, transform: CGAffineTransform? = nil) {
        let destination: any RBPathConsumer = transform.map {
            RBPathAffineTransformer(matrix: $0, destination: consumer)
        } ?? consumer
        let mapper = RBPathMapper(destination: destination)
        _ = callbacks.apply(self) {
            mapper.append($0)
            return true
        }
        mapper.finish()
    }

    func forEach(_ body: (Path.Element) -> Void) {
        withoutActuallyEscaping(body) {
            map(to: RBPathElementConsumer($0))
        }
    }
}
