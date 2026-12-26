//
//  MusicaAyudaAccesibleTests.swift — la ayuda de los textos de Música también
//  llega por accessibilityHint (2).
//
//  Guardia estructural: las explicaciones que solo vivían en tooltips sobre texto
//  no enfocable no llegan ni con teclado ni con VoiceOver. El mismo texto debe
//  estar también en accessibilityHint; este test fija el pareo en el fuente para
//  que no se pierda al refactorizar.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Ayuda accesible del estudio de Música", .estadoDePruebaPropio)
struct MusicaAyudaAccesibleTests {
    /// Raíz del paquete: este archivo vive en App/Tests/GestorModelosTests.
    private static let raiz = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Textos no enfocables cuya ayuda debe llegar igual: archivo, clave del
    /// catálogo y texto exacto del tooltip en español.
    private static let ayudas: [(archivo: String, clave: String, texto: String)] = [
        ("Sources/GestorModelos/VistaEstudioMusica.swift",
         "estudio.musica.sheetsage2-extrae-la-melodia-de-la",
         "SheetSage2 extrae la melodía de la canción de origen."),
        ("Sources/GestorModelos/VistaEstudioMusica.swift",
         "estudio.musica.el-modelo-puede-terminar-antes-de",
         "El modelo puede terminar antes de la duración pedida."),
        ("Sources/GestorModelos/VistaEstudioMusica+Resultado.swift",
         "estudio.musica.el-modelo-puede-terminar-antes-de",
         "El modelo puede terminar antes de la duración pedida."),
    ]

    @Test("Cada tooltip de texto no enfocable tiene el mismo texto en accessibilityHint")
    func tooltipDuplicadoEnHint() throws {
        for ayuda in Self.ayudas {
            let url = Self.raiz.appendingPathComponent(ayuda.archivo)
            let fuente = try String(contentsOf: url, encoding: .utf8)
            #expect(TextosZona02d.t(ayuda.clave, locale: Locale(identifier: "es")) == ayuda.texto,
                    "\(ayuda.clave): el texto en español cambió")
            #expect(fuente.contains(".tooltipBrida(TextosZona02d.t(\"\(ayuda.clave)\"))"),
                    "\(ayuda.archivo): falta el tooltip «\(ayuda.texto)»")
            #expect(fuente.contains(".accessibilityHint(TextosZona02d.t(\"\(ayuda.clave)\"))"),
                    "\(ayuda.archivo): la ayuda «\(ayuda.texto)» no llega por accessibilityHint")
        }
    }
}