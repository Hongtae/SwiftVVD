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
            if let context = path.context {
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

    private static let bufferCallbacks = Callbacks()
    private static let storageCallbacks = Callbacks()
    private(set) var context: Path.PathBox?
    private let storage: UnsafePointer<Path.PathData>?
    private(set) var callbacks: Callbacks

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
            defer { count += 1 }
            switch (count, command) {
            case (0, .element(.move)), (1, .element(.line)): return true
            default: return false
            }
        }
        return complete && count == 2
    }

    var boundingRect: CGRect {
        if callbacks.depth == 0, let context { return context.boundingRect }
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
