//
//  File: SpatialEventGesture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
#if canImport(Spatial) && (os(macOS) || os(visionOS))
import Spatial
#endif

public enum Chirality: Hashable, Sendable {
    case left
    case right
}

/// A snapshot of the contacts belonging to one gesture.
public struct SpatialEventCollection: Collection, Equatable, ~Sendable {
    public struct Event: Identifiable, Hashable, ~Sendable {
        public struct ID: Hashable, ~Sendable {
            let value: Int
        }

        public enum Kind: Hashable, ~Sendable {
            case touch
            case directPinch
            case indirectPinch
            case pencil
            case pointer
        }

        public enum Phase: Hashable, ~Sendable {
            case active
            case ended
            case cancelled
        }

        public struct InputDevicePose: Hashable, ~Sendable {
            public var altitude: Angle
            public var azimuth: Angle
            #if canImport(Spatial) && (os(macOS) || os(visionOS))
            public var pose3D: Spatial.Pose3D = .identity
            #endif
        }

        public var id: ID
        public var timestamp: TimeInterval
        public var kind: Kind
        public var location: CGPoint
        public var phase: Phase
        public var modifierKeys: EventModifiers
        public var inputDevicePose: InputDevicePose?
        #if canImport(Spatial) && (os(macOS) || os(visionOS))
        public var selectionRay: Spatial.Ray3D?
        #endif
        public var chirality: Chirality?
        let details: Details?

        init(id: EventID, touch: TouchEvent) {
            self.id = ID(value: id.serial)
            details = touch.details
            timestamp = touch.timestamp.seconds
            location = touch.location
            modifierKeys = touch.modifiers
            switch touch.phase {
            case .began, .active: phase = .active
            case .ended: phase = .ended
            case .failed: phase = .cancelled
            }
            switch touch.touchType {
            case .direct, .indirect: kind = .touch
            case .pencil: kind = .pencil
            case .indirectPointer: kind = .pointer
            }
            if touch.touchType != .indirectPointer {
                inputDevicePose = InputDevicePose(altitude: touch.altitude,
                                                  azimuth: touch.azimuth)
            }
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(timestamp)
            hasher.combine(kind)
            hasher.combine(location.x)
            hasher.combine(location.y)
            hasher.combine(phase)
            hasher.combine(modifierKeys)
            if let inputDevicePose {
                hasher.combine(inputDevicePose.altitude)
                hasher.combine(inputDevicePose.azimuth)
            }
        }
    }

    private var events: [Event.ID: Event] = [:]

    init(_ touches: [EventID: TouchEvent]) {
        events.reserveCapacity(touches.count)
        for (id, touch) in touches {
            let event = Event(id: id, touch: touch)
            events[event.id] = event
        }
    }

    public subscript(index: Event.ID) -> Event? {
        events[index]
    }

    public struct Iterator: IteratorProtocol, ~Sendable {
        fileprivate var eventIterator: Dictionary<Event.ID, Event>.Iterator

        public mutating func next() -> Event? {
            eventIterator.next()?.value
        }
    }

    public func makeIterator() -> Iterator {
        Iterator(eventIterator: events.makeIterator())
    }

    public struct Index: Comparable, ~Sendable {
        fileprivate let storage: Dictionary<Event.ID, Event>.Index

        public static func < (lhs: Index, rhs: Index) -> Bool {
            lhs.storage < rhs.storage
        }
    }

    public var startIndex: Index { Index(storage: events.startIndex) }
    public var endIndex: Index { Index(storage: events.endIndex) }

    public subscript(position: Index) -> Event {
        events[position.storage].value
    }

    public func index(after i: Index) -> Index {
        Index(storage: events.index(after: i.storage))
    }
}

/// Tracks concurrent contacts in the coordinate space of the receiving view.
public struct SpatialEventGesture: Gesture, PubliclyPrimitiveGesture, ~Sendable {
    public typealias Value = SpatialEventCollection
    public typealias Body = Never

    public let coordinateSpace: CoordinateSpace
    private var _action: ((Value) -> Void)?
    var eventMask: SpatialEventMask = .contacts

    public init(coordinateSpace: any CoordinateSpaceProtocol = .local) {
        self.coordinateSpace = coordinateSpace.coordinateSpace
    }

    init(coordinateSpace: any CoordinateSpaceProtocol, action: @escaping (Value) -> Void) {
        self.init(coordinateSpace: coordinateSpace)
        _action = action
    }

    typealias Contacts = [EventID: TouchEvent]
    typealias InternalBody = ModifierGesture<
        MapGesture<Contacts, Value>,
        ModifierGesture<
            DependentGesture<Contacts>,
            ModifierGesture<CoordinateSpaceGesture<Contacts>, MultiEventListener<TouchEvent>>
        >
    >

    var internalBody: InternalBody {
        MultiEventListener<TouchEvent>(allowsFailure: false, eventMask: eventMask)
            .coordinateSpace(coordinateSpace)
            .dependency(.pausedUntilFailed)
            .modifier(MapGesture { phase in
                guard let contacts = phase.unwrapped else {
                    return phase.isPossible ? .possible(nil) : .failed
                }
                let events = Value(contacts)
                if let action = _action {
                    Update.enqueueAction { action(events) }
                }
                return phase.withValue(events)
            })
    }

    public static func _makeGesture(
        gesture: _GraphValue<Self>,
        inputs: _GestureInputs
    ) -> _GestureOutputs<Value> {
        var outputs = makeGesture(gesture: gesture, inputs: inputs)
        outputs.preferences.setValue(gesture[\.eventMask]._attribute.identifier,
                                     for: SpatialEventMask.Key.self)
        return outputs
    }
}
