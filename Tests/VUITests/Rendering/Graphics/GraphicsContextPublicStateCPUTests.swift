import Foundation
import XCTest
@testable import VUI

final class GraphicsContextPublicStateCPUTests: XCTestCase {
    private func snapshot(_ context: GraphicsContext) -> [String: Any] {
        let t = context.transform
        return ["opacityBits": String(context.opacity.bitPattern, radix: 16),
                "blend": Int(context.blendMode.rawValue),
                "transformBits": [t.a, t.b, t.c, t.d, t.tx, t.ty].map { String(Double($0).bitPattern, radix: 16) },
                "locale": context.environment.locale.identifier,
                "scheme": String(describing: context.environment.colorScheme)]
    }

    @MainActor
    func testOriginalPublicStateValuesAndCopies() throws {
        var environment = EnvironmentValues()
        environment.locale = Locale(identifier: "en_US")
        environment.colorScheme = .light
        var records: [[String: Any]] = []
        let values: [Double] = [-.infinity, -.greatestFiniteMagnitude, -2, -1, -0.5, -0.0,
            0, .leastNonzeroMagnitude, 0.1, 0.5, 1.nextUp, 1, 2, .greatestFiniteMagnitude, .infinity, .nan]
        for (index, value) in values.enumerated() {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var original = makeContext(list, environment)
            original.opacity = value
            var copy = original
            copy.opacity = 0.3
            records.append(["kind": "opacity", "case": index,
                "inputBits": String(value.bitPattern, radix: 16),
                "original": snapshot(original), "copy": snapshot(copy)])
            withExtendedLifetime((list, original, copy)) {}
        }
        let matrices: [CGAffineTransform] = [
            .identity,
            .init(a: 1, b: 0.25, c: -0.5, d: 1.75, tx: 8.3, ty: -4.2),
            .init(a: 0, b: 0, c: 0, d: 0, tx: -0.0, ty: 0),
            .init(a: .infinity, b: 0, c: 0, d: 1, tx: 0, ty: 0),
            .init(a: .nan, b: -0.0, c: 0, d: 1, tx: 0, ty: 0)]
        for (index, matrix) in matrices.enumerated() {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var original = makeContext(list, environment)
            original.transform = matrix
            var copy = original
            copy.transform = .identity
            records.append(["kind": "transform", "case": index,
                "original": snapshot(original), "copy": snapshot(copy)])
            withExtendedLifetime((list, original, copy)) {}
        }
        for seed in 0..<2 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var context = makeContext(list, environment)
            context.transform = matrices[seed]
            let operations: [(inout GraphicsContext) -> Void] = [
                { $0.translateBy(x: 0.1, y: -8.3) },
                { $0.scaleBy(x: 1.25, y: -0.75) },
                { $0.rotate(by: Angle(radians: .pi / 6)) },
                { $0.concatenate(.init(a: 0.75, b: 0.25, c: -0.125, d: 1.5, tx: 2.75, ty: -3.5)) }]
            for (step, operation) in operations.enumerated() {
                operation(&context)
                records.append(["kind": "composition", "case": seed * 4 + step, "value": snapshot(context)])
            }
            withExtendedLifetime((list, context)) {}
        }
        for detached in [false, true] {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 16))
            var original = makeContext(list, environment)
            var copy = original
            copy.environment.locale = Locale(identifier: "ko_KR")
            copy.environment.colorScheme = .dark
            if detached { copy.opacity = 0.5 }
            records.append(["kind": "environment-copy", "case": detached ? 1 : 0,
                "original": snapshot(original), "copy": snapshot(copy)])
            original.opacity = 0.75
            records.append(["kind": "environment-original-detach", "case": detached ? 1 : 0,
                "original": snapshot(original), "copy": snapshot(copy)])
            withExtendedLifetime((list, original, copy)) {}
        }
        let nativeRecords = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(nativePublicStateReferences.utf8)) as? [[String: Any]])
        XCTAssertEqual(records.count, nativeRecords.count)
        let original = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys])
        for index in records.indices where records[index]["kind"] as? String == "composition" {
            var value = try XCTUnwrap(records[index]["value"] as? [String: Any])
            let expected = try XCTUnwrap(nativeRecords[index]["value"] as? [String: Any])
            let actualBits = try XCTUnwrap(value["transformBits"] as? [String])
            let expectedBits = try XCTUnwrap(expected["transformBits"] as? [String])
            XCTAssertEqual(actualBits.count, expectedBits.count)
            for (actual, native) in zip(actualBits, expectedBits) {
                let a = try XCTUnwrap(UInt64(actual, radix: 16))
                let b = try XCTUnwrap(UInt64(native, radix: 16))
                XCTAssertEqual(a >> 63, b >> 63)
                let distance = a > b ? a - b : b - a
                XCTAssertLessThanOrEqual(distance, 1, "computed transform index=\(index)")
            }
            value["transformBits"] = expectedBits
            records[index]["value"] = value
        }
        let actual = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys])
        let native = try JSONSerialization.data(withJSONObject: nativeRecords, options: [.sortedKeys])
        XCTAssertEqual(actual, native)
        if let output = ProcessInfo.processInfo.environment["VUI_PUBLIC_STATE_CPU_CAPTURE"] {
            try original.write(to: URL(fileURLWithPath: output))
        }
        print("VUI_PUBLIC_STATE_CPU_RECORDS \(records.count)")
    }

    private func makeContext(_ list: RBDisplayList, _ environment: EnvironmentValues) -> GraphicsContext {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 16)
        return GraphicsContext(displayList: list,
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil),
            backend: nil, environment: environment)
    }
}

