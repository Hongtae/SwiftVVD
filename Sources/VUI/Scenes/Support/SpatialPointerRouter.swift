//
//  File: SpatialPointerRouter.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

/// Routes only the hover and wheel streams requested by a spatial gesture.
/// Contact capture stays with the window. Each stream uses the normal
/// gesture graph for location conversion, callbacks, and cancellation.
final class SpatialPointerRouter {
    private struct Stream {
        let id: EventID
        let binding: EventBinding
        var sample: SpatialPointerEvent
    }

    private unowned let host: WindowController
    private var hovers: [Int: Stream] = [:]
    private var scrolls: [Int: Stream] = [:]

    init(host: WindowController) {
        self.host = host
    }

    func reset(at time: Time) {
        let activeHovers = hovers
        let activeScrolls = scrolls
        hovers.removeAll()
        scrolls.removeAll()
        for stream in activeHovers.values {
            finish(stream, phase: .failed, at: time)
        }
        for stream in activeScrolls.values {
            finish(stream, phase: .failed, at: time)
        }
    }

    func endHover(deviceID: Int, at time: Time) {
        if let stream = hovers.removeValue(forKey: deviceID) {
            finish(stream, phase: .ended, at: time)
        }
    }

    func hover(
        _ hover: HoverEvent,
        pointer: SpatialEventCollection.Event.PointerInfo,
        over hit: ResponderNode?
    ) {
        let deviceID = pointer.deviceID
        let time = hover.timestamp
        let point = hover.globalLocation
        let canHover = pointer.pressedButtonNumbers.isEmpty && scrolls[deviceID] == nil
        let binding = canHover
            ? host.gestureEnvironment.spatialBinding(from: hit, including: .hover)
            : nil
        if let previous = hovers[deviceID], previous.binding != binding {
            hovers[deviceID] = nil
            finish(previous, phase: .ended, at: time, location: point)
        }
        guard let binding else { return }
        let previous = hovers[deviceID]
        let event = SpatialPointerEvent(
            timestamp: time,
            phase: previous == nil ? .began : .active,
            binding: binding,
            location: point,
            globalLocation: point,
            modifiers: hover.modifiers,
            pointer: pointer,
            scroll: nil
        )
        let stream = Stream(id: previous?.id ?? nextID(), binding: binding, sample: event)
        hovers[deviceID] = stream
        send(stream)
    }

    func scroll(
        at point: CGPoint,
        delta: CGPoint,
        sample: PlatformMouseEvent?,
        time: Time
    ) -> Bool {
        let deviceID = sample?.deviceID ?? 0
        let device = sample?.device ?? .genericMouse
        let data = sample?.scrollData
        // Some hosts report a direct end and a momentum begin in one event.
        // The displacement belongs to that single sample.
        let rawPhase = data?.nativeMomentumPhase ?? data?.phase
        let previous = scrolls[deviceID]
        if previous == nil && (rawPhase == .ended || rawPhase == .cancelled) {
            return false
        }

        let phase: EventPhase = switch rawPhase {
        case .ended: .ended
        case .cancelled: .failed
        default: previous == nil ? .began : .active
        }
        var event = SpatialPointerEvent(
            timestamp: time,
            phase: phase,
            binding: nil,
            location: point,
            globalLocation: point,
            modifiers: EventModifiers(platformFlags: sample?.modifiers ?? []),
            pointer: .init(deviceID: deviceID,
                           buttonNumber: nil,
                           pressedButtonNumbers: host.pressedButtons(device: device, id: deviceID),
                           delta: .zero,
                           clickCount: 0),
            scroll: .init(delta: delta, data: data)
        )
        guard let binding = previous?.binding ??
                host.gestureEnvironment.spatialBinding(for: event) else { return false }
        if rawPhase == .mayBegin { return true }
        endHover(deviceID: deviceID, at: time)
        event.binding = binding
        let stream = Stream(id: previous?.id ?? nextID(), binding: binding, sample: event)
        scrolls[deviceID] = phase.isTerminal || rawPhase == nil ? nil : stream
        send(stream)
        if rawPhase == nil {
            // Discrete wheels have no native end. Close the stream without
            // repeating its displacement.
            finish(stream, phase: .ended, at: time)
        }
        return true
    }

    private func nextID() -> EventID {
        EventID(type: SpatialPointerEvent.self, serial: host.nextEventSerial())
    }

    private func finish(
        _ stream: Stream,
        phase: EventPhase,
        at time: Time,
        location: CGPoint? = nil
    ) {
        var stream = stream
        stream.sample.timestamp = time
        stream.sample.phase = phase
        if let location {
            stream.sample.location = location
            stream.sample.globalLocation = location
        }
        let pointer = stream.sample.pointer
        stream.sample.pointer = .init(deviceID: pointer.deviceID,
                                      buttonNumber: nil,
                                      pressedButtonNumbers: phase == .failed ? [] : pointer.pressedButtonNumbers,
                                      delta: .zero,
                                      clickCount: 0)
        stream.sample.scroll = stream.sample.scroll?.withoutDisplacement
        send(stream)
    }

    private func send(_ stream: Stream) {
        _ = host.gestureEnvironment.send([stream.id: stream.sample], at: stream.sample.timestamp)
    }
}
