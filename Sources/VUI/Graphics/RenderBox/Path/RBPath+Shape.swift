//
//  File: RBPath+Shape.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBPath {
    enum Shape {
        case rect(CGRect, CGAffineTransform)
        case ellipse(CGRect, CGAffineTransform)
        case line(CGPoint, CGPoint)
        case roundedRect(CGRect, CGSize, RoundedCornerStyle, CGAffineTransform)
        case unevenRoundedRect(CGRect, SIMD4<Double>, RoundedCornerStyle, CGAffineTransform)
        case transformed(RBPath, CGAffineTransform)
        case stroked(RBPath, Path.PathData.Stroke)
    }

    // Shape inspection keeps the retained commands and nested callback view.
    // Mapping them into curves here would discard primitive and scope identity.
    @discardableResult
    func applyShape(_ body: (Shape) -> Void) -> Bool {
        if let command = singleCommand {
            switch command {
            case .pushAffine(let matrix): body(.transformed(nested(), matrix))
            case .pushStroke(let style): body(.stroked(nested(), style))
            case let .primitive(kind, values, matrix):
                let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
                let matrix = matrix ?? .identity
                switch kind {
                case 5, 6: body(.rect(rect, matrix))
                case 7: body(.ellipse(rect, matrix))
                case 8, 9:
                    body(.roundedRect(rect, CGSize(width: values[4], height: values[5]),
                                      kind == 8 ? .circular : .continuous, matrix))
                case 10, 11:
                    body(.unevenRoundedRect(rect, SIMD4(values[4], values[5], values[6], values[7]),
                                            kind == 10 ? .circular : .continuous, matrix))
                default: return false
                }
            default: return false
            }
            return true
        }
        guard isSingleLine else { return false }
        var first = CGPoint.zero
        var last = CGPoint.zero
        applyCommands {
            switch $0 {
            case let .element(.move(to: point)): first = point
            case let .element(.line(to: point)): last = point
            default: break
            }
            return true
        }
        body(.line(first, last))
        return true
    }
}
