//
//  File: ViewportNode.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

enum ViewportShading: Hashable, Sendable {
    case lit
    case unlit
}

/// Compose editor tools and scene renderers without loading resources in a view.
protocol ViewportNode: Sendable {
    var viewportGroup: ViewportGroup { get }
}

extension ViewportNode {
    func scale(_ x: Double, _ y: Double, _ z: Double) -> ViewportGroup {
        transformed(by: .identity.scaled(x: x, y: y, z: z))
    }

    func translate(_ x: Double, _ y: Double, _ z: Double) -> ViewportGroup {
        transformed(by: .identity.translated(x: x, y: y, z: z))
    }

    func transformed(by transform: AffineTransform3) -> ViewportGroup {
        var group = viewportGroup
        for index in group.items.indices {
            group.items[index].transform.concatenate(transform)
        }
        return group
    }
}

/// A value describes what to draw. Only the render worker creates and uses
/// the corresponding drawable, which can hold non-Sendable engine objects.
protocol ViewportRenderer: ViewportNode, Hashable {
    var label: String { get }
    var needsDepth: Bool { get }
    var supportsShading: Bool { get }
    func makeDrawable(in context: ViewportRenderContext) throws -> any ViewportDrawable
}

extension ViewportRenderer {
    var viewportGroup: ViewportGroup {
        ViewportGroup(items: [.init(renderer: self)])
    }

    var needsDepth: Bool { true }
    var supportsShading: Bool { false }
    var key: AnyHashable { AnyHashable(self) }
}

protocol ViewportDrawable {
    var bounds: AABB { get }
    func draw(encoder: RenderCommandEncoder, scene: SceneState,
              size: ViewportSize, shading: ViewportShading) throws
}

extension ViewportDrawable {
    // Editor guides do not affect the framing of scene content.
    var bounds: AABB { .null }
}

/// Keep one placement per leaf. Nested groups apply child transforms first,
/// without copying a renderer's own scene graph into the editor.
struct ViewportGroup: ViewportNode, Equatable {
    struct Item: Equatable, Sendable {
        let renderer: any ViewportRenderer
        var transform: AffineTransform3 = .identity

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.transform == rhs.transform && lhs.renderer.key == rhs.renderer.key
        }
    }

    fileprivate(set) var items: [Item]
    var viewportGroup: Self { self }
    var supportsShading: Bool { items.contains { $0.renderer.supportsShading } }
    var label: String {
        if items.count == 1 { return items[0].renderer.label }
        return "\(items.count) renderers"
    }

    init(@ViewportBuilder content: () -> ViewportGroup) {
        self = content()
    }

    fileprivate init(items: [Item]) {
        self.items = items
    }
}

@resultBuilder
enum ViewportBuilder {
    static func buildExpression(_ node: some ViewportNode) -> ViewportGroup {
        node.viewportGroup
    }

    static func buildBlock(_ groups: ViewportGroup...) -> ViewportGroup {
        buildArray(groups)
    }

    static func buildArray(_ groups: [ViewportGroup]) -> ViewportGroup {
        ViewportGroup(items: groups.flatMap(\.items))
    }

    static func buildOptional(_ group: ViewportGroup?) -> ViewportGroup {
        group ?? ViewportGroup(items: [])
    }

    static func buildEither(first group: ViewportGroup) -> ViewportGroup { group }
    static func buildEither(second group: ViewportGroup) -> ViewportGroup { group }
}
