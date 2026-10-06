//
//  File: Path+Bounds.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension Path.PathBox {
    var boundingRect: CGRect {
        if let direct = data.directPrimitiveBounds { return direct }
        if let cached = cachedBounds.withLock({ $0 }) { return cached }
        let result: CGRect
        if let shape = RBPathShapeBounds(data) {
            let rect = shape.rect
            result = CGRect(x: Double(Float(rect.origin.x)), y: Double(Float(rect.origin.y)),
                            width: Double(Float(rect.size.width)), height: Double(Float(rect.size.height)))
        } else {
            var consumer = RBPathBoundingRect()
            RBPathMapper.apply(data.commands) { consumer.append($0) }
            result = consumer.rect
        }
        return cachedBounds.withLock {
            if let cached = $0 { return cached }
            $0 = result
            return result
        }
    }
}
