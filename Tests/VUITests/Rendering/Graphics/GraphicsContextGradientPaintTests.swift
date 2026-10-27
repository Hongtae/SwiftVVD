import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextGradientPaintTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?
    override func setUpWithError() throws { device = try makeGraphicsTestDeviceContext() }
    override func tearDownWithError() throws { retainedDeviceResources = nil; device = nil }

    private func render(palette: Int, route: Int, transformed: Bool,
                        resolved: Bool, recorded: Bool) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 24, height: 12)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        func paint(_ context: inout GraphicsContext) {
            let red = Color(.sRGB, red: 1, green: 0, blue: 0)
            let green = Color(.sRGB, red: 0, green: 1, blue: 0, opacity: palette == 0 ? 1 : 0.25)
            let blue = Color(.sRGB, red: 0, green: 0, blue: 1)
            let gradient = palette == 2
                ? Gradient(stops: [.init(color: red, location: 0.15),
                    .init(color: green, location: 0.4), .init(color: blue, location: 0.85)])
                : Gradient(colors: [red, green])
            let start = CGPoint(x: 4, y: 2), end = CGPoint(x: 20, y: 2)
            let shading: GraphicsContext.Shading
            switch route {
            case 0: shading = .linearGradient(gradient, startPoint: start, endPoint: end)
            case 1: shading = .linearGradient(gradient, startPoint: start, endPoint: end, options: .linearColor)
            case 2: shading = .style(LinearGradient(gradient: gradient, startPoint: .leading, endPoint: .trailing))
            case 3: shading = .style(.linearGradient(gradient.colorSpace(.device), startPoint: .leading, endPoint: .trailing))
            case 4: shading = .style(.linearGradient(gradient.colorSpace(.perceptual), startPoint: .leading, endPoint: .trailing))
            case 5: shading = .linearGradient(gradient.colorSpace(.device), startPoint: start, endPoint: end)
            case 6: shading = .linearGradient(gradient.colorSpace(.perceptual), startPoint: start, endPoint: end)
            default: shading = .linearGradient(gradient.colorSpace(.perceptual), startPoint: start, endPoint: end, options: .linearColor)
            }
            if transformed {
                context.translateBy(x: 3, y: 1)
                context.scaleBy(x: 0.75, y: 1)
            }
            context.fill(Path(CGRect(x: 4, y: 2, width: 16, height: 8)),
                with: resolved ? context.resolve(shading) : shading, style: .init(antialiased: false))
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "gradient paint readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    func testRetainedGradientColorSpaceAcrossDrawingRoutes() throws {
        for palette in 0..<3 {
            for route in 0..<8 {
                for transformed in [false, true] {
                    for resolved in [false, true] {
                        let space = route == 1 || route == 7 ? 1 : route == 3 || route == 5 || (route == 0 && !resolved) ? 0 : 2
                        let reference = expected(palette: palette, transformed: transformed, space: space)
                        var immediate: [UInt8] = []
                        for recorded in [false, true] {
                            let pixels = try render(palette: palette, route: route,
                                transformed: transformed, resolved: resolved, recorded: recorded)
                            let label = "palette \(palette), route \(route), transformed \(transformed), resolved \(resolved), recorded \(recorded)"
                            let errors = zip(pixels, reference).map { abs(Int($0) - Int($1)) }
                            // Spatial byte dither permits one unit. The opaque
                            // perceptual conversion has at most three additional
                            // one-unit rounding differences across the full image.
                            let perceptualRounding = palette == 0 && space == 2
                            let deviceRounding = palette == 2 && route == 0 && !resolved && !transformed
                            XCTAssertLessThanOrEqual(errors.max()!, perceptualRounding || deviceRounding ? 2 : 1, label)
                            XCTAssertLessThanOrEqual(errors.filter { $0 > 1 }.count,
                                perceptualRounding ? 3 : deviceRounding ? 1 : 0, label)
                            for pixel in 0..<(24 * 12) where reference[pixel * 4 + 3] == 0 {
                                XCTAssertEqual(Array(pixels[pixel * 4..<pixel * 4 + 4]), [0, 0, 0, 0], label)
                            }
                            if recorded { XCTAssertEqual(pixels, immediate, label) }
                            else { immediate = pixels }
                            if let output = ProcessInfo.processInfo.environment["VUI_GRADIENT_PAINT_CAPTURE"] {
                                let directory = URL(fileURLWithPath: output, isDirectory: true)
                                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                                let index = palette * 32 + route * 4 + (transformed ? 2 : 0) + (resolved ? 1 : 0)
                                try Data(pixels).write(to: directory.appendingPathComponent("\(index)-\(recorded ? "recorded" : "immediate").rgba"))
                            }
                        }
                    }
                }
            }
        }
    }

    private func expected(palette: Int, transformed: Bool, space: Int) -> [UInt8] {
        let data = Array(Data(base64Encoded: gradientPaintPixels[palette * 6 + (transformed ? 3 : 0) + space])!)
        let width = transformed ? 12 : 16, x = transformed ? 6 : 4, y = transformed ? 3 : 2
        var pixels = [UInt8](repeating: 0, count: 24 * 12 * 4)
        for row in 0..<8 {
            pixels.replaceSubrange(((y + row) * 24 + x) * 4..<((y + row) * 24 + x + width) * 4,
                with: data[row * width * 4..<(row + 1) * width * 4])
        }
        return pixels
    }
}

