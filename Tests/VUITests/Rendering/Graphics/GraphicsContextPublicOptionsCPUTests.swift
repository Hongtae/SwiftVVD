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
        cmlnaW5hbCI6eyJibGVuZCI6MCwibG9jYWxlIjoia29fS1IiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJkYXJrIiwidHJh
        bnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX19LHsiY2FzZSI6MSwiY29weSI6eyJi
        bGVuZCI6MCwibG9jYWxlIjoia29fS1IiLCJvcGFjaXR5Qml0cyI6IjNmZjAwMDAwMDAwMDAwMDAiLCJzY2hlbWUiOiJkYXJrIiwidHJhbnNmb3JtQml0cyI6
        WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiXX0sImtpbmQiOiJzYW1lLXZhbHVlIiwib3JpZ2luYWwiOnsi
        YmxlbmQiOjAsImxvY2FsZSI6ImtvX0tSIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoiZGFyayIsInRyYW5zZm9ybUJpdHMi
        OlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19fSx7ImNhc2UiOjIsImNvcHkiOnsiYmxlbmQiOjAsImxv
        Y2FsZSI6ImtvX0tSIiwib3BhY2l0eUJpdHMiOiIzZmYwMDAwMDAwMDAwMDAwIiwic2NoZW1lIjoiZGFyayIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAw
        MDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJraW5kIjoic2FtZS12YWx1ZSIsIm9yaWdpbmFsIjp7ImJsZW5kIjowLCJs
        b2NhbGUiOiJrb19LUiIsIm9wYWNpdHlCaXRzIjoiM2ZmMDAwMDAwMDAwMDAwMCIsInNjaGVtZSI6ImRhcmsiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAw
        MDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJjYXNlIjozLCJjb3B5Ijp7ImJsZW5kIjowLCJsb2NhbGUiOiJrb19L
        UiIsIm9wYWNpdHlCaXRzIjoiMCIsInNjaGVtZSI6ImRhcmsiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAw
        MDAwMDAwMDAiLCIwIiwiMCJdfSwia2luZCI6InNhbWUtdmFsdWUiLCJvcmlnaW5hbCI6eyJibGVuZCI6MCwibG9jYWxlIjoia29fS1IiLCJvcGFjaXR5Qml0
        cyI6IjAiLCJzY2hlbWUiOiJkYXJrIiwidHJhbnNmb3JtQml0cyI6WyIzZmYwMDAwMDAwMDAwMDAwIiwiMCIsIjAiLCIzZmYwMDAwMDAwMDAwMDAwIiwiMCIs
        IjAiXX19LHsiY2FzZSI6NCwiY29weSI6eyJibGVuZCI6MCwibG9jYWxlIjoiZW5fVVMiLCJvcGFjaXR5Qml0cyI6IjdmZjgwMDAwMDAwMDAwMDAiLCJzY2hl
        bWUiOiJsaWdodCIsInRyYW5zZm9ybUJpdHMiOlsiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIiwiM2ZmMDAwMDAwMDAwMDAwMCIsIjAiLCIwIl19LCJraW5k
        Ijoic2FtZS12YWx1ZSIsIm9yaWdpbmFsIjp7ImJsZW5kIjowLCJsb2NhbGUiOiJrb19LUiIsIm9wYWNpdHlCaXRzIjoiN2ZmODAwMDAwMDAwMDAwMCIsInNj
        aGVtZSI6ImRhcmsiLCJ0cmFuc2Zvcm1CaXRzIjpbIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCIsIjNmZjAwMDAwMDAwMDAwMDAiLCIwIiwiMCJdfX0seyJi
        bHVyIjpbeyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijp0cnVlLCJpbnB1dCI6MCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmlj
        RGlmZmVyZW5jZSI6NSwidW5pb24iOjUsInZhbHVlIjowfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MSwiaW50ZXJzZWN0aW9u
        IjoxLCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NCwidW5pb24iOjUsInZhbHVlIjoxfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHki
        OmZhbHNlLCJpbnB1dCI6MiwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6Miwic3ltbWV0cmljRGlmZmVyZW5jZSI6NywidW5pb24iOjcsInZhbHVl
        IjoyfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NCwiaW50ZXJzZWN0aW9uIjo0LCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmlj
        RGlmZmVyZW5jZSI6MSwidW5pb24iOjUsInZhbHVlIjo0fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6OCwiaW50ZXJzZWN0aW9u
        IjowLCJzdWJ0cmFjdGluZyI6OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MTMsInVuaW9uIjoxMywidmFsdWUiOjh9LHsiY29udGFpbnMiOnRydWUsImVtcHR5
        IjpmYWxzZSwiaW5wdXQiOjE1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjoxMCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MTAsInVuaW9uIjoxNSwi
        dmFsdWUiOjE1fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGlu
        ZyI6MjE0NzQ4MzY0OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MywidW5pb24iOjIxNDc0ODM2NTMsInZhbHVlIjoyMTQ3NDgzNjQ4fSx7ImNv
        bnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OSwiaW50ZXJzZWN0aW9uIjoxLCJzdWJ0cmFjdGluZyI6MjE0NzQ4MzY0OCwi
        c3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MiwidW5pb24iOjIxNDc0ODM2NTMsInZhbHVlIjoyMTQ3NDgzNjQ5fSx7ImNvbnRhaW5zIjp0cnVlLCJl
        bXB0eSI6ZmFsc2UsImlucHV0Ijo0Mjk0OTY3Mjk1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjo0Mjk0OTY3MjkwLCJzeW1tZXRyaWNEaWZmZXJl
        bmNlIjo0Mjk0OTY3MjkwLCJ1bmlvbiI6NDI5NDk2NzI5NSwidmFsdWUiOjQyOTQ5NjcyOTV9XSwiY2xpcCI6W3siY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6
        dHJ1ZSwiaW5wdXQiOjAsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjUsInVuaW9uIjo1LCJ2YWx1ZSI6
        MH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjEsImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0Rp
        ZmZlcmVuY2UiOjQsInVuaW9uIjo1LCJ2YWx1ZSI6MX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIsImludGVyc2VjdGlvbiI6
        MCwic3VidHJhY3RpbmciOjIsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjcsInVuaW9uIjo3LCJ2YWx1ZSI6Mn0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijpm
        YWxzZSwiaW5wdXQiOjQsImludGVyc2VjdGlvbiI6NCwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEsInVuaW9uIjo1LCJ2YWx1ZSI6
        NH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjgsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjgsInN5bW1ldHJpY0Rp
        ZmZlcmVuY2UiOjEzLCJ1bmlvbiI6MTMsInZhbHVlIjo4fSx7ImNvbnRhaW5zIjp0cnVlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoxNSwiaW50ZXJzZWN0aW9u
        Ijo1LCJzdWJ0cmFjdGluZyI6MTAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEwLCJ1bmlvbiI6MTUsInZhbHVlIjoxNX0seyJjb250YWlucyI6ZmFsc2UsImVt
        cHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDgsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVu
        Y2UiOjIxNDc0ODM2NTMsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5w
        dXQiOjIxNDc0ODM2NDksImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTIs
        InVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OX0seyJjb250YWlucyI6dHJ1ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NDI5NDk2NzI5NSwi
        aW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6NDI5NDk2NzI5MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NDI5NDk2NzI5MCwidW5pb24iOjQyOTQ5Njcy
        OTUsInZhbHVlIjo0Mjk0OTY3Mjk1fV0sImZpbHRlciI6W3siY29udGFpbnMiOmZhbHNlLCJlbXB0eSI6dHJ1ZSwiaW5wdXQiOjAsImludGVyc2VjdGlvbiI6
        MCwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjUsInVuaW9uIjo1LCJ2YWx1ZSI6MH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijpm
        YWxzZSwiaW5wdXQiOjEsImludGVyc2VjdGlvbiI6MSwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjQsInVuaW9uIjo1LCJ2YWx1ZSI6
        MX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIsInN5bW1ldHJpY0Rp
        ZmZlcmVuY2UiOjcsInVuaW9uIjo3LCJ2YWx1ZSI6Mn0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjQsImludGVyc2VjdGlvbiI6
        NCwic3VidHJhY3RpbmciOjAsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEsInVuaW9uIjo1LCJ2YWx1ZSI6NH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijpm
        YWxzZSwiaW5wdXQiOjgsImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjEzLCJ1bmlvbiI6MTMsInZhbHVl
        Ijo4fSx7ImNvbnRhaW5zIjp0cnVlLCJlbXB0eSI6ZmFsc2UsImlucHV0IjoxNSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6MTAsInN5bW1ldHJp
        Y0RpZmZlcmVuY2UiOjEwLCJ1bmlvbiI6MTUsInZhbHVlIjoxNX0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDgs
        ImludGVyc2VjdGlvbiI6MCwic3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTMsInVuaW9uIjoyMTQ3NDgz
        NjUzLCJ2YWx1ZSI6MjE0NzQ4MzY0OH0seyJjb250YWlucyI6ZmFsc2UsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjIxNDc0ODM2NDksImludGVyc2VjdGlvbiI6
        MSwic3VidHJhY3RpbmciOjIxNDc0ODM2NDgsInN5bW1ldHJpY0RpZmZlcmVuY2UiOjIxNDc0ODM2NTIsInVuaW9uIjoyMTQ3NDgzNjUzLCJ2YWx1ZSI6MjE0
        NzQ4MzY0OX0seyJjb250YWlucyI6dHJ1ZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NDI5NDk2NzI5NSwiaW50ZXJzZWN0aW9uIjo1LCJzdWJ0cmFjdGluZyI6
        NDI5NDk2NzI5MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NDI5NDk2NzI5MCwidW5pb24iOjQyOTQ5NjcyOTUsInZhbHVlIjo0Mjk0OTY3Mjk1fV0sImdyYWRp
        ZW50IjpbeyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijp0cnVlLCJpbnB1dCI6MCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmlj
        RGlmZmVyZW5jZSI6NSwidW5pb24iOjUsInZhbHVlIjowfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MSwiaW50ZXJzZWN0aW9u
        IjoxLCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NCwidW5pb24iOjUsInZhbHVlIjoxfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHki
        OmZhbHNlLCJpbnB1dCI6MiwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6Miwic3ltbWV0cmljRGlmZmVyZW5jZSI6NywidW5pb24iOjcsInZhbHVl
        IjoyfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NCwiaW50ZXJzZWN0aW9uIjo0LCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmlj
        RGlmZmVyZW5jZSI6MSwidW5pb24iOjUsInZhbHVlIjo0fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6OCwiaW50ZXJzZWN0aW9u
        IjowLCJzdWJ0cmFjdGluZyI6OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MTMsInVuaW9uIjoxMywidmFsdWUiOjh9LHsiY29udGFpbnMiOnRydWUsImVtcHR5
        IjpmYWxzZSwiaW5wdXQiOjE1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjoxMCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MTAsInVuaW9uIjoxNSwi
        dmFsdWUiOjE1fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGlu
        ZyI6MjE0NzQ4MzY0OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MywidW5pb24iOjIxNDc0ODM2NTMsInZhbHVlIjoyMTQ3NDgzNjQ4fSx7ImNv
        bnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OSwiaW50ZXJzZWN0aW9uIjoxLCJzdWJ0cmFjdGluZyI6MjE0NzQ4MzY0OCwi
        c3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MiwidW5pb24iOjIxNDc0ODM2NTMsInZhbHVlIjoyMTQ3NDgzNjQ5fSx7ImNvbnRhaW5zIjp0cnVlLCJl
        bXB0eSI6ZmFsc2UsImlucHV0Ijo0Mjk0OTY3Mjk1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjo0Mjk0OTY3MjkwLCJzeW1tZXRyaWNEaWZmZXJl
        bmNlIjo0Mjk0OTY3MjkwLCJ1bmlvbiI6NDI5NDk2NzI5NSwidmFsdWUiOjQyOTQ5NjcyOTV9XSwia2luZCI6Im9wdGlvbnMiLCJuYW1lZCI6eyJibHVyLWRp
        dGhlciI6MiwiYmx1ci1vcGFxdWUiOjEsImNsaXAtaW52ZXJzZSI6MSwiZmlsdGVyLWxpbmVhciI6MSwiZ3JhZGllbnQtbGluZWFyIjo0LCJncmFkaWVudC1t
        aXJyb3IiOjIsImdyYWRpZW50LXJlcGVhdCI6MSwic2hhZG93LWFib3ZlIjoxLCJzaGFkb3ctZGlzYWJsZS1ncm91cCI6OCwic2hhZG93LWludmVyc2UiOjQs
        InNoYWRvdy1vbmx5IjoyfSwic2hhZG93IjpbeyJjb250YWlucyI6ZmFsc2UsImVtcHR5Ijp0cnVlLCJpbnB1dCI6MCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0
        cmFjdGluZyI6MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NSwidW5pb24iOjUsInZhbHVlIjowfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJp
        bnB1dCI6MSwiaW50ZXJzZWN0aW9uIjoxLCJzdWJ0cmFjdGluZyI6MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6NCwidW5pb24iOjUsInZhbHVlIjoxfSx7ImNv
        bnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MiwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6Miwic3ltbWV0cmljRGlmZmVyZW5j
        ZSI6NywidW5pb24iOjcsInZhbHVlIjoyfSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6NCwiaW50ZXJzZWN0aW9uIjo0LCJzdWJ0
        cmFjdGluZyI6MCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MSwidW5pb24iOjUsInZhbHVlIjo0fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJp
        bnB1dCI6OCwiaW50ZXJzZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MTMsInVuaW9uIjoxMywidmFsdWUiOjh9LHsi
        Y29udGFpbnMiOnRydWUsImVtcHR5IjpmYWxzZSwiaW5wdXQiOjE1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjoxMCwic3ltbWV0cmljRGlmZmVy
        ZW5jZSI6MTAsInVuaW9uIjoxNSwidmFsdWUiOjE1fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OCwiaW50ZXJz
        ZWN0aW9uIjowLCJzdWJ0cmFjdGluZyI6MjE0NzQ4MzY0OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MywidW5pb24iOjIxNDc0ODM2NTMsInZh
        bHVlIjoyMTQ3NDgzNjQ4fSx7ImNvbnRhaW5zIjpmYWxzZSwiZW1wdHkiOmZhbHNlLCJpbnB1dCI6MjE0NzQ4MzY0OSwiaW50ZXJzZWN0aW9uIjoxLCJzdWJ0
        cmFjdGluZyI6MjE0NzQ4MzY0OCwic3ltbWV0cmljRGlmZmVyZW5jZSI6MjE0NzQ4MzY1MiwidW5pb24iOjIxNDc0ODM2NTMsInZhbHVlIjoyMTQ3NDgzNjQ5
        fSx7ImNvbnRhaW5zIjp0cnVlLCJlbXB0eSI6ZmFsc2UsImlucHV0Ijo0Mjk0OTY3Mjk1LCJpbnRlcnNlY3Rpb24iOjUsInN1YnRyYWN0aW5nIjo0Mjk0OTY3
        MjkwLCJzeW1tZXRyaWNEaWZmZXJlbmNlIjo0Mjk0OTY3MjkwLCJ1bmlvbiI6NDI5NDk2NzI5NSwidmFsdWUiOjQyOTQ5NjcyOTV9XX1d
        """
}
