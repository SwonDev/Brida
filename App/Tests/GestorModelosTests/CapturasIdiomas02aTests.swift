//
//  CapturasIdiomas02aTests.swift — capturas fuera de pantalla de la zona 02a
//
//  Solo corre con BRIDA_CAPTURAS_IDIOMAS02A=<carpeta>. Cada pantalla se hospeda
//  en un NSHostingView con ventana sin pantalla (nunca de primer plano), se
//  activa el idioma con IdiomaApp y se guarda el PNG de cacheDisplay.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas fuera de pantalla", .estadoCompartidoEnSerie)
@MainActor
struct CapturasIdiomas02aTests {
    private let idiomas: [(SeleccionIdiomaApp, String)] = [
        (.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh-Hans"),
    ]
    private let temas: [(NSAppearance.Name, ColorScheme, String)] = [
        (.aqua, .light, "claro"), (.darkAqua, .dark, "oscuro"),
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_IDIOMAS02A"] != nil,
                   "Requiere BRIDA_CAPTURAS_IDIOMAS02A"))
    func capturasDeLaZona() async throws {
        let ruta = try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_IDIOMAS02A"])
        let carpeta = URL(fileURLWithPath: ruta, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        // Los iconos se rasterizan en segundo plano: se dejan listos antes de
        // fotografiar para que ninguna captura salga con el recuadro de espera.
        for icono in IconoBrida.allCases {
            for lado in [24, 48] {
                await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: lado))
            }
        }

        let item = try itemCivitai()
        let carpetaFavoritos = FileManager.default.temporaryDirectory
            .appendingPathComponent("idiomas02a-favoritos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaFavoritos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpetaFavoritos) }

        try capturar("ficha-civitai", tamano: CGSize(width: 1440, height: 900), carpeta: carpeta) { _ in
            let explorador = AlmacenExplorador()
            explorador.ficha = EstadoFicha(fase: .listo, item: item, mensaje: nil)
            let descargas = AlmacenDescargas(
                cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                firmador: FirmadorFalsoBrida()
            )
            let favoritos = AlmacenFavoritos(directorio: carpetaFavoritos, semillaCaptura: false)
            let secciones = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
            return AnyView(
                FichaCivitai(cerrar: {})
                    .environment(explorador)
                    .environment(descargas)
                    .environment(favoritos)
                    .environment(secciones)
                    .environment(SuperposicionesBrida())
            )
        }

        try capturar("chat-vlm", tamano: CGSize(width: 1280, height: 900), carpeta: carpeta) { _ in
            let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasChat())
            almacen.prepararCapturaT33("codigo")
            return AnyView(
                VistaChatVLM(almacen: almacen)
                    .environment(SuperposicionesBrida())
            )
        }

        try capturar("hoja-glosario", tamano: CGSize(width: 1100, height: 760), carpeta: carpeta) { _ in
            let glosario = AlmacenGlosarioPrompt(soloMemoria: true)
            _ = glosario.anadirTermino(TerminoGlosarioPrompt(termino: "Brida", categoria: .nombrePropio))
            _ = glosario.anadirTermino(TerminoGlosarioPrompt(termino: "LoRA", categoria: .nombrePropio))
            return AnyView(
                ZStack {
                    Estilo.superficie.ignoresSafeArea()
                    HojaGlosarioPrompt(glosario: glosario)
                        .padding(20)
                }
                .environment(SuperposicionesBrida())
            )
        }

        try capturar("hoja-estilos", tamano: CGSize(width: 1100, height: 760), carpeta: carpeta) { _ in
            let estilos = AlmacenEstilosEstudio(soloMemoria: true)
            return AnyView(
                ZStack {
                    Estilo.superficie.ignoresSafeArea()
                    HojaGestionEstilosEstudio(estilos: estilos, modalidadSeleccionada: .imagen,
                                              alAplicarEstilo: { _ in })
                        .padding(20)
                }
                .environment(SuperposicionesBrida())
            )
        }

        try capturar("ayuda-atajos", tamano: CGSize(width: 1000, height: 720), carpeta: carpeta) { _ in
            let atajos = AlmacenAtajos(defaults: DefaultsDePrueba.nuevo())
            return AnyView(
                ZStack {
                    Estilo.superficie.ignoresSafeArea()
                    VistaAyudaBrida(atajos: atajos)
                }
                .environment(SuperposicionesBrida())
            )
        }

        try capturar("ajustes-sonidos", tamano: CGSize(width: 760, height: 360), carpeta: carpeta) { _ in
            let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
            return AnyView(
                ZStack {
                    Estilo.superficie.ignoresSafeArea()
                    AjustesSonidosVista().padding(24)
                }
                .environment(preferencias)
                .environment(SuperposicionesBrida())
            )
        }
    }

    private func itemCivitai() throws -> ItemCatalogo {
        let url = try #require(
            Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json",
                              subdirectory: "ContratosReales")
                ?? Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json")
        )
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: try Data(contentsOf: url))
        return try #require(respuesta.items.first)
    }

    private func capturar(
        _ nombre: String,
        tamano: CGSize,
        carpeta: URL,
        pantalla: @escaping (IdiomaApp) -> AnyView
    ) throws {
        for (seleccion, codigo) in idiomas {
            let idioma = IdiomaApp(
                almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue),
                activar: true
            )
            for (apariencia, esquema, nombreApariencia) in temas {
                let vista = pantalla(idioma)
                    .environment(idioma)
                    .environment(\.locale, idioma.locale)
                    .environment(\.colorScheme, esquema)
                    .environment(\.reducirMovimientoBrida, true)
                    .frame(width: tamano.width, height: tamano.height)
                try guardar(vista, apariencia: apariencia, tamano: tamano, carpeta: carpeta,
                            nombre: "\(nombre)-\(codigo)-\(nombreApariencia)")
            }
        }
    }

    private func guardar<V: View>(
        _ vista: V,
        apariencia: NSAppearance.Name,
        tamano: CGSize,
        carpeta: URL,
        nombre: String
    ) throws {
        let anfitrion = NSHostingView(rootView: vista)
        anfitrion.appearance = NSAppearance(named: apariencia)
        anfitrion.frame = NSRect(origin: .zero, size: tamano)
        anfitrion.wantsLayer = true
        anfitrion.effectiveAppearance.performAsCurrentDrawingAppearance {
            anfitrion.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let ventana = NSWindow(contentRect: NSRect(origin: .zero, size: tamano),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: apariencia)
        ventana.contentView = anfitrion
        ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        anfitrion.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        anfitrion.layoutSubtreeIfNeeded()

        let archivo = carpeta.appendingPathComponent("\(nombre).png")
        guard !FileManager.default.fileExists(atPath: archivo.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: archivo.path])
        }
        let representacion = try #require(anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds))
        anfitrion.cacheDisplay(in: anfitrion.bounds, to: representacion)
        let png = try #require(representacion.representation(using: .png, properties: [:]))
        try png.write(to: archivo, options: .atomic)
        let razonAncho = Double(representacion.pixelsWide) / tamano.width
        let razonAlto = Double(representacion.pixelsHigh) / tamano.height
        #expect(razonAncho >= 1)
        #expect(abs(razonAncho - razonAlto) < 0.001)
    }
}

private struct RepositorioCapturasChat: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}
