import Foundation
import XCTest
@testable import VUI

final class NamedImageKeyTests: XCTestCase {
    func testSymbolFontPriorityUsesAllOptionalInputsAndRestoresPreviousValues() {
        var environment = EnvironmentValues()
        for mask in Array(0..<16) + Array((0..<16).reversed()) {
            environment[SymbolFontKey.self] = mask & 1 != 0 ? .system(size: 19) : nil
            environment.font = mask & 2 != 0 ? .system(size: 23) : nil
            environment[DefaultSymbolFontKey.self] = mask & 4 != 0 ? .system(size: 29) : nil
            environment.defaultFont = mask & 8 != 0 ? .system(size: 31) : nil
            let key = NamedImage.VectorKey(name: "heart.fill", location: .system, in: environment)
            let expected: CGFloat = mask & 1 != 0 ? 19 : mask & 2 != 0 ? 23 :
                mask & 4 != 0 ? 29 : mask & 8 != 0 ? 31 : 13
            XCTAssertEqual(key.pointSize, expected, "input mask \(mask)")
        }
    }

    func testDefaultFontParticipatesInNamedVectorResolutionAndRestoration() {
        var environment = EnvironmentValues()
        for mask in Array(0..<4) + Array((0..<4).reversed()) {
            environment.font = mask & 1 != 0 ? .system(size: 23) : nil
            environment.defaultFont = mask & 2 != 0 ? .system(size: 31) : nil
            let key = NamedImage.VectorKey(name: "heart.fill", location: .system, in: environment)
            XCTAssertEqual(key.pointSize, mask & 1 != 0 ? 23 : mask & 2 != 0 ? 31 : 13)
        }
    }

    func testLegibilityWeightPreservesTheStrictBoundaryAndPromotedCoordinates() {
        let cases: [(CGFloat, Float)] = [
            (-.infinity, -0.6), (.nan, -0.6), (.infinity, 0.62), (-1, -0.6), (1, 0.62),
            (-0.1, 0), (0.1, 0.3), (-0.001001, 0), (-0.001, 0),
            (-0.000999, 0.3), (0, 0.3), (0.001, 0.3),
            (0.298999011920929, 0.4), (0.29900001192092895, 0.4),
            (0.2990010119209289, 0.56), (0.30000001192092896, 0.56)]
        var environment = EnvironmentValues()
        environment.legibilityWeight = .bold
        for (weight, expected) in cases {
            environment.font = .system(size: 12, weight: .init(value: weight))
            let key = NamedImage.VectorKey(name: "heart.fill", location: .system, in: environment)
            XCTAssertEqual(key.weight, CGFloat(expected), "input \(weight)")
        }
    }

    func testLegibilityWeightAdjustsOnlyTheNamedVectorLookupWeight() {
        let weights: [(VUI.Font.Weight, VUI.Font.Weight)] = [
            (.ultraLight, .thin), (.thin, .light), (.light, .regular),
            (.regular, .semibold), (.medium, .bold), (.semibold, .heavy),
            (.bold, .black), (.heavy, .black), (.black, .black)]
        var environment = EnvironmentValues()
        for (input, adjusted) in weights {
            environment.font = .system(size: 12, weight: input)
            for legibility: LegibilityWeight? in [nil, .regular, .bold] {
                environment.legibilityWeight = legibility
                let key = NamedImage.VectorKey(name: "heart.fill", location: .system, in: environment)
                XCTAssertEqual(key.weight,
                    legibility == .bold ? CGFloat(Float(adjusted.value)) : input.value)
                XCTAssertEqual(key.pointSize, 12)
                // The adjustment belongs to the named-vector query, not the font value.
                XCTAssertEqual(environment.font!.resolveTraits(in: environment.fontResolutionContext).weight,
                    input.value)
            }
        }
    }
}
