import Foundation
import XCTest
@testable import VUI

final class GraphicsContextPublicOptionsCPUTests: XCTestCase {
    private func snapshot(_ context: GraphicsContext) -> [String: Any] {
        let t = context.transform
        return ["opacityBits": String(context.opacity.bitPattern, radix: 16),
                "blend": Int(context.blendMode.rawValue),
                "transformBits": [t.a, t.b, t.c, t.d, t.tx, t.ty].map { String(Double($0).bitPattern, radix: 16) },
                "locale": context.environment.locale.identifier,
                "scheme": String(describing: context.environment.colorScheme)]
    }

    private func makeContext(_ list: RBDisplayList, _ environment: EnvironmentValues) -> GraphicsContext {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 16)
        return GraphicsContext(displayList: list,
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil),
            backend: nil, environment: environment)
    }
    private func records() -> [[String: Any]] {
        var environment = EnvironmentValues()
        environment.locale = Locale(identifier: "en_US")
        environment.colorScheme = .light
        var records: [[String: Any]] = []
        let modes: [(String, GraphicsContext.BlendMode)] = [
            ("normal", .normal),
            ("multiply", .multiply),
            ("screen", .screen),
            ("overlay", .overlay),
            ("darken", .darken),
            ("lighten", .lighten),
            ("colorDodge", .colorDodge),
            ("colorBurn", .colorBurn),
            ("softLight", .softLight),
            ("hardLight", .hardLight),
            ("difference", .difference),
            ("exclusion", .exclusion),
            ("hue", .hue),
            ("saturation", .saturation),
            ("color", .color),
            ("luminosity", .luminosity),
            ("clear", .clear),
            ("copy", .copy),
            ("sourceIn", .sourceIn),
            ("sourceOut", .sourceOut),
            ("sourceAtop", .sourceAtop),
            ("destinationOver", .destinationOver),
            ("destinationIn", .destinationIn),
            ("destinationOut", .destinationOut),
            ("destinationAtop", .destinationAtop),
            ("xor", .xor),
            ("plusDarker", .plusDarker),
            ("plusLighter", .plusLighter),

            ("raw-min", .init(rawValue: .min)),
            ("raw-negative", .init(rawValue: -1)),
            ("raw-28", .init(rawValue: 28)),
            ("raw-29", .init(rawValue: 29)),
            ("raw-max", .init(rawValue: .max))]
        for (name, mode) in modes {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var original = makeContext(list, environment)
            original.blendMode = mode
            var copy = original
            copy.blendMode = mode == .normal ? .multiply : .normal
            records.append(["kind": "blend", "name": name, "input": Int(mode.rawValue),
                            "original": snapshot(original), "copy": snapshot(copy)])
            withExtendedLifetime((list, original, copy)) {}
        }
        for operation in 0..<5 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var original = makeContext(list, environment)
            if operation == 3 { original.opacity = 0 }
            if operation == 4 { original.opacity = .nan }
            var copy = original
            copy.environment.locale = Locale(identifier: "ko_KR")
            copy.environment.colorScheme = .dark
            switch operation {
            case 0: copy.blendMode = .normal
            case 1: copy.opacity = 1
            case 2: copy.transform = .identity
            case 3: copy.opacity = -0.0
            case 4: copy.opacity = .nan
            default: preconditionFailure()
            }
            records.append(["kind": "same-value", "case": operation,
                            "original": snapshot(original), "copy": snapshot(copy)])
            withExtendedLifetime((list, original, copy)) {}
        }
        func optionOperations<T: OptionSet>(_ type: T.Type) -> [[String: Any]] where T.RawValue == UInt32, T.Element == T {
            let masks: [UInt32] = [0, 1, 2, 4, 8, 15, 0x80000000, 0x80000001, .max]
            return masks.map { raw in
                let a = T(rawValue: raw)
                let b = T(rawValue: 5)
                return ["input": Int64(raw), "value": Int64(a.rawValue),
                        "union": Int64(a.union(b).rawValue),
                        "intersection": Int64(a.intersection(b).rawValue),
                        "symmetricDifference": Int64(a.symmetricDifference(b).rawValue),
                        "subtracting": Int64(a.subtracting(b).rawValue),
                        "contains": a.contains(b), "empty": a.isEmpty]
            }
        }
        records.append(["kind": "options", "named": [
            "clip-inverse": Int64(GraphicsContext.ClipOptions.inverse.rawValue),
            "shadow-above": Int64(GraphicsContext.ShadowOptions.shadowAbove.rawValue),
            "shadow-only": Int64(GraphicsContext.ShadowOptions.shadowOnly.rawValue),
            "shadow-inverse": Int64(GraphicsContext.ShadowOptions.invertsAlpha.rawValue),
            "shadow-disable-group": Int64(GraphicsContext.ShadowOptions.disablesGroup.rawValue),
            "blur-opaque": Int64(GraphicsContext.BlurOptions.opaque.rawValue),
            "blur-dither": Int64(GraphicsContext.BlurOptions.dithersResult.rawValue),
            "filter-linear": Int64(GraphicsContext.FilterOptions.linearColor.rawValue),
            "gradient-repeat": Int64(GraphicsContext.GradientOptions.repeat.rawValue),
            "gradient-mirror": Int64(GraphicsContext.GradientOptions.mirror.rawValue),
            "gradient-linear": Int64(GraphicsContext.GradientOptions.linearColor.rawValue)],
            "clip": optionOperations(GraphicsContext.ClipOptions.self),
            "shadow": optionOperations(GraphicsContext.ShadowOptions.self),
            "blur": optionOperations(GraphicsContext.BlurOptions.self),
            "filter": optionOperations(GraphicsContext.FilterOptions.self),
            "gradient": optionOperations(GraphicsContext.GradientOptions.self)])
        return records
    }
    @MainActor
    func testOriginalPublicOptionsAndSameValueAssignments() throws {
        let values = records()
        let actual = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        if let output = ProcessInfo.processInfo.environment["VUI_PUBLIC_OPTIONS_CPU_CAPTURE"] {
            try actual.write(to: URL(fileURLWithPath: output))
        }
        let reference = try XCTUnwrap(Data(base64Encoded: Self.nativeReferences,
                                          options: .ignoreUnknownCharacters))
        let native = try XCTUnwrap(JSONSerialization.jsonObject(
            with: reference) as? [[String: Any]])
        XCTAssertEqual(values.count, native.count)
        for index in values.indices {
            let a = try JSONSerialization.data(withJSONObject: values[index], options: [.sortedKeys])
            let b = try JSONSerialization.data(withJSONObject: native[index], options: [.sortedKeys])
            XCTAssertEqual(a, b, "public option record index=\(index)")
        }
        print("VUI_PUBLIC_OPTIONS_CPU_RECORDS \(values.count)")
    }

    private static let nativeReferences = """
        W3siY29weSI6eyJibGVuZCI6MSwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRy
        YW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MCwia2luZCI6ImJs
        ZW5kIiwibmFtZSI6Im5vcm1hbCIsIm9yaWdpbmFsIjp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAw
        MCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAi
        XX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIs
        InRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MSwia2luZCI6
        ImJsZW5kIiwibmFtZSI6Im11bHRpcGx5Iiwib3JpZ2luYWwiOnsiYmxlbmQiOjEsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAw
        MDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIw
        IiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6Imxp
        Z2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoyLCJr
        aW5kIjoiYmxlbmQiLCJuYW1lIjoic2NyZWVuIiwib3JpZ2luYWwiOnsiYmxlbmQiOjIsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAw
        MDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAi
        LCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6
        ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0Ijoz
        LCJraW5kIjoiYmxlbmQiLCJuYW1lIjoib3ZlcmxheSIsIm9yaWdpbmFsIjp7ImJsZW5kIjozLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2Zm
        MDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAw
        MDAwIiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hl
        bWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1
        dCI6NCwia2luZCI6ImJsZW5kIiwibmFtZSI6ImRhcmtlbiIsIm9yaWdpbmFsIjp7ImJsZW5kIjo0LCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoi
        M2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAw
        MDAwMDAwIiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJz
        Y2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJp
        bnB1dCI6NSwia2luZCI6ImJsZW5kIiwibmFtZSI6ImxpZ2h0ZW4iLCJvcmlnaW5hbCI6eyJibGVuZCI6NSwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0
        cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAw
        MDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAw
        Iiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJd
        fSwiaW5wdXQiOjYsImtpbmQiOiJibGVuZCIsIm5hbWUiOiJjb2xvckRvZGdlIiwib3JpZ2luYWwiOnsiYmxlbmQiOjYsImxvY2FsZSI6ImVuX1VTIiwib3Bh
        Y2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIs
        IjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAw
        MDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwi
        MCIsIjAiXX0sImlucHV0Ijo3LCJraW5kIjoiYmxlbmQiLCJuYW1lIjoiY29sb3JCdXJuIiwib3JpZ2luYWwiOnsiYmxlbmQiOjcsImxvY2FsZSI6ImVuX1VT
        Iiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIw
        IiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2Zm
        MDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAw
        MDAwIiwiMCIsIjAiXX0sImlucHV0Ijo4LCJraW5kIjoiYmxlbmQiLCJuYW1lIjoic29mdExpZ2h0Iiwib3JpZ2luYWwiOnsiYmxlbmQiOjgsImxvY2FsZSI6
        ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAw
        MDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRz
        IjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAw
        MDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0Ijo5LCJraW5kIjoiYmxlbmQiLCJuYW1lIjoiaGFyZExpZ2h0Iiwib3JpZ2luYWwiOnsiYmxlbmQiOjksImxv
        Y2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAw
        MDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNp
        dHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIz
        ZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoxMCwia2luZCI6ImJsZW5kIiwibmFtZSI6ImRpZmZlcmVuY2UiLCJvcmlnaW5hbCI6eyJibGVu
        ZCI6MTAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpb
        IjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9V
        UyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwi
        MCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoxMSwia2luZCI6ImJsZW5kIiwibmFtZSI6ImV4Y2x1c2lvbiIsIm9yaWdpbmFs
        Ijp7ImJsZW5kIjoxMSwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9y
        bUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2Fs
        ZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAw
        MDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjEyLCJraW5kIjoiYmxlbmQiLCJuYW1lIjoiaHVlIiwib3JpZ2lu
        YWwiOnsiYmxlbmQiOjEyLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNm
        b3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVuZCI6MCwibG9j
        YWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAw
        MDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MTMsImtpbmQiOiJibGVuZCIsIm5hbWUiOiJzYXR1cmF0aW9u
        Iiwib3JpZ2luYWwiOnsiYmxlbmQiOjEzLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0
        IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVu
        ZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsi
        M2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MTQsImtpbmQiOiJibGVuZCIsIm5hbWUiOiJj
        b2xvciIsIm9yaWdpbmFsIjp7ImJsZW5kIjoxNCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJs
        aWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsi
        YmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRz
        IjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjE1LCJraW5kIjoiYmxlbmQiLCJuYW1l
        IjoibHVtaW5vc2l0eSIsIm9yaWdpbmFsIjp7ImJsZW5kIjoxNSwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJz
        Y2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7
        ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFu
        c2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjE2LCJraW5kIjoiYmxl
        bmQiLCJuYW1lIjoiY2xlYXIiLCJvcmlnaW5hbCI6eyJibGVuZCI6MTYsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAw
        Iiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJd
        fX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0Iiwi
        dHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoxNywia2luZCI6
        ImJsZW5kIiwibmFtZSI6ImNvcHkiLCJvcmlnaW5hbCI6eyJibGVuZCI6MTcsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAw
        MDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwi
        MCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0
        IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoxOCwia2lu
        ZCI6ImJsZW5kIiwibmFtZSI6InNvdXJjZUluIiwib3JpZ2luYWwiOnsiYmxlbmQiOjE4LCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAw
        MDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAw
        IiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUi
        OiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6
        MTksImtpbmQiOiJibGVuZCIsIm5hbWUiOiJzb3VyY2VPdXQiLCJvcmlnaW5hbCI6eyJibGVuZCI6MTksImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMi
        OiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAw
        MDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIs
        InNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0s
        ImlucHV0IjoyMCwia2luZCI6ImJsZW5kIiwibmFtZSI6InNvdXJjZUF0b3AiLCJvcmlnaW5hbCI6eyJibGVuZCI6MjAsImxvY2FsZSI6ImVuX1VTIiwib3Bh
        Y2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIs
        IjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAw
        MDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwi
        MCIsIjAiXX0sImlucHV0IjoyMSwia2luZCI6ImJsZW5kIiwibmFtZSI6ImRlc3RpbmF0aW9uT3ZlciIsIm9yaWdpbmFsIjp7ImJsZW5kIjoyMSwibG9jYWxl
        IjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAw
        MDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJp
        dHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAw
        MDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjIyLCJraW5kIjoiYmxlbmQiLCJuYW1lIjoiZGVzdGluYXRpb25JbiIsIm9yaWdpbmFsIjp7ImJsZW5k
        IjoyMiwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsi
        M2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VT
        Iiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIw
        IiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjIzLCJraW5kIjoiYmxlbmQiLCJuYW1lIjoiZGVzdGluYXRpb25PdXQiLCJvcmln
        aW5hbCI6eyJibGVuZCI6MjMsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFu
        c2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJs
        b2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAw
        MDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoyNCwia2luZCI6ImJsZW5kIiwibmFtZSI6ImRlc3RpbmF0
        aW9uQXRvcCIsIm9yaWdpbmFsIjp7ImJsZW5kIjoyNCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUi
        OiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHki
        OnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1C
        aXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjI1LCJraW5kIjoiYmxlbmQiLCJu
        YW1lIjoieG9yIiwib3JpZ2luYWwiOnsiYmxlbmQiOjI1LCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVt
        ZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY29w
        eSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9y
        bUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MjYsImtpbmQiOiJibGVuZCIs
        Im5hbWUiOiJwbHVzRGFya2VyIiwib3JpZ2luYWwiOnsiYmxlbmQiOjI2LCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAw
        MCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAi
        XX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIs
        InRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MjcsImtpbmQi
        OiJibGVuZCIsIm5hbWUiOiJwbHVzTGlnaHRlciIsIm9yaWdpbmFsIjp7ImJsZW5kIjoyNywibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAw
        MDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAw
        MCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1l
        IjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQi
        Oi0yMTQ3NDgzNjQ4LCJraW5kIjoiYmxlbmQiLCJuYW1lIjoicmF3LW1pbiIsIm9yaWdpbmFsIjp7ImJsZW5kIjotMjE0NzQ4MzY0OCwibG9jYWxlIjoiZW5f
        VVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIs
        IjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIz
        ZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAw
        MDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOi0xLCJraW5kIjoiYmxlbmQiLCJuYW1lIjoicmF3LW5lZ2F0aXZlIiwib3JpZ2luYWwiOnsiYmxlbmQiOi0xLCJs
        b2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAw
        MDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFj
        aXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwi
        M2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJpbnB1dCI6MjgsImtpbmQiOiJibGVuZCIsIm5hbWUiOiJyYXctMjgiLCJvcmlnaW5hbCI6eyJibGVuZCI6
        MjgsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNm
        ZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIs
        Im9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIs
        IjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImlucHV0IjoyOSwia2luZCI6ImJsZW5kIiwibmFtZSI6InJhdy0yOSIsIm9yaWdpbmFsIjp7ImJs
        ZW5kIjoyOSwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMi
        OlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImVu
        X1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAi
        LCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwiaW5wdXQiOjIxNDc0ODM2NDcsImtpbmQiOiJibGVuZCIsIm5hbWUiOiJyYXctbWF4Iiwi
        b3JpZ2luYWwiOnsiYmxlbmQiOjIxNDc0ODM2NDcsImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoi
        bGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjYXNlIjow
        LCJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJrb19LUiIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImRhcmsiLCJ0cmFu
        c2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwia2luZCI6InNhbWUtdmFsdWUiLCJv
        cmlnaW5hbCI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJsaWdodCIsInRy
        YW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNhc2UiOjEsImNvcHkiOnsi
        YmxlbmQiOjAsImxvY2FsZSI6ImtvX0tSIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoiZGFyayIsInRyYW5zZm9ybUJpdHMi
        OlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJraW5kIjoic2FtZS12YWx1ZSIsIm9yaWdpbmFsIjp7
        ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0
        cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY2FzZSI6MiwiY29weSI6eyJibGVuZCI6MCwi
        bG9jYWxlIjoia29fS1IiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJkYXJrIiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAw
        MDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImtpbmQiOiJzYW1lLXZhbHVlIiwib3JpZ2luYWwiOnsiYmxlbmQiOjAs
        ImxvY2FsZSI6ImVuX1VTIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoibGlnaHQiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAw
        MDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjYXNlIjozLCJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJr
        b19LUiIsIm9wYWNpdHlCaXRzIjoiMCIsInNjaGVtZSI6ImRhcmsiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAw
        MDAwMDAwMDAwMDAiLCIwIiwiMCJdfSwia2luZCI6InNhbWUtdmFsdWUiLCJvcmlnaW5hbCI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5
        Qml0cyI6IjAiLCJzY2hlbWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIs
        IjAiLCIwIl19fSx7ImNhc2UiOjQsImNvcHkiOnsiYmxlbmQiOjAsImxvY2FsZSI6ImtvX0tSIiwib3BhY2l0eUJpdHMiOiI3ZmY4MDAwMDAwMDAwMDAwIiwi
        c2NoZW1lIjoiZGFyayIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJr
        aW5kIjoic2FtZS12YWx1ZSIsIm9yaWdpbmFsIjp7ImJsZW5kIjowLCJsb2NhbGUiOiJlbl9VUyIsIm9wYWNpdHlCaXRzIjoiN2ZmODAwMDAwMDAwMDAwMCIs
        InNjaGVtZSI6ImxpZ2h0IiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19
        LHsiYmx1ciI6W3siY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6dHJ1ZSwiaW5wdXQiOjAsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjAsInN5bW1l
        dHJpY0RpZmZlcmVuY2UiOjUsInVuaW9uIjo1LCJ2YWx1ZSI6MH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjEsImludGVyc2Vj
        dGlvbiI6MSwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQsInVuaW9uIjo1LCJ2YWx1ZSI6MX0seyJjb250YWlucyI6ZmFsc2UsImVt
        cHR5IjpmYWxzZSwiaW5wdXQiOjIsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjcsInVuaW9uIjo3LCJ2
        YWx1ZSI6Mn0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQsImludGVyc2VjdGlvbiI6NCwic3VidHJhY3RpbmciOjAsInN5bW1l
        dHJpY0RpZmZlcmVuY2UiOjEsInVuaW9uIjo1LCJ2YWx1ZSI6NH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjgsImludGVyc2Vj
        dGlvbiI6MCwic3VidHJhY3RpbmciOjgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEzLCJ1bmlvbiI6MTMsInZhbHVlIjo4fSx7ImNvbnRhaW5zIjp0cnVlLCJl
        bXB0eSI6ZmFsc2UsImlucHV0IjoxNSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6MTAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEwLCJ1bmlvbiI6
        MTUsInZhbHVlIjoxNX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDgsImludGVyc2VjdGlvbiI6MCwic3VidHJh
        Y3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTMsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OH0s
        eyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDksImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjIxNDc0ODM2
        NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTIsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OX0seyJjb250YWlucyI6dHJ1
        ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NDI5NDk2NzI5NSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6NDI5NDk2NzI5MCwic3ltbWV0cmljRGlm
        ZmVyZW5jZSI6NDI5NDk2NzI5MCwidW5pb24iOjQyOTQ5NjcyOTUsInZhbHVlIjo0Mjk0OTY3Mjk1fV0sImNsaXAiOlt7ImNvbnRhaW5zIjpmYWxzZSwiZW1w
        dHkiOnRydWUsImlucHV0IjowLCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjo1LCJ1bmlvbiI6NSwidmFs
        dWUiOjB9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoxLCJpbnRlcnNlY3Rpb24iOjEsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRy
        aWNEaWZmZXJlbmNlIjo0LCJ1bmlvbiI6NSwidmFsdWUiOjF9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoyLCJpbnRlcnNlY3Rp
        b24iOjAsInN1YnRyYWN0aW5nIjoyLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjo3LCJ1bmlvbiI6NywidmFsdWUiOjJ9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0
        eSI6ZmFsc2UsImlucHV0Ijo0LCJpbnRlcnNlY3Rpb24iOjQsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoxLCJ1bmlvbiI6NSwidmFs
        dWUiOjR9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0Ijo4LCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjo4LCJzeW1tZXRy
        aWNEaWZmZXJlbmNlIjoxMywidW5pb24iOjEzLCJ2YWx1ZSI6OH0seyJjb250YWlucyI6dHJ1ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MTUsImludGVyc2Vj
        dGlvbiI6NSwic3VidHJhY3RpbmciOjEwLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoxMCwidW5pb24iOjE1LCJ2YWx1ZSI6MTV9LHsiY29udGFpbnMiOmZhbHNl
        LCJlbXB0eSI6ZmFsc2UsImlucHV0IjoyMTQ3NDgzNjQ4LCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjoyMTQ3NDgzNjQ4LCJzeW1tZXRyaWNEaWZm
        ZXJlbmNlIjoyMTQ3NDgzNjUzLCJ1bmlvbiI6MjE0NzQ4MzY1MywidmFsdWUiOjIxNDc0ODM2NDh9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2Us
        ImlucHV0IjoyMTQ3NDgzNjQ5LCJpbnRlcnNlY3Rpb24iOjEsInN1YnRyYWN0aW5nIjoyMTQ3NDgzNjQ4LCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoyMTQ3NDgz
        NjUyLCJ1bmlvbiI6MjE0NzQ4MzY1MywidmFsdWUiOjIxNDc0ODM2NDl9LHsiY29udGFpbnMiOnRydWUsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQyOTQ5Njcy
        OTUsImludGVyc2VjdGlvbiI6NSwic3VidHJhY3RpbmciOjQyOTQ5NjcyOTAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQyOTQ5NjcyOTAsInVuaW9uIjo0Mjk0
        OTY3Mjk1LCJ2YWx1ZSI6NDI5NDk2NzI5NX1dLCJmaWx0ZXIiOlt7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOnRydWUsImlucHV0IjowLCJpbnRlcnNlY3Rp
        b24iOjAsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjo1LCJ1bmlvbiI6NSwidmFsdWUiOjB9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0
        eSI6ZmFsc2UsImlucHV0IjoxLCJpbnRlcnNlY3Rpb24iOjEsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjo0LCJ1bmlvbiI6NSwidmFs
        dWUiOjF9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoyLCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjoyLCJzeW1tZXRy
        aWNEaWZmZXJlbmNlIjo3LCJ1bmlvbiI6NywidmFsdWUiOjJ9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0Ijo0LCJpbnRlcnNlY3Rp
        b24iOjQsInN1YnRyYWN0aW5nIjowLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoxLCJ1bmlvbiI6NSwidmFsdWUiOjR9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0
        eSI6ZmFsc2UsImlucHV0Ijo4LCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjo4LCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoxMywidW5pb24iOjEzLCJ2
        YWx1ZSI6OH0seyJjb250YWlucyI6dHJ1ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MTUsImludGVyc2VjdGlvbiI6NSwic3VidHJhY3RpbmciOjEwLCJzeW1t
        ZXRyaWNEaWZmZXJlbmNlIjoxMCwidW5pb24iOjE1LCJ2YWx1ZSI6MTV9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoyMTQ3NDgz
        NjQ4LCJpbnRlcnNlY3Rpb24iOjAsInN1YnRyYWN0aW5nIjoyMTQ3NDgzNjQ4LCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoyMTQ3NDgzNjUzLCJ1bmlvbiI6MjE0
        NzQ4MzY1MywidmFsdWUiOjIxNDc0ODM2NDh9LHsiY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoyMTQ3NDgzNjQ5LCJpbnRlcnNlY3Rp
        b24iOjEsInN1YnRyYWN0aW5nIjoyMTQ3NDgzNjQ4LCJzeW1tZXRyaWNEaWZmZXJlbmNlIjoyMTQ3NDgzNjUyLCJ1bmlvbiI6MjE0NzQ4MzY1MywidmFsdWUi
        OjIxNDc0ODM2NDl9LHsiY29udGFpbnMiOnRydWUsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQyOTQ5NjcyOTUsImludGVyc2VjdGlvbiI6NSwic3VidHJhY3Rp
        bmciOjQyOTQ5NjcyOTAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQyOTQ5NjcyOTAsInVuaW9uIjo0Mjk0OTY3Mjk1LCJ2YWx1ZSI6NDI5NDk2NzI5NX1dLCJn
        cmFkaWVudCI6W3siY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6dHJ1ZSwiaW5wdXQiOjAsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjAsInN5bW1l
        dHJpY0RpZmZlcmVuY2UiOjUsInVuaW9uIjo1LCJ2YWx1ZSI6MH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjEsImludGVyc2Vj
        dGlvbiI6MSwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQsInVuaW9uIjo1LCJ2YWx1ZSI6MX0seyJjb250YWlucyI6ZmFsc2UsImVt
        cHR5IjpmYWxzZSwiaW5wdXQiOjIsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjcsInVuaW9uIjo3LCJ2
        YWx1ZSI6Mn0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQsImludGVyc2VjdGlvbiI6NCwic3VidHJhY3RpbmciOjAsInN5bW1l
        dHJpY0RpZmZlcmVuY2UiOjEsInVuaW9uIjo1LCJ2YWx1ZSI6NH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjgsImludGVyc2Vj
        dGlvbiI6MCwic3VidHJhY3RpbmciOjgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEzLCJ1bmlvbiI6MTMsInZhbHVlIjo4fSx7ImNvbnRhaW5zIjp0cnVlLCJl
        bXB0eSI6ZmFsc2UsImlucHV0IjoxNSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6MTAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEwLCJ1bmlvbiI6
        MTUsInZhbHVlIjoxNX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDgsImludGVyc2VjdGlvbiI6MCwic3VidHJh
        Y3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTMsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OH0s
        eyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDksImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjIxNDc0ODM2
        NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTIsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OX0seyJjb250YWlucyI6dHJ1
        ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NDI5NDk2NzI5NSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6NDI5NDk2NzI5MCwic3ltbWV0cmljRGlm
        ZmVyZW5jZSI6NDI5NDk2NzI5MCwidW5pb24iOjQyOTQ5NjcyOTUsInZhbHVlIjo0Mjk0OTY3Mjk1fV0sImtpbmQiOiJvcHRpb25zIiwibmFtZWQiOnsiYmx1
        ci1kaXRoZXIiOjIsImJsdXItb3BhcXVlIjoxLCJjbGlwLWludmVyc2UiOjEsImZpbHRlci1saW5lYXIiOjEsImdyYWRpZW50LWxpbmVhciI6NCwiZ3JhZGll
        bnQtbWlycm9yIjoyLCJncmFkaWVudC1yZXBlYXQiOjEsInNoYWRvdy1hYm92ZSI6MSwic2hhZG93LWRpc2FibGUtZ3JvdXAiOjgsInNoYWRvdy1pbnZlcnNl
        Ijo0LCJzaGFkb3ctb25seSI6Mn0sInNoYWRvdyI6W3siY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6dHJ1ZSwiaW5wdXQiOjAsImludGVyc2VjdGlvbiI6MCwi
        c3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjUsInVuaW9uIjo1LCJ2YWx1ZSI6MH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxz
        ZSwiaW5wdXQiOjEsImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQsInVuaW9uIjo1LCJ2YWx1ZSI6MX0s
        eyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIsInN5bW1ldHJpY0RpZmZl
        cmVuY2UiOjcsInVuaW9uIjo3LCJ2YWx1ZSI6Mn0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQsImludGVyc2VjdGlvbiI6NCwi
        c3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEsInVuaW9uIjo1LCJ2YWx1ZSI6NH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxz
        ZSwiaW5wdXQiOjgsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEzLCJ1bmlvbiI6MTMsInZhbHVlIjo4
        fSx7ImNvbnRhaW5zIjp0cnVlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoxNSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6MTAsInN5bW1ldHJpY0Rp
        ZmZlcmVuY2UiOjEwLCJ1bmlvbiI6MTUsInZhbHVlIjoxNX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDgsImlu
        dGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTMsInVuaW9uIjoyMTQ3NDgzNjUz
        LCJ2YWx1ZSI6MjE0NzQ4MzY0OH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDksImludGVyc2VjdGlvbiI6MSwi
        c3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTIsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4
        MzY0OX0seyJjb250YWlucyI6dHJ1ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NDI5NDk2NzI5NSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6NDI5
        NDk2NzI5MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NDI5NDk2NzI5MCwidW5pb24iOjQyOTQ5NjcyOTUsInZhbHVlIjo0Mjk0OTY3Mjk1fV19XQ==
        """
}
