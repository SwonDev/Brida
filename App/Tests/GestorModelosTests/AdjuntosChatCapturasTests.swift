//
//  AdjuntosChatCapturasTests.swift — la tarjeta de los adjuntos en claro y en oscuro.
//
//  Solo se ejecuta con BRIDA_CAPTURAS_ADJUNTOS=1 y BRIDA_CAPTURA_ADJUNTOS_DIR. No abre ventanas.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Adjuntos del chat · capturas de la tarjeta", .estadoCompartidoEnSerie)
@MainActor
struct AdjuntosChatCapturasTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ADJUNTOS"] == "1"))
    func tarjetaEnClaroYOscuro() async throws {
        guard let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURA_ADJUNTOS_DIR"] else {
            Issue.record("Falta BRIDA_CAPTURA_ADJUNTOS_DIR para guardar las capturas.")
            return
        }
        _ = NSApplication.shared
        TemaActivo.compartido.tema = .brida
        let carpeta = URL(fileURLWithPath: ruta, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("captura-adjuntos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }

        let png = temporal.appendingPathComponent("captura.png")
        try LectorAdjuntosAsistenteTests.imagen(.png, texto: "Error 4242 en la carga").write(to: png)

        let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasAdjuntos())
        almacen.prepararCapturaT33("metricas")
        almacen.agregarAdjuntos([
            ReferenciaImagenConversacionVLM(ruta: png.resolvingSymlinksInPath().path, nombre: "captura.png", mime: "image/png"),
        ])
        almacen.agregarDocumentos([
            AdjuntoDocumentoConversacionVLM(nombre: "contrato.pdf", tipo: .pdf, contenido: "x"),
            AdjuntoDocumentoConversacionVLM(nombre: "acuerdo.docx", tipo: .docx, contenido: "x"),
            AdjuntoDocumentoConversacionVLM(nombre: "saludo.swift", tipo: .texto, contenido: "x"),
        ])
        almacen.texto = "Revisa estos archivos"
        // Como AppEntry: los iconos se rasterizan antes de que la vista los pida.
        await AlmacenIconoRaster.compartido.precargar(estilo: .pixel)

        for (apariencia, esquema, nombre) in [
            (NSAppearance.Name.aqua, ColorScheme.light, "claro"),
            (.darkAqua, .dark, "oscuro"),
        ] {
            try guardar(
                VistaChatVLM(almacen: almacen)
                    .environment(\.colorScheme, esquema)
                    .environment(SuperposicionesBrida()),
                apariencia: apariencia,
                ancho: 1100,
                carpeta: carpeta,
                nombre: "adjuntos-tarjeta-\(nombre)"
            )
        }
    }

    private func guardar<V: View>(
        _ vista: V,
        apariencia: NSAppearance.Name,
        ancho: Int,
        carpeta: URL,
        nombre: String
    ) throws {
        let alto = 1050
        let contenido = NSHostingView(rootView: vista.frame(width: CGFloat(ancho), height: CGFloat(alto)))
        contenido.appearance = NSAppearance(named: apariencia)
        contenido.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        contenido.wantsLayer = true
        contenido.effectiveAppearance.performAsCurrentDrawingAppearance {
            contenido.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let ventana = NSWindow(contentRect: contenido.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.appearance = NSAppearance(named: apariencia)
        ventana.contentView = contenido
        contenido.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        contenido.layoutSubtreeIfNeeded()

        let archivo = carpeta.appendingPathComponent("\(nombre).png")
        let representacion = try #require(contenido.bitmapImageRepForCachingDisplay(in: contenido.bounds))
        contenido.cacheDisplay(in: contenido.bounds, to: representacion)
        let png = try #require(representacion.representation(using: .png, properties: [:]))
        try png.write(to: archivo, options: .atomic)
        // El bitmap puede salir a 1x o 2x según la pantalla: la proporción es lo que se comprueba.
        let escala = max(1, representacion.pixelsWide / ancho)
        #expect(representacion.pixelsWide == ancho * escala)
        #expect(representacion.pixelsHigh == alto * escala)
    }
}

private struct RepositorioCapturasAdjuntos: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}
