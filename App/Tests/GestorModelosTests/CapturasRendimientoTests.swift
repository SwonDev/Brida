//
//  CapturasRendimientoTests.swift — capturas fuera de pantalla del motor y los ajustes de un modelo
//
//  Solo corre con BRIDA_CAPTURAS_RENDIMIENTO=<carpeta nueva>. Guarda el bloque de la ficha y el panel de Ajustes en los
//  tres idiomas, en claro y en oscuro, desde una ventana que nunca llega a la pantalla.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Informe completo de `perfil-rendimiento`, como lo devuelve el backend.
nonisolated enum InformeRendimientoDePrueba {
    static let json = """
    {"estado": "ok", "error": null, "ram_gib": 128.0, "activo": "economico", "previo_disponible": true,
     "perfiles": [
      {"id": "equilibrado", "nombre": "Equilibrado", "reserva_extra_gib": 0, "para_apps_gib": 8.0, "presupuesto_gib": 92.8, "modelos": []},
      {"id": "maximo", "nombre": "Máximo", "reserva_extra_gib": -4.0, "para_apps_gib": 4.0, "presupuesto_gib": 96.8, "modelos": []},
      {"id": "economico", "nombre": "Económico", "reserva_extra_gib": 8.0, "para_apps_gib": 16.0, "presupuesto_gib": 84.8,
       "modelos": [{"id": "alfa", "nombre": "Alfa", "fijado": ["contexto", "max_memoria"], "origen_fijado": {"contexto": "sin_saber", "max_memoria": "persona"}, "sin_dato": false,
         "contexto": 65536, "contexto_actual": 131072, "slots": 2, "slots_actual": 4, "motor": "mlx",
         "motor_actual": "mlx", "motor_fuente": "actual", "memoria_gib": 64.0, "memoria_actual_gib": 78.5,
         "cabe": true}]}],
     "convivencia": {"presupuesto_gib": 84.8, "suma_gib": 88.4, "cabe": true,
       "modelos": [{"id": "alfa", "gib": 64.0, "configuracion": {"parallel_slots": 2}, "cambio": {"parallel_slots": 2},
                    "motivo": "«Alfa» atiende 2 peticiones a la vez en vez de 4 para caber junto a Gama: entre todos ocupan 88,4 de los 84,8 GB disponibles para modelos."},
                   {"id": "gama", "gib": 24.4, "configuracion": {}, "cambio": null, "motivo": null}],
       "esperas": [{"id": "beta", "motivo": "«Beta» espera a que haya sitio: necesita 40 GB y Alfa y Gama ya ocupan 88,4 de los 84,8 GB disponibles para modelos.", "desde": 1}]},
     "autoajuste": {"modelos": [
         {"id": "alfa", "campo": "max_memoria", "antes": "70GB", "despues": "64GB", "desde": 1, "estado": "confirmado",
          "motivo": "Usa como máximo 64 GB en vez de 70: le faltó memoria 3 veces con el equipo lleno.",
          "medida": "En 40 respuestas parecidas pasó de 41 a 48 tokens por segundo, contando la espera."},
         {"id": "alfa", "campo": "parallel_slots", "antes": 4, "despues": 2, "desde": 2, "estado": "probando",
          "motivo": "Atiende 2 peticiones a la vez en vez de 4: le faltó memoria 3 veces.", "medida": null}],
       "historial": [{"id": "delta", "campo": "parallel_slots", "antes": 1, "despues": 2, "desde": 1,
                      "motivo": "Atiende 2 peticiones a la vez en vez de 1: en el 40 % de las últimas 50 había alguna esperando turno y hay memoria para una más.", "medida": null, "resultado": "revertido", "hasta": 3.5}],
       "excluidos": ["beta"]},
     "motores": {
       "alfa": {"motor": "mlx", "nombre": "MLX", "por_que": "En este Mac fue más rápido que llama.cpp.",
         "capacidades": [
           {"capacidad": "texto", "estado": "probada", "motivo": "Responde bien: probado en este Mac el 22/12/2026.", "fecha": 1, "tok_s": 48.0},
           {"capacidad": "vision", "estado": "caducada", "motivo": "MLX cambió después de su última prueba; hay que repetirla.", "fecha": 1, "tok_s": null}]},
       "beta": {"motor": "llamacpp", "nombre": "llama.cpp", "por_que": "Lo elegiste tú.",
         "capacidades": [{"capacidad": "texto", "estado": "fallida", "motivo": "llama.cpp no respondió en la prueba del 21/12/2026.", "fecha": 1, "tok_s": null}]},
       "delta": {"motor": "mlx", "nombre": "MLX", "por_que": "Es el del catálogo.",
         "capacidades": [{"capacidad": "texto", "estado": "sin_medir", "motivo": "Sin probar todavía en este Mac.", "fecha": null, "tok_s": null}]}}}
    """

    static func completo() throws -> InformePerfilesRendimiento {
        try JSONDecoder().decode(InformePerfilesRendimiento.self, from: Data(json.utf8))
    }

    struct Ejecutor: EjecutorBackend {
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        }
    }
}

