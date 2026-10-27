import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStrokePrimitiveTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testRectangularStrokePrimitiveCompleteBuffers() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<36 {
            let native = try reference(scene)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "scene \(scene), replay differs")
            for (actual, recorded) in [(immediate, false), (recorded, true)] {
                let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(recorded)")
            }
        }
    }

    func testGeneralStrokeControlsRetainExactReplay() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 36..<48 {
            let native = try reference(scene)
            let immediate = try render(scene, recorded: false, device: device)
            XCTAssertEqual(try render(scene, recorded: true, device: device), immediate)
            if scene == 41 || scene == 47 { XCTAssertEqual(immediate, native) }
        }
    }

    func testPublicLayerStrokeInputCoordinates() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 48..<96 {
            let native = try reference(scene)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "scene \(scene), replay differs")
            for (actual, isRecorded) in [(immediate, false), (recorded, true)] {
                let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(isRecorded)")
            }
        }
    }

    private func reference(_ scene: Int) throws -> [UInt8] {
        let data = try XCTUnwrap(Data(base64Encoded: strokePrimitiveReferences[scene]))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            XCTFail("Invalid complete reference")
            return []
        }
        let bytes = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(bytes.count, 4096)
        return bytes
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            strokePrimitiveScene(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { strokePrimitiveScene(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "stroke primitive readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device)
        if let folder = ProcessInfo.processInfo.environment["VUI_STROKE_PRIMITIVE_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        withExtendedLifetime(context) {}
        return result
    }
}

private func strokePrimitiveScene(_ context: inout GraphicsContext, scene: Int) {
    let plain = FillStyle(antialiased: false)
    context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.blue), style: plain)
    let family = scene / 6
    let width: CGFloat = [0.5, 1, 1.5, 2, 6, -1][scene % 6]
    var rect = CGRect(x: 8, y: 8, width: 16, height: 16)
    if family >= 8 {
        rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        if family == 10 { context.addFilter(.brightness(0)) }
        if family == 12 { context.translateBy(x: 7, y: 7) }
        if family == 14 { context.scaleBy(x: 0.75, y: 1.25) }
        if family == 15 {
            context.blendMode = .copy
            context.addFilter(.brightness(0))
        }
        let draw = { (child: inout GraphicsContext) in
            if family == 9 || family == 11 { child.addFilter(.brightness(0)) }
            if family == 15 { child.translateBy(x: 0.25, y: 0.25) }
            let color = family == 11
                ? Color(.sRGB, red: 0.8, green: 0.3, blue: 0.1, opacity: 0.4) : .white
            child.stroke(Path(rect), with: .color(color), style: StrokeStyle(lineWidth: width))
        }
        context.drawLayer { child in
            if family == 13 { child.drawLayer(content: draw) }
            else { draw(&child) }
        }
        return
    }
    if family == 1 { rect = CGRect(x: 8.25, y: 8.25, width: 15.5, height: 15.5) }
    if family == 2 { context.scaleBy(x: 0.75, y: 1.25) }
    if (3...5).contains(family) { context.blendMode = .copy }
    if family == 4 { context.addFilter(.brightness(0)) }
    if family == 5 { context.addFilter(.brightness(0.01)) }
    let style = StrokeStyle(lineWidth: width, lineJoin: family == 7 ? .round : .miter,
                            dash: family == 6 ? [2, 2] : [])
    context.stroke(Path(rect), with: .color(.white), style: style)
}

