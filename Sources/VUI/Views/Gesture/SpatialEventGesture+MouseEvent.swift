//
//  File: SpatialEventGesture+MouseEvent.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

/// Selects the kinds of input delivered to a spatial event gesture.
public struct SpatialEventMask: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let contacts = Self(rawValue: 1 << 0)
    public static let hover = Self(rawValue: 1 << 1)
    public static let scroll = Self(rawValue: 1 << 2)
    public static let all: Self = [.contacts, .hover, .scroll]

    struct Key: PreferenceKey {
        static var defaultValue: SpatialEventMask { [] }

        static func reduce(value: inout SpatialEventMask, nextValue: () -> SpatialEventMask) {
            value.formUnion(nextValue())
        }
    }
}

extension SpatialEventGesture {
    /// The default initializer receives contacts only, including all mouse buttons.
    public init(
        coordinateSpace: any CoordinateSpaceProtocol = .local,
        including mask: SpatialEventMask
    ) {
        self.init(coordinateSpace: coordinateSpace)
        self.eventMask = mask
    }
}

extension SpatialEventCollection.Event {
    public struct PointerInfo: Equatable, Sendable {
        public enum Button: Hashable, Sendable {
            case primary
            case secondary
            case middle
            case back
            case forward
            case other(Int)

            init(number: Int) {
                switch number {
                case 0: self = .primary
                case 1: self = .secondary
                case 2: self = .middle
                #if os(Windows)
                case 3: self = .back
                case 4: self = .forward
                #elseif os(Linux)
                case 5: self = .forward
                case 6: self = .back
                #endif
                default: self = .other(number)
                }
            }
        }

        public let deviceID: Int
        public let buttonNumber: Int?
        public let pressedButtonNumbers: Set<Int>
        public let delta: CGPoint
        public let clickCount: Int

        /// The button that began this contact. Hover and scroll have no button.
        public var button: Button? { buttonNumber.map(Button.init(number:)) }

        /// Buttons still held on this device after this sample.
        public var pressedButtons: Set<Button> {
            Set(pressedButtonNumbers.map(Button.init(number:)))
        }
    }

    public struct ScrollInfo: Equatable, Sendable {
        public enum Unit: Hashable, Sendable {
            case points
            case lines
            case scaledWheelTicks
            case platform
        }

        /// The displacement of this sample, with no additional acceleration.
        public private(set) var delta: CGPoint
        public let unit: Unit
        public let phase: ScrollEventPhase?
        public let momentumPhase: ScrollEventPhase?
        public let source: ScrollEventSource
        public let isPrecise: Bool
        public let isDirectionInvertedFromDevice: Bool

        var withoutDisplacement: Self {
            var copy = self
            copy.delta = .zero
            return copy
        }

        init(delta: CGPoint, data: ScrollEventData?) {
            self.delta = delta
            #if os(macOS)
            unit = data.map { $0.isPrecise ? .points : .lines } ?? .platform
            #elseif os(Windows)
            unit = data?.source == .wheel || data?.source == .wheelTilt
                ? .scaledWheelTicks : .platform
            #elseif os(Linux)
            unit = data == nil ? .platform : .points
            #else
            unit = .platform
            #endif
            phase = data?.phase
            momentumPhase = data?.nativeMomentumPhase
            source = data?.source ?? .unknown
            isPrecise = data?.isPrecise ?? false
            isDirectionInvertedFromDevice = data?.isDirectionInvertedFromDevice ?? false
        }
    }

    public struct TouchInfo: Equatable, Sendable {
        public let deviceID: Int
        public let pressure: CGFloat
        public let maximumPossiblePressure: CGFloat
        public let majorRadius: CGFloat
        public let majorRadiusTolerance: CGFloat
    }

    public var pointer: PointerInfo? {
        guard case .pointer(let pointer, _) = details else { return nil }
        return pointer
    }

    public var scroll: ScrollInfo? {
        guard case .pointer(_, let scroll) = details else { return nil }
        return scroll
    }

    public var touch: TouchInfo? {
        guard case .touch(let touch) = details else { return nil }
        return touch
    }

    // Keep a value snapshot independent of the window and of later input.
    enum Details: Equatable {
        case pointer(PointerInfo, ScrollInfo?)
        case touch(TouchInfo)
    }
}

/// An opt-in sample that cannot trigger a tap, drag, or pan recognizer.
struct SpatialPointerEvent: EventType, SpatialEventType, HitTestableEventType {
    var timestamp: Time
    var phase: EventPhase
    var binding: EventBinding?
    var location: CGPoint
    var globalLocation: CGPoint
    var modifiers: EventModifiers
    var pointer: SpatialEventCollection.Event.PointerInfo
    var scroll: SpatialEventCollection.Event.ScrollInfo?

    var kind: SpatialEvent.Kind? { .mouse }
    var radius: CGFloat { 0 }
    var mask: SpatialEventMask { scroll == nil ? .hover : .scroll }
}

extension TouchEvent {
    init(
        pointer: some SpatialEventType,
        modifiers: EventModifiers,
        info: SpatialEventCollection.Event.PointerInfo?,
        scroll: SpatialEventCollection.Event.ScrollInfo?
    ) {
        self.init(timestamp: pointer.timestamp,
                  phase: pointer.phase,
                  binding: pointer.binding,
                  location: pointer.location,
                  globalLocation: pointer.globalLocation,
                  radius: 0,
                  force: 0,
                  maximumPossibleForce: 1,
                  modifiers: modifiers,
                  altitude: .zero,
                  azimuth: .zero,
                  touchType: .indirectPointer,
                  details: info.map { .pointer($0, scroll) })
    }
}
