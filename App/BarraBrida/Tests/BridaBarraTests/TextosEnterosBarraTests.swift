import AppKit
import Foundation
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("Los textos de la barra se leen enteros", .estadoCompartidoEnSerie)
@MainActor
struct TextosEnterosBarraTests {
    private func alto(_ resumen: String) async throws -> CGFloat {
        let host = NSHostingView(rootView: SeccionPlegableBarra(titulo: "Motores y programas", resumen: resumen, abierto: false,
                                                                accion: { _ in }) { EmptyView() }
            .frame(width: DisenoBarra.anchoPanel))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test("Un resumen que no cabe baja de línea en vez de acabar en puntos suspensivos")
    func resumenLargo() async throws {
        LetrasDePrueba.registrar()
        let corto = try await alto("9 en marcha")
        let largo = try await alto("9 servidores · 1 de imagen · 1 descargando · 2 esperando a que haya sitio en la memoria")
        #expect(largo > corto + 10, "\(corto) → \(largo)")
    }

    @Test("Ninguna vista de la barra recorta un texto")
    func sinRecortes() throws {
        let carpeta = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BarraBrida")
        // Lo que copia una persona no tiene fin: su historial enseña el principio.
        let deLaPersona = ["VistaPortapapeles.swift"]
        let archivos = FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        #expect(archivos.count > 40)
        for archivo in archivos where archivo.pathExtension == "swift" && !deLaPersona.contains(archivo.lastPathComponent) {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            #expect(!codigo.contains(".lineLimit(") && !codigo.contains(".truncationMode("), "\(archivo.lastPathComponent)")
        }
    }

    @Test("Ningún icono de la barra se parece al de descargar, salvo el de las descargas")
    func iconoDeDescarga() {
        // Una flecha que baja hasta una bandeja: una columna hasta la base y una línea debajo.
        let conBandeja = IconoBarra.allCases.filter { icono in
            let trazos = icono.trazos.joined()
            return trazos.contains("h16v2H4z") && trazos.contains("h2v16h-2z") && !trazos.contains("M4 2h16v2H4z")
        }
        #expect(conBandeja.isEmpty, "\(conBandeja)")
    }
}
