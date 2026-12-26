//
//  EnsambladoVideoGaleriaTests.swift — estados y capturas de la hoja
//
//  Renderiza la hoja real con datos de demostración en claro y oscuro, a ancho
//  mínimo y amplio, y en los estados vacío, en curso, error y éxito. Las
//  capturas quedan en la carpeta de compilación.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Hoja de ensamblado", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct EnsambladoVideoGaleriaTests {
    @Test("La hoja se ve en claro y oscuro, a ancho mínimo y 1440, en todos los estados")
    func capturasDeEstados() async throws {
        TemaActivo.compartido.tema = .brida
        await AlmacenIconoRaster.compartido.precargar(lados: [24, 48])
        let capturas = try carpetaCapturas()
        let videos = videosDemo()
        let ids = Set(videos.prefix(2).map(\.id))
        let estados: [(String, FaseEnsambladoGaleria, Double, [VideoGaleriaEditable])] = [
            ("eligiendo", .eligiendo, 0, videos),
            ("vacio", .eligiendo, 0, []),
            ("en-curso", .ensamblando, 0.42, videos),
            ("error", .error("No queda espacio en el disco para la exportación. Libera espacio y vuelve a intentarlo."), 0, videos),
            ("exito", .exito(ResultadoEnsamblado(
                jobId: "0123456789abcdef",
                carpeta: capturas.appendingPathComponent("generacion"),
                salida: capturas.appendingPathComponent("generacion/salida.mp4"),
                duracion: 8.4, ancho: 1280, alto: 720, fps: 24, formato: .mp4)), 0, videos),
        ]
        var generadas: [URL] = []
        for (nombre, fase, progreso, lista) in estados {
            for (esquema, sufijo) in [(ColorScheme.light, "claro"), (.dark, "oscuro")] {
                let anchos: [CGFloat] = [900, 1440]
                for ancho in anchos {
                    let alto: CGFloat = ancho >= 1200 ? 900 : 700
                    let vista = ventanaConHoja(
                        EnsambladoVideoGaleria(
                            videos: lista, seleccionInicial: ids, faseInicial: fase,
                            progresoInicial: progreso, alCerrar: {}, alTerminar: { _ in }),
                        ancho: ancho, alto: alto)
                    let destino = capturas.appendingPathComponent(
                        "\(nombre)-\(sufijo)-\(Int(ancho)).png")
                    try renderizar(vista, ancho: ancho, alto: alto, destino: destino, esquema: esquema)
                    generadas.append(destino)
                    // Cada captura ocupa el hilo principal cerca de un segundo: entre dos se cede el turno.
                    await Task.yield()
                }
            }
        }
        for url in generadas {
            #expect(FileManager.default.fileExists(atPath: url.path), "falta \(url.lastPathComponent)")
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            #expect(bytes > 8_000, "\(url.lastPathComponent) parece vacía (\(bytes) B)")
        }
    }

    /// Reproduce la presentación real de `hojaBrida`: velo, superficie de 720,
    /// borde y sombra sobre el fondo de la app. Así la captura enseña la hoja
    /// como la ve una persona, no el contenido suelto.
    private func ventanaConHoja<V: View>(_ contenido: V, ancho: CGFloat, alto: CGFloat) -> some View {
        ZStack {
            Estilo.fondo
            Color.black.opacity(0.32)
            contenido
                .padding(Estilo.espacioSeccion)
                .frame(maxWidth: 720)
                .background(Estilo.superficie)
                .overlay { Rectangle().strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
                .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(Estilo.espacioSeccion)
        }
        .frame(width: ancho, height: alto)
    }

    private func videosDemo() -> [VideoGaleriaEditable] {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("r414-ui-\(UUID().uuidString)/generaciones/video/2026-12-08",
                                    isDirectory: true)
        let ids = ["aa11bb22cc33dd01", "aa11bb22cc33dd02", "aa11bb22cc33dd03"]
        return ids.enumerated().map { indice, id in
            let carpeta = raiz.appendingPathComponent(id, isDirectory: true)
            return VideoGaleriaEditable(
                id: id, ruta: carpeta.appendingPathComponent("clip-\(indice + 1).mp4"),
                titulo: ["Plano de apertura", "Plano medio", "Cierre al atardecer"][indice],
                carpeta: carpeta, fecha: "2026-12-08 10:0\(indice)")
        }
    }

    private func carpetaCapturas() throws -> URL {
        let builds = ProcessInfo.processInfo.environment["BRIDA_BUILDS"]
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("builds")
        let carpeta = builds.appendingPathComponent("capturas/ensamblado", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return carpeta
    }

    private func renderizar<V: View>(_ vista: V, ancho: CGFloat, alto: CGFloat, destino: URL,
                                     esquema: ColorScheme) throws {
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ancho, height: alto),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.appearance = NSAppearance(named: esquema == .dark ? .darkAqua : .aqua)
        ventana.ignoresMouseEvents = true
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderFrontRegardless()
        ventana.makeFirstResponder(nil)
        defer {
            ventana.contentView = nil
            ventana.close()
        }
        host.layoutSubtreeIfNeeded()
        // Deja que capas, iconos y estilos de control se asienten antes del
        // volcado; sin esta pausa un borde podía dibujarse dos veces.
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        // Fuera de pantalla antes del volcado: el puntero no puede dejar un
        // botón en estado hover y la captura sale como el estado en reposo.
        ventana.orderOut(nil)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw ErrorCapturaUI.sinRepresentacion
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw ErrorCapturaUI.sinPNG
        }
        try png.write(to: destino, options: .atomic)
    }

    private enum ErrorCapturaUI: Error { case sinRepresentacion, sinPNG }
}
