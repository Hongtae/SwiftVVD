import Foundation
@testable import VUI

enum PathStrokeContoursInputs {
    static func source(_ i: Int) -> Path {
        var p = Path()
        func move(_ x: Double, _ y: Double) { p.move(to: CGPoint(x: x, y: y)) }
        func line(_ x: Double, _ y: Double) { p.addLine(to: CGPoint(x: x, y: y)) }
        move(3.25, 4.5)
        switch i {
        case 0: break
        case 1: line(3.25, 4.5)
        case 2: line(17.75, 4.5)
        case 3: line(17.75, 8.25)
        case 4:
            line(17.75, 4.5)
            line(17.75, 16.5)
        case 5:
            line(17.75, 4.5)
            line(17.75, -6.5)
        case 6:
            line(17.75, 4.5)
            line(3.25, 4.5)
        case 7:
            line(4.25, 4.5)
            line(3.5, 4.75)
        case 8:
            line(9.25, 4.5)
            line(17.75, 4.5)
        case 9:
            line(17.75, 8.25)
            move(21, 4)
            line(25, 16)
        case 10:
            line(17.75, 8.25)
            line(5.25, 16.5)
            p.closeSubpath()
        case 11:
            line(17.75, 8.25)
            p.closeSubpath()
            line(5.25, 16.5)
        case 12:
            move(40000, 4)
            line(40000 + 1e-8, 4 + 1e-8)
        case 13:
            line(17.75, 8.25)
            line(17.75, 8.25)
            p.closeSubpath()
            p.closeSubpath()
        case 14: p.closeSubpath()
        case 15:
            line(3.25, 4.5)
            p.closeSubpath()
        case 16:
            move(40000, 4)
            line(40000 + 1e-8, 4 + 1e-8)
            line(40001, 5)
        case 17:
            p.closeSubpath()
            line(17.75, 8.25)
        case 18:
            move(40000, 4)
            line(40000 + 1e-8, 4 + 1e-8)
            move(21, 4)
            line(25, 16)
        default:
            move(40000, 4)
            line(40000 + 0.000100001, 4)
        }
        return p
    }
    static func style(_ i: Int) -> StrokeStyle {
        if i < 9 {
            return .init(lineWidth: 4,
                         lineCap: [.butt, .round, .square][i / 3],
                         lineJoin: [.miter, .round, .bevel][i % 3],
                         miterLimit: 2)
        }
        if i == 9 { return .init(lineWidth: 0, lineCap: .round, lineJoin: .round) }
        if i == 10 { return .init(lineWidth: -2, lineCap: .square, lineJoin: .bevel) }
        return .init(lineWidth: 2.123456789,
                     lineCap: .round,
                     lineJoin: .miter,
                     miterLimit: 40000.123456789)
    }
}