private let strokePrimitiveReferences = [
    "KLUv/WAAD20BAGAAiP////8AiACI//8JAJfHCCsgHAp48Ezh3wF/0MFLeAuT8GdzxgAUVFZdIg==",
    "KLUv/WAAD1UBAEAAiP//AIj//woAYXcVJAwAquC8FA8c8B/Agf+KwmRgKNCFsAAaKqsuEQ==",
    "KLUv/WAAD1UBAEAAiP//AIj//woAYXcVJAwAquC8FA8c8B/Agf+KwmRgKNCFsAAaKqsuEQ==",
    "KLUv/WAAD1UBAEAAiP//AIj//woAYXcVJAwAquC8FA8c8B/Agf+KwmRgKNCFsAAaKqsuEQ==",
    "KLUv/WAAD2UBAEAAiP//AIj//wuA4OUBj9YKq+POb4PnyjkXDPg/SEfgpQZWeRlxwNRGqisD",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD50BAJAAiP///////wCI/////wCI//8JAJfHCCvcbhofPCXw6+B/vIcmRbtnMEj4IyPhyqpLBA==",
    "KLUv/WAAD1UBAEAAiP//AIj//woAYXcVJAwAquC8FA8c8B/Agf+KwmRgKNCFsAAaKqsuEQ==",
    "KLUv/WAADyUBADAAiP//AIgIgHCDhQNhd1Xc4Fn1HPwfYa4YGLUupACqyqpLAg==",
    "KLUv/WAADyUBADAAiP//AIgIgHCDhQNhd1Xc4Fn1HPwfYa4YGLUupACqyqpLAg==",
    "KLUv/WAADw0BACAAiP//CIDA4wFpdlXYwXP1HaojxCUHVr2MOGByI9UlAQ==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD70BAIAAiP//AIj//wCI/////wCIDYAQAxcHrx3VuLNyMJAyMD0PfgEUOPvqpAeG+sKYxkUXnGvEf3c=",
    "KLUv/WAADx0BADAAiP//AIgIgHCDhQOvHfUaEKRcA/inljcDQ7VrKjjViP+S",
    "KLUv/WAAD5UBAFAAiP//////////DIBgA8cBZXAwfRoQVPmWrwf/qUoJpk/x6sBQxqPuYShvIWID/isD",
    "KLUv/WAAD/UAACAAiP//B4DA4wHhA4Lq9fCf4okcmHoPIw2cNuC/Ow==",
    "KLUv/WAAD3UBAFAAiP//////////DIBgA8cBMgcDK3AAYt+AH2A/mDrR88Grjkt+hFSmILGQ6so=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD/0BAOAAiP///////wAAAAAAAAD/////AP////8AiP//CgCXxwgruCtBHzynoFf3J8RP3YFJw3uc/LM5YwAKKqsuEQ==",
    "KLUv/WAAD40BAFAAiP//AAAA/wAADIBQLx1kd5XMAKCqg2ZJceCP7ikBKi4SHDxKcmgt0xMBeomqSwI=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADYBwLR0V1wmrxKFqBgDVDpqlxYE/uqcEqHBRcPCokEP7TCMGqCWqLgk=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADYBwLR0V1wmrxKFqBgDVDpqlxYE/uqcEqHBRcPCokEP7TCMGqCWqLgk=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADoBwLR0N5gsrxk3cnboNntWHR1YH1bllgimuEWzwKslN729kMFWB6rY=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD/0BAOAAiP///////wAAAAAAAAD/////AP////8AiP//CgCXxwgruCtBHzynoFf3J8RP3YFJw3uc/LM5YwAKKqsuEQ==",
    "KLUv/WAAD40BAFAAiP//AAAA/wAADIBQLx1kd5XMAKCqg2ZJceCP7ikBKi4SHDxKcmgt0xMBeomqSwI=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADYBwLR0V1wmrxKFqBgDVDpqlxYE/uqcEqHBRcPCokEP7TCMGqCWqLgk=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADYBwLR0V1wmrxKFqBgDVDpqlxYE/uqcEqHBRcPCokEP7TCMGqCWqLgk=",
    "KLUv/WAAD6UBAFAAiP//AAAA/wAADoBwLR0N5gsrxk3cnboNntWHR1YH1bllgimuEWzwKslN729kMFWB6rY=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADyUBABgA/wAKgHAfmc8IK8Kh9OCZ9jvgv4OXsgf5KyLBKQE0zBVAAQ==",
    "KLUv/WAADyUBABgA/wAKgHAfYXGVwQCgig2aaYED/gPnv6IlA0MdmBJAw1wBFA==",
    "KLUv/WAADyUBABgA/wAKgHAfYXGVwQCgig2aaYED/gPnv6IlA0MdmBJAw1wBFA==",
    "KLUv/WAADyUBABgA/wAKgHAfYXGVwQCgig2aaYED/gPnv6IlA0MdmBJAw1wBFA==",
    "KLUv/WAADz0BACAA/wAAC4BQH5HeCqvgJN0Gz8oDyQoG/A+Acg1Rg1cF4gSmkCpgAw==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD40BAEAAiP//AIj//wyA4OUBm78Iq9sBIFXAAPnvhpc6W1GfIdQuTPrASOBKz4wAh8yquwM=",
    "KLUv/WAAD40BAEAAiP//AIj//wyA4OUBm78Iq9sBIFXAAPnvhpc6W1GfIdQuTPrASOBKz4wAh8yquwM=",
    "KLUv/WAAD40BAEAAiP//AIj//wyA4OUBm78Iq9sBIFXAAPnvhpc6W1GfIdQuTPrASOBKz4wAh8yquwM=",
    "KLUv/WAAD40BAEAAiP//AIj//wyA4OUBm78Iq9sBIFXAAPnvhpc6W1GfIdQuTPrASOBKz4wAh8yquwM=",
    "KLUv/WAAD+UBACAAiP//E4Dw5Z3GCqu+g4D6MHjqXdkxGCCrrjsbpuq4KWlA9cN3blzqg1O/oxEgRQOjzj2fGQHOM6luCg==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD20BAGAAiP////8AiACI//8JAJfHCCsgHAp48Ezh3wF/0MFLeAuT8GdzxgAUVFZdIg==",
    "KLUv/WAAD1UBAEAAiP//AIj//woAYXcVJAwAquC8FA8c8B/Agf+KwmRgKNCFsAAaKqsuEQ==",
    "KLUv/WAADyUBAEAAiP//AIj//weAwOMBl8cIq90AgDp4wH8PPv2zOQegVlbdHQ==",
    "KLUv/WAADyUBAEAAiP//AIj//weAwOMBl8cIq90AgDp4wH8PPv2zOQegVlbdHQ==",
    "KLUv/WAAD0UBAEAAiP//AIj//wmA0POTzgrVHx5aZvCs+hnw/zF4FYLJlTEXoIukuik=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AABj/AIgIgHDtY935H6RwyxdQZ+rB4FEfbkoNfg==",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAXWnbABbA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AABj/AIgIgHDtY935H6RwyxdQZ+rB4FEfbkoNfg==",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAXWnbABbA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AABj/AIgIgHDtY935H6RwyxdQZ+rB4FEfbkoNfg==",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAXWnbABbA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADwUBADhScKP/AIj/BwBi3fmAGSAoEAMKZmggDB4FBEgH+hIB",
    "KLUv/WAADyUBADhScKP/AIj/CYCQUw/eBH8wb96lMQMEJQbUGZoweNQESIu+KQ==",
    "KLUv/WAADyUBADhScKP/AIj/CYCQUw/eBH8wb96lMQMEJQbUGZoweNQESIu+KQ==",
    "KLUv/WAAD7UAADhScKP/AIj/BAD9Ax/6DkwFFEwDc4k=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD3UBAFAAiP////8AiP//C4BQA8cBMbr/5RlzBa+5BxeVQdoM1xt8ysLkczNpoLiy6u4=",
    "KLUv/WAADx0BACAAiP//CoDQ8zGC//KMufoDJN2DXAcUEI+BUXszE1BSWXVl",
    "KLUv/WAAD90AACAAiP//BgDFgR8yf5oVJBp8BXszEwAFVFZdIg==",
    "KLUv/WAAD90AACAAiP//BgDFgR8yf5oVJBp8BXszEwAFVFZdIg==",
    "KLUv/WAAD6UAACAAiP//BABpcD5UM3g/BCVopLpE",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AABj/AIgIgHDtY935H6RwyxdQZ+rB4FEfbkoNfg==",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAADwUBACj/AIgAiAmAkHvf3P2NcYQBhau/gDpTDwaPynBT1cAG",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAXWnbABbA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD+0AACAAiP//CIDA4wHr3Pl/kEjuuwfU1xsHJgWdsfSS",
    "KLUv/WAADy0BADj/AIgAiACICYAQ6wFn3PniBJECooABQjVB6kM6MDBUx02RABg=",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAWOm2IC2A==",
    "KLUv/WAAD5UAABj/AIgEAP0DH/oOTAWOm2IC2A==",
    "KLUv/WAAD50AABj/AIgEAP0CH/oYmB8MN8UasAE=",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AACgAAP8AAAcAaAW+OA7iBq/CHBBAIL0gwZ8CNg==",
    "KLUv/WAAD0UBAHD/AAAAAAAAAAAAAAAAAAgAZAU+EAwQFIEOSJCSCiklBoYCAtKrARs=",
    "KLUv/WAAD80AADD/AAAAAAAFAP10PmgbJJUSBk8FAtKrARs=",
    "KLUv/WAAD5UAABj/AAAEAOR0vlQavAoASC8EbA==",
    "KLUv/WAAD40AABD/AAQA/QMf+g5MBQymawAb",
    "KLUv/WAAD0UAAAgAAQD894EQ",
]
