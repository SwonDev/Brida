//
//  ChatVLMCapturasTests.swift — capturas del chat completo en tres anchos.
//
//  Solo se ejecuta con BRIDA_CAPTURAS_VLM=1 y BRIDA_CAPTURA_VLM_DIR. Los estados
//  salen de fixtures locales de AlmacenChatVLM y no contactan con servicios.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas del chat completo", .estadoCompartidoEnSerie)
@MainActor
struct ChatVLMCapturasTests {
    private let escenarios = ["streaming", "codigo", "tabla", "parado", "error", "metricas", "herramienta-pendiente", "confirmacion"]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_VLM"] == "1"))
    func renderizaEstadosEnTresAnchosYDosApariencias() throws {
        guard let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURA_VLM_DIR"] else {
            Issue.record("Falta BRIDA_CAPTURA_VLM_DIR para guardar las capturas.")
            return
        }
        _ = NSApplication.shared
        TemaActivo.compartido.tema = .brida
        let carpeta = URL(fileURLWithPath: ruta, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)

        for escenario in escenarios {
            let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasChat())
            almacen.prepararCapturaT33(escenario)
            for ancho in [1100, 1440, 1920] {
                for (apariencia, esquema, nombreApariencia) in [
                    (NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                    (.darkAqua, .dark, "oscuro"),
                ] {
                    try guardar(
                        VistaChatVLM(almacen: almacen)
                            .environment(\.colorScheme, esquema)
                            .environment(SuperposicionesBrida()),
                        apariencia: apariencia,
                        ancho: ancho,
                        carpeta: carpeta,
                        nombre: "chat-t33-\(escenario)-\(ancho)-\(nombreApariencia)"
                    )
                }
            }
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
        guard !FileManager.default.fileExists(atPath: archivo.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: archivo.path])
        }
        let representacion = try #require(contenido.bitmapImageRepForCachingDisplay(in: contenido.bounds))
        contenido.cacheDisplay(in: contenido.bounds, to: representacion)
        let png = try #require(representacion.representation(using: .png, properties: [:]))
        try png.write(to: archivo, options: .atomic)
        #expect(representacion.pixelsWide == ancho)
        #expect(representacion.pixelsHigh == alto)
    }
}

private struct RepositorioCapturasChat: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}
