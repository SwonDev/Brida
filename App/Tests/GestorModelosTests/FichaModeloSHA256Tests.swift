import ArbolPulsable
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
import Vision
@testable import GestorModelos

@Suite("Ficha de modelo · SHA-256", .estadoCompartidoEnSerie)
@MainActor
struct FichaModeloSHA256Tests {
    @Test("La fila real de integridad renderiza la etiqueta y la huella completa",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func muestraSha256() throws {
        let hash = String(repeating: "a1b2", count: 16)
        let renderer = ImageRenderer(
            content: FilaSHA256Modelo(hash: hash)
                .frame(width: 1100, height: 64)
        )
        renderer.scale = 2
        let imagen = try #require(renderer.nsImage)
        var rect = CGRect(origin: .zero, size: imagen.size)
        let cgImage = try #require(imagen.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        let peticion = VNRecognizeTextRequest()
        peticion.recognitionLevel = .accurate
        peticion.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: cgImage).perform([peticion])
        let texto = (peticion.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")

        #expect(texto.contains("SHA-256"))
        #expect(texto.contains(hash))
    }
}
