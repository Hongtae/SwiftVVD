//
//  File: RBCustomShader+Library.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

extension RBCustomShader {
    private static let identifiers = Atomic<UInt32>(0)

    fileprivate static func nextIdentifier() -> UInt32 {
        identifiers.wrappingAdd(1, ordering: .relaxed).newValue
    }

    final class Library: @unchecked Sendable {
        // The adapter retains the portable source independently of the
        // public wrapper. Prepared functions belong to the logical device.
        let backend: ShaderLibrary.Storage
        let identifier: UInt32
        fileprivate let lock = NSLock()
        private let references = Atomic<UInt32>(1)
        private var functions: [[UInt16]: Function] = [:]
        private struct Observer {
            let identifier: ObjectIdentifier
            weak var context: AnyObject?
            let callback: @Sendable (Library, AnyObject) -> Void
        }
        private var observers: [Observer] = []

        init(source: ShaderLibrary.Storage.Source) {
            backend = ShaderLibrary.Storage(source: source)
            identifier = RBCustomShader.nextIdentifier()
        }

        var referenceCount: UInt32 { references.load(ordering: .relaxed) }

        fileprivate func retain() {
            precondition(references.wrappingAdd(1, ordering: .relaxed).oldValue > 0)
        }

        func retainForDeferredError() -> Bool {
            var count = references.load(ordering: .relaxed)
            while count > 0 {
                let result = references.compareExchange(expected: count, desired: count + 1,
                    ordering: .acquiringAndReleasing)
                if result.exchanged { return true }
                count = result.original
            }
            return false
        }

        func addObserver(_ context: AnyObject,
                         callback: @escaping @Sendable (Library, AnyObject) -> Void) {
            lock.lock()
            observers.append(Observer(identifier: ObjectIdentifier(context),
                                      context: context, callback: callback))
            lock.unlock()
        }

        func removeObserver(_ context: AnyObject) {
            lock.lock()
            if let index = observers.firstIndex(where: { $0.identifier == ObjectIdentifier(context) }) {
                observers.swapAt(index, observers.count - 1)
                observers.removeLast()
            }
            lock.unlock()
        }

        var observerCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return observers.count
        }

        func logError(_ error: any Error) {
            Log.error("Custom shader error: \(error.localizedDescription)")
        }

        func release() {
            let previous = references.wrappingSubtract(1, ordering: .acquiringAndReleasing).oldValue
            precondition(previous > 0)
            if previous == 1 {
                DispatchQueue.global().async { self.finalize() }
            }
        }

        // The returned function carries one external reference. Its allocation
        // remains in this table after the last external reference is released.
        func internFunction(_ name: String) -> Function {
            lock.lock()
            defer { lock.unlock() }
            precondition(referenceCount > 0)
            let key = Array(name.utf16)
            if let function = functions[key] {
                if function.activeLibrary == nil {
                    retain()
                    function.activeLibrary = self
                }
                function.references += 1
                return function
            }
            let function = Function(library: self, name: name)
            functions[key] = function
            return function
        }

        private func finalize() {
            precondition(referenceCount == 0)
            lock.lock()
            let callbacks = observers.compactMap { observer in
                observer.context.map { (context: $0, callback: observer.callback) }
            }
            for pending in callbacks { pending.callback(self, pending.context) }
            observers.removeAll()
            lock.unlock()
            // No public wrapper or active Function remains. Keep the Library
            // allocation alive until all inactive table entries are destroyed.
            withExtendedLifetime(callbacks) {
                precondition(functions.values.allSatisfy { $0.references == 0 && $0.activeLibrary == nil })
                functions.removeAll()
            }
        }
    }

    final class Function: @unchecked Sendable {
        unowned let library: Library
        let name: String
        let identifier: UInt32
        fileprivate var references: UInt32 = 1
        fileprivate var activeLibrary: Library?

        fileprivate init(library: Library, name: String) {
            self.library = library
            self.name = name
            identifier = RBCustomShader.nextIdentifier()
            activeLibrary = library
            library.retain()
        }

        var referenceCount: UInt32 {
            library.lock.lock()
            defer { library.lock.unlock() }
            return references
        }

        func function(in frame: RBRenderFrame, closure: Closure, usage: Shader.UsageType) throws -> RBFunction {
            precondition(closure.function === self)
            let device = frame.device
            return try device.queue.sync {
                try function(on: device, closure: closure, usage: usage)
            }
        }

        func function(on device: RBDevice.Device, closure: Closure, usage: Shader.UsageType) throws -> RBFunction {
            dispatchPrecondition(condition: .onQueue(device.queue))
            precondition(closure.function === self)
            guard let prepared = device.functionLibrary(library, name: name, usage: usage) else {
                throw RBShaderError.unknownFunction(name)
            }
            return try prepared.function(closure, usage: usage)
        }

        func retain() {
            library.lock.lock()
            defer { library.lock.unlock() }
            precondition(references > 0 && activeLibrary != nil)
            references += 1
        }

        func release() {
            let library = library
            library.lock.lock()
            precondition(references > 0)
            references -= 1
            let lease: Library?
            if references == 0 {
                lease = activeLibrary
                activeLibrary = nil
            } else {
                lease = nil
            }
            library.lock.unlock()
            // Library finalization may destroy the table and this Function.
            // Release the active lease only after leaving the table lock.
            lease?.release()
        }
    }
}
