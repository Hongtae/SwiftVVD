//
//  File: RBSymbolPresentation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

extension RBSymbol {
    struct Presentation {
        struct Layer {
            let glyphLayer: Glyph.Layer
            var alpha: Float
            var alpha2: Float
        }

        struct Symbol {
            let model: Model
            let layers: [Layer]

            init(model: Model) {
                self.model = model
                self.layers = Self.makeLayers(model: model)
            }

            private static func makeLayers(model: Model) -> [Layer] {
                let index = model.valueIndex
                let activeIndex = index >= 0 ? UInt32(clamping: Int64(index)) : nil
                return model.glyphInfo.layers.map { layer in
                    let alpha: Float
                    let alpha2: Float
                    if let activeIndex, layer.valueIndex != .max {
                        alpha = layer.valueIndex <= activeIndex ? model.alpha(0) :
                            (model.glyphInfo.renderingMode == 3 ? model.alpha(2) : 0.3)
                        alpha2 = alpha
                    } else {
                        alpha = model.alpha(layer.alphaIndex)
                        alpha2 = 1
                    }
                    return Layer(glyphLayer: layer, alpha: alpha, alpha2: alpha2)
                }
            }
        }

        let symbols: [Symbol]

        init(animator: Animator) {
            symbols = [Symbol(model: animator.model)]
        }
    }
}
