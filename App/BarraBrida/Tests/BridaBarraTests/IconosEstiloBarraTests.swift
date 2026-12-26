import AppKit
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Iconos y foco de la barra", .estadoDePruebaPropio, .serialized)
@MainActor
struct IconosEstiloBarraTests {
    @Test("Cada icono sale en el juego del estilo, sin caer en el de píxel", arguments: TemaBrida.allCases)
    func juegoDelEstilo(tema: TemaBrida) {
        let juego = tema.ficha.iconos
        for icono in IconoBarra.allCases where icono != .glifo {
            let imagen = JuegoIconosBarra.imagen(icono, juego)
            #expect((imagen != nil) == (juego != .pixel), "\(tema.rawValue): \(icono.rawValue) en \(juego.rawValue)")
            #expect(imagen?.isTemplate ?? true, "toma el color del texto")
        }
    }

    @Test("Todo botón del panel dibuja su foco: el de macOS, azul y ceñido al icono, parecía un emoji")
    func focoPropio() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/BarraBrida")
        // También las utilidades, que están en carpetas.
        let archivos = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        #expect(archivos.contains { $0.lastPathComponent == "VistaPortapapeles.swift" })
        for archivo in archivos where archivo.pathExtension == "swift" {
            let lineas = try String(contentsOf: archivo, encoding: .utf8).components(separatedBy: "\n")
            for (indice, linea) in lineas.enumerated()
            where linea.contains(".buttonStyle(.plain)") || linea.contains(".buttonStyle(EstiloBotonBarra") {
                let conAro = linea.contains("aroFocoBarra") || (indice + 1 < lineas.count && lineas[indice + 1].contains("aroFocoBarra"))
                #expect(conAro, "\(archivo.lastPathComponent):\(indice + 1)")
            }
        }
    }
}