@Suite("Rendimiento: el peor caso se cuenta como peor caso", .estadoCompartidoEnSerie)
@MainActor
struct PeorCasoRendimientoTests {
    private func plan(slots: Int, memoria: Double, cabe: Bool) throws -> PlanModeloRendimiento {
        try JSONDecoder().decode(PlanModeloRendimiento.self, from: Data("""
        {"id": "a", "nombre": "A", "fijado": [], "sin_dato": false, "contexto": 1048576, "contexto_actual": 1048576,
         "slots": \(slots), "slots_actual": \(slots), "motor": "splash", "motor_actual": "splash", "motor_fuente": "actual",
         "memoria_gib": \(memoria), "memoria_actual_gib": \(memoria), "cabe": \(cabe)}
        """.utf8))
    }

    @Test("Dice con qué se llena, cuánto pediría y cuánto hay; nunca que no cabe")
    func texto() throws {
        func aviso(_ slots: Int, _ memoria: Double, cabe: Bool = false) throws -> String? {
            RendimientoAjustesVista.peorCaso(try plan(slots: slots, memoria: memoria, cabe: cabe), presupuesto: 112)
        }
        #expect(try aviso(8, 126, cabe: true) == nil)
        let ocho = try #require(try aviso(8, 126)), una = try #require(try aviso(1, 126)), tope = try #require(try aviso(8, 70))
        #expect(ocho == "En el peor caso, con las 8 peticiones llenas a la vez, pediría 126 GB; el perfil deja 112 GB.")
        #expect(una == "En el peor caso, con todo su contexto lleno, pediría 126 GB; el perfil deja 112 GB.")
        #expect(tope.hasPrefix("En el peor caso") && !tope.contains("112"))
        #expect([ocho, una, tope].allSatisfy { !$0.localizedCaseInsensitiveContains("no cab") })
    }
}

@Suite("Rendimiento: capturas del motor y sus ajustes", .estadoCompartidoEnSerie)
@MainActor
struct CapturasRendimientoTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_RENDIMIENTO"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_RENDIMIENTO"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] {
                await AlmacenIconoRaster.compartido.asegurar(IconoRaster.Clave(icono: icono, lado: lado))
            }
        }
        let almacen = AlmacenPerfilesRendimiento(cliente: BackendCliente(ejecutor: InformeRendimientoDePrueba.Ejecutor()))
        await almacen.cargar()
        var estado = try Fixture.objeto("estado_app_exito")
        estado["otros_programas"] = [["pid": 7, "ram_gib": 53.0, "programa": "llama-server", "modelo": "Grande-Q4.gguf",
                                      "puertos": [18931], "de_brida": false] as [String: Any]]
        estado["modelos"] = (estado["modelos"] as? [[String: Any]])?.filter { $0["activo"] as? Bool == false }
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        app.aplicarEstado(try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(estado)), turno: app.pedirTurnoEstado())
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                (.darkAqua, .dark, "oscuro")] {
                func guardar(_ nombre: String, _ tamano: CGSize, _ vista: some View) throws {
                    let preparada = vista.padding(Estilo.margenContenido)
                        .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                        .background(Estilo.superficie)
                        .environment(idioma).environment(\.locale, idioma.locale)
                        .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                        .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                    try fotografiar(preparada, apariencia, tamano,
                                    carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema).png"))
                }
                for modelo in ["alfa", "beta", "delta"] {
                    try guardar("ficha-\(modelo)", CGSize(width: 400, height: 640),
                                MotorYAjustesFicha(modelo: modelo, almacen: almacen))
                }
                try guardar("ajustes", CGSize(width: 760, height: 900), RendimientoAjustesVista(almacen: almacen))
                try guardar("ajustes-programa-ajeno", CGSize(width: 760, height: 900),
                            RendimientoAjustesVista(almacen: almacen).environment(app))
            }
        }
    }

    private func fotografiar(_ vista: some View, _ apariencia: NSAppearance.Name, _ tamano: CGSize, _ archivo: URL) throws {
        let anfitrion = NSHostingView(rootView: vista)
        anfitrion.frame = NSRect(origin: .zero, size: tamano)
        let ventana = NSWindow(contentRect: anfitrion.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: apariencia)
        ventana.contentView = anfitrion
        ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        anfitrion.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        anfitrion.layoutSubtreeIfNeeded()
        let imagen = try #require(anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds))
        anfitrion.cacheDisplay(in: anfitrion.bounds, to: imagen)
        let png = try #require(imagen.representation(using: .png, properties: [:]))
        try png.write(to: archivo, options: .withoutOverwriting)
    }
}
