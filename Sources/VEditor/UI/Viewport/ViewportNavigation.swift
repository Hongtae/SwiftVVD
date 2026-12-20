//
//  File: ViewportNavigation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VUI

/// Lives with one image. Contacts are interpreted in local points, even
/// when dragging beyond an edge or rendering at a reduced resolution.
struct ViewportNavigation {
    private typealias Event = SpatialEventCollection.Event

    private enum Interaction {
        case idle
        case drag(Event.ID)
        case pinch(Pinch)
        case waitingForRelease
    }

    private struct Pinch {
        let first: Event.ID
        let second: Event.ID
        let center: CGPoint
        let distance: CGFloat
        let camera: ViewportCamera

        init(_ a: Event, _ b: Event, camera: ViewportCamera) {
            first = a.id
            second = b.id
            center = CGPoint(x: (a.location.x + b.location.x) * 0.5,
                             y: (a.location.y + b.location.y) * 0.5)
            distance = hypot(a.location.x - b.location.x, a.location.y - b.location.y)
            self.camera = camera
        }
    }

    private(set) var camera: ViewportCamera
    private var interaction = Interaction.idle
    private var previous: SpatialEventCollection?

    init(camera: ViewportCamera = ViewportCamera()) {
        self.camera = camera
    }

    mutating func cancel() {
        interaction = .idle
        previous = nil
    }

    /// A snapshot includes the last sample of every other live contact.
    /// Consume a wheel sample once, and give a drag to its original button.
    mutating func handle(_ events: SpatialEventCollection,
                         in size: ViewportSize,
                         displayScale: CGFloat) {
        let contacts = events.filter { $0.phase == .active && $0.kind == .touch }
        switch interaction {
        case .idle:
            if let touch = contacts.first {
                interaction = .drag(touch.id)
            } else if let drag = events.first(where: {
                $0.phase == .active && ($0.pointer?.button == .secondary || $0.pointer?.button == .middle)
            }) {
                interaction = .drag(drag.id)
            }
        case .drag(let id):
            if let event = events[id] {
                if event.phase != .cancelled, let start = previous?[id]?.location,
                   start != event.location, event.kind != .touch || contacts.count < 2 {
                    if event.pointer?.button == .middle {
                        camera.pan(from: start, to: event.location, in: size)
                    } else {
                        let delta = CGSize(width: event.location.x - start.x,
                                           height: event.location.y - start.y)
                        camera.orbit(by: delta, in: size)
                    }
                }
                if event.phase != .active { interaction = .idle }
            } else {
                interaction = .idle
            }
        case .pinch(let start):
            if let a = events[start.first], let b = events[start.second],
               a.phase != .cancelled, b.phase != .cancelled {
                let current = Pinch(a, b, camera: camera)
                if start.distance < 1 {
                    interaction = .pinch(current)
                } else if current.distance >= 1 {
                    camera = start.camera
                    camera.pan(from: start.center,
                               to: current.center,
                               in: size,
                               magnification: Double(current.distance / start.distance))
                }
                if a.phase != .active || b.phase != .active {
                    interaction = .waitingForRelease
                }
            } else {
                interaction = .waitingForRelease
            }
        case .waitingForRelease:
            break
        }

        if case let .drag(id) = interaction, contacts.count >= 2,
           let first = events[id], first.kind == .touch,
           let second = contacts.first(where: { $0.id != id }) {
            interaction = .pinch(Pinch(first, second, camera: camera))
        }
        if contacts.isEmpty {
            if case .waitingForRelease = interaction { interaction = .idle }
            for event in events where event.phase != .cancelled {
                if let scroll = event.scroll, scroll.delta.y != 0, event != previous?[event.id] {
                    zoom(scroll, displayScale: displayScale)
                }
            }
        }
        previous = events.contains(where: { $0.phase == .active }) ? events : nil
    }

    private mutating func zoom(_ scroll: Event.ScrollInfo, displayScale: CGFloat) {
        let delta = Double(scroll.delta.y)
        let steps: Double
        switch scroll.unit {
        case .scaledWheelTicks: steps = delta * Double(displayScale) / 120
        case .lines: steps = delta
        case .points, .platform: steps = delta / 24
        }
        guard steps.isFinite else { return }
        camera.zoom(by: pow(1.12, min(max(steps, -12), 12)))
    }
}
