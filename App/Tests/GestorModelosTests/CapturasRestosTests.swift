//
//  CapturasRestosTests.swift — Inventario, ficha, borrar del disco, vídeo propio, voces y peor caso, en claro y oscuro
//
//  Solo corre con BRIDA_CAPTURAS_RESTOS=<carpeta>. Nada llama al backend ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de Inventario, Estudio y Ajustes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasRestosTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_RESTOS"]

    @Test("Secciones con datos de muestra", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("restos-\(UUID().uuidString)")
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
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
        let filas = try Self.inventario()
        let conPieza = try #require(filas.first { !$0.copias.isEmpty })
        let rendimiento = AlmacenPerfilesRendimiento(cliente: BackendCliente(ejecutor: PeorCaso()))
        await rendimiento.cargar()
        let conversion = AlmacenEstudioVoz(raizGaleria: temporal)
        conversion.recursos = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Self.sinConversion())
        conversion.carga = .listo
        conversion.elegir(modo: "conversion")
        #expect(conversion.modo == "conversion" && conversion.motorFaltante != nil)
        let sinMotores = try Self.sinMotores()
        let vozDelMac = AlmacenEstudioVoz(
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: sinMotores))
            }),
            raizGaleria: temporal, leerVocesDelMac: { [VozDelMac.Voz(id: "es-1", nombre: "Luz", idioma: "es-ES")] })
        await vozDelMac.cargar()
        #expect(vozDelMac.usaVozDelMac)
        vozDelMac.prompt = "Buenos días. Hoy hay tres reuniones y la primera empieza a las diez."
        let borrable = BorrarDelDiscoTests.almacen(.init(ejecutable: true)), enUso = BorrarDelDiscoTests.almacen(.init(ejecutable: false))
        await borrable.prepararTodo()
        await enUso.prepararTodo()
        let clip = temporal.appendingPathComponent("clip.mp4")
        try await escribirVideoDePrueba(clip, fps: 24, fotogramas: 24)
        let propio = try await VideoPorSuavizar.importar(clip, raiz: temporal.appendingPathComponent("generaciones"))

        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] where codigo == "es" || oscuro {
                // El contenido de una ventana de 1.100 y de 1.600: sin la barra lateral.
                for ancho: CGFloat in [852, 1352] {
                    let entorno = CapturasInterfazTests.Entorno(idioma: seleccion, carpeta: temporal)
                    entorno.almacen.inventario.valor = filas
                    entorno.almacen.inventario.fase = .listo
                    func guardar<V: View>(_ nombre: String, _ titulo: String, @ViewBuilder _ vista: @escaping () -> V) async throws {
                        let raiz = entorno.raiz { MarcoSeccion(titulo: titulo) { EmptyView() } contenido: { vista() } }
                            .environment(\.locale, entorno.idioma.locale)
                        try await CapturasInterfazTests.fotografiar(
                            raiz, ancho: ancho, alto: 760, oscuro: oscuro,
                            en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                    }
                    try await guardar("inventario", "Inventario") { VistaInventario(defaults: DefaultsDePrueba.nuevo()) }
                    try await guardar("ficha-pieza", "Inventario") {
                        // El inspector mide como mucho 360 pt; en su ventana, la ficha ocupa todo el ancho.
                        FichaModelo(fila: conPieza, marca: nil).frame(maxWidth: ancho == 852 ? 360 : .infinity)
                    }
                    for (nombre, limpieza) in [("borrar", borrable), ("borrar-en-uso", enUso)] {
                        try await guardar(nombre, "Inventario") {
                            BorrarDelDiscoVista(repo: "org/Zeta-DFlash2", limpieza: limpieza)
                                .padding(Estilo.espacioTarjeta).background(Estilo.superficie)
                                .padding(Estilo.espacioMargen).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    let video = AlmacenEstudio(raizGaleria: temporal.appendingPathComponent("vacia"))
                    video.carga = .listo
                    try await guardar("video-sin-modelo", "Estudio") {
                        ScrollView { EstudioVideo(almacen: video).padding(Estilo.espacioMargen) }
                    }
                    try await guardar("suavizar-propio", "Estudio") {
                        PanelBrida {
                            HojaSuavizadoVideo(video: propio.video, duracion: propio.duracion, fps: propio.fps,
                                               alRefrescar: {}, sesion: SesionSuavizadoVideo())
                        }
                        .frame(maxWidth: 560).padding(Estilo.espacioMargen)
                    }
                    try await guardar("voz-del-mac", "Estudio") {
                        VStack(spacing: 0) {
                            ScrollView { EstudioVoz(almacen: vozDelMac).padding(Estilo.espacioMargen) }
                            BarraAccionVoz(almacen: vozDelMac)
                        }
                    }
                    try await guardar("voz-conversion", "Estudio") {
                        ScrollView { EstudioVoz(almacen: conversion).padding(Estilo.espacioMargen) }
                    }
                    try await guardar("rendimiento", "Ajustes") {
                        RendimientoAjustesVista(almacen: rendimiento).padding(Estilo.espacioMargen)
                    }
                    try await guardar("manual", "Manual de Brida") {
                        EstadoSinDatos(titulo: TextosZona02d.t("manual.no-disponible"),
                                       causa: ManualBrida.mensajeAusente, esError: true).padding(Estilo.espacioMargen)
                    }
                }
            }
        }
    }

    /// EmbeddingGemma con su conversión en el disco, un modelo con su borrador aparte y otro al que le faltan los pesos.
    private static func inventario() throws -> [FilaModelo] {
        let motores = try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos("modelos_servicios_motores")).motores
        let transformers = MotorEjecucion(id: "transformers", nombre: "Transformers", instalado: true)
        let filas = InventarioModelos.construir(FuentesInventario(
            estado: try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos("estado_app_exito")),
            motores: motores,
            ejecutables: [
                ModeloEjecutable(repo: "mlx-community/embeddinggemma-2-bf16", nombre: "embeddinggemma-2-bf16", ejecutable: true,
                                 estado: .motorHabitual, motor: .init(id: "egemma", nombre: "EmbeddingGemma", instalado: true)),
                ModeloEjecutable(repo: "org/Zeta-9B", nombre: "Zeta-9B", modalidad: "texto", ejecutable: true, estado: .lista,
                                 motor: transformers),
                ModeloEjecutable(repo: "org/Zeta-9B-DFlash2", nombre: "Zeta-9B-DFlash2", ejecutable: false, estado: .pieza,
                                 motivo: "No es un modelo: acelera las respuestas de otro", pieza: .init(papel: "borrador", de: [])),
                ModeloEjecutable(repo: "org/Omega-30B-GGUF", nombre: "Omega-30B-GGUF", ejecutable: false, estado: .faltanPesos,
                                 motivo: "Faltan los pesos del modelo: aquí solo están las piezas que lo acompañan. Descárgalo para poder usarlo"),
                ModeloEjecutable(repo: "org/Delta-7B-DFlash2", nombre: "Delta-7B-DFlash2", ejecutable: false, estado: .pieza,
                                 motivo: "No es un modelo: acelera las respuestas de otro", pieza: .init(papel: "borrador", de: [])),
            ]))
        // Caben en una pantalla los que interesan: el que salía doble, la pieza suelta y el que perdió los pesos.
        return filas.filter { $0.repoBorrable != nil || $0.id.contains("embeddinggemma") || $0.modelo.activo }
    }

    private static func sinConversion() throws -> Data {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("recursos_voz_real")) as? [String: Any])
        var motores = try #require(raiz["motores"] as? [String: [String: Any]])
        motores["seed-vc"] = ["instalado": false]
        raiz["motores"] = motores
        return try JSONSerialization.data(withJSONObject: raiz)
    }

    private static func sinMotores() throws -> Data {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("recursos_voz_real")) as? [String: Any])
        let motores = try #require(raiz["motores"] as? [String: [String: Any]])
        raiz["motores"] = motores.mapValues { _ in ["instalado": false] }
        return try JSONSerialization.data(withJSONObject: raiz)
    }

    private struct PeorCaso: EjecutorBackend {
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            func plan(_ id: String, _ nombre: String, slots: Int, memoria: Double) -> String {
                """
                {"id": "\(id)", "nombre": "\(nombre)", "fijado": [], "sin_dato": false, "contexto": 1048576, "contexto_actual": 1048576,
                 "slots": \(slots), "slots_actual": \(slots), "motor": "splash", "motor_actual": "splash", "motor_fuente": "actual",
                 "memoria_gib": \(memoria), "memoria_actual_gib": \(memoria), "cabe": false}
                """
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("""
            {"estado": "ok", "error": null, "ram_gib": 128.0, "activo": "equilibrado", "previo_disponible": false,
             "perfiles": [{"id": "equilibrado", "nombre": "Equilibrado", "reserva_extra_gib": 0.0, "presupuesto_gib": 112.0,
               "modelos": [\(plan("a", "Mistral 5 Nano 95B", slots: 8, memoria: 126)), \(plan("b", "Zeta 40B", slots: 1, memoria: 118)),
                           \(plan("c", "Omega 30B", slots: 4, memoria: 70))]}]}
            """.utf8))
        }
    }
}
