//
//  File: RBHeap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Arena objects destroy their initialized fields at Heap retirement, independently
// of any Swift references that still identify the object wrapper.
protocol RBHeapObject: AnyObject {
    func registerHeapObject(in heap: RBHeap.Storage)
    func destroyHeapObject()
}

struct RBHeap {
    struct Entry {
        enum Kind: UInt {
            case allocation = 0
            case object = 1
            case resource = 2
        }

        let value: UnsafeMutableRawPointer
        let link: UInt

        var next: UnsafeMutablePointer<Entry>? {
            UnsafeMutablePointer<Entry>(bitPattern: link & ~3)
        }

        var kind: Kind { Kind(rawValue: link & 3)! }
    }

    private(set) var head: UnsafeMutablePointer<Entry>?
    private(set) var current: UnsafeMutableRawPointer?
    private(set) var end: UnsafeMutableRawPointer?

    var entryCount: Int {
        var count = 0
        var entry = head
        while let node = entry {
            count += 1
            entry = node.pointee.next
        }
        return count
    }

    mutating func addEntry(kind: Entry.Kind, value: UnsafeMutableRawPointer?, retaining: Bool) {
        guard let value else { return }
        if kind == .resource {
            var entry = head
            for _ in 0..<8 {
                guard let node = entry else { break }
                if node.pointee.value == value {
                    if !retaining { Unmanaged<AnyObject>.fromOpaque(value).release() }
                    return
                }
                entry = node.pointee.next
            }
            if retaining { _ = Unmanaged<AnyObject>.fromOpaque(value).retain() }
        } else {
            precondition(!retaining, "Only resource entries accept a retaining reference.")
        }
        let node = allocate(byteCount: MemoryLayout<Entry>.stride, alignmentMask: 7)
            .bindMemory(to: Entry.self, capacity: 1)
        node.initialize(to: Entry(value: value, link: UInt(bitPattern: head) | kind.rawValue))
        head = node
    }

    mutating func reset(buffer: UnsafeMutableRawPointer?, capacity: Int) {
        precondition(capacity >= 0 && (buffer != nil || capacity == 0))
        removeAllEntries()
        head = nil
        current = buffer
        end = buffer?.advanced(by: capacity)
    }

    mutating func allocate(byteCount: Int, alignmentMask: Int) -> UnsafeMutableRawPointer {
        validate(byteCount: byteCount, alignmentMask: alignmentMask)
        if let result = allocateExisting(byteCount: byteCount, alignmentMask: alignmentMask) {
            return result
        }
        return allocateSlow(byteCount: byteCount, alignmentMask: alignmentMask)
    }

    mutating func allocateSlow(byteCount: Int, alignmentMask: Int) -> UnsafeMutableRawPointer {
        validate(byteCount: byteCount, alignmentMask: alignmentMask)
        if byteCount + alignmentMask < 2026 {
            if let result = allocateExisting(byteCount: byteCount, alignmentMask: alignmentMask) {
                return result
            }
            let block = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
            current = block
            end = block.advanced(by: 4096)
            let node = allocateExisting(byteCount: MemoryLayout<Entry>.stride, alignmentMask: 7)!
                .bindMemory(to: Entry.self, capacity: 1)
            node.initialize(to: Entry(value: block, link: UInt(bitPattern: head)))
            head = node
            return allocateExisting(byteCount: byteCount, alignmentMask: alignmentMask)!
        }

        let allocation = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        let node = allocate(byteCount: MemoryLayout<Entry>.stride, alignmentMask: 7)
            .bindMemory(to: Entry.self, capacity: 1)
        node.initialize(to: Entry(value: allocation, link: UInt(bitPattern: head)))
        head = node
        return allocation
    }

    private func validate(byteCount: Int, alignmentMask: Int) {
        precondition(byteCount > 0 && byteCount <= Int.max - 15)
        precondition(alignmentMask >= 0 && alignmentMask <= 15)
        precondition(alignmentMask & (alignmentMask + 1) == 0)
    }

    private mutating func allocateExisting(byteCount: Int, alignmentMask: Int) -> UnsafeMutableRawPointer? {
        guard let current, let end else { return nil }
        let aligned = (UInt(bitPattern: current) + UInt(alignmentMask)) & ~UInt(alignmentMask)
        let limit = UInt(bitPattern: end)
        guard aligned <= limit && UInt(byteCount) <= limit - aligned else { return nil }
        let result = UnsafeMutableRawPointer(bitPattern: aligned)!
        self.current = result.advanced(by: byteCount)
        return result
    }

    // Object entries consume one constructor-owned reference; resource entries
    // retain or consume an incoming reference at registration. Arena objects
    // destroy their fields before the Heap releases its wrapper reference.
    // Save each next link before cleanup can retire its backing page.
    mutating func removeAllEntries() {
        var entry = head
        while let node = entry {
            let value = node.pointee
            entry = value.next
            node.deinitialize(count: 1)
            switch value.kind {
            case .allocation: value.value.deallocate()
            case .object:
                let object = Unmanaged<AnyObject>.fromOpaque(value.value)
                (object.takeUnretainedValue() as? RBHeapObject)?.destroyHeapObject()
                object.release()
            case .resource:
                Unmanaged<AnyObject>.fromOpaque(value.value).release()
            }
        }
    }

    // Stable inline bytes and the allocation cursor share one Swift allocation.
    // Task payload owners can lease this storage and destroy their own values.
    // Registered object payloads instead retire with the Heap and must not hold
    // a storage lease, which would form a cycle through their object entry.
    final class Storage: ManagedBuffer<RBHeap, UInt8> {
        static func make(inlineCapacity: Int) -> Storage {
            precondition(inlineCapacity >= 0)
            let storage = create(minimumCapacity: inlineCapacity) { _ in RBHeap() } as! Storage
            storage.withUnsafeMutablePointers { heap, bytes in
                heap.pointee.reset(buffer: UnsafeMutableRawPointer(bytes), capacity: inlineCapacity)
            }
            return storage
        }

        func emplace<Value>(_ value: Value) -> UnsafeMutablePointer<Value> {
            let pointer = withUnsafeMutablePointerToHeader { heap in
                heap.pointee.allocate(byteCount: MemoryLayout<Value>.stride,
                                      alignmentMask: MemoryLayout<Value>.alignment - 1)
            }.bindMemory(to: Value.self, capacity: 1)
            pointer.initialize(to: value)
            return pointer
        }

        func ownObject(_ object: AnyObject) {
            (object as? RBHeapObject)?.registerHeapObject(in: self)
            let value = Unmanaged.passRetained(object).toOpaque()
            withUnsafeMutablePointerToHeader {
                $0.pointee.addEntry(kind: .object, value: value, retaining: false)
            }
        }

        func ownResource(_ object: AnyObject) {
            let value = Unmanaged.passUnretained(object).toOpaque()
            withUnsafeMutablePointerToHeader {
                $0.pointee.addEntry(kind: .resource, value: value, retaining: true)
            }
        }

        deinit {
            withUnsafeMutablePointerToHeader { $0.pointee.removeAllEntries() }
        }
    }
}
