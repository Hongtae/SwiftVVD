//
//  File: Path+Commands.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension Path.PathData {
    enum Command: Equatable {
        case element(Path.Element)
        case primitive(kind: UInt8, arguments: [Double], matrix: CGAffineTransform?)
        case pushAffine(CGAffineTransform)
        case pushStroke(Stroke)
        case pop
    }

    struct Stroke: Equatable {
        let width: Double
        let cap: CGLineCap
        let join: CGLineJoin
        let miterLimit: Double
        let dash: [Double]
        let phase: Double

        init(_ style: StrokeStyle) {
            let values = Path.PathData.stored(
                [Double(style.lineWidth), Double(style.miterLimit), Double(style.dashPhase)] +
                style.dash.prefix(4096).map(Double.init), matrix: nil).0
            width = values[0]
            miterLimit = values[1]
            phase = values[2]
            dash = Array(values.dropFirst(3))
            cap = style.lineCap
            join = style.lineJoin
        }
    }

    mutating func appendElement(_ element: Path.Element) {
        commands.append(.element(element))
    }

    mutating func appendPrimitive(kind: UInt8, arguments: [Double],
                                  transform: CGAffineTransform = .identity,
                                  encoded: Bool = true) {
        let matrix = transform.isIdentity ? nil : transform
        let (arguments, storedMatrix) = encoded
            ? Self.stored(arguments, matrix: matrix) : (arguments, matrix)
        let command = Command.primitive(kind: kind, arguments: arguments, matrix: storedMatrix)
        commands.append(command)
    }

    mutating func appendCommands(_ source: [Command], transform: CGAffineTransform) {
        guard !source.isEmpty else { return }
        var appended = source
        if !transform.isIdentity {
            let matrix = Self.stored([], matrix: transform).1!
            appended.insert(.pushAffine(matrix), at: 0)
            appended.append(.pop)
        }
        commands.append(contentsOf: appended)
    }

    private static func stored(_ arguments: [Double], matrix: CGAffineTransform?)
        -> ([Double], CGAffineTransform?) {
        let matrixValues = matrix.map { [Double($0.a), Double($0.b), Double($0.c),
                                          Double($0.d), Double($0.tx), Double($0.ty)] } ?? []
        let values = arguments + matrixValues
        var format: UInt8 = 0x60
        for value in values {
            let magnitude = abs(value)
            if !magnitude.isFinite || magnitude > 32767 {
                format = 0
                break
            }
            if abs(floor(magnitude + 0.5) - magnitude) > Double(Float(1e-5)) {
                format &= ~0x20
            }
        }
        func convert(_ value: Double) -> Double {
            if format & 0x20 != 0 { return floor(value + 0.5) }
            if format & 0x40 != 0 { return Double(Float(value)) }
            return value
        }
        let matrix = matrix.map { _ in
            let m = matrixValues.map(convert)
            return CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        }
        return (arguments.map(convert), matrix)
    }

    var isSingleCommand: Bool {
        var depth = 0
        var count = 0
        var openPoint = false
        for command in commands {
            switch command {
            case .pushAffine, .pushStroke:
                if depth == 0 {
                    count += 1
                    openPoint = true
                }
                depth += 1
            case .pop:
                depth -= 1
            case .element(let element) where depth == 0:
                if case .closeSubpath = element {
                    if openPoint {
                        count += 1
                        openPoint = false
                    }
                } else {
                    count += 1
                    openPoint = true
                }
            case .primitive where depth == 0:
                count += 1
            default:
                break
            }
            if count > 1 { return false }
        }
        return count == 1
    }

    var directPrimitiveBounds: CGRect? {
        guard isSingleCommand,
              case let .primitive(_, arguments, nil) = commands.first else { return nil }
        return CGRect(x: arguments[0], y: arguments[1], width: arguments[2], height: arguments[3])
    }

    typealias Mapper = RBPathMapper

    // Locate the first scope at the requested depth. Preserve every scope
    // inside that region and stop before its matching pop.
    @discardableResult
    func applyCommands(atDepth requestedDepth: Int, _ body: (Command) -> Bool) -> Bool {
        precondition(requestedDepth >= 0)
        var index = commands.startIndex
        var depth = 0
        while depth < requestedDepth {
            guard index < commands.endIndex else { return false }
            switch commands[index] {
            case .pushAffine, .pushStroke: depth += 1
            case .pop: return false
            default: break
            }
            index += 1
        }
        while index < commands.endIndex {
            let command = commands[index]
            switch command {
            case .pushAffine, .pushStroke: depth += 1
            case .pop:
                if depth == requestedDepth { return true }
                depth -= 1
            default: break
            }
            guard body(command) else { return false }
            index += 1
        }
        return true
    }
}
