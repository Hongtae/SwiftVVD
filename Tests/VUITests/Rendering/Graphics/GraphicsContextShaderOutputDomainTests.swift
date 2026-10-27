import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderOutputDomainTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testCompleteShaderCreatedAlphaDomains() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<144 {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderOutputDomainReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4608)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            for build in 0..<2 {
                let expected = native[(build * 2304)..<((build + 1) * 2304)]
                let maximum = zip(immediate, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), native build \(build), max \(maximum)")
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            try drawDomain(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { try drawDomain(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "shader output domain readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_OUTPUT_DOMAIN_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }
}

private func drawDomain(_ context: inout GraphicsContext, scene: Int) throws {
    let group = scene % 2
    let clip = (scene / 2) % 3
    let shape = (scene / 6) % 2
    let paint = (scene / 12) % 2
    let dither = (scene / 24) % 2
    let factory = scene / 48
    let name = factory == 1 ? "custom_filter_distortion" : "custom_filter_domain"
    let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
        .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
    let bundle = try XCTUnwrap(Bundle(url: bundleURL))
    let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
    var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
        arguments: [.float2(2.25, -1.5), .float(0.75), .color(.primary)])
    shader.dithersColor = dither == 1
    let clipping = Path(CGRect(x: 5, y: 6, width: 12, height: 8))
    if clip == 1 { context.clip(to: clipping, style: .init(antialiased: false)) }
    let filter: GraphicsContext.Filter = switch factory {
    case 0: .colorShader(shader)
    case 1: .distortionShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
    default: .layerShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
    }
    context.addFilter(filter)
    context.environment.colorScheme = .dark
    if clip == 2 { context.clip(to: clipping, style: .init(antialiased: false)) }
    let color = Color(.sRGB, red: 0.8, green: 0.25, blue: 0.5, opacity: paint == 0 ? 0.75 : 0)
    let draw: (inout GraphicsContext) -> Void = { target in
        for x in (group == 1 ? [4.0, 14.0] : [4.0]) {
            let rect = CGRect(x: x, y: 5, width: 6, height: 10)
            target.fill(shape == 0 ? Path(rect) : Path(ellipseIn: rect),
                        with: .color(color), style: .init(antialiased: false))
        }
    }
    if group == 1 { context.drawLayer(content: draw) } else { draw(&context) }
}

// Complete RGBA8 buffers for Debug and optimized builds.
private let shaderOutputDomainReferences: [String] = [
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwV5EbXRQhKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwV5EbXRQhKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwV5EbXRQhKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwV5EbXRQhKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAETUDAJgAPyCAv0AfIH+/AIA/Hz8fPx8/I6BgeQlQzswESAIND6R/5VtpX8vVSh5Dc/lIolb2EdGXbV8hroD+OFNWHBqaYLZl08qkQFdfW74Rb991U2B0CKo5Hgs9aVIAVZzD5kLozq7eHQ==",
    "KLUv/WAAEW0FABQCAD8ggL9AHyB/v3+Avz8/AD8/Hx+AH38/Hz+APz8APx8/QKBAdxRQxtDIURUND8T/tni1fbJXT6Ywmd/KCz8bwal7F4gj0Y5VPoY8If+EFPcxyKJxPpaomgX/Id+OzKZmJ/qHfKnGdVturDJzGNprj3OUP4NckjF1ez25ETvf4Ux2X2jqlqOMj5CJvKC7GcdaWMfPomfJHuhfFmkE+JMz5J95+fFySyyTXXU2",
    "KLUv/WAAEbUCAMgAQCB/vwBAIIC/PwA/f38fAEA/f78/fwB/F4CAdNgBqQ4E/tQHVVEWypW7zgNyDLF3aEUNbZDmD1oMbo5IXkjU4aMzYAFs4YouCgB0ueiicRFQKoAC",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEbUCAMgAQCB/vwBAIIC/PwA/f38fAEA/f78/fwB/F4CAdNgBqQ4E/tQHVVEWypW7zgNyDLF3aEUNbZDmD1oMbo5IXkjU4aMzYAFs4YouCgB0ueiicRFQKoAC",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAETUDAJgAPyCAv0AfIH+/AIA/Hz8fPx8/I6BgeQlQzswESAIND6R/5VtpX8vVSh5Dc/lIolb2EdGXbV8hroD+OFNWHBqaYLZl08qkQFdfW74Rb991U2B0CKo5Hgs9aVIAVZzD5kLozq7eHQ==",
    "KLUv/WAAEW0FABQCAD8ggL9AHyB/v3+Avz8/AD8/Hx+AH38/Hz+APz8APx8/QKBAdxRQxtDIURUND8T/tni1fbJXT6Ywmd/KCz8bwal7F4gj0Y5VPoY8If+EFPcxyKJxPpaomgX/Id+OzKZmJ/qHfKnGdVturDJzGNprj3OUP4NckjF1ez25ETvf4Ux2X2jqlqOMj5CJvKC7GcdaWMfPomfJHuhfFmkE+JMz5J95+fFySyyTXXU2",
    "KLUv/WAAEbUCAMgAQCB/vwBAIIC/PwA/f38fAEA/f78/fwB/F4CAdNgBqQ4E/tQHVVEWypW7zgNyDLF3aEUNbZDmD1oMbo5IXkjU4aMzYAFs4YouCgB0ueiicRFQKoAC",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEbUCAMgAQCB/vwBAIIC/PwA/f38fAEA/f78/fwB/F4CAdNgBqQ4E/tQHVVEWypW7zgNyDLF3aEUNbZDmD1oMbo5IXkjU4aMzYAFs4YouCgB0ueiicRFQKoAC",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEW0FABQCAD8ggL9AHyB/v3+Avz8/AD8/Hx+AH38/Hz+APz8APx8/QKBAdxRQxtDIURUND8T/tni1fbJXT6Ywmd/KCz8bwal7F4gj0Y5VPoY8If+EFPcxyKJxPpaomgX/Id+OzKZmJ/qHfKnGdVturDJzGNprj3OUP4NckjF1ez25ETvf4Ux2X2jqlqOMj5CJvKC7GcdaWMfPomfJHuhfFmkE+JMz5J95+fFySyyTXXU2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEW0FABQCAD8ggL9AHyB/v3+Avz8/AD8/Hx+AH38/Hz+APz8APx8/QKBAdxRQxtDIURUND8T/tni1fbJXT6Ywmd/KCz8bwal7F4gj0Y5VPoY8If+EFPcxyKJxPpaomgX/Id+OzKZmJ/qHfKnGdVturDJzGNprj3OUP4NckjF1ez25ETvf4Ux2X2jqlqOMj5CJvKC7GcdaWMfPomfJHuhfFmkE+JMz5J95+fFySyyTXXU2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEdUBANAAEwYMGE0YMGA5EiRIACYMGDCZMGC/cyRIjwkAuQ4E/tDNrSDIiLmC4cKAoGOoiItwcFHtIgykAmw=",
    "KLUv/WAAEf0BANAAEwYMGE0YMGA5EiRIACYMGDCZMGC/cyRIjwsAuQ4E/lDLrSDIkrmCGC4oZBxDBb4leRF2w3CpUrsIA6kAGw==",
    "KLUv/WAAEV0BAJAATRgwYDkSJEgAmTBgv3MkSI8HAKkOBP7QH/wg0hiKuBYBd7RrEZQKXAE=",
    "KLUv/WAAEf0BANgATRgwYDkSJEgAEwYMGACZMGC/cyRIjyYMGDANgLAsegepDgT++oP/NmOoAgQEX+Za4I24yM5A17iBoFRgBQ==",
    "KLUv/WAAEdUBANAAEwYMGE0YMGA5EiRIACYMGDCZMGC/cyRIjwkAVQ4E/tDTraDUcLmCgQKCQmOoiMtxclHtckyqAmw=",
    "KLUv/WAAEV0CAAQCABMGDBhNGDBgORIkSAAAACYMGDCZMGC/cyRIjwAAAAANgDApRw9VDgT+Id1Kqe9yJQPllGYM1Z8cR3HsOODMnxwfJe9yJFWBGg==",
    "KLUv/WAAEUUDACQCACYMGDCZMGC/cyRIjwATBgwYYB48d4YqVKc5EiRITRgwYBmAsJWUbgbRDwT+cC6uUj7Mag4Xk4GCp8eX4tCcAcjFXUQgAjtysoiPxX1IryyI475H0okVAo4vDMESjoHyB9CEogIb",
    "KLUv/WAAEb0DACQCACYMGDCZMGC/cyRIjwATBgwYYB48d4YqVKc5EiRITRgwYCGAwClyDdEPBP5cLq5SjszqhwvpB8okOL5UD83Ubn72fgzjyIiJs0Ms5Y8N/qbcTZ7HkC51Bpa8c3PjWMr5ihz7YWd+Q8ASjoEKnKUUA7yOooIf",
    "KLUv/WAAER0CALAAhipUpzkSJEgAmTBgv3MkSI9NGDBgD4BgJ3UzqQ4E/v1BJcpAWYNkKQ0fFTDhouz4ZAXkXAKWjyFxBhEJTAmlAiM=",
    "KLUv/WAAEe0CAPAAhipUpzkSJEgAEwYMGGAePHeZMGC/cyRIjyYMGDAYgLCV2lgDqQ4E/tlBFeWkrA4SpDN8lKu43Dnpg5QTyom4lIvfGdTlzsqIz1J/X7+gfCUDhy+lJJBIKBWwAQ==",
    "KLUv/WAAEdUBANAAEwYMGE0YMGA5EiRIACYMGDCZMGC/cyRIjwkAVQ4E/tDTraDUcLmCgQKCQmOoiMtxclHtckyqAmw=",
    "KLUv/WAAEV0CAAQCABMGDBhNGDBgORIkSAAAACYMGDCZMGC/cyRIjwAAAAANgDApRw9VDgT+Id1Kqe9yJQPllGYM1Z8cR3HsOODMnxwfJe9yJFWBGg==",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEYUDAPQCABMGDBhNGDBgTDkSJEgAACYMGDCYMGC/mXMkSI+Zcl8vLzBfYTFhmjFgv5gATE0XoEDoBK4WA/BQUWIduQ4k/ejmqBxkRDUZAIc3MY9adI2bqkPL0NSEfwJGbPqHUXrSE9UoNNjJlQwAXCDVpQE=",
    "KLUv/WAAEb0EAEQDABMGDBhNGDBgTDkSJEgATCYMGDCYMGC/mXMkSI+ZcmFfmpgvmpkvLzFhX5phmZqYL0xNTCygsDQBBaBsopraALkOxF+tWx1kyVerhKECGJ5hA7M8KrhfgWPzEUc2DdFxwnUAXFzURow/yPAMC4MzBfzcdWwEZ5wAHLrMkcWdcXf7sS7C9RG/dCOUfbTIi66ASg6QCtQ=",
    "KLUv/WAAEeUBALAATRgwYEw5EiRIAJkwYL9zJEiPcl9hDACpDgT+0B9UEGWgXAEUhwFq9NBMpzCxHMNk1yLgTtoFFEoF2A==",
    "KLUv/WAAEZUDAJQCAE0YMGBMORIkSAATBgwYAJkwYL9zJEiPACYMGDByYV+amJqZLzFhmmEdoLCwAg/AbmQkNhypDuQvO66OcpJUx90GSSNIJI0nLAZ3g5t8t8H3SAQ4fEESftMxJ4KzBwKTPQA+usoMtS/W1IhAKBX3AQ==",
    "KLUv/WAAES0DAIQCABMGDBhNGDBgTDoSJEgAJgwYMJkwYL9yJEiPX79zL3MvMF8xYZpMORWAcOhsqwNVDgR+eqq4stRwuQJAIPgnDAMlAOM70ZE1XEsXTNmdBEyGRuYGFG8Mk71c0ou8fndFqgI1",
    "KLUv/WAAES0EAFQDABMGDBhNGDBgTDoSJEgAAAA5JgwYMJkwYL9yJEiPAAAAc1+/c5ovYJowYTAvXzFhmplMTTkjoLByWG6wjAKihQ1VDsRfyFdd6ruv/nAGJrncM78lB5BxTRDTBK2Lph9Zoijwdt+azxwD+idL1Gms/LLk4KOTC26ey1D3DuR6Y0WqUjQ=",
    "KLUv/WAAER0FAJQDACYMGDCZMGC/cyRJjwBfSJgwYRMGDBhgHjx3hipUpzkSJEhfOnJgL4YrVKdMGDBgTZoqTWExcy+YLqAQO2jWAMBoJCrdANEPxL9wbq2kfPiq4YKgszIu81P7q4QLmeg1xvd0xtDBBvfsntFywxI61OP8Gt2gIDRigDvcs7IPXrkeFI3MlbUc5LZOIZ1FDTOj/Io5Yk3ytJ0YOO7ojYqiFhQ=",
    "KLUv/WAAEeUGAPQDACYMGDCZMGC/cyRJjwBIX3KYMGFhEwYMGGAePHeGKlSnORIkSF86YZqYL4Yrmk0YMGBMmjFfmkxzcy+YmoUpSqAgF0gacAgAUFkH0Q9kfy43V1KOpJphO7CHJ9rAPD7gflv/KqyV48jh4sNaNzHeyvvt+Zom9JHGbcRzdr6Z8Ivn4nAcX39O+hg4az2aU4jJEwCgP39ie2rfqThyCX8Wn8t31S4RZ4UC5q+XeDzKh0XvWBHATVl0gheLy2O/+b+o65NzrgHfbKFms1LgPFqXZ3ME3nVS5o2iAhY=",
    "KLUv/WAAEf0CABQCAIYqVKc5EiRIAJkwYL86ciRIj1+/c4YrVKdMGDBgTZphGKBAM6jp4IyUSg0HqQ7k339WowwkZVDr1ceQZtzNyDnBEmTF2VyBkoExtqWQyY6hlcbnmp4sQqegVD0G",
    "KLUv/WAAEW0EAEQDAIYqVKc5EiRIABMGDBhgHjx3mTBgvzoAciRIjyYMGDBhX79zmpgwYIYrX5qZL5oxYSqacyWg4Ni2hgLAgomqpgOpDsRfdlWJctKrjVP89sJIkt/6QfBhzmHp5QP0pERsPOkuY6APCIw1BSelAejaxh/Pafluef4vMTBeQG7AV1LiI74DVsWTDKVSKw==",
    "KLUv/WAAES0DAIQCABMGDBhNGDBgTDoSJEgAJgwYMJkwYL9yJEiPX79zL3MvMF8xYZpMORWAcOhsqwNVDgR+eqq4stRwuQJAIPgnDAMlAOM70ZE1XEsXTNmdBEyGRuYGFG8Mk71c0ou8fndFqgI1",
    "KLUv/WAAES0EAFQDABMGDBhNGDBgTDoSJEgAAAA5JgwYMJkwYL9yJEiPAAAAc1+/c5ovYJowYTAvXzFhmplMTTkjoLByWG6wjAKihQ1VDsRfyFdd6ruv/nAGJrncM78lB5BxTRDTBK2Lph9Zoijwdt+azxwD+idL1Gms/LLk4KOTC26ey1D3DuR6Y0WqUjQ=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAQCCAvwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVdMnrMgSlAlc=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAHUPBP7QB/zAwhh+6JK3WxKhCq4=",
    "KLUv/WAAEe0AADAAQCCAvwAGAHUPBP7QB/zAwhg+uO8NFyVCFVwB",
    "KLUv/WAAEeUAADAAQCCAvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAQCCAvwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVdMnrMgSlAlc=",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEeUAADAAQCCAvwAGAHUPBP7QB/zAwhh+6JK3WxKhCq4=",
    "KLUv/WAAEe0AADAAQCCAvwAGAHUPBP7QB/zAwhg+uO8NFyVCFVwB",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEdUAACgAQCCAvwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0AADAAQCCAvwAGAHUPBP7QB/zAwhg+uO8NFyVCFVwB",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEdUAACgAQCCAvwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEeUAADAAQCCAvwAGAKkOBP7QH/yAawwVuPTNNQlKBa4=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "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",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEVUIADQDAD8ggL9Af79Af78fHz8gH38fPyAfgIA/H4A/QCAffz8/gD8fP3+AHz8/QH8ffz8ffx9/ZaBQdwQwBhAiOw7ZD6T/ofjVkC9dvS/OU8GZ4BscF8dRQY4iC+wGKvsm8tneyWs4yCX8ZvMTh/vdPMYf7x6mFv6McBs0BPmswwbow/8cY0N6G3eEakuyZm0t9nCR9IzGwC2w/rZYNtxGHx1HOBzZm8JLe8JqyWOSno3bpHSzlx0fjPB47GazTO9J2N8WY30v3nbMdcSx5Oh5amyP/2zlNr7/s4ccjYa6/5FXnLoBxTdeIQ6c47ftuB/9vAkL1k/Jf/mY5abbHa0ZByH2OdLnPr8EUcEO",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEbUGANQCAEAgf79AIIC/f78fgD8/IAAfPyA/AD8fgD8fHz8fHx8/fz9/Hz9/H0Affz8fTaAwtTQAQMjMkFUHdQ/E/4agUjjfVVN57sb93t0Ap3GoY8dsRmLYvq2i4ZB3RPmhe8OaUcFt7wYrzeAhv3AYN3GJajPHf6TipHAGa+8//lgsx3g2+OwYjTtcYDQU53g8l/QY1yCLwbTO78ZgtpupNsgYofDMux+uO065Vw4OjrRdjPctvos+HDfV/jo2mLLPMYdyLnePSe2PwyVbeACPZadL2kFC1dU=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEVUIADQDAD8ggL9Af79Af78fHz8gH38fPyAfgIA/H4A/QCAffz8/gD8fP3+AHz8/QH8ffz8ffx9/ZaBQdwQwBhAiOw7ZD6T/ofjVkC9dvS/OU8GZ4BscF8dRQY4iC+wGKvsm8tneyWs4yCX8ZvMTh/vdPMYf7x6mFv6McBs0BPmswwbow/8cY0N6G3eEakuyZm0t9nCR9IzGwC2w/rZYNtxGHx1HOBzZm8JLe8JqyWOSno3bpHSzlx0fjPB47GazTO9J2N8WY30v3nbMdcSx5Oh5amyP/2zlNr7/s4ccjYa6/5FXnLoBxTdeIQ6c47ftuB/9vAkL1k/Jf/mY5abbHa0ZByH2OdLnPr8EUcEO",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEe0DANgAQCB/vz8fgIC/PyCAgH+/AAA/H4B/Pz8/fx8roEA3BlBGqYEjAakOhH/2W41yUuslsSOII06HSeeZM9rHGWBQ6HkR8Ym8P+TxJ3hJe4U3LDTm0OSB+UnkleLj0c7me24SHohJRED0DBb0gtnY/WABUQfIguEHkIYMpXI2",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEbUGANQCAEAgf79AIIC/f78fgD8/IAAfPyA/AD8fgD8fHz8fHx8/fz9/Hz9/H0Affz8fTaAwtTQAQMjMkFUHdQ/E/4agUjjfVVN57sb93t0Ap3GoY8dsRmLYvq2i4ZB3RPmhe8OaUcFt7wYrzeAhv3AYN3GJajPHf6TipHAGa+8//lgsx3g2+OwYjTtcYDQU53g8l/QY1yCLwbTO78ZgtpupNsgYofDMux+uO065Vw4OjrRdjPctvos+HDfV/jo2mLLPMYdyLnePSe2PwyVbeACPZadL2kFC1dU=",
]
