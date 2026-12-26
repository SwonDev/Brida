import SwiftUI
import Testing
@testable import GestorModelos

/// Sin vídeos ni modelo, la galería sigue a la vista con su encabezado y su
/// acceso; su vacío cabe en una línea, de modo que ya no se apilan dos huecos
/// cuando además falta el modelo.
@Suite("Galería sin vídeos ni modelo", .estadoDePruebaPropio)
@MainActor
struct VideoGaleriaVaciaTests {
    @Test("El vacío de la galería cabe en una línea")
    func vacioDeGaleriaEsCompacto() throws {
        let medida = try MedidorBrida.medir(
            GaleriaVideoVista(almacen: AlmacenEstudio()).environment(SuperposicionesBrida()), ancho: 900, interior: true
        )

        // Encabezado de sección más una línea de ayuda: el bloque vacío con
        // relleno vertical que había antes ocupaba bastante más.
        #expect(medida.height <= 72, "la galería vacía mide \(medida.height) pt")
        #expect(medida.width <= 900.5, "la galería vacía mide \(medida.width) pt de ancho")
    }

    @Test("El Estudio de vídeo no oculta la galería cuando falta el modelo")
    func estudioNoOcultaLaGaleria() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // GestorModelosTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // App
            .appendingPathComponent("Sources/GestorModelos/VistaEstudioVideo.swift")
        let fuente = try String(contentsOf: url, encoding: .utf8)
        let cuerpo = try #require(fuente.range(of: "var body: some View {"))
        let fin = try #require(fuente.range(of: "// MARK: - Formulario",
                                             range: cuerpo.upperBound..<fuente.endIndex))
        let bloque = String(fuente[cuerpo.upperBound..<fin.lowerBound])

        #expect(bloque.contains("GaleriaVideoVista(almacen: almacen)"))
        #expect(!bloque.contains("almacen.videos.isEmpty"),
                "la galería ya no depende de que haya vídeos o modelo")
    }
}
