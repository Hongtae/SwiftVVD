//
//  File: DynamicPropertyCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization

// Independent window graphs can discover the same modifier concurrently.
struct DynamicPropertyCache {
    struct Fields: Sendable {
        // Only immutable reflection metadata crosses windows. Each graph
        // installs and updates the property instances in its own buffer.
        struct Entry: @unchecked Sendable {
            let offset: Int
            let type: any DynamicProperty.Type
        }
        let entries: [Entry]
        var isEmpty: Bool { entries.isEmpty }
    }

    private static let cache = Mutex<[ObjectIdentifier: Fields]>([:])

    static func fields(of type: Any.Type) -> Fields {
        let key = ObjectIdentifier(type)
        if let cached = cache.withLock({ $0[key] }) { return cached }

        // Reflect outside the lock. Concurrent misses produce the same
        // immutable layout, so either result can populate the cache.
        var entries: [Fields.Entry] = []
        _forEachField(of: type) { _, offset, fieldType in
            if let dpType = fieldType as? any DynamicProperty.Type {
                entries.append(Fields.Entry(offset: offset, type: dpType))
            }
            return true
        }
        let result = Fields(entries: entries)
        cache.withLock { $0[key] = result }
        return result
    }
}