enum PathStrokeCurvesInputs {
    static func source(_ i: Int) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 3.25, y: 4.5))
        switch i {
        case 0:
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 12.5, y: 27.25))
        case 1:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: 25.5))
        case 2:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: -25.5))
        case 3:
            p.addCurve(to: CGPoint(x: 3.25, y: 4.5),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: 25.5))
        case 4:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 3.25, y: 4.5),
                       control2: CGPoint(x: 27.75, y: 8.25))
        case 5:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 27.75, y: 8.25),
                       control2: CGPoint(x: 3.25, y: 4.5))
        case 6:
            p.addCurve(to: CGPoint(x: 3.25, y: 4.5),
                       control1: CGPoint(x: 3.25, y: 4.5),
                       control2: CGPoint(x: 3.25, y: 4.5))
        case 7:
            p.addQuadCurve(to: CGPoint(x: 3.25, y: 4.5), control: CGPoint(x: 3.25, y: 4.5))
        case 8:
            p.addLine(to: CGPoint(x: 12.5, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 16.5, y: 27.25))
            p.closeSubpath()
        case 9:
            p.addCurve(to: CGPoint(x: 17.75, y: 4.5),
                       control1: CGPoint(x: 32.5, y: 4.5),
                       control2: CGPoint(x: -8.5, y: 4.5))
        case 10:
            p.move(to: CGPoint(x: 40000, y: 4))
            p.addCurve(to: CGPoint(x: 40000 + 3e-8, y: 4 + 3e-8),
                       control1: CGPoint(x: 40000 + 1e-8, y: 4 + 1e-8),
                       control2: CGPoint(x: 40000 + 2e-8, y: 4 + 2e-8))
        case 11:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: -25.5))
            p.addLine(to: CGPoint(x: 30, y: 18))
            p.closeSubpath()
        case 12:
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 4.5), control: CGPoint(x: 12.5, y: 4.5))
        case 13:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 3.25, y: 4.5),
                       control2: CGPoint(x: 3.25, y: 4.5))
        case 14:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 27.75, y: 8.25),
                       control2: CGPoint(x: 27.75, y: 8.25))
        case 15:
            p.addCurve(to: CGPoint(x: 3.25, y: 4.5),
                       control1: CGPoint(x: 3.25, y: 4.5),
                       control2: CGPoint(x: 3.25, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 12.5, y: 27.25))
        case 16:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: 25.5))
            p.closeSubpath()
            p.addCurve(to: CGPoint(x: 20, y: 14),
                       control1: CGPoint(x: 10, y: -4),
                       control2: CGPoint(x: 15, y: 27))
        case 17:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25),
                       control1: CGPoint(x: 8.5, y: 23.25),
                       control2: CGPoint(x: 22.5, y: -25.5))
            p.addQuadCurve(to: CGPoint(x: 3.25, y: 4.5), control: CGPoint(x: 20, y: -15))
            p.move(to: CGPoint(x: 40, y: 4))
            p.addQuadCurve(to: CGPoint(x: 58, y: 11), control: CGPoint(x: 50, y: 24))
        case 18:
            p.addCurve(to: CGPoint(x: 15, y: 8),
                       control1: CGPoint(x: -20, y: 30),
                       control2: CGPoint(x: 40, y: -15))
        default:
            p.move(to: CGPoint(x: 40000.125, y: 4.5))
            p.addCurve(to: CGPoint(x: 40027.75, y: 8.25),
                       control1: CGPoint(x: 40008.5, y: 23.25),
                       control2: CGPoint(x: 40022.5, y: -25.5))
        }
        return p
    }
    static func style(_ i: Int) -> StrokeStyle {
        switch i {
        case 0: return .init(lineWidth: 4, lineCap: .round, lineJoin: .round)
        case 1: return .init(lineWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 2)
        case 2: return .init(lineWidth: 4, lineCap: .square, lineJoin: .bevel, miterLimit: 2)
        case 3: return .init(lineWidth: 0, lineCap: .round, lineJoin: .round)
        case 4: return .init(lineWidth: -2, lineCap: .round, lineJoin: .round)
        case 6: return .init(lineWidth: 1024, lineCap: .round, lineJoin: .round)
        default:
            return .init(lineWidth: 2.123456789,
                         lineCap: .round,
                         lineJoin: .miter,
                         miterLimit: 40000.123456789)
        }
    }
}

