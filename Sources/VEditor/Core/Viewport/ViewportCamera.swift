//
//  File: ViewportCamera.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

/// The logical surface and its backing resolution are independent. Above
/// the pixel budget both axes scale together to preserve the projection.
struct ViewportSize: Equatable, Sendable {
    let points: CGSize
    let width: Int
    let height: Int

    init?(points: CGSize, displayScale: CGFloat) {
        guard points.width.isFinite, points.height.isFinite, displayScale.isFinite,
              points.width > 0, points.height > 0, displayScale > 0 else { return nil }
        let scale = min(displayScale, 4096 / max(points.width, points.height))
        let width = (points.width * scale).rounded()
        let height = (points.height * scale).rounded()
        guard width >= 1, height >= 1 else { return nil }
        self.points = points
        self.width = Int(width)
        self.height = Int(height)
    }

    var aspectRatio: Double { Double(points.width / points.height) }
}

struct ViewportCamera: Equatable, Sendable {
    private(set) var target = Vector3.zero
    private(set) var distance = 16.0
    private(set) var azimuth = Double.pi / 5
    private(set) var elevation = Double.pi / 5

    // Keep a 50 degree field of view across the shorter edge, even when
    // the editor is split into tall, narrow panes.
    private static let halfAngle = 25 * Double.pi / 180
    private static let halfExtent = tan(halfAngle)

    init() {}

    init(framing bounds: AABB) {
        self.init()
        guard !bounds.isNull else { return }
        let radius = bounds.extents.length * 0.5
        guard radius.isFinite, radius > 0 else { return }
        // Fit the bounding sphere even when the viewport changes orientation.
        target = bounds.center
        distance = max(0.5, radius / sin(Self.halfAngle))
        elevation = .pi / 12
    }

    var position: Vector3 {
        let horizontal = distance * cos(elevation)
        return target + Vector3(horizontal * sin(azimuth),
                                distance * sin(elevation),
                                horizontal * cos(azimuth))
    }

    var view: ViewTransform {
        ViewTransform(position: position,
                      direction: target - position,
                      up: Vector3(0.0, 1.0, 0.0))
    }

    func projection(for size: ViewportSize) -> ProjectionTransform {
        let fov = 2 * atan(Self.halfExtent / min(size.aspectRatio, 1))
        return .perspectiveRH(aspect: size.aspectRatio, fov: fov, near: 0.05, far: 256)
    }

    func viewProjection(for size: ViewportSize) -> Matrix4 {
        view.matrix4.concatenating(projection(for: size).matrix)
    }

    mutating func orbit(by delta: CGSize, in size: ViewportSize) {
        guard delta.width.isFinite, delta.height.isFinite else { return }
        let anglePerPoint = Double.pi / Double(min(size.points.width, size.points.height))
        let yaw = azimuth - Double(delta.width) * anglePerPoint
        let pitch = elevation + Double(delta.height) * anglePerPoint
        guard yaw.isFinite, pitch.isFinite else { return }
        azimuth = yaw.truncatingRemainder(dividingBy: 2 * .pi)
        elevation = min(max(pitch, .pi / 180), .pi * 89 / 180)
    }

    mutating func zoom(by factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        distance = min(max(distance / factor, 0.5), 128)
    }

    /// Keep the point on the target plane under the drag or pinch center.
    /// For two fingers, supply their previous and current separation ratio.
    mutating func pan(from start: CGPoint,
                      to end: CGPoint,
                      in size: ViewportSize,
                      magnification: Double = 1) {
        guard start.x.isFinite, start.y.isFinite,
              end.x.isFinite, end.y.isFinite else { return }
        let scale = 2 * Self.halfExtent / Double(min(size.points.width, size.points.height))
        let basis = view.matrix3
        func offset(_ point: CGPoint, distance: Double) -> Vector3 {
            let x = Double(point.x - size.points.width / 2)
            let y = Double(size.points.height / 2 - point.y)
            return (basis.column1 * x + basis.column2 * y) * (scale * distance)
        }
        let anchor = target + offset(start, distance: distance)
        zoom(by: magnification)
        target = anchor - offset(end, distance: distance)
    }
}