private let nativePublicStateReferences = #"""
[
  {
    "case" : 0,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "fff0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "fff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 1,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "ffefffffffffffff",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "fff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 2,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "c000000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "c000000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 3,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "bff0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "bff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 4,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "bfe0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "bfe0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 5,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "8000000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "8000000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 6,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "0",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "0",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 7,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "1",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "0",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 8,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "3fb999999999999a",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fb99999a0000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 9,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "3fe0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fe0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 10,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "3ff0000000000001",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 11,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "3ff0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 12,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "4000000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "4000000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 13,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "7fefffffffffffff",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "7ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 14,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "7ff0000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "7ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 15,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fd3333340000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "inputBits" : "7ff8000000000000",
    "kind" : "opacity",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "7ff8000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 0,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "transform",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 1,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "transform",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "3fd0000000000000",
        "bfe0000000000000",
        "3ffc000000000000",
        "402099999999999a",
        "c010cccccccccccd"
      ]
    }
  },
  {
    "case" : 2,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "transform",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "0",
        "0",
        "0",
        "0",
        "8000000000000000",
        "0"
      ]
    }
  },
  {
    "case" : 3,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "transform",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "7ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 4,
    "copy" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "transform",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "7ff8000000000000",
        "8000000000000000",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 0,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "3fb999999999999a",
        "c02099999999999a"
      ]
    }
  },
  {
    "case" : 1,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff4000000000000",
        "0",
        "8000000000000000",
        "bfe8000000000000",
        "3fb999999999999a",
        "c02099999999999a"
      ]
    }
  },
  {
    "case" : 2,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff1520cd1372feb",
        "bfd7ffffffffffff",
        "bfe3ffffffffffff",
        "bfe4c8dc2e423980",
        "3fb999999999999a",
        "c02099999999999a"
      ]
    }
  },
  {
    "case" : 3,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3fe4fb1339d2c7e0",
        "bfdc646e17211cbf",
        "bff12a419a26e5fd",
        "bfedad4a45635640",
        "40150ecf363c5758",
        "c01c3b52def63a0c"
      ]
    }
  },
  {
    "case" : 4,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "3fd0000000000000",
        "bfe0000000000000",
        "3ffc000000000000",
        "402919999999999a",
        "c032b33333333334"
      ]
    }
  },
  {
    "case" : 5,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff4000000000000",
        "3fd4000000000000",
        "3fd8000000000000",
        "bff5000000000000",
        "402919999999999a",
        "c032b33333333334"
      ]
    }
  },
  {
    "case" : 6,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff4520cd1372feb",
        "bfd8adf32ec8d014",
        "bfd33723d1bdc67e",
        "bff4afc0a879f250",
        "402919999999999a",
        "c032b33333333334"
      ]
    }
  },
  {
    "case" : 7,
    "kind" : "composition",
    "value" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3fec142ebf9b0f10",
        "bfe3991b85c84730",
        "bfe37dde119c20d9",
        "bffe42316340a4f7",
        "403117eaf63aa9e4",
        "c02e787502b64e47"
      ]
    }
  },
  {
    "case" : 0,
    "copy" : {
      "blend" : 0,
      "locale" : "ko_KR",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "dark",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "environment-copy",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 0,
    "copy" : {
      "blend" : 0,
      "locale" : "ko_KR",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "dark",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "environment-original-detach",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fe8000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 1,
    "copy" : {
      "blend" : 0,
      "locale" : "ko_KR",
      "opacityBits" : "3fe0000000000000",
      "scheme" : "dark",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "environment-copy",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3ff0000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  },
  {
    "case" : 1,
    "copy" : {
      "blend" : 0,
      "locale" : "ko_KR",
      "opacityBits" : "3fe0000000000000",
      "scheme" : "dark",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    },
    "kind" : "environment-original-detach",
    "original" : {
      "blend" : 0,
      "locale" : "en_US",
      "opacityBits" : "3fe8000000000000",
      "scheme" : "light",
      "transformBits" : [
        "3ff0000000000000",
        "0",
        "0",
        "3ff0000000000000",
        "0",
        "0"
      ]
    }
  }
]
"""#