enum PathStrokeDashInputs {
    static func source(_ i: Int) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 3.25, y: 4.5))
        switch i {
        case 0:
            for x in [10.25, 13.25, 23.25, 23.25, 26.25] { p.addLine(to: CGPoint(x: x, y: 4.5)) }
        case 1:
            for a in [(17.25, 4.5), (17.25, 14.5), (3.25, 14.5)] { p.addLine(to: CGPoint(x: a.0, y: a.1)) }
            p.closeSubpath()
        case 2:
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 12.5, y: 27.25))
        case 3:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25), control1: CGPoint(x: 8.5, y: 23.25), control2: CGPoint(x: 22.5, y: -25.5))
        case 4:
            p.addCurve(to: CGPoint(x: 3.25, y: 4.5), control1: CGPoint(x: 8.5, y: 23.25), control2: CGPoint(x: 22.5, y: 25.5))
        case 5:
            p.addQuadCurve(to: CGPoint(x: 3.25, y: 4.5), control: CGPoint(x: 3.25, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 12.5, y: 27.25))
        case 6:
            p.addCurve(to: CGPoint(x: 3.25, y: 4.5), control1: CGPoint(x: 3.25, y: 4.5), control2: CGPoint(x: 3.25, y: 4.5))
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25), control1: CGPoint(x: 3.25, y: 4.5), control2: CGPoint(x: 3.25, y: 4.5))
        case 7:
            p.addLine(to: CGPoint(x: 12.5, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 27.75, y: 8.25), control: CGPoint(x: 16.5, y: 27.25))
            p.closeSubpath()
        case 8:
            p.addCurve(to: CGPoint(x: 27.75, y: 8.25), control1: CGPoint(x: 8.5, y: 23.25), control2: CGPoint(x: 22.5, y: -25.5))
            p.addLine(to: CGPoint(x: 30, y: 18))
            p.closeSubpath()
            p.addCurve(to: CGPoint(x: 20, y: 14), control1: CGPoint(x: 10, y: -4), control2: CGPoint(x: 15, y: 27))
        case 9:
            p.closeSubpath()
            p.move(to: CGPoint(x: 17.5, y: 9))
            p.move(to: CGPoint(x: 19, y: 10))
        case 10:
            p.addLine(to: CGPoint(x: 12.5, y: 4.5))
            p.move(to: CGPoint(x: 40, y: 4))
            p.addCurve(to: CGPoint(x: 67.75, y: 8.25), control1: CGPoint(x: 48.5, y: 23.25), control2: CGPoint(x: 62.5, y: -25.5))
            p.addQuadCurve(to: CGPoint(x: 58, y: 11), control: CGPoint(x: 50, y: 24))
        case 11:
            p.move(to: CGPoint(x: 40000.125, y: 4.5))
            p.addCurve(to: CGPoint(x: 40027.75, y: 8.25), control1: CGPoint(x: 40008.5, y: 23.25), control2: CGPoint(x: 40022.5, y: -25.5))
        case 12:
            p.addCurve(to: CGPoint(x: 2e8, y: 0), control1: CGPoint(x: 0, y: 1e8), control2: CGPoint(x: 1e8, y: -1e8))
        default:
            p.addCurve(to: CGPoint(x: 24.25, y: 4.5), control1: CGPoint(x: 10.25, y: 4.5), control2: CGPoint(x: 17.25, y: 4.5))
        }
        return p
    }
    static func style(_ i: Int) -> StrokeStyle {
        let patterns: [[CGFloat]] = [[7, 3], [3, 0, -2], [0, 0], [-4, 6], [0, 4], [4, 0], [2, 3, 5, 7, 11], [4]]
        let phases: [CGFloat] = [0, -2.25, 1.123456789, 14, 0, 4, 100.123456789, -9.125]
        if i < 8 {
            let caps: [CGLineCap] = [.round, .butt, .square, .round, .round, .square, .round, .round]
            let joins: [CGLineJoin] = [.round, .miter, .bevel, .round, .round, .bevel, .round, .round]
            let widths: [CGFloat] = [4, 4, 2.123456789, 4, 4, 4, -2, 0]
            return .init(lineWidth: widths[i], lineCap: caps[i], lineJoin: joins[i], miterLimit: 40000.123456789, dash: patterns[i], dashPhase: phases[i])
        }
        switch i {
        case 8: return .init(lineWidth: 4, lineCap: .round, dash: [7, 3], dashPhase: 7)
        case 9: return .init(lineWidth: 4, lineCap: .round, dash: [7, 3], dashPhase: 10)
        case 10: return .init(lineWidth: 4, lineCap: .round, dash: [7, 3], dashPhase: -10)
        case 11: return .init(lineWidth: 4, lineCap: .round, dash: [7, 3], dashPhase: 6.99999999)
        case 12: return .init(lineWidth: 4, lineCap: .round, miterLimit: 40000.123456789, dash: [1e-17, -1e-17], dashPhase: 0)
        default: return .init(lineWidth: 4, lineCap: .butt, dash: [1e9, 2e9], dashPhase: 0)
        }
    }
}

