//
//  CapturasConDatosTests.swift — Recomendados, Estudio, Galería, exploradores y Perfiles con datos de muestra
//
//  Solo corre con BRIDA_CAPTURAS_INTERFAZ=<carpeta>. Los datos son respuestas grabadas del servicio, dichas en el idioma
//  de la captura como las diría él. Nada llama al servicio, a la red ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de las secciones con datos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasConDatosTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]
    @Test("Secciones con datos en inglés y chino, en claro y oscuro", .enabled(if: Self.ruta != nil),
          arguments: [(SeleccionIdiomaApp.ingles, "en"), (.chinoSimplificado, "zh")])
    func capturar(idioma: SeleccionIdiomaApp, codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("datos-\(UUID().uuidString)")
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let locale = Locale(identifier: idioma.rawValue)
        let servicio = try RespuestasDeMuestra(locale: locale)
        let cliente = BackendCliente(ejecutor: servicio)

        for ancho: CGFloat in [840, 1240] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: servicio)
                func guardar<V: View>(_ nombre: String, _ seccion: String, alto: CGFloat = 1_100,
                                      @ViewBuilder _ vista: @escaping () -> V) async throws {
                    entorno.estado.seccion = try #require(Seccion.todas.first { $0.id == seccion })
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz(vista).environment(\.locale, locale), ancho: ancho, alto: alto, oscuro: oscuro,
                        en: salida.appendingPathComponent("datos-\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                let recomendados = AlmacenRecomendados(
                    lector: LectorRecomendadosDoble(
                        valor: try JSONDecoder().decode(CacheRecomendaciones.self, from: try #require(servicio.leer("recomendaciones_--json"))),
                        fallo: nil),
                    lectorSenales: LectorSenalesBackend(cliente: cliente), directorioLocal: temporal)
                await recomendados.cargarCache()
                try await guardar("recomendados", "recomendados") { VistaRecomendados(defaults: entorno.defaults, almacen: recomendados) }

                let estudio = AlmacenEstudio(cliente: cliente, raizGaleria: temporal, firmador: FirmadorFalsoBrida(),
                                             estilos: .init(soloMemoria: true), glosarioPrompt: .init(soloMemoria: true))
                await estudio.cargar()
                try await guardar("estudio-imagen", "estudio", alto: 1_900) { ScrollView { EstudioImagen(almacen: estudio).padding(Estilo.espacioMargen) } }
                try await guardar("estudio-video", "estudio", alto: 1_900) { ScrollView { EstudioVideo(almacen: estudio).padding(Estilo.espacioMargen) } }
                try await guardar("estudio-musica", "estudio", alto: 1_900) { ScrollView { EstudioMusica(almacen: estudio).padding(Estilo.espacioMargen) } }

                let galeria = AlmacenGaleria(
                    cliente: cliente, firmador: FirmadorFalsoBrida(),
                    instantanea: .init(url: temporal.appendingPathComponent("galeria.json"), activa: false))
                await galeria.recargar()
                try await guardar("galeria", "galeria") { VistaGaleria(estado: entorno.estado, almacen: galeria) }

                let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: servicio))
                for proveedor in ProveedorCatalogo.allCases {
                    await explorador.buscar(proveedor: proveedor, consulta: "", filtros: FiltrosExplorador())
                    try await guardar(proveedor.rawValue, proveedor.rawValue) { VistaExplorador(proveedor: proveedor).environment(explorador) }
                }

                await entorno.almacen.cargarPerfiles()
                try await guardar("perfiles", "perfiles", alto: 700) { VistaPerfiles() }
            }
        }
    }
}
