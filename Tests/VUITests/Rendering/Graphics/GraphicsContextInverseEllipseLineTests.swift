import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextInverseEllipseLineTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    @MainActor
    func testCompleteInverseEllipseLineOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: inverseEllipseLineReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid inverse ellipse line references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 7_372_800)
            let resources = SceneResources()
            let image = Image(size: CGSize(width: 4, height: 4)) { target in
                target.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 4)),
                            with: .color(.white), style: .init(antialiased: false))
                target.fill(Path(CGRect(x: 2, y: 0, width: 2, height: 4)),
                            with: .color(.red), style: .init(antialiased: false))
            }
            let bytes: [UInt8] = (0..<33).map { UInt8(($0 * 37 + 11) % 256) }
            let data = Data(bytes)
            let values: [Float] = (0..<257).map { Float($0 % 13 + 1) / 16 }
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let names = ["custom_shading_output_range", "custom_line_position",
                         "custom_mixed_paint_a", "custom_mixed_paint_b"]
            let functions = try names.map { name -> VUI.ShaderFunction in
                let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                                  withExtension: "spv", subdirectory: "SPIRV"))
                return ShaderFunction(library: ShaderLibrary(url: url), name: name)
            }
            var offset = 0
            for scene in 0..<1280 {
                let program = scene / 320
                let dither = (scene / 160) % 2 == 1
                let density = CGFloat((scene / 80) % 2 + 1)
                let cap: CGLineCap = (scene / 40) % 2 == 0 ? .butt : .round
                let width: CGFloat = (scene / 20) % 2 == 0 ? 0.25 : 6
                let copy = (scene / 10) % 2 == 1
                let basis = (scene / 2) % 5
                let antialiased = scene % 2 == 1
                let arguments: [VUI.Shader.Argument]
                if program < 2 {
                    arguments = [.float4(0.75, 0.125, 0.375, 1)]
                } else if program == 2 {
                    arguments = [.image(image), .data(data), .floatArray(values),
                                 .color(.green.opacity(0.75)), .float(0.75)]
                } else {
                    arguments = [.floatArray(values), .color(.green.opacity(0.75)),
                                 .data(data), .image(image), .float(0.75)]
                }
                var shader = VUI.Shader(function: functions[program], arguments: arguments)
                shader.dithersColor = dither
                let count = Int(24 * density) * Int(24 * density) * 4
                let reference = Array(references[offset..<offset + count])
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let actual = try render(density: density, recorded: recorded,
                        device: device, resources: resources) {
                        self.draw(&$0, shading: .shader(shader), cap: cap, width: width,
                                  copy: copy, basis: basis, antialiased: antialiased)
                    }
                    if let directory = ProcessInfo.processInfo.environment["VUI_INVERSE_ELLIPSE_LINE_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(actual).write(to: folder.appendingPathComponent("\(scene)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(actual.count, count)
                    let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "inverse ellipse line \(scene), program \(program), dither \(dither), copy \(copy), basis \(basis), antialiased \(antialiased), recorded \(recorded), max \(maximum)")
                    if recorded {
                        XCTAssertEqual(actual, immediate, "inverse ellipse line \(scene), replay differs")
                    } else { immediate = actual }
                }
                offset += count
            }
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(density: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext, resources: SceneResources,
                        draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let resolution = CGSize(width: 24 * density, height: 24 * density)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: resources, environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: density, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { draw(&context) }
        context.finish()
        let done = expectation(description: "inverse ellipse line readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    private func draw(_ context: inout GraphicsContext, shading: GraphicsContext.Shading,
                      cap: CGLineCap, width: CGFloat, copy: Bool, basis: Int, antialiased: Bool) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        let matrix = basis < 3
            ? CGAffineTransform(a: 0.8, b: 0.2, c: -0.15, d: 0.9, tx: 3, ty: 1)
            : CGAffineTransform(a: -0.75, b: 0.25, c: 0.2, d: 0.9, tx: 19.5, ty: -2)
        if basis == 1 || basis == 3 { context.concatenate(matrix) }
        context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 2, width: 8, height: 20)),
                     style: .init(antialiased: antialiased), options: .inverse)
        if basis == 2 || basis == 4 { context.concatenate(matrix) }
        if copy { context.blendMode = .copy }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let inverseEllipseLineReferences = """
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
O6lzwrA7lnZ8i7WhnBbR7tps9rEhTlH0e61qRfB+g0VcLQCUJRhKnMs2zBxKnM00S6DX2AZ45vIOFlCm0BdQptDRGC2p2jAuUarb
BXrp9Alx2uwFe+v1FHHb8BtQp9MIGRdQptAWFzCp2un0EV683AV86/UHd+Tx+hdt1u4qRKT/LESk/y5Do/8wQ6JqN3A2kv9yNpEo
RaWjazeRdjaQJkWl/yhFpESiaziS/26QeTWPo6GR/3GPpEWibJD/dHk2jkajoWw4kf9vN496J0ak/ylFLUSi/y+gOJD/co6joW2P
/3U3j/94oqBtOJD/cI6hRKCP/3M3oJ9uOI7/djeO/3lFMkSfbjmP/3EBhv3/FGnV/ydNsP8vRaVoOZX/XkKi/zNjzQZ98P8iUbZd
Rqb/E3vtIFK2X0alEWrWN2LMIU+xaEGeJUemdziRJkemdziQIU+waRJq1ThjywGG/P8hUrRhRqMHffD/I1KzX0ek/xR77QGG/P8V
adT/KU6t/zBFoWs7kv9hQ5//NGPMKS1Eo/8wQ6M1J0UrJUalKkWi/zFDoiZGQ6IrRDiVoGs3cTaRKEaj/ypsN3I2MkOgbStFof8u
RKD/MESgezUsZXI3kP91No//eESf/zFsOJH/cDeQ/3M3No7/fDU5Qpx9NW44kHQ3jziOfGo5kP9tOXo2anQ4AYb9/wx15v8YZM//
F2fT/wt56wZ+8v8gVLlQsxBs2B5Tt+wkS6szYcsjTa5lPpv/HXPjG1vAZUCe/w5/8gx15EVYvhxcwWw+mgKF+/8dXsQJfO7/GmbP
/ytSs/83RKBtP0NbwWJGoslnPJRaSqn/EnzuE3rs/x5y4f8UeuyBKqihMZNoQABJAHEFQBAYEAAggAwANAMSoKAwjIMwjAIAAAII
AAggEAgkAocgIQggDMOaOCHMA9kBBAE8j3OUSaMOEB5JA6AJqJmYwwsp27KLAQJhADQH3zyhzcUHSCUGQBstwgRFJQOkCzIA2gjW
dtl8XmIAtFnYAPmYPqlfhUWWU/o1NrBMulLrlxJwB2bvAGjCMkA+tnOmpAF2AyQqg7SYHCCis2QDpNkZAA1JHiCfjghIaAA0LtwA
oZlq2rFPnp930sRppenp9IoTsuMrDf1vaJMzHMw2YPwSryrXAdBWaxJ4pRHLu9LiDe3w5s4mtKw3BG/o4ABoD1lxf5fInNaekBoA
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
JW/Ne4ad1bwklubVqFLHOOrlk/vj5vbHyp6jZmrpnpw7ji7ZlpmlO7LYNveht+5o3d/LuL9Dt787s3RfYumObJt7kW3uwuvMgd3P
0diEVs9/PNk28yqq59q/ocu540bOwKrfPqq8p3YTe7zOGzh3hJNUAm5XPYPbd5GfMw4pEQ8CW2RAuajbWoCEAyfiapIkIAHaWOsa
Ky4rBIfJYA0RDSG0tHCAvLKVgAnoDZNJC+aL+hLW6/rTZsnklpXA9wYOhFU2DBihylaCG4v8nPFBdqBL1ZneyjtWWvjg1HFxL0uf
lp8yX09onmw1/bLeXOHiiP6gCeiSVTkV0hMdoGQEAyhEfs4E1PGYnagYNpDqd8MpNaJ6a+RMILmft+zWPKe35kGxNM9GluZ9bT9P
2f28prfmPelqXlmVmoe2/cxulK6Oz7Y/XnJ/7OzWMdRbx2Z0dYxDS3fl9vcm9/dnt+5l3rqjZeme1P7O3P4+1v096q37Wa+y6nKW
7kgt3Zfb353c36Hdz83Y5i40gqEXsTQXy9JcqaV5c/v5k/t5Gf+xEbE0T2ZpztTSfGz7edTque868yDbzIltM6+aO24klt7LLL2d
2r+hVJn3qp77rJ4DrzMfss28SOW4xbDHrczSuzmVd4/qN1XVb6DVb+F13kUqxx02d9xJqam8p6h+/6x+B69+B4KLqBI8DqcRIAPA
AGEoAFIMgCA4wAABwNaA5AMSoKAwAAMAAAQAAhAgqACCBCAAGIAgIggAgoBhQKTFHEEcnaQYYlpel2pBHkDK+jgPIH8wzBoCm8/2
F1mGYGoDCNMAX+hZj5zazXSu2/pFRo4TckNbbAD5CRJsixhxbA2AtkMaICaEXQcICAHNDhCnA84HCK0zANpCGSCI2RsZWbDzAQKs
UuAZZqSIBiom0rMn+bsx0mvSysUqtTUA2mUJLkxg7DsSnlE9C5lCTsiwHyB43kqG43D3X2V3SRKMlxoAzT+dceu8MjatU1qZJjUA
2mQaxmprdAC0qfe6pNXQU4GuEioHQCv5bOWQHLwc65guoeBQbqj9yHUibjkAWkkVh0EDWEEE8cwocT0gs/iLiRjAqspzjKo9zayZ
f9bosO8AX7ZxZ0iqXV2W/gHQVp8+o3dl+VqJJnEGEEciagPIAS41gMgsrDSA9ONSA8ic/rs4XAcQFBmuA0gJ0OoA4oKXOoDkWKgO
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
ZwMQHjNAJr9//fUdcnhr/x4vBlsyGz4aeQAJtt0AhGdxZ65/bs0Aor+Nn2OnOZFTXlZYIVTaAIQjeZkt1XJ26YUmD0D4d6riUgOk
Bz4EZBySNQCHxOfQDiCX4IoG4HCiA4Sw4XBnVox5I8XcaXQ7544qcDzRAw4wcdibIGoTZThCvvhekjTyj9L6ca6bQ8PiKfGDqNoA
hFMcIDAMIImdBiC81HUAwrP3gtgGIExygMSPrQEIL91yjBJEHAB0DgAbM6ENLqkKphBlLm4rajiTNpL/c0alQ6OR/3Y2j/94NqT/
KaP/L2w3kv9uOJH/cTYnoWw4kXM3RS9EkHo1ji6hNzaOJkakKkWhRKCQ/3V7N205kf9wN4+PejWiQ5+P/3ZFcnA4jv901i5EpaFo
dzeRsWlCOGJhRqRfR6P/E02ibDqS/2BDnv81KKQpJUaiYUWiajc3RaI1kEWgbTiS/3A2kUOgazg3kXc1N5B1N5D/eDWP/3svRTiR
jv95NTo6N5B+NpJ1N47/dzaNko+OO2k3a478H1S5ObZawH5KQmNFo2Y7k1pL64D2oOCwBgIA4YUDA4BgmTB9esBfbgDCT9EA2TkA
moR7BiCMiqJoAMKp1Ys6qNVFAxAuygAp/QZAA+UHkPsk9BgALVLcB5B74ogYAA2ajg4g9/QIMQDaKGA/ygcg/OgGyHcbQO75BB0A
TaQDJHoZQK5SMQBa6DWmoRgg7x/U60sDEAbqAAE8gFy/QgOgEVUDpDkTFLg3gNwdBuETFAMQLmk/wvqg2Ob2GSSl2rHQAIShVr2c
xOX1xhl0AMJIdQwgV3rOAfZWgAOgiei/hD4zyg8IDn32nmxzeAEPgDZaHkCuoTe+p7r0AdBABpC7pgO9NzStPgCaQw8d7P0M1Xhp
aA2wV6J3+0TOkI1ztYDTAHJb5AHQBDFA0g4gV26EqZmGgxsAzZGDZcUdHXCVAQgrDQawEh0grYnHpG5HSoZVA1gRfUAaP8yyO1gz
PxRDzwPIxbs0gBUqZtto6mGW9SAYMg9AWP18ALRnrFMDEI4qZBLC/QCES4teYhEZgDBJpJbisAMQ1jPDAJG6AQh7HloMgHaabMWQ
FLQYAM0nBsjMAIQjIqyfrvRAkezSSSlNk4UaIMUPxafP7OF8ALTjtru6B9B9hcR71g+ABoU/wNVZeIhhnYk0ANopEq4BCIdueBaw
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
APz/ORACTAAACAABAPz/ORACRQAACEoBAPz/DoQ=
"""
