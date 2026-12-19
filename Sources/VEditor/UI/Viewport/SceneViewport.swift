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
                        Text("Preparing grid…")
                            .foregroundColor(.white)
                    case .image(let texture):
                        Image(decorative: texture, scale: 1)
                            .resizable()
                            .interpolation(.low)
                    case .failed(let message):
                        Text("Could not draw grid. \(message)")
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
                    session = Session(context: context, size: size)
                }
            }
            .gesture(SpatialEventGesture(including: [.contacts, .scroll])
                .onChanged(handle)
                .onEnded(handle))

            HStack(spacing: 12) {
                Text("Perspective")
                    .font(.system(.caption, weight: .semibold))
                Text("10 × 10 grid")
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
        private var navigation = ViewportNavigation()

        init(context: GraphicsDeviceContext, size: ViewportSize) {
            self.surface = ViewportSurface(context: context)
            self.size = size
            surface.request(camera: navigation.camera, size: size)
        }

        func resize(to size: ViewportSize) {
            guard size != self.size else { return }
            self.size = size
            navigation.cancel()
            surface.request(camera: navigation.camera, size: size)
        }

        func handle(_ events: SpatialEventCollection, displayScale: CGFloat) {
            let previous = navigation.camera
            navigation.handle(events, in: size, displayScale: displayScale)
            if navigation.camera != previous {
                surface.request(camera: navigation.camera, size: size)
            }
        }

        func reset() {
            navigation = ViewportNavigation()
            surface.request(camera: navigation.camera, size: size)
        }
    }
}
