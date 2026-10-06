//
//  File: RBDisplayListTransform.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBDisplayListTransform: NSObject, NSCopying {
    private struct Replacement {
        let from: RecordedColor
        let to: RecordedColor
    }
    private var replacements: [Replacement] = []

    func addColorReplacement(from: SIMD4<Float>, to: SIMD4<Float>, colorSpace: RBColorSpace) {
        precondition((0..<4).allSatisfy { to[$0] != -32768 },
            "Replacement-side wildcard channels are not implemented.")
        replacements.append(Replacement(from: RecordedColor(from, colorSpace: colorSpace),
                                        to: RecordedColor(to, colorSpace: colorSpace)))
    }

    func removeAll() { replacements.removeAll() }

    func copy(with zone: NSZone? = nil) -> Any {
        let copy = RBDisplayListTransform()
        copy.replacements = replacements
        return copy
    }

    private func applying(to source: RBDisplayList.Item, using builder: RBDisplayList.Builder,
                          copyingStylesWith transform: RBDisplayList.CachedTransform) -> RBDisplayList.Item {
        let item = source.copy(using: builder)
        apply(to: item, using: builder, copyingStylesWith: transform)
        return item
    }

    private func apply(to item: RBDisplayList.Item, using builder: RBDisplayList.Builder,
                       copyingStylesWith transform: RBDisplayList.CachedTransform) {
        item.state.style = transform.transformStyle(item.state.style)
        if let item = item as? RBDisplayList.LayerItem, let layer = item.layer {
            for child in layer.items {
                apply(to: child, using: builder, copyingStylesWith: transform)
            }
            layer.invalidateBounds()
        } else if case let .layer(contents, frame) = item.contents {
            item.contents = .layer(RBLayerExecutionView(taking: contents.items.map {
                applying(to: $0, using: builder, copyingStylesWith: transform)
            }, profile: contents.profile), frame: frame)
        } else if var color = item.color {
            var changed = false
            for replacement in replacements where replacement.from.matches(color) {
                var next = replacement.to
                if replacement.from.components.w == -32768 {
                    next.components.w = Float(Float16(color.components.w * next.components.w))
                }
                color = next
                changed = true
            }
            if changed {
                item.color = color
                item.replaceShading(.color(Color(color.resolved)))
            }
        }
    }

    func copyApplyingToDisplayList(_ contents: any RBDisplayListContents) -> any RBDisplayListContents {
        let items = recordedItems(in: contents)
        for item in items { item.requireColorOperations() }
        if items.isEmpty { return RBEmptyDisplayListContents() }
        let builder = RBDisplayList.Builder()
        let transform = RBDisplayList.CachedTransform(builder: builder)
        let copied = items.map {
            applying(to: $0, using: builder, copyingStylesWith: transform)
        }
        return RBMovedDisplayListContents(contents: builder.moveContents(taking: copied))
    }
}
