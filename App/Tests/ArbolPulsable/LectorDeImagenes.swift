//
//  LectorDeImagenes.swift — si Vision puede leer texto en este Mac
//
//  En un Mac virtual sin GPU (los de GitHub), Vision falla con cualquier imagen: devuelve un error, no un texto distinto. Las
//  pruebas que leen una imagen de verdad preguntan aquí y, si no puede, se saltan diciéndolo. Solo cuenta que lea sin
//  fallar: si leyera mal, la prueba corre y lo dice.
//

import CoreGraphics
import CoreText
import Foundation
import Vision

public nonisolated enum LectorDeImagenes {
    public static let motivo = "Vision no puede leer imágenes en este Mac (le pasa a uno virtual sin GPU)"

    /// Se comprueba una vez, leyendo una imagen con una palabra.
    public static let funciona: Bool = {
        guard let lienzo = CGContext(data: nil, width: 400, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return true }
        lienzo.setFillColor(CGColor(gray: 1, alpha: 1))
        lienzo.fill(CGRect(x: 0, y: 0, width: 400, height: 120))
        let letra = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
        let palabra = NSAttributedString(string: "Brida", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): letra])
        lienzo.textPosition = CGPoint(x: 40, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(palabra), lienzo)
        guard let imagen = lienzo.makeImage() else { return true }
        let texto = VNRecognizeTextRequest()
        texto.recognitionLevel = .accurate
        do {
            try VNImageRequestHandler(cgImage: imagen).perform([texto, VNDetectBarcodesRequest()])
            return true
        } catch {
            print("\(motivo): \(error)")
            return false
        }
    }()
}