enum PathStrokeBoundsInputs {
    static func source(_ i: Int) -> Path {
        var p = Path()
        switch i {
        case 0:
            p.move(to: .init(x: 3.25, y: 4.5))
            p.addLine(to: .init(x: 17.75, y: 8.25))
        case 1:
            p.move(to: .init(x: 2, y: 3))
            p.addLine(to: .init(x: 19, y: 4))
            p.addLine(to: .init(x: 5, y: 18))
        case 2:
            p = source(1)
            p.closeSubpath()
        case 3:
            p.move(to: .init(x: 2, y: 3))
            p.addQuadCurve(to: .init(x: 17, y: 15), control: .init(x: 19, y: -7))
        case 4:
            p.move(to: .init(x: 2, y: 3))
            p.addCurve(to: .init(x: 17, y: 15), control1: .init(x: 30, y: -17), control2: .init(x: -12, y: 34))
        case 5:
            p.move(to: .init(x: 3.25, y: 4.5))
        case 6:
            break
        case 7:
            p = source(5)
            p.addLine(to: .init(x: 3.25, y: 4.5))
        case 8:
            p = source(5)
            p.addCurve(to: .init(x: 3.25, y: 4.5), control1: .init(x: 3.25, y: 4.5), control2: .init(x: 3.25, y: 4.5))
        case 9:
            p = source(1)
            p.move(to: .init(x: 21, y: 2))
            p.addLine(to: .init(x: 29, y: 14))
            p.move(to: .init(x: 23, y: 21))
        case 10:
            p = Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25))
        case 11:
            p = Path(ellipseIn: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25))
        case 12:
            p = source(5)
            p.addCurve(to: .init(x: 17, y: 15), control1: .init(x: 3.25, y: 4.5), control2: .init(x: 17, y: 15))
        case 13:
            p.move(to: .init(x: 16777216, y: 16777216))
            p.addLine(to: .init(x: 16777230, y: 16777219))
        case 14:
            p.move(to: .init(x: 2, y: 3))
            p.addLine(to: .init(x: 19, y: 4))
            p.addLine(to: .init(x: 2.125, y: 3.125))
        default:
            p = source(2)
            p.closeSubpath()
            p.addLine(to: .init(x: 5, y: 6))
            p.closeSubpath()
        }
        return p
    }
    static func style(_ i: Int, _ variant: Int) -> StrokeStyle {
        let caps: [CGLineCap] = [.butt, .round, .square]
        let joins: [CGLineJoin] = [.miter, .round, .bevel]
        let widths: [Double] = [2.123456789, 0, -2, 1e-8, 4]
        return .init(lineWidth: widths[variant % 5], lineCap: caps[i / 2], lineJoin: joins[i / 2],
                     miterLimit: variant == 4 ? 1 : 4.123456789,
                     dash: i % 2 == 0 ? [] : [2.125, 3.5], dashPhase: 0.875123456789)
    }
}

enum PathStrokeStorageInputs {
    static func source(_ index: Int) -> Path {
        let r = CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)
        switch index {
        case 0: return Path()
        case 1: return Path(r)
        case 2:
            var p = Path()
            p.move(to: CGPoint(x: 2, y: 3))
            p.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1))
            p.addLine(to: CGPoint(x: 5, y: 18))
            p.closeSubpath()
            return p
        case 3:
            var p = Path()
            p.move(to: CGPoint(x: 3, y: 4))
            p.addLine(to: CGPoint(x: 17, y: 4))
            return p
        case 4: return source(2).applying(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        default: return source(2).strokedPath(.init(lineWidth: 1, lineCap: .round, dash: [2, 3]))
        }
    }
    static func style(_ index: Int) -> StrokeStyle {
        switch index {
        case 0: return .init(lineWidth: 2)
        case 1: return .init(lineWidth: 0)
        case 2: return .init(lineWidth: -2)
        case 3: return .init(lineWidth: 2.25, miterLimit: 3.75, dash: [1.25, 2.5, 3.75], dashPhase: 0.625)
        case 4: return .init(lineWidth: 2, dash: [1.000001, 2.000003], dashPhase: 1)
        case 5: return .init(lineWidth: 40000, dash: [1, 2], dashPhase: 1)
        case 6: return .init(lineWidth: 3.5, dash: [40000, 2], dashPhase: 1)
        case 7: return .init(lineWidth: 4, lineCap: .round, lineJoin: .bevel, miterLimit: 6, dash: [2, 3])
        case 8: return .init(lineWidth: 4, lineCap: .square, lineJoin: .miter, dash: [2, 3, 4], dashPhase: -1)
        case 9: return .init(lineWidth: 3, lineCap: .round, lineJoin: .round)
        default: return .init(lineWidth: 2, dash: Array(repeating: 2.25, count: 4097), dashPhase: 0.5)
        }
    }
}
