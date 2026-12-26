//
//  CapturasMacTests.swift — las secciones con lo que contesta el servicio de un Mac de verdad
//
//  Solo corre con BRIDA_CAPTURAS_MAC=<carpeta de salida> y BRIDA_DATOS_MAC=<carpeta con lo que contestó cada orden>. Cada
//  archivo se llama como la primera palabra de la orden: `motores.json` es la salida de `modelos-control motores --json`.
//  Nada llama al servicio: con datos inventados, un nombre demasiado largo o un estado viejo no se ven.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas con los datos de un Mac", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasMacTests {
    nonisolated private static let entorno = ProcessInfo.processInfo.environment
    nonisolated private static let ruta = entorno["BRIDA_CAPTURAS_MAC"]

    private struct Grabado: EjecutorBackend {
        let carpeta: URL

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            let nombre = orden.argumentos.first ?? ""
            let datos: Data
            if case let .puestaEnMarchaPlan(_, _, ligeras) = orden {
                datos = try Fixture.datos(ligeras.isEmpty ? "plan_imagen_capaz" : "plan_imagen_ligera")
            } else {
                do { datos = try Data(contentsOf: carpeta.appending(path: "\(nombre).json")) } catch { throw RunnerError.procesoNoDisponible }
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
    }

    @Test("Inicio, Inventario, Motores, Almacenamiento, Asistente, Estudio y Salud", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let datos = URL(fileURLWithPath: try #require(Self.entorno["BRIDA_DATOS_MAC"]), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("capturas-mac-\(UUID().uuidString)", isDirectory: true)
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
        let ejecutor = Grabado(carpeta: datos)
        let cliente = BackendCliente(ejecutor: ejecutor)
        for (idioma, codigo, oscuros) in [(SeleccionIdiomaApp.espanol, "es", [false, true]), (.ingles, "en", [true]),
                                          (.chinoSimplificado, "zh", [false])] {
            for oscuro in oscuros {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: ejecutor, vigilante: Self.vigilante)
                let app = entorno.almacen
                await app.cargarInicio()
                await app.cargarInventario()
                await app.cargarCapacidad()
                await app.cargarMotores()
                let estudio = AlmacenEstudio(cliente: cliente, raizGaleria: temporal.appending(path: "vacia"),
                                             firmador: FirmadorFalsoBrida(), estilos: .init(soloMemoria: true),
                                             glosarioPrompt: .init(soloMemoria: true),
                                             repositorioColaEstudio: RepositorioColaEstudio(directorio: temporal.appending(path: "cola")),
                                             almacenRecuperacion: AlmacenRecuperacionEstudio(directorio: temporal.appending(path: "recuperacion")))
                await estudio.cargar(forzar: true)
                let chat = AlmacenChatVLM(
                    transporte: AsistenteSinModeloPorDefectoTests.ServicioFalso(
                        modeloServido: nil, instalados: ["mistral-5-nano-95b", "qwen4-35b-a3b", "muse-glimmer-1.5-30b"]),
                    repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(), harnessesAptos: [])
                func guardar<V: View>(_ nombre: String, _ titulo: String, alto: CGFloat = 800,
                                      @ViewBuilder _ vista: @escaping () -> V) async throws {
                    let raiz = entorno.raiz { MarcoSeccion(titulo: titulo) { EmptyView() } contenido: { vista() } }
                        .environment(\.locale, entorno.idioma.locale)
                    try await CapturasInterfazTests.fotografiar(
                        raiz, ancho: 1_075, alto: alto, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                try await guardar("inicio", "Inicio") { VistaInicio() }
                try await guardar("inventario", "Inventario") { VistaInventario(defaults: DefaultsDePrueba.nuevo()) }
                let enTarjetas = DefaultsDePrueba.nuevo()
                enTarjetas.set(ModoVistaBrida.rejilla.rawValue, forKey: PreferenciaVista.claveModo("inventario"))
                try await guardar("inventario-tarjetas", "Inventario", alto: 1_300) { VistaInventario(defaults: enTarjetas) }
                try await guardar("motores", "Motores", alto: 1_700) { VistaMotores() }
                try await guardar("almacenamiento", "Almacenamiento", alto: 1_300) {
                    VistaAlmacenamiento(cliente: cliente, firmador: FirmadorFalsoBrida())
                }
                try await guardar("asistente", "Asistente") { VistaAsistente(almacenChat: chat) }
                try await guardar("estudio", "Estudio") { VistaEstudio(almacen: estudio) }
                try await guardar("salud", "Salud", alto: 420) {
                    VistaCentroSalud().padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    /// Lo que el vigilante tenía apuntado: va en un archivo de estado, no en la respuesta de una orden.
    private static let vigilante = DatosVigilante(
        avisos: 1, servicios: 3, serviciosConFallos: 0, ultima: 1,
        avisosDetallados: [AvisoVigilante(id: "acceso:por-renovar", texto: "", desde: 1,
                                          accion: "arreglar:acceso_por_renovar:acceso")])
}