private let gradientPaintPixels: [String] = [
    "9wgA/+YXAP/XKAD/yDgA/7dHAP+oVwD/l2gA/4d3Af93iAD/aJcA/1enAP9IuAD/OMcA/yjXAP8X5wD/CPcA//cIAP/oGAH/1ygA/8c4AP+3SAD/p1gA/5dnAP+HdwD/eIcB/2iXAP9XpwD/R7YA/zjHAP8o2AD/GOcA/wn3Af/3CAD/5xkA/9cpAP/HOAH/uEcA/6dYAP+YZwH/h3gA/3eHAP9nmAD/V6cA/0e4AP84xwD/KNcA/xjnAP8J9wD/9ggB/+cXAP/XJwD/xzgA/7dIAP+nWAD/mGgB/4h4AP93hwD/aJcA/1inAf9HuAD/OMcB/ynXAf8X5wD/B/cA//cJAP/nGAD/1ygA/8c4AP+3SAD/qFcA/5dnAP+HdwD/d4gB/2iXAP9YpwD/SLcA/zfHAP8o1wD/GOcA/wj2AP/4CAD/5xgA/9coAf/IOAD/t0kB/6ZYAP+YaAD/iHgA/3iHAP9nmAD/V6cA/0i3AP84yAD/KNcA/xnnAP8I9wD/9wcA/+cYAP/YKAD/xzgA/7hIAP+nVwD/l2gA/4d3AP93hwD/aJgA/1inAf9HuAD/OMcA/yfYAP8Y5wH/CPgA//gIAP/oGAD/1ycA/8c3AP+3RwD/qFgA/5hoAP+HeAD/eIcA/2iYAP9XpwD/SLgA/zjHAP8o1wD/F+cA/wj3AP8=",
    "/DEA//RWAP/tbgD/5YIA/9yQAP/VngD/y6sA/8C2Af+2wQD/q8oA/57UAP+S3gD/geQA/2/tAP9W9QD/MvwA//wxAP/1VgH/7W4A/+WBAP/ckQD/1J8A/8urAP/BtgD/t8EB/6vLAP+e1AD/kdwA/4HkAP9u7QD/VvQA/zL7Af/8MgD/9FcA/+1vAP/lgQH/3ZAA/9SfAP/LqgH/wLcA/7bBAP+rzAD/n9QA/5DdAP+B5QD/b+0A/1b0AP8y/AD/+zIB//RWAP/tbgD/5YEA/92RAP/TnwD/y6sB/8G2AP+2wQD/rMsA/5/TAf+Q3QD/geUB/2/tAf9W9QD/MfwA//wyAP/1VgD/7W4A/+WBAP/dkQD/1J4A/8qqAP/BtgD/tcIB/6zLAP+f1AD/kdwA/4DkAP9u7QD/VvUA/zL7AP/8MgD/9FYA/+1vAf/lgQD/3ZIB/9OfAP/LqwD/wrcA/7bBAP+rywD/ntQA/5HdAP+B5QD/bu0A/1f1AP8y+wD/+zEA//RWAP/tbwD/5IEA/92RAP/UngD/y6sA/8G2AP+2wQD/q8sA/5/UAf+Q3QD/geQA/27tAP9W9AH/MfwA//wxAP/1VgD/7W4A/+WAAP/ckAD/1J8A/8yrAP/BtgD/tsEA/6zLAP+e1AD/kd0A/4HlAP9u7QD/VvQA/zL7AP8=",
    "/SYA//hFAP/0WgH/8GwB/+l6AP/kiQD/3ZcA/9SiA//LrwD/wboA/7XFAv+o0QD/mNoB/4TlAv9o8AL/PvoB//0mAP/6RQH/9VoA/+9sAP/qewH/44oA/92WAP/VogL/zK8A/8G6AP+1xQH/p9AA/5jaAf+D5gL/aO8B/z75Av/9JgD/+UYA//RbAP/wbAL/6noB/+SKAP/dlgH/1KMC/8uuAP/BuwD/tsUC/6bRAP+Z2wH/hOUC/2jwAv8++gD//CYB//lEAP/1WgH/8GwB/+p7AP/jigD/3ZYB/9WiAv/LrwD/wroA/7bEA/+m0QD/mNoC/4TlA/9o8AH/PfoB//0nAP/5RQD/9FoA/+9sAP/qewD/5IkA/9yWAP/UogL/yq8A/8K6AP+2xAL/p9AA/5faAf+D5QL/aPAB/z75Af/+JgD/+UUA//RbAf/wawH/6nwB/+OJAP/dlwD/1aMC/8uuAP/BugD/tcUC/6fQAP+Y2wL/g+UC/2nwAv8++QH//SYA//lFAP/1WwD/72wB/+t7Af/jiQD/3ZYB/9SiAv/LrgD/wboA/7bEA/+m0QD/mNoC/4PmAv9o7wL/PvoB//4mAP/6RQD/9FoA//BrAP/qegH/5IkA/96WAP/VogL/y64A/8K6AP+1xQH/p9EA/5jbAv+D5gL/aPAB/z75Af8=",
    "9QsA/98gAP/JNQD/tEsA/59fAP+KdQD/dooB/2CfAP9KtQD/NckA/yDfAP8K9QD/9AsA/98gAf/KNAD/tUsA/59fAf+KdQD/dIoA/1+gAP9KtQD/NcoA/yHfAP8L9AD/9QoA/98gAP/KNQD/tEsA/6BgAf+LdQD/dYoA/2CfAP9KtAH/NcsA/yDfAf8L9AH/9AsA/98gAP/KNQD/tUoA/59fAP+KdQD/dIsB/2CfAP9KtAD/NcoA/x/fAP8K9AD/9AsB/+AgAP/KNgH/tEsA/6BgAP+LdgD/dYoA/2CfAP9KtQD/NsoA/yDgAP8L9AD/9QsA/98gAP/LNQD/tEoA/59gAP+KdAD/dIoA/2CgAP9LtAH/NcoA/yDfAP8K9QD/9AoA/98fAP/KNQD/tUsA/6BgAP+KdQD/dYoA/2CgAP9KtQD/NsoA/yDfAP8L9QD/9AsB/+AhAP/JNQD/tEoA/59fAP+KdQD/dooB/2CfAP9KtQD/NckA/yDfAP8K9QD/",
    "+zkA//BjAP/mfgD/25QA/8+lAP/CtAD/tcIB/6XPAP+T2wD/fuUA/2PwAP85+wD/+joA//FjAf/mfQD/25QA/9CkAf/CtQD/tMIA/6XQAP+T2wD/feYA/2TxAP86+gD/+zkA//FjAP/mfgD/25QA/9ClAf/DtAD/tMIA/6bPAP+T2wH/fucA/2PxAf86+gH/+jkA//BjAP/mfgD/3JMA/8+kAP/CtAD/s8MB/6bPAP+T2wD/fuYA/2PwAP85+gD/+joB//FjAP/mfwH/2pMA/9ClAP/DtQD/tMIA/6XQAP+T2wD/fuYA/2PxAP85+gD/+zoA//BjAP/nfgD/25IA/8+lAP/CtAD/tMIA/6XQAP+T2wH/fuYA/2TwAP85+wD/+jkA//FjAP/mfgD/3JMA/9ClAP/CtAD/tMIA/6bQAP+S2wD/fuYA/2TxAP85+wD/+joB//FkAP/lfgD/25MA/8+lAP/CtQD/tcIB/6XPAP+T2wD/feUA/2PwAP85+wD/",
    "/SwA//dQAP/waQH/6H8A/+CQAP/WoQD/yrAA/7y/AP+qzgD/lNwA/3fqAP9F+QD//S0A//dQAv/xaAH/6X8A/+CPAf/VoQD/ybAA/7zAAP+qzgD/k90A/3frAP9F+QD//SwA//dQAf/xaQD/6H4A/+CQAv/WoQD/ybAA/72/AP+qzgD/lN0A/3fqAf9G+QD//CwA//dQAf/xaQD/6X4A/9+PAf/VoAD/ybEA/72/AP+qzgD/lNwA/3bqAP9F+AD//S0B//hPAf/xagH/6H4A/+CQAP/WoQD/yrAA/7y/AP+qzgD/lN0A/3frAf9F+QD//S0A//dQAf/xaQH/6H0A/+CQAf/WoAD/ybAA/7y/AP+qzgD/lN0A/3fqAf9F+QD//SwA//dPAf/waQH/6X4A/+GQAf/WoQD/yrAA/72/AP+pzgD/lN0A/3fqAf9F+QD//C0B//hQAf/waQD/6H4A/9+QAf/VoQD/yrAA/7y/AP+pzwD/k9wA/3bqAf9F+QD/",
    "9wIA+eYGAO3XCgDhxw8A1bcRAMmoFgC9lxoAsYceAKV3IgCZaCYAjVcqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcCAPnoBgHt1woA4ccOANW3EgDJpxYAvZcaALGHHgCleCIAmWgmAI1YKgCBSC0AdjgyAGooNgBeGDoAUgg+AEb3AgD55wcA7dcLAOHHDgHVuBEAyacWAL2YGgCxhx4ApXciAJlnJgCNWCoAgUcuAHY4MgBqKDYAXhg6AFIIPgBG9gIB+ecFAO3XCQDhxw4A1bcSAMmnFgC9mBoAsYgeAKV3IgCZaCYAjVgqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcDAPnnBgDt1woA4ccOANW3EgDJqBYAvZcZALGHHgCldyIAmWgmAI1YKgCBSC4AdjgyAGooNgBeGDoAUgg+AEb4AgD55wYA7dcKAOHIDgDVtxMByacWAL2YGgCxiB4ApXgiAJloJgCNWCoAgUguAHY4MgBqKDYAXhg6AFIIPgBG9wEA+ecGAO3XCgDhxw4A1bgSAMmnFQC9lxoAsYcdAKV3IgCZaCYAjVgqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcCAPnoBgDt1wkA4ccOANW3EgDJqBYAvZgaALGHHgCleCIAmWgmAI1XKgCBSC4AdjgyAGooNgBeGDoAUgg+AEY=",
    "+BUA+eopAO3dNADhzz0A1cFCAMm0RwC9pUsAsZdMAKWJTgCZfE4AjW1OAIFfTgB2UEsAakBJAF4vRgBSGkIARvkVAPnrKQHt3TQA4c89ANXBQgDJs0cAvaVKALGXTAClik4AmXxOAI1tTgCBXk0AdlBLAGpASgBeL0YAUhpCAEb5FgD56ioA7d01AOHPPQHVwkIAybRHAL2lSgCxl00ApYlOAJl7TwCNbU4AgV5OAHZQTABqQEkAXi9GAFIaQgBG+BYB+eooAO3dNADhzz0A1cFCAMmzRwC9pkoAsZhNAKWJTgCZfE4AjW1OAIFeTgB2UEwAakBJAF4vRgBSGkIARvkWAPnrKQDt3DQA4c89ANXBQgDJtEcAvaVKALGXTACliU4AmXxOAI1tTgCBX00Adk9LAGpASQBeL0YAUhpCAEb5FgD56ikA7d01AOHPPADVwUMBybNHAL2mSgCxmE0ApYlOAJl7TwCNbU4AgV9NAHZQTABqQEkAXi9GAFIaQgBG+BUA+eopAO3dNQDhzz0A1cJDAMmzRgC9pUoAsZdMAKWJTgCZe08AjW1OAIFeTQB2UEsAakBKAF4vRgBSGkIARvkVAPnrKQDt3TQA4c88ANXBQgDJtEcAvaZKALGXTQCliU4AmXxPAI1tTgCBX00AdlBMAGpASQBeL0YAUhpCAEY=",
    "+BAA+esgAO3fKAHh0jAA1cQ0AMm4OQC9qz0AsZ0+AqWQQgCZg0IBjXRDAYFnRAB2WEMAakhDAF42QgBSIEEBRvkQAPnsIAHt3ygA4dIwANXENQHJtzoAvas8ALGePwGlkEEAmYNCAY10QwGBZkMAdlhDAGpIQwBeNkIAUiBAAUb5EAD56yEA7d8pAOHSMADVxTQBybg6AL2rPAGxnT8BpZBBAJmCQwGNdEMBgWZEAHZYRABqSEMAXjZCAFIgQQBG+BEB+esgAO3fKAHh0jAA1cU1Acm3OgC9qzwBsZ4/AaWQQQCZg0IBjXVDAYFmRAB2WEMAakhDAF42QgBSH0EBRvkRAPnrIADt3ygA4dIwANXFNQDJuDoAvas8ALGePwGlj0IAmYNCAY10QwGBZ0QAdldDAGpIQwBeNkIAUiBAAUb5EQD56yAA7d8oAeHSMADVxTUCybc6AL2rPQCxnj8BpZBBAJmCQgGNdEMBgWdEAHZYRABqSEMAXjdCAFIgQAFG+BAA+esgAO3fKADh0jAA1cU1Acm3OQC9qzwBsZ4+AaWQQQCZgkIBjXVDAYFmRAB2WEMAakhDAF42QgBSIEEBRvkQAPnsIADt3ygA4dIvANXENAHJuDoAvaw9ALGePwGlkEEAmYNCAo10QwGBZ0QAdlhDAGpIQwBeNkIAUiBAAUY=",
    "9QMA998IAOfJDQDXtBMAx58YALeKHQCndSIAl2AoAIdKLQB4NTIAaCA4AFgLPQBI9AMA998IAefKDQDXtRMAx58YALeKHQCndSIAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9QIA998IAOfKDQDXtBMAx6AYALeLHQCndSIAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9AMA998IAOfKDQDXtRIAx58XALeKHQCndCMAl2AoAIdKLQB4NTIAaCA4AFgLPQBI9AMB9+AIAOfKDgHXtBMAx6AYALeLHgCndSIAl2AoAIdKLQB4NTIAaCA4AFgLPQBI9QMA998IAOfKDQDXtBIAx58YALeKHQCndSIAl2AoAIdKLQB4NTMAaCA4AFgKPQBI9AIA998IAOfKDQDXtRMAx6AYALeKHQCndSIAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9AMB9+AJAOfJDQDXtBMAx58YALeKHQCndSMAl2AoAIdKLQB4NTIAaCA4AFgLPQBI",
    "9hoA9+MvAOfROwDXv0QAx6xJALeaTACniE4Al3ROAIdhTQB4TUsAaDhIAFgeQwBI9hsA9+QvAefSOwDXv0QAx6xIALeaTACnh04Al3RPAIdhTgB4TUwAaDhIAFgeQwBI9hkA9+QvAOfROwDXv0QAx61JALeaTACnh04Al3ROAIdhTQB4TUwAaDhIAFgeQwBI9hoA9+MvAOfROwDXv0MAx6xIALeaTACnh04Al3ROAIdhTQB4TUsAaDhIAFgeQwBI9hoB9+QvAOfRPAHXvkMAx61JALebTQCnh04Al3ROAIdhTQB4TUsAaDhIAFgeQwBI9hoA9+MvAOfSOwDXv0MAx6xJALeaTACnh04Al3RPAIdhTQB4TUsAaDhIAFgeQwBI9hkA9+QvAOfROwDXv0MAx61JALeaTACnh04Al3RPAIdhTgB4TUsAaDhIAFgeQwBI9RoB9+QwAOfROwDXv0MAx6xJALeaTACniE4Al3ROAIdhTgB4TUsAaDhIAFgeQwBI",
    "9xEB9+UjAefULgHXwjcBx7E7ALefPwCnjkEBl3xDAIdpQwF4VUMAaEBCAFgkQQBI9hIA9+UjAufVLgHXwzcAx7E7ALefPwCnjUEAl3tDAIdpQwF4VUMAaEBDAFgkQQBI9xEB9+YjAefULgHXwjYBx7E7ALegPwCnjkEAl3xDAIdpQwF4VUQAaEBCAFgkQQBI9hEA9+UjAefULgDXwzYAx7E7ALefPwCnjUIBl3xDAIdpQwF4VUMBaD9CAFgkQQBI9hEB9+YjAefULwHXwjYBx7E8ALegQACnjkEAl3tDAIdpQwF4VkMAaEBDAFgkQQBI9xEB9+UjAefVLgHXwjYAx7E7ALefPwCnjUEAl3tDAIdpQwF4VUMAaEBCAFgkQQBI9hEA9+UjAefULgHXwzYBx7I8ALefPwCnjkEAl3xDAIdpQwF4VkMAaEBDAFgkQQBI9hEB9+YkAefULgDXwjYBx7E7ALefPwCnjkIBl3xDAIdpRAF4VUMAaEBCAFgkQQBI",
    "/wAA//4AAP/5AgD6uRIAynkhAJs6MQBrAD8EQgA2J10ALUp4ACRukgAbka0BE7XHAAnY4gAB/P0AAP//AQD///8AAP//AAH/+QEA+rkSAMp5IQCbOTIAawA/A0IANiddAC1LeAAkbpIAG5GtABK1xwAJ2OIAAfz9AAD//wEA////AAD//wEA//kCAPq5EgHKeSEAmzkyAGsAPwRCADYnXQAtSngAJW6SABuSrQATtccBCtjiAAH7/QAA//8BAP7//gAB//8AAP/5AQD6uRIAynkhAJs5MgBrAD8EQgA2J10ALUp4ACRukgAbkq0AE7XHAArZ4gEB/f0AAP//AAD///8BAP//AAD/+AIA+rkRAMp5IQCbOjEAawA/BEIANiddAC1LeAAkbpIAG5GtABK1xwAJ2OIAAfv9AAD//wAA////AAD//wAA//kCAfq5EQDKeSIBmzkxAGsAPwRCADYnXQAtSngAJG6SABuRrQAStMcACtjiAAH7/QEA//8AAP///wAA//8AAP/5AgD6uRIAynohAJs5MQBrAD8EQgA2J10ALUp4ACRukgAbkq0AE7XHAAnY4gAB/P0AAP//AAD///8AAP//AAD/+QEA+rkRAMp5IQCbOjEAawA/BEIANiddAC1LeAAkbpIAG5GtABO1xwAK2OIAAfv9AAD//wAA//8=",
    "/wAA//4AAP/6EgD6w0IAyopNAJtRTABrAEERQgBJQF0ATmF4AE6BkgBLoK0BRL/HADPe4gAL/P0AAP//AQD///8AAP//AAH/+hIA+sJCAMqLTgCbUUwAawBBEUIAST9dAE5heABOgZIAS6CtAEO/xwAz3uIAC/z9AAD//wEA////AAD//wEA//oTAPrCQgHKi00Am1FMAGsAQRFCAEk/XQBNYXgAT4GSAEugrQBEv8cBNN3iAAv8/QAA//8BAP7//gAB//8AAP/6EgD6w0IAyotOAJtRTABrAEERQgBJP10ATmF4AE6BkgBLoK0ARL/HADTe4gEL/f0AAP//AAD///8BAP//AAD/+RIA+sJCAMqLTgCbUUwAawBBEUIAST9dAE5heABOgZIAS6CtAEO/xwAz3eIAC/z9AAD//wAA////AAD//wAA//oTAfrDQgDKi04Bm1FMAGsAQRFCAEk/XQBNYXgAToGSAEugrQBDv8cANN7iAAv8/QEA//8AAP///wAA//8AAP/6EwD6wkIAyotOAJtRSwBrAEERQgBJP10ATWF4AE+BkgBLoK0AQ7/HADPe4gAL/P0AAP//AAD///8AAP//AAD/+hIA+sJCAMqLTQCbUUwAawBBEUIAST9dAE1heABPgZIAS6CtAEO/xwA03uIAC/z9AAD//wAA//8=",
    "/wAA//4AAP/6DwD6xjYAypFAAJtaQwBrAEASQgBDQV0ARWJ4AEKCkgA/oa0AOMDHACne4gAH/P0AAP//AAD///8AAP//AAD/+g8A+sY1AMqRQQGbWUQAawBAEkIAQ0FdAEVieABDgpIAPqCtADa/xwAp3uIAB/z9AAD//wAA////AAD//wAA//oQAPrGNQHKkkAAm1pEAGsAQBJCAENBXQBEYngAQ4GSAD+hrQA3wMcAKd7iAAf8/QAA//8AAP7//gAA//8AAP/6DwD6xjUBypFBAJtZRABrAEASQgBDQV0ARGJ4AEOBkgA+oa0AOL/HACnf4gAH/f0AAP//AAD///8AAP//AAD/+Q8A+sY1AMqRQQCbWkMAawBAEkIAQ0FdAEVieABDgpIAPqGtADfAxwAp3uIAB/z9AAD//wAA////AAD//wAA//oQAPrGNQHKkUEBm1lDAGsAQBJCAENBXQBEYngAQ4KSAD+grQA3v8cAKt7iAAf8/QAA//8AAP///wAA//8AAP/6EAD6xjUAypJBAZtZQwBrAEASQgBDQV0ARGJ4AEOBkgA+oa0AN7/HACne4gAH/P0AAP//AAD///8AAP//AAD/+g8A+sY1AMqRQAGbWkQAawBAEkIAQ0FdAERieABDgpIAP6CtADe/xwAp3uIAB/z9AAD//wAA//8=",
    "/wAA//8AAP/DDwDSbiQAkxo5AFMANyFZACxRfAAggJ8AFK/DAAfe5gAA//8AAP///wEA//8AAf/EDgDSbyUAkxo5AFMAOCFZACxQfAAgf58AFK/DAAne5gEA/v8AAP///wAA//8AAP/DDwDSbiQAkxo5AFMANyFZACxQfAAgf58AFLDDAAne5gAA//8BAP///wAA//8AAP/DDwDSbyQAkxk5AFMANyFZACxRfAAggJ8AFK/DAAje5gAA//8AAP7//wAB//8AAP/DEAHSbiQAkxo5AFMAOCFZACxQfAAggJ8AFK/DAAje5gAB//8AAP///wAA//8AAP/EDwDSbiQAkxk5AFMANyFZACxQfAAgf58AFK/DAAne5gAA//8AAP///wAA//8AAP/DDwDSbyQAkxo5AFMAOCFZACxRfAAggJ8AFK/DAAne5gAA//8AAP///wAB//8BAP/DDwDSbiQAkxk5AFMAOCFZACxRfAAfgJ8AFK/DAAfe5gAA//8AAP//",
    "/wAA//8AAP/LPgDSgU8AkzFGAFMASDlZAE5nfABNkJ8ARbrDAC/i5gAA//8AAP///wEA//8AAf/MPQDSgU8AkzFGAFMASDlZAE5mfABOkJ8ARbrDADDi5gEA/v8AAP///wAA//8AAP/MPgDSgU8AkzFHAFMASDlZAE5mfABNkJ8ARbvDADHi5gAA//8BAP///wAA//8AAP/MPgDSgU4AkzFGAFMASDlZAE5nfABNkJ8ARbrDADDj5gAA//8AAP7//wAB//8AAP/MPwHSgU4AkzFHAFMASDlZAE5mfABNkJ8ARbrDADDi5gAB//8AAP///wAA//8AAP/MPgDSgU4AkzFHAFMASDlZAE5mfABNkJ8ARbrDADDi5gAA//8AAP///wAA//8AAP/LPgDSgU4AkzFHAFMASDlZAE5nfABNkZ8ARbrDADDi5gAA//8AAP///wAB//8BAP/LPgDSgU4AkzFGAFMASDlZAE5nfABNkJ8ARbrDAC/i5gAA//8AAP//",
    "/wAA//8AAP/OMQDSiEIAkzlCAVMAQztZAERofABBkZ8AObrDACXj5gAA//8AAP///wAA//8AAP/PMQDSiEIAkzlCAVMAQzpZAERnfABBkZ8AObvDACfj5gAA/v8AAP///wAA//8AAP/OMQDSiEIAkzlCAVMAQztZAERnfABBkZ8AOLvDACfj5gAA//8AAP///wAA//8AAP/PMQDSiEIAkzlCAVMAQztZAERofABBkZ8AOLvDACbj5gAA//8AAP7//wAA//8AAP/OMgDSiEIBkzlCAVMAQztZAERnfABBkZ8AObrDACbi5gAA//8AAP///wAA//8AAP/PMQDSiEIAkzlCAVMAQztZAERnfABBkZ8AOLvDACfj5gAA//8AAP///wAA//8AAP/OMQDSiEIAkzlCAVMAQzpZAERofABBkp8AObrDACfj5gAA//8AAP///wAA//8AAP/OMQDSiEIAkzhCAVMAQzpZAERofABBkZ8AObvDACXi5gAA//8AAP//",
]
