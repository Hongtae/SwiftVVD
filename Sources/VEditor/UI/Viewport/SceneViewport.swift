//
//  File: SceneViewport.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import class VVD.GraphicsDeviceContext
import VUI

struct SceneViewport: View {
    @Environment(\.graphicsDeviceContext) private var context
    @Environment(\.displayScale) private var displayScale
    @State private var session: Session?
    @State private var shading: ViewportShading = .lit
    private let content: ViewportGroup

    init(@ViewportBuilder content: () -> ViewportGroup) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(red: 0.076, green: 0.096, blue: 0.129)
                if context == nil {
                    Text("Graphics device unavailable")
                        .foregroundColor(.white)
                } else if let session {
                    switch session.surface.output {
                    case .loading:
                        Text("Preparing viewport…")
                            .foregroundColor(.white)
                    case .image(let texture, _):
                        Image(decorative: texture, scale: 1)
                            .resizable()
                            .interpolation(.low)
                    case .failed(let message):
                        Text("Could not draw viewport. \(message)")
                            .foregroundColor(.white)
                            .padding(16)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onGeometryChange(for: ViewportSize?.self) { [displayScale] proxy in
                ViewportSize(points: proxy.size, displayScale: displayScale)
            } action: { size in
                guard let size, let context else {
                    session = nil
                    return
                }
                if let session {
                    session.resize(to: size)
                } else {
                    session = Session(context: context, size: size, content: content, shading: shading)
                }
            }
            .onChange(of: content) { _, group in
                session?.update(group)
            }
            .onChange(of: shading) { _, mode in
                session?.setShading(mode)
            }
            .gesture(SpatialEventGesture(including: [.contacts, .scroll])
                .onChanged(handle)
                .onEnded(handle))

            HStack(spacing: 12) {
                Text("Perspective")
                    .font(.system(.caption, weight: .semibold))
                if content.supportsShading {
                    ViewportShadingPicker(selection: $shading)
                }
                Text(content.label)
                    .font(.system(.caption))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Reset View") { session?.reset() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onDisappear { session = nil }
    }

    private func handle(_ events: SpatialEventCollection) {
        session?.handle(events, displayScale: displayScale)
    }

    // Only the view's event handlers mutate the camera. The render worker
    // gets a value snapshot, never a reference to the view's mutable state.
    private final class Session {
        let surface: ViewportSurface
        private var size: ViewportSize
        private var content: ViewportGroup
        private var shading: ViewportShading
        private var navigation: ViewportNavigation?

        init(context: GraphicsDeviceContext, size: ViewportSize, content: ViewportGroup,
             shading: ViewportShading) {
            self.surface = ViewportSurface(context: context)
            self.size = size
            self.content = content
            self.shading = shading
            request()
        }

        private func request() {
            surface.request(content, camera: navigation?.camera, size: size, shading: shading)
        }

        func setShading(_ mode: ViewportShading) {
            guard mode != shading else { return }
            shading = mode
            request()
        }

        func update(_ content: ViewportGroup) {
            guard content != self.content else { return }
            // Moving the subject must not also move the camera to follow it.
            if navigation == nil, case let .image(_, home) = surface.output {
                navigation = ViewportNavigation(camera: home)
            }
            self.content = content
            request()
        }

        func resize(to size: ViewportSize) {
            guard size != self.size else { return }
            self.size = size
            navigation?.cancel()
            request()
        }

        func handle(_ events: SpatialEventCollection, displayScale: CGFloat) {
            if navigation == nil {
                guard case let .image(_, home) = surface.output else { return }
                navigation = ViewportNavigation(camera: home)
            }
            let previous = navigation?.camera
            navigation?.handle(events, in: size, displayScale: displayScale)
            if navigation?.camera != previous {
                request()
            }
        }

        func reset() {
            navigation = nil
            request()
        }
    }
}

private struct ViewportShadingPicker: View {
    @Binding var selection: ViewportShading

    var body: some View {
        Picker(selection: $selection) {
            Text("Lit").tag(ViewportShading.lit)
            Text("Unlit").tag(ViewportShading.unlit)
        } label: {
            EmptyView()
        } currentValueLabel: {
            HStack(spacing: 4) {
                Text(selection == .lit ? "Lit" : "Unlit")
                    .font(.system(.caption, weight: .medium))
                    .frame(width: 30, alignment: .leading)
                Image(systemName: "arrowtriangle.down.fill")
                    .resizable()
                    .frame(width: 13, height: 13)
            }
        }
        .pickerStyle(.menu)
    }
}
