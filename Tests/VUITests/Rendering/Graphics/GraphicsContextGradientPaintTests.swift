import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextGradientPaintTests: GraphicsDeviceTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() async throws {
        retainedDeviceResources = nil
        try await super.tearDown()
    }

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
    "+AcA/+cYAP/YKAD/xzgA/7hHAP+oVwD/l2gA/4d3AP93hwD/Z5cA/1ioAP9HtwD/OMgA/yjXAP8Z5wD/B/gA//cIAP/mGAD/2CgA/8c4Af+3SAD/p1gA/5doAP+IdwD/eIgA/2iXAP9YpgD/SLcA/zjHAP8n1wD/GOcB/wj2AP/3BwD/5xgA/9coAP/HNwD/t0gA/6hXAP+XaAD/iHgA/3iIAP9nlwD/WKgA/0e3AP84xwD/KdgA/xjoAP8I9wD/9wgA/+cYAP/XJwD/yDgB/7dIAP+oWAD/l2gB/4d3AP93iAD/aJcA/1ioAP9IuAD/N8cB/yjXAP8X5wH/CPcA//cIAP/oGAD/1ygA/8c3AP+3SAD/p1cA/5hoAP+IeAD/d4cB/2iXAP9XpwD/SLgA/zjHAP8o2AD/GOcA/wj3AP/3CAD/5xcA/9coAP/IOAD/t0gA/6dYAP+YaAD/h3gA/3iIAP9nmAD/WKcA/0e3AP84xwD/KNgA/xfnAf8I+AD/9wgA/+cYAP/XKAD/xzgA/7dIAP+nWAD/mGgA/4d3AP93hwD/aJgA/1inAP9ItwD/OMgA/yfWAP8Z5wD/CPYA//cJAP/nGAD/2CgA/8Y4AP+4RwD/qFcA/5doAP+IdwH/d4gA/2iYAP9XpwD/SLgA/zjHAP8o2AD/GOcA/wf3AP8=",
    "/DEA//RWAP/ubgD/5IEA/92RAP/VngD/y6sA/8G2AP+2wQD/q8sA/5/UAP+Q3AD/geYA/27sAP9X9AD/MfwA//wxAP/0VwD/7W4A/+WBAf/dkgD/058A/8urAP/BtgD/t8IA/6vLAP+f0wD/kd0A/4HlAP9t7AD/V/UB/zL7AP/8MQD/9FcA/+1vAP/lgAD/3ZEA/9SeAP/LqwD/wbYA/7fBAP+qywD/n9QA/5DcAP+B5QD/b+0A/1b1AP8x/AD//DEA//VXAP/tbgD/5oEB/9yRAP/UnwD/yqwB/8G1AP+2wQD/rMoA/5/UAP+R3QD/gOQB/2/sAP9W9AH/MfwA//wxAP/1VwD/7G8A/+WAAP/dkQD/1J4A/8urAP/BtgD/tsEB/6vKAP+e1AD/kd0A/4HlAP9u7QD/V/QA/zL7AP/7MQD/9FYA/+1vAP/lgQD/3JEA/9SfAP/LqwD/wbcA/7fBAP+qywD/n9QA/5HcAP+B5QD/bu0A/1b1Af8y/AD//DEA//VXAP/tbgD/5YEA/92RAP/UnwD/y6sA/8C2AP+2wQD/q8sA/5/TAP+R3QD/geUA/27sAP9X9AD/MvsA//wyAP/0VgD/7W4A/+SBAP/dkQD/1J4A/8qrAP/BtQH/tsEA/6vLAP+e1AD/kd0A/4HlAP9u7QD/VvUA/zH7AP8=",
    "/iYA//lFAP/1WgD/72wB/+p7Af/kiAD/3ZYA/9SiAv/LrgD/wboA/7bFAv+m0AD/mNsC/4PlAv9q7wH/PfsB//0mAP/4RQD/9VoA/+9sAv/qfAH/44kA/92WAP/VogL/zK8A/8G6AP+2xAL/p9EA/5jbAf+D5QL/afAC/z75Af/9JQD/+UYA//RbAP/wawD/6nsB/+SJAP/dlgD/1aIC/8yvAP/AugD/tsUC/6bQAP+Y2wH/hOYC/2nwAf8++gH//SYA//lGAP/0WgD/8GwC/+l7AP/kiQD/3JcB/9WhAf/LrwD/wroB/7bFAv+n0QD/l9oC/4TlAv9o7wL/PvoB//0mAf/6RQD/9FoB//BrAf/qewD/5IkA/92WAP/VogL/y68A/8G6AP+1xAH/p9EA/5jaAf+D5gP/ae8B/z76Af/9JgD/+UUA//RbAP/wbAH/6XsA/+OJAP/dlgD/1KIC/8yvAP/AuwD/tsUC/6fQAP+Y2gH/g+YC/2jwAv8++wH//SYB//lFAP/0WgD/8GsB/+p7Af/jiQD/3ZcA/9SiAv/LrgD/wboA/7bEAv+n0QD/mNsB/4PlAv9p7wL/PvkB//0nAP/5RQD/9VoB/+9sAP/qewD/5IkA/9yWAP/VoQP/y68A/8G7AP+1xAL/p9EA/5jaAv+D5gL/afAB/z36Af8=",
    "9QoA/98gAf/KNgD/tEsA/59gAP+LdAD/dYsA/2CfAP9LtAD/NcoA/yDfAP8K9AD/9AsA/98fAP/KNQD/tUoA/59gAP+KdQD/dYoA/1+fAP9LtQD/NMoA/yDfAP8L9QD/9AoA/+AgAf/JNQD/tUoA/59gAf+KdAD/dIoA/2CfAP9KtQD/NcoA/x/fAf8L9AD/9AsA/98fAP/KNQD/tUoA/59gAP+KdQD/dYoB/2CfAP9KtAD/NsoA/yDfAP8L9QD/9AsA/+AgAP/JNgD/tUoA/6BgAP+KdQD/dooA/1+gAP9LtQD/NckA/yDfAP8L9QD/9AoA/98gAP/KNQD/tEoA/6BgAP+JdAD/dYoA/2CgAP9KtAD/NcoA/yDgAP8K9AD/9QoA/94gAP/KNQD/tUoA/59gAP+KdAH/dYoA/2CgAP9KtAD/NcoA/yDfAP8K9QD/9AsA/98gAf/KNQD/tEsA/6BgAP+KdQD/dosA/1+fAP9KtQH/NsoA/yDfAP8L9QD/",
    "+zkA//BjAf/mfwD/2pMA/8+lAP/DtAD/tcMA/6XPAP+T2gD/fuYA/2TxAP85+gD/+joA//FiAP/mfgD/3JMA/8+lAP/CtAD/tcMA/6TPAP+T3AD/feYA/2PxAP86+wD/+jkA//FkAf/lfgD/3JMA/8+mAf/CswD/tMMA/6bPAP+T2wD/fucA/2PwAf86+gD/+joA//FjAP/mfgD/25MA/9ClAP/CtAD/tMIB/6XPAP+S2wD/fucA/2TwAP86+wD/+joA//FjAP/lfgD/25MA/9ClAP/CtQD/tcMA/6TQAP+T2wD/fuYA/2PwAP86+wD/+jkA//FjAP/mfgD/25MA/9ClAP/BtAD/tMIA/6XQAP+T2wD/fuYA/2TxAP85+gD/+zkA//BkAP/mfgD/3JMA/8+lAP/CswH/tMIA/6XQAP+T2wD/fuYA/2PwAP85+wD/+joA//BjAf/mfgD/2pMA/9ClAP/CtQD/tcMA/6TPAP+T2wH/fuYA/2PwAP86+wD/",
    "/SwA//dPAv/xagH/6H4A/+CQAf/WoAD/yrEA/7y/AP+qzQD/lN0A/3frAP9E+AD//C0A//dPAf/xaQD/6X4A/+CQAP/WoQD/yrEA/7u/AP+qzwD/k9wA/3fqAf9G+QD//SwA//hQAv/waQD/6X4A/9+QAv/WoAD/ybEA/72/AP+qzwD/lN0A/3bqAf9G+AD//C0A//dPAf/xaQD/6X0A/+CQAf/WoQD/ybAA/7y/AP+pzgD/lN0A/3fqAP9F+QD//S0A//hQAf/waQD/6H4A/+CQAP/VoQD/yrEA/7vAAP+qzgD/lNwA/3bqAP9F+QD//SwA//dPAf/xaQH/6H4A/+CQAf/VoAD/ybAA/7y/AP+qzgD/lN0A/3frAf9F+AD//SwA//ZQAP/xaQD/6X4A/9+QAf/WoAH/yrEA/7zAAP+pzgD/lN0A/3bqAf9F+QD//S0A//dQAv/xaQH/6H4A/+CQAP/WoQD/yrEA/7u/AP+qzgD/lN0A/3fqAf9G+QD/",
    "+AEA+ecGAO3YCgDhxw4A1bgSAMmoFQC9lxoAsYceAKV3IgCZZyYAjVgqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcCAPnmBgDt2AoA4ccOAdW3EwDJpxYAvZcaALGIHgCleCIAmWgmAI1YKQCBSC4AdjgyAGooNgBeGDoAUgg+AEb3AQD55wYA7dcKAOHHDQDVtxIAyagWAL2XGgCxhx4ApXgiAJlnJgCNWCoAgUcuAHY4MgBqKDYAXhg6AFIIPgBG9wIA+ecGAO3XCgDhyA4B1bcSAMmoFgC9lxoBsYcdAKV3IgCZaCYAjVgqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcCAPnoBgDt1woA4ccOANW3EgDJpxYAvZgaALGIHgCldyIAmWgmAI1XKgCBSC4AdjgyAGooNgBeGDoAUgg+AEb3AgD55wUA7dcKAOHIDgDVtxIAyacWAL2YGgCxhx4ApXgiAJlnJgCNWCoAgUguAHY4MgBqKDYAXhg6AFIIPgBG9wIA+ecGAO3XCgDhxw4A1bcSAMmnFgC9mBoAsYceAKV3IgCZaCYAjVgqAIFILgB2ODIAaig2AF4YOgBSCD4ARvcDAPnnBgDt1woA4ccOANW4EgDJqBYAvZcaALGIHQCleCIAmWgmAI1XKgCBSC4AdjgyAGooNgBeGDoAUgg+AEY=",
    "+RUA+eopAO3dNADhzz0A1cJCAMm0RgC9pUoAsZdMAKWJTgCZe04AjW1OAIFeTQB2UEwAakBJAF4vRgBSGkIARvkVAPnqKQDt3TQA4c88AdXBQwDJs0cAvaVKALGYTAClik4AmXtPAI1tTgCBX00AdlBMAGpASQBeL0YAUhpCAEb4FQD56ikA7dw1AOHPPADVwUIAybRHAL2lSgCxl00ApYpOAJl7TwCNbU4AgV5NAHZQTABqQEoAXi9GAFIaQgBG+RUA+espAO3dNADh0D0B1cFDAMm0RwC9pUsBsZdMAKWJTgCZfE4AjW1OAIFfTgB2T0sAakBJAF4vRgBSGkIARvkVAPnrKQDt3DUA4c88ANXBQwDJtEcAvaVKALGYTQCliU4AmXtOAI1tTgCBX04AdlBMAGpASgBeL0YAUhpCAEb4FQD56igA7d01AOHPPQDVwUMAybNHAL2mSgCxl00ApYpOAJl7TwCNbU4AgV5NAHZQTABqQEoAXi9GAFIaQgBG+BUA+espAO3dNADhzzwA1cFCAMmzRwC9pksAsZdMAKWJTgCZfE8AjW1OAIFfTQB2UEwAakBJAF4vRgBSGkIARvkWAPnqKQDt3TQA4c49ANXCQgDJtEcAvaVKALGYTACliU4AmXtPAI1tTgCBX04AdlBMAGpASgBeL0YAUhpCAEY=",
    "+RAA+esgAO3gKADh0jAA1cU1Acm4OQC9qzwAsZ0/AaWQQQCZgkIBjXVEAYFmRAB2WEQAakhDAF43QgBSH0EBRvkQAPnqIADt3ygA4dIwANXFNQHJtzoAvas8ALGePgGlkEIAmYJCAo11QwGBZ0QAdlhDAGpIQwBeNkIAUiBAAUb4EAD56yEA7d8oAOHSLwDVxTUBybg6AL2rPACxnj8CpZBCAJmCQgGNdUQBgWZEAHZYQwBqSEMAXjZCAFIgQQFG+RAA+eshAO3fKADh0zAA1cQ1Acm4OgC9qj0BsZ4+AaWQQgCZg0ICjXVDAYFnRAB2WEMAakhDAF42QgBSIEEBRvkQAPnsIADt3igB4dIvANXFNQHJuDkAvas8ALGePwGlkEEAmYJCAY10QwGBZ0QAdlhDAGpIQwBeNkIAUiBAAUb4EAD56yAA7d8pAOHSMADVxDUBybc6AL2rPACxnj8BpZBCAJmCQwGNdUMBgWZEAHZYQwBqSEMAXjZCAFIgQQFG+BAA+esgAO3fKADh0jAA1cU1Acm3OgC9qz0AsZ0+AqWQQQCZg0IBjXVDAYFmRAB2WEQAakhDAF43QgBSIEABRvkRAPnrIADt3ygB4dEwANXFNQHJuDoAvas9ALGePgKlkEEAmYJDAY10QwGBZkQAdlhDAGpIQwBeNkIAUh9AAUY=",
    "9QIA998IAefKDgDXtBMAx58YALeLHQCndSMAl2AoAIdKLQB4NTMAaCA4AFgKPQBI9AMA998HAOfKDQDXtRIAx58YALeKHQCndSMAl18oAIdKLQB4NTIAaCA4AFgLPQBI9AIA9+AIAefJDQDXtRMAx58YAbeKHQCndSMAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9AMA998HAOfKDQDXtRIAx58YALeKHQCndSIAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9AMA998IAOfJDgDXtRMAx6AYALeKHQCndSMAl18oAIdKLQB4NTIAaCA4AFgLPQBI9AIA998IAOfKDQDXtBMAx6AYALeKHQCndSIAl2AoAIdKLQB4NTIAaCA4AFgKPQBI9QMA998JAOfKDQDXtRIAx58YALeKHQCndSMAl2AoAIdKLQB4NTMAaCA4AFgLPQBI9AMA998IAefKDQDXtBMAx6AYALeKHQCndSMAl18oAIdKLQB4NTMAaCA4AFgLPQBI",
    "9hoA9+MvAefRPADXvkQAx6xJALeaTACnh04Al3ROAIdhTQB4TUsAaDhIAFgeQwBI9hoA9+QvAOfROwDXv0MAx6xJALeaTACnh04Al3ROAIdhTgB4TUsAaDhIAFgeQwBI9hkA9+QwAefROwDXv0MAx6xJAbeaTACnh04Al3ROAIdhTgB4TUwAaDhIAFgeQwBI9RoA9+QvAOfROwDXv0MAx6xJALeaTACnh04Al3ROAIdhTQB4TUwAaDhIAFgeQwBI9hoA9+QvAOfRPADXv0MAx61JALeaTACnh04Al3RPAIdhTgB4TUsAaDhIAFgeQwBI9hoA9+QvAOfROwDXv0MAx61JALeaTACnh04Al3RPAIdhTQB4TUsAaDhIAFgeQwBI9hoA9+MwAOfSOwDXv0MAx6xJALeaTACnh04Al3RPAIdhTQB4TUwAaDhIAFgeQwBI9hoA9+MvAefSOwDXvkQAx61JALeaTACnh04Al3ROAIdhTQB4TUsAaDhIAFgeQwBI",
    "9xEA9+UjAufULwHXwjYBx7E7ALegPwCnjkIAl3xDAIdpQwF4VUMAaEBDAFgkQQBI9hEA9+UiAefULgHXwzYBx7E7ALefPwCnjkIAl3tDAIdpRAF4VUMAaEBDAFgkQQBI9hEA9+YjAufTLgDXwzYAx7E8AbefPwCnjUIAl3xDAIdpRAF4VUQAaD9CAFgkQQBI9hEB9+UjAefULgHXwzYBx7E7ALefPwCnjkEBl3xDAIdpQwB4VkQBaEBCAFgkQQBI9hIA9+YjAefTLwHXwjYBx7E7ALefPwCnjkIAl3tDAIdpQwF4VUMBaEBCAFgkQQBI9hEA9+YjAefULgHXwjYBx7E8ALefPwCnjkEAl3xDAIdpQwF4VUMAaEBDAFgkQQBI9xEB9+UkAOfULgDXwzYBx7E8ALefPgCnjkIAl3xDAIdpQwF4VUMAaEBCAFgkQQBI9hEA9+UjAufULgHXwjYAx7E8ALefPwCnjkIAl3tDAIdpQwF4VkMAaEBCAFgkQQBI",
    "/wAA//8AAP/6AQD6uBIAynkhAJs6MQBrAD8DQgA2J10ALUt4ACRukgAckq0AErXHAArY4gAB+/0BAP//AAH///8AAP/+AAD/+QEA+rkRAcp5IgCbOTIAawA/BEIANiddAC1LeAAkbpIAG5GtABO1xwAK2OIAAPz9AAD//wAA////AAD//wEA//gCAPq5EQDKeSEAmzoxAGsAPwNCADYnXQAtSngAJG2SAByRrQAStccACtjiAQH7/QAB//8AAP///wAA//8AAP/5AQD6uRIBynkhAJs6MQBrAD8EQgA2J10ALUp4ACRukgAckq0AE7THAAnZ4gAA/P0AAP//AAD+//8AAP//AAD/+AIA+rkRAMp5IgCbOTEAawA/BEIANiddAC1LeAAkbpIAG5GtABO1xwAJ2OIAAfz9AAD//wAA////AAD//wAA//kCAPq5EgDKeSIAmzkxAGsAPwNCADYnXQAtSngAJW6SABuSrQAStccACdjiAAH7/QAA//8AAf///wAA//8AAP/5AQD6uREAynkhAJs5MQBrAD8EQgA2J10ALUp4ACRukgAbka0AE7XHAArY4gAA/P0BAP//AAD///8BAP//AAD/+QEA+rgSAMp5IQCbOjEAawA/BEIANiddAC1LeAAlbpIAG5KtABO0xwAJ2OIAAfz9AAD//wAA//8=",
    "/wAA//8AAP/7EgD6wkIAyotOAJtRSwBrAEERQgBJP10ATWF4AE6BkgBLoK0AQ7/HADXe4gAL/P0BAP//AAH///8AAP/+AAD/+hIA+sJCAcqLTgCbUUwAawBBEUIAST9dAE5heABOgZIAS6CtAEO/xwA03eIACvz9AAD//wAA////AAD//wEA//kTAPrCQQDKi04Am1FMAGsAQRFCAEk/XQBOYXgAToCSAEugrQBDv8cANN7iAQv8/QAB//8AAP///wAA//8AAP/6EgD6w0IByopOAJtRTABrAEERQgBJP10ATmF4AE6BkgBLoK0ARL/HADPf4gAK/P0AAP//AAD+//8AAP//AAD/+RMA+sNBAMqLTgCbUUwAawBBEUIAST9dAE5heABOgZIAS6CtAES/xwA03eIAC/39AAD//wAA////AAD//wAA//oTAPrDQgDKik4Am1FMAGsAQRFCAEk/XQBOYXgAT4GSAEugrQBDv8cANN7iAAv8/QAA//8AAf///wAA//8AAP/6EgD6w0IAyotOAJtRTABrAEERQgBJP10ATWF4AE6BkgBLoK0AQ7/HADTe4gAK/P0BAP//AAD///8BAP//AAD/+hIA+sJCAMqLTgCbUUwAawBBEUIASUBdAE5heABPgZIAS6CtAES/xwA03uIAC/z9AAD//wAA//8=",
    "/wAA//8AAP/7DwD6xTUAypJBAJtaQwBrAEASQgBDQV0ARGJ4AEOCkgA/oa0AN8DHACre4gAH/P0AAP//AAD///8AAP/+AAD/+g8A+sY1AcqRQQCbWUQAawBAEkIAQ0FdAEVieABDgpIAPqGtADe/xwAp3uIAB/z9AAD//wAA////AAD//wAA//kQAPrGNADKkUEAm1pDAGsAQBJCAENBXQBFYngAQ4GSAD+hrQA3v8cAKd7iAAf8/QAA//8AAP///wAA//8AAP/6DwD6xjUBypFBAJtaQwBrAEASQgBDQV0ARWJ4AEKCkgA/oa0AN7/HACnf4gAG/P0AAP//AAD+//8AAP//AAD/+Q8A+sY1AMqRQQCbWkMAawBAEkIAQ0FdAEVieABDgpIAPqCtADfAxwAp3uIACP39AAD//wAA////AAD//wAA//oQAPrGNQHKkUEAm1pDAGsAQBJCAENBXQBFYngAQ4GSAD+hrQA3wMcAKd7iAAf8/QAA//8AAf///wAA//8AAP/6DwD6xjUBypFBAZtZQwBrAEASQgBDQV0ARGJ4AEOCkgA+oa0AN7/HACre4gAG/P0AAP//AAD///8AAP//AAD/+g8A+sU2AMqSQACbWkMAawBAEkIAQ0FdAEVieABDgZIAPqGtADe/xwAp3uIACPz9AAD//wAA//8=",
    "/wAA//8AAf/EEADSbiQAkxo5AFMANyFZACxQfAAggJ8AE6/DAAje5gEA//8AAP///wAA//8AAP/DDwDSbyQAkxk5AFMAOCFZACxQfAAgf58AFK/DAAje5gAA//8BAP///wAA//8BAf/DDwDSbyQAkxk6AFMANyFZACxQfAAggJ8AFK/DAAne5gAA//8AAP///gAA//8AAP/EDwDSbyQAkxo5AFMAOCFZACxRfAAggJ8AFK7DAAne5gAA/v8AAf///wEA//8AAP/DDwDSbiQAkxo5AFMAOCFZACxQfAAgf58AFK/DAAje5gAA//8AAf///wAA//8AAP/DDwDSbiQAkxo6AFMANyFZACtQfAAggJ8AFK/DAAje5gAB//8AAP///wAA//4BAP/EDwDSbyQAkxk5AFMANyFZACxQfAAgf58AFK/DAAnd5gAA//8AAf///wAA//8AAf/EDwDSbiQAkxo6AFMAOCFZACxQfAAggJ8AFK/DAAje5gAA//8AAP//",
    "/wAA//8AAf/MPwDSgU4AkzFHAFMASDlZAE5mfABNkZ8ARLrDADDi5gEA//8AAP///wAA//8AAP/MPgDSgU4AkzFHAFMASDlZAE5mfABNkJ8ARbrDADDi5gAA//8BAP///wAA//8BAf/LPgDSgU4AkzFHAFMASDlZAE5mfABNkZ8ARbrDADDi5gAA//8AAP///gAA//8AAP/MPgDSgU4AkzFHAFMASDlZAE5nfABNkJ8ARbnDADDj5gAA/v8AAf///wEA//8AAP/LPgDSgU4AkzFHAFMASDlZAE5mfABOkJ8ARbrDADDj5gAA//8AAf///wAA//8AAP/MPgDSgU4AkzFHAFMASDlZAE5mfABNkJ8ARbrDADDi5gAB//8AAP///wAA//4BAP/MPgDSgU4AkzFHAFMASDlZAE5mfABOkJ8ARbrDADDi5gAA//8AAf///wAA//8AAf/MPgDSgU4AkzFHAFMASDlZAE5mfABNkJ8ARbrDADDi5gAA//8AAP//",
    "/wAA//8AAP/PMgDSiEIAkzlCAVMAQztZAERnfABBkp8AOLvDACbj5gAA//8AAP///wAA//8AAP/PMQDSiEIAkzlCAVMAQztZAERnfABBkZ8AObvDACbj5gAA//8AAP///wAA//8AAP/OMQDSiEIAkzhCAVMAQzpZAERnfABBkp8AObvDACfi5gAA//8AAP///gAA//8AAP/PMQDSiEIBkzlCAVMAQztZAERofABBkZ8AOLrDACfj5gAA/v8AAP///wAA//8AAP/OMgDSiEIAkzlCAVMAQztZAERnfABBkZ8AObvDACbj5gAA//8AAP///wAA//8AAP/OMQDSiEIAkzlCAVMAQztZAERnfABBkZ8AOLvDACbj5gAA//8AAP///wAA//4AAP/PMQDSiEIBkzlCAVMAQztZAERnfABBkZ8AOLvDACfi5gAA//8AAP///wAA//8AAP/PMQDSiEIAkzlCAVMAQztZAERnfABBkZ8AObvDACbj5gAA//8AAP//",
]
