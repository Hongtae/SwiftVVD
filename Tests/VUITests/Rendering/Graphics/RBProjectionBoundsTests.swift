import Foundation
import VVD
import XCTest
@testable import VUI

final class RBProjectionBoundsTests: XCTestCase {
    private struct Sample: Decodable {
        let id: String
        let rect, matrix, output: [UInt32]
    }

    private func samples() throws -> [Sample] {
        let output = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: Self.reference, options: .ignoreUnknownCharacters))
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "Projection bounds fixture", code: 1)
        }
        return try JSONDecoder().decode([Sample].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    func testEffectBoundsPreserveFloatArithmeticAndSentinels() throws {
        let samples = try samples()
        XCTAssertEqual(samples.count, 482)
        for sample in samples {
            let input = sample.rect.map(Float.init(bitPattern:))
            let rect = RBRect(origin: SIMD2(input[0], input[1]), size: SIMD2(input[2], input[3]))
            var output = rect
            let effect = RBDisplayList.Layer.Effect(projection:
                RBProjectionMatrix(sample.matrix.map(Float.init(bitPattern:))))
            effect.apply(to: &output)
            let actual = [output.origin.x, output.origin.y, output.size.x, output.size.y]
            for (index, expected) in sample.output.enumerated() {
                if Float(bitPattern: expected).isNaN {
                    XCTAssertTrue(actual[index].isNaN, "\(sample.id), lane \(index)")
                } else {
                    XCTAssertEqual(actual[index].bitPattern, expected, "\(sample.id), lane \(index)")
                }
            }
            var unchanged = rect
            RBDisplayList.Layer.Effect().apply(to: &unchanged)
            XCTAssertEqual([unchanged.origin.x, unchanged.origin.y, unchanged.size.x, unchanged.size.y]
                .map(\.bitPattern), sample.rect, sample.id)
            XCTAssertEqual(effect.projection?.value.values.map(\.bitPattern), sample.matrix, sample.id)
        }
    }

    func testProjectedLayerItemUsesEffectBoundsAndKeepsSourceGeometry() throws {
        let viewport = CGRect(x: -100, y: -100, width: 200, height: 200)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        let original = CGRect(x: CGFloat(Float(3.1)), y: CGFloat(Float(2.7)),
                              width: CGFloat(Float(9.3)), height: CGFloat(Float(7.2)))
        context.fill(Path(original), with: .color(.white), style: .init(antialiased: false))
        let contents = list.moveContents()
        let layer = try XCTUnwrap(contents.contents?.rootLayer)
        let item = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 2))
        item.recording = .init(state: GraphicsContext.DrawingState(context), contents: nil,
                               geometryBounds: layer.boundingRect)
        item.effect = .init(projection: RBProjectionMatrix([1, 0, 0.025, 0, 1, -0.01, 0, 0, 1]))
        let before = layer.boundingRect
        let bounds = RBRect(item.bounds)
        XCTAssertEqual([bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y].map(\.bitPattern),
                       [1077730504, 1074179889, 1089026908, 1090532758])
        XCTAssertEqual(layer.boundingRect, before)
        XCTAssertEqual(item.geometryBounds, before)
        let clipBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(clipBuilder) {} }
        let inverse = try XCTUnwrap(item.registeredClip(using: clipBuilder, alpha: 1, mode: 1) as? RBDisplayList.LayerClip)
        XCTAssertEqual(inverse.bounds, .infinite)
        XCTAssertEqual(inverse.contents.boundingRect, before)
    }

    private static let reference = """
        KLUv/aAsWgEAfbcAWh5hIB1wN0DgOYPfxUi0tjuJrojAjkgppUwpIW71joALAQ8C9AEAAv+YPndXMpR4NBkZSByl+hjozyMZx2l8o3Dd1RaVFi
        VS/y0VVLHOE1lEX2fJRPNEVMQScUwzIhERpjpGK+mKiqiGX8zjh/isIa+myBS766xlqtJpaARpavj84oNEOxTB0sX0ORslrb8zS0iZKjOiIm9z
        0mpEkIpvDFsu1mqKaR9ocik5p1haZlRayGpPokWhlGQu4tB5tGxNVa+Z9pMrnV1q6wpJzlqUCQmq3xGSuWH7WWmgGFdNhPqpT6RMQ0Rtz2lJW1
        qcuJsJj2pvtNXQF48EOZofVzbDC0lE7ImEMhIsRky2tcScVe2R0FFTSuzw57Y4MjTIf0KZxkZD5cTVIEGxqENZpSjry2bCaHBqPU2ITLyL6nfn
        xr9ep0RlFT02MR9DPRGaPTNVfKPljMEyprd1INlglQ6MrZ6MoTJ0F9GBvIZfFWL9pkVXQ+pSY7Br9KgxVE39vw5TpsvXM6SihYlYGx8DjTcejq
        EdRxdjILpUTIoekZnio3EhMZX1vaiV2VCzFWn6WTyv5fLNi8Ia8ygJC+vprs6YFURzd6YxiLxmTi/x4xnLoiBlDNtkgj62PMR9DCRefBgOQPDb
        nHdWQVOBSnEhEICCQSAYWbGERRbXGNif/Yxh1JdnDixAgAMLKDAIBAvEh1yCDgv2PLaOYUFYh0NGAwoYFMBAwYEDEhiEwRIgYAWDAgYAMDAwgA
        EBNS+VSuidmBJ/L5KpoPJrUV0UZiRe884Mkxk6rfYquwkq/3jsq3vt6Yx4Q4P++4a9Uo4bahkPtRKkIkhSwcAKl/6VKhIxHjEsE/e+klKnekVN
        9NPeCAudzjyLklphysJC1OlcyfWkYmXcsiSEcTci1O5yjdGRX1iXHApPZ+i8Lh1Wpibk3SVS4nBah3Dlp51F1oyhHqQx7CvGapyOHDJTFVKYOr
        7eKVXT15er1Wjk6VHZ6QORdCNvQaXoVM1TFHIGmZK4/BKRXjokLjKmYZLLlJSQyzakQ9s7XmnSYUdClu1DJ6mOG5JoYWdG2KDvVepKRVYZkqv4
        ROHUrd3hc0pV/KtGNDWuU1TNWzMjksZyHKtKd90UE6GR9ahZSXBmKo5YxaWMlevQ4VQ3UkuIiipR9ztpmcryTgnjr5vGo7eZj7j7LBt34tU40Z
        U4hthRGsPoKkaknCDJGMpBfycjan0UEfHpmMSIvRWnqqJ/u1KSTu1BGpn2iG2Cfov8I+tbJDFLXEqK9ESPR1FHO6vFIENFpw40c4WqnpcEccJw
        1jCFOyolxIYFaWpuI4IlKhmi7jkU09dQfQvHjslgl4foZFhM0I06iJi21E3+Yi4xqyyiqsOR3JHobugUNaSBlde8u3n6vjRfmlNaNoQ0fVRpzn
        qPU+9HvwPjt8iiuYbdox+uJRJXo8g9p6KnykxUkTjUdlytWZGrOP28MNGkVcWxE7txoniixjjJYthT84bWUtEXnqpmmUuCD88ylVnRnvi8hFMd
        PHE6VCKS63Ev7x8plUyiqpFhkEQlqGrT7awYFslfUedcwiKtMUlGSEJKeP59Fh0uSCE1H9qKPuw4HMMg3kFxcl+Shncp1+QznRJpLQ3PjPtR06
        tEzx1pE40hC+MLoSJiazbDtuKqav0dDQk3ROKUlI2cdj0j75+KkWv/5giazB5VdbxNL6r2XsVKl3rVpUUtwZg4WZSqzwSlaDbnjDGS+nhTk1QU
        jJBKESc0IyUiESIZQxxPtMqMOSnGlqbnUMeoSZ4QziWqs8w/FHcoHivlZMZMSKciVonXJiiCqCGkISq2HJPPmCpqGDUVUzwpVPwPswmeJlOnfe
        VvOmMIsTK00Eg8XnROvJqZU2w2q5dpoijG9fgzRdJkamS2BC+LeGdarBXCUI4hE2R+DF47ZoyhpNUT6+ARiVv29RVx/GtsrkNMeOZDn4SMoatf
        2DpYqqvOGCzs6afDSH2yjIHz4bzoQIm4WRVYndXh8S8jYAAKGDiAwAEFAggOnHNU0nMeQuIPEaf+RlQuY2DPuq5hhZbSGEgkTMsYJmjhMo2pJm
        jVV+dHnEjsqeLrJAmq1LVMlISUqzpRAQRV60i5OZavV+NVdKjZQmWqLCYjRK7EiGoLCVvDKCuUBbLVWV5KTUKqrLp0lJPdQpYESV/D2dtURDff
        Z6NmQ56TxCgcEcVEKMhMzYli1lJ4YmRCXjp4CXL8I7uC4RbdIhIVq0vmdzDumpJr6ZMpQyI8VHskUy4hrngiH+OKBf+ODBmqchh1HQe3mfb2pN
        gyyzhVcWrQ4aAaV8iJchRpTThTIwx2j4jvwXFRCX2Ik1gs9CX2xLeaoszHMoZ07a9HzHiI3XfyEd/UOdNLgkzppV/cs9q30u51bnI5YsQM0rQ2
        E22eQTPJp7jXZXwqfyzdznKuIxUfx/siJDexeHqEyhVBUafST1UnEXKR7MyE0Y1rk6sfjl5ECXFMgiyqvrvpmrTTzEJphfBDompt5io14f7jqN
        8vMomIC4U+MxvuUywvkNiqSolMnNMpRWny51vQJKrhdKfNjBtRq/pPJ+KLSMsoQWLpS0yji0SIjPhfiSrh02YSeoMtamOChN1vmkLqIJmYEbLp
        KUOxz8pp7EadfJpRS/V0z4i2RqZWdJD3oU3E9pTrtTJvZr4SIZkoy9Q0Vb6EiModT9T5kptQeKgL7Cg6RTEddrG1hxWUak3JIIlXTm4aVlt5EE
        mrIpcoFefHKHwfnLA8OvZHm3bqklkiiHoJhuKoU/koRUE8pJoBABAQAACTdAEYBoQCkCiQ23QGw2CyKAwIhEGlsCAIAIEIAMAAEEAQCCAwAAAB
        AAEIAFAoLkd59gMQ7L8HOhpR9f5Xxn9FDDuW5eMQ3P7etZ24E/AhEpDg3I4/a9L6sQ6LKJ5Z54DU31+4E/de+eQBqBR2WzYRtOs9KgX50wHDxe
        /VqQGTh42sW+HRceIgWHaHFo24/JFl6n1xgSGPa5gCo/g8C0EV8qtFo73USw5JSWv/q+O7QLCZNo34ybA0NoxIupn9laEQ5EN+74ubZQhkbY3r
        fjvfgeCQfTSicHGFyxfnSLnnIejmPyWNigMLKqfD3q7gmI75BsnL1zKVp0GQ4XOPRtMJggB4FQFzpOC94DpuEQRd/OehETiCreOIMVNAZ3atwp
        +HYMx3L2M3RHvTCq5MdRzEBzT/vUsjd1Qjay3Cg1WjHz/gq/2eRXoeVMhNM+i4CQgyyH+PRjqLcOJswKbFdRzPINhG/hM0MhwszU8P2Q5Aho6T
        ZUU+q9Cobn34I2ANkZ/DLBCMADqNstcEwwv3RMe7hGD6e1E0cjMOIruzdYejgCAzZXnC+XxFpL9asmxDwdaGCa8SxML2uqkE9TQj5bsUaZ52mJ
        dxHJDI9s2VWMKRm+fj9sDlU0F2HT98QGX7jysR95H9TflEUqPjxP33bH92JaJzZO0GNTyiCZLqnlD573zNTPxoNrfnKBEBUeCBjm8eUCDR8hU5
        wppVEk+CKl8dwR/MRbj4AeHLLK1IeGjuHfUHqV7HiR/QnGjsFblOzf2ifoerRseJH9BcZuwVuU7N/ZOSk81o1XHiB3x//67odGj294w5+EGkct
        z6gH3b9yAihCM3jz/oJ2Qs3D1Lx0UdsMj2GUSvcOSWyc2ekNxQU8+0c1U5XuyAm+wKsc6I1XwVKMyrCdquRmM5YGJ78ECE+8QSr1PgJP5KjSIL
        TsBaiw4Y+722UxT4XbYQvwx1aQerWKNxB7zkf3/9+kiI6VKgnjnOSgh2I79p0Ag0zyY8yhDa0W4gx3FCsPj4WBpdPNgpXPBtoxPk+KEhKDf+t/
        Uigmd8e3YHCHxZOSc5LoVgr/j/SSOlhWKEMjSD0XFYQtBMfDeN/DbBxhh65JfErRcCy5qBtdk+UJjZRSPt+l19ZnJgtnIccQ6MnGfu+l6lCU4w
        QCtruPjU6kYzYk58H8rdvtZahCOk1ftanSYybJSXDDzEImXEZixQSmGBeAye4z0CNJD1iRHCUsARm6B8RlusAUwMI/96a4Ubh8aUaTNkjOrd9f
        0JBIC+KEW4GAsuWUAicpwTgTVKX3y6CCGCGCRIU0G6u3iJkH8eHzDLltbeIsTKGBAhkmMVxNTpGos4sKMXifxKDJia4xhH3RYjOUccaVYkDgmb
        188mRa5PQGK3QDz4oUx0r36hkWs0TZKSCDoOe0Kdeh8M90VQW+3PFlImOwoqY8OAFDZTmPLvhJnD2TLUMidaxKXAR6SFvq/yquftoNAqUQVfE4
        Mf/XMrTm5fnPzAQmDeKUxkOk21M4QS+nKipABdXQhxh0xKd6E2bJiWBYnIbV+omtEknLXylbQrQFVYpGXm9mDRkek5K+ULOi1xanZG/Eu4JgJ4
        GfD75UgDDpfrGuiMGi/aDhqzCeFI4vu02Ps3kFxpxq4JltfXKfT7eW78GHEb+ArLgkPCrc40cHLny/Je8qr6X22t8HZch0k3cZS87KiU6zFjB5
        ewNsaYTK4P3z2IgNCHr3PRXa2bbxm3OEMRwWc9ezlZ28nqrU8qW7iy64V+UWeua37M3FSHTh95op/Ky2LggjSAinF1CipncVov/cv69+rcsaGa
        Vytta7wbtXfnMLyJ6l8uJb1IKx/sFsCpaDrQWYXxMf/ZGe1xcFocdUdSu1XDW0WZeJdI02+9JFcGTK0b4b2JV6J0eA4IkXB1K9ztBVzR6q872k
        uCg87Gv3E5v0ZJKkQFjGRUjSJmi4S2V8M7Aze3gS+fi5JCSOy+XXwf3pI9qkd8ZPz5gMwKmDtZYG9RhOdPI/K9DyYvXqDq0vEdxIn+BQLi8D5/
        DCeOLNCp4vYOUpxw5IUNk3UOoq30b/asvnSA+0id5uVC0ZKycKIhBuXgGS8yxWxMob9QvjvfFwgH8edjxoj+8ABjMv45uU1J/5ULlt9bX1LQIV
        9td/J0bV7Oor8Y+s37a1TYzSHDUrK+X6rMmTxbqJSoA6vt/rVqebNy13qNIKh+pJCOi6ECM5+ipIgIElQuxM2uEOEjT1bHz33fF/vMt4wk/m/+
        a1H8Rw6V7p/jI7i9dZRt/Nu817eL2/dnE+w32NR9ExMr/P1jSwL2Yyn0ccTHKbNk5Y+ogrfJ0emGniaRteZO1osDJOtGUanbP6rm1l0cv15Fxa
        JXYK3k+1VMooIl4nXs7wdbWbvmyTdsg7SgFWvceccShwwv2UhWmrRhEHppDMc/oEwK4S/awcU37Yh4fj8rzxnjo81TJe60HfpSU0kShHQVIa9d
        dIXqDjNQH+wmoY9eYM8Ma7CVNDfXczzrInWDDZyQBktgmyXGMcECRYOqVpTWkP697kGVTtka//q47sa2zSzIpcg/3OJLG7jmrS5mGil/RjZ8h0
        eZbH8c2P7n/Xyj9nSVFvaqLu/qO/k2css+cWBBiRTePegrG7EVgZFwVJetv6I+K/4Sy8efWDoQM4soWOkrYJqb23WRK9V4GvC/afCB22uAkwfH
        IhNoiOWDMRb2varDavy1Neyg4+gu2GCTtef71ypFfGYb7ENB4BHdVIeinF+Dop3XReUaq7rsOmYsMihsTNEnAhD2EwHHo6/3oLuUy28rHM5sGb
        8xbqXI+r8i7X/R1cXtxVM36SQJv9t5n3gJCD4tj4dqRNTNwVw1zqvZn270wEU0wMtwIXAJjK3WSulGv1frJ1tq+sAOthb9rdbj3ttVGnG+VIhS
        OJ9TrgTbFOousdEnJY023VJFoiuaxOT4gRZIfTyHCOj+N8W9gW9mdFfndlmNm1VM0+rlJjHaQEtQk7qh1VdiufFCsvBV2ZST7kcqN1FQonGlEK
        1+nBZ/4oUp1UiMWQ9lQP5mk7QX+nZn+gKRUf18AxmFHx5VZar/W7wvLOD+c7H6WkZFGeksdqBezXv4omEbbAuOOeHo6jP+Tf6r6Y74zKir6+zD
        OLTEo3V1ycl0L8jnSZd2gEdbrfr3W1iwGc4JGVVUSWDCASS44N8d2k1zVCNlzU5eVKtDBPTXxRFe+4zJ/Jz3p7nveOEQ4r/ju4PCPX6oeB/gvg
        T6V1CDSBjliDZ1kx1989ik3yT7Sba6nszECn//2ZaA/ZoKdRzxtcrko5xC62sy0zsKzdrk8gDbt0oOOffMQNwnnf1WgcPnAEb6bRomx/z6e42P
        X7gyvy+oNcbtSzHOzfW1pXv6cpWy/HxrZbNxyZdrW+wrvlJM7ocvRMC/l0ZA7t3L78349jp1fcheUm9EXm+x7aYYU69dwyiyzdUffY3dSK9dbd
        uOosCNQoHy0H39nHKuPECNX5TGn9I3+N2Gn5cT6Em3Ts95ja1e1yCS/PrOwfNjP2q1i6nVbQpt7w+NDZ3xeJ3ZbToh9QzHoJcrW0EVXTt4cx9u
        MCuAk2zdeGWCV4Vp0QbOpR1QeYrS+K9665l95Wk5Ge9wEurTrrn2G+vDI6TpDbB/D4MBU6gFrcYQqX9U5QePVPj83v8UsjbObZqzlcCWOt72q4
        raY6MX2FUYQ+VLJHoXskrFIH74i2TFzQCsVeD5zAaCnznOwlP3PGfMpEZDY5f2k6r/41bMge0iP5Vw1BTIJ7TVxTVLp2xK4OdkWouGqB8f9GUn
        K5lWFucg4+fHvoruA9HGP20t7cCufMCT2jo3xDChpHwcMsdaUdURMe0fQ2EAbHUu3M2ShL4OzPD9Zomu+tyjhePtRxMeYNnIxDH8SlJgWtpPMF
        wr89Sz1nX65TSi6+vtn6L9r5lcPEy0CeuO+ahlFvvxwE3T8M45wgUL899JM00qJZNBkIzlCbeHasJmLJLKomVKgvTLcP/WKalg/gWKHFudQj8O
        GWkgia3j0v3ZKZaGGeoDm+4J+XVQKP7oe0WC5ZgmTn+xqEd+bTJaRjJq0BPyysogLGaSURjpWgFtf/suT7YkUsvxXj0hJYL+y1nafvynYejxAe
        A9BmWVC0Zk9m0sKpl0dxZ4pu/KxuNUYwyJBbC+seV4r8227QfQcWJjhgz1/RudbhXUVP1J3IaC2/4EUPEvkj1mkrA1V3kgFn/NNOpZv9HVr0El
        i9usvl4RJ+5za92XLLaJMURuv8/x2vr9BdOd59zyHHobD9hatvFswPCWVIdIvtjpanMtLzlzGODHS7d9DUxm0CsCN8IR6MVmitcE4yjrUrEpy5
        /HtPUF3oAuT/lbToCnA6KlCG7drT2zAXvIrriEFojEH//9JGHwm9cbh363lsVTsMV4+aWGLLCxwm2X+VayMXRBTh7OEmffYv5S3aSCI+dw8oTb
        Cq/MeHADm0AU+f4dBuyQaV3jlrD8vExLPvgt3PcW4XEwUeYE/hJYxyCbiFwBNkm8QGDzEPm+PfrL81vf2N3Pcss485YMW8sJXUAoOljMK+/AVk
        IIwUp1nieXw7J5G4tU3LPtdz3+354YqzH4BOFez8w72d5edGaCJf+hUj3DhISbbgm2Mm/LGC2C0OsNTVRp1oViKcOPxzT0Qd4CbV75Gk7E34F1
        ldWS+Nx5/hm9GIF9eszgIBlUXiOIxD875vHz8y+GM8+txcVWsLWY1kOjLpwEtoowFJUC2Tt6CVFszc3ax2Pwfh4UbiYdSvRSbWs5akWmQzDMEO
        UXJgJwi46ApiCp/X/PeElsl7wENJAqDuwqg8WxwzyKaWhohuYTlydElcGoHQgHgb2qCxPfuZg1rO/FNR0vfoeeGlAdCwhaY3y58ubwwlWyws5s
        OzM9k+GwqJaejBPNOv+YiJhUHJFqkOHc8wXrbQaLct1vn7+XAlj3sr5N9wpJip9u8G+t/VuDq8q3+IRtfxAJRIilgLGHopZycdSzycF/Xu1wvu
        jaunsg87ggWHnGj/VnEN6bJhog/tOTCfQB
        """
}
