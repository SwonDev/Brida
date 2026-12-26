//
//  AsistenteCapturasComponentesTests.swift — estados del chat del Asistente renderizados en claro y oscuro
//
//  Solo corre con BRIDA_CAPTURAS_ASISTENTE=<carpeta>: cada estado se construye con el almacén real y los
//  transportes de prueba, se hospeda en una ventana sin pantalla con la apariencia fijada en esa ventana
//  (nunca la del sistema) y se escribe como PNG. Sin la variable no hace nada.
//  No sustituye la captura de la ventana de la app: es la vista del componente en ambas apariencias.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

nonisolated private final class RepositorioCapturasAsistente: RepositorioConversacionesVLM, @unchecked Sendable {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

/// Transporte con guion: emite sus eventos y, si `abierto`, deja el turno sin cerrar (estado de streaming).
nonisolated private final class TransporteGuionCapturas: TransporteChat, @unchecked Sendable {
    let eventos: [EventoChatVLM]
    let abierto: Bool
    private(set) var continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?

    init(_ eventos: [EventoChatVLM], abierto: Bool = false) {
        self.eventos = eventos
        self.abierto = abierto
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            self.continuacion = continuacion
            for evento in self.eventos { continuacion.yield(evento) }
            if !self.abierto { continuacion.finish() }
        }
    }

    func detener() async {}
}

private let finCapturas = EventoChatVLM.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))
private let pendienteCapturas = #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"abcdefghijklmnop1234","impacto":"Abre la sección «Motores» en Brida.","nivel":"accion","objetivo":"motores"}}"#
private let denegadaCapturas = #"{"estado":"denegada","motivo":"Brida no abre esa sección."}"#

@MainActor
private func almacenOmpCapturas(_ transporte: any TransporteChat) async -> AlmacenChatVLM {
    let almacen = AlmacenChatVLM(repositorio: RepositorioCapturasAsistente(), harnessesAptos: [.omp],
                                 transporteHarness: transporte, modelosHarness: ["brida-sim"])
    await almacen.cargar()
    await almacen.elegirHarness(.omp)
    almacen.modelo = "brida-sim"
    return almacen
}

@MainActor
private func esperarCapturas(_ condicion: () -> Bool) async {
    _ = await esperarConPlazo(cada: .milliseconds(2)) { condicion() }
}

@MainActor
private func escribirPNG<V: View>(_ vista: V, apariencia: NSAppearance.Name, en carpeta: URL, nombre: String,
                                    alto: CGFloat = 760) throws {
    _ = NSApplication.shared
    _ = FuentesBrida.registrar()
    let ancho: CGFloat = 900
    let hospedaje = NSHostingView(rootView: vista.frame(width: ancho, height: alto)
        .environment(SuperposicionesBrida()).environment(EstadoSecciones(defaults: PreferenciasEnMemoria())))
    hospedaje.appearance = NSAppearance(named: apariencia)
    hospedaje.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
    // Fondo de ventana del propio sistema de Brida, resuelto con la apariencia de esta ventana.
    hospedaje.wantsLayer = true
    hospedaje.effectiveAppearance.performAsCurrentDrawingAppearance {
        hospedaje.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
    let ventana = NSWindow(contentRect: hospedaje.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    ventana.appearance = NSAppearance(named: apariencia)
    ventana.contentView = hospedaje
    hospedaje.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    hospedaje.layoutSubtreeIfNeeded()
    let representacion = try #require(hospedaje.bitmapImageRepForCachingDisplay(in: hospedaje.bounds))
    hospedaje.cacheDisplay(in: hospedaje.bounds, to: representacion)
    let png = try #require(representacion.representation(using: .png, properties: [:]))
    try png.write(to: carpeta.appendingPathComponent("\(nombre)-\(apariencia == .darkAqua ? "oscuro" : "claro").png"))
}

@MainActor
private func escenas() async -> [(nombre: String, almacen: AlmacenChatVLM)] {
    var resultado: [(nombre: String, almacen: AlmacenChatVLM)] = []

    resultado.append(("chat-vacio", await almacenOmpCapturas(TransporteGuionCapturas([]))))

    let directo = AlmacenChatVLM(repositorio: RepositorioCapturasAsistente(), harnessesAptos: [.omp],
                                 transporteHarness: TransporteGuionCapturas([]), modelosHarness: ["brida-sim"])
    directo.modelo = "brida-sim"
    resultado.append(("chat-vacio-directo", directo))

    let sinModelos = AlmacenChatVLM(repositorio: RepositorioCapturasAsistente(), harnessesAptos: [.omp],
                                    endpointOpenAIOmp: "http://127.0.0.1:1/v1")
    await sinModelos.elegirHarness(.omp)
    resultado.append(("sin-modelos", sinModelos))

    let adjuntos = await almacenOmpCapturas(TransporteGuionCapturas([]))
    adjuntos.texto = "Resume estos documentos"
    adjuntos.agregarDocumentos([
        AdjuntoDocumentoConversacionVLM(nombre: "contrato.pdf", tipo: .pdf, contenido: "x"),
        AdjuntoDocumentoConversacionVLM(nombre: "notas.md", tipo: .texto, contenido: "x"),
    ])
    resultado.append(("adjuntos", adjuntos))

    let tarjeta = await almacenOmpCapturas(TransporteGuionCapturas([
        .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
        .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: pendienteCapturas),
        .texto("Necesito tu confirmación en Brida para abrir Motores."),
        finCapturas,
    ]))
    tarjeta.texto = "Abre Motores"
    await tarjeta.enviar()
    resultado.append(("tarjeta", tarjeta))

    let denegado = await almacenOmpCapturas(TransporteGuionCapturas([
        .llamadaHerramienta(nombre: "mcp__brida_ui_navegar", argumentos: "{}"),
        .resultadoHerramienta(nombre: "mcp__brida_ui_navegar", resultado: denegadaCapturas),
        .texto("No puedo abrir esa sección desde aquí."),
        finCapturas,
    ]))
    denegado.texto = "Abre Inkling"
    await denegado.enviar()
    resultado.append(("denegado", denegado))

    let streaming = await almacenOmpCapturas(TransporteGuionCapturas([
        .razonamiento("Compruebo qué modelos hay cargados."),
        .llamadaHerramienta(nombre: "mcp__brida_estado", argumentos: "{}"),
        .texto("Hay tres modelos cargados y"),
    ], abierto: true))
    streaming.texto = "¿Qué modelos tengo cargados?"
    let envio = Task { await streaming.enviar() }
    await esperarCapturas { streaming.respuestaEnCurso.count > 10 }
    resultado.append(("streaming", streaming))
    envio.cancel()

    let cancelado = await almacenOmpCapturas(TransporteGuionCapturas([], abierto: true))
    cancelado.texto = "Abre Motores"
    let turno = Task { await cancelado.enviar() }
    await esperarCapturas { cancelado.estado == .enviando }
    await cancelado.detener()
    await turno.value
    resultado.append(("cancelado", cancelado))

    return resultado
}

@Suite("Asistente · capturas de estados en claro y oscuro", .estadoCompartidoEnSerie)
@MainActor
struct AsistenteCapturasComponentesTests {

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"] != nil))
    func escribeElBloqueDeActividadEnClaroYOscuro() async throws {
        let carpeta = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"]),
                          isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let url = try #require(Bundle.module.resourceURL?.appending(path: "asistente-auditoria.jsonl"))
        let registros = RegistroAuditoriaAsistente.leerJSONL(try String(contentsOf: url, encoding: .utf8))
        let ejecutor = EjecutorDoble { orden in
            guard case .actividad = orden else { return nil }
            return respuestaFixture(orden, "actividad_exito")
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 lector: LectorLocalDoble(auditoriaDatos: registros),
                                 ahora: { MarcaFrescura.parsear("2026-11-28T15:30:00+00:00") ?? Date() })
        await almacen.cargarActividad()
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            try escribirPNG(VistaActividad().environment(almacen).environment(SuperposicionesBrida()),
                            apariencia: apariencia, en: carpeta, nombre: "actividad-asistente")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"] != nil))
    func escribeElBloqueAgrupadoConMasEnClaroYOscuro() async throws {
        let carpeta = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"]),
                          isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let registros = RegistroAuditoriaAsistente.leerJSONL("""
        {"ts":"2026-11-28T15:10:00+00:00","herramienta":"ui_navegar","estado":"ejecutada","confirmado_por":"app","confirmacion_id":"c1"}
        {"ts":"2026-11-28T15:10:30+00:00","herramienta":"personal_favorito","estado":"ejecutada"}
        {"ts":"2026-11-28T15:11:00+00:00","herramienta":"ui_filtrar","estado":"ejecutada"}
        {"ts":"2026-11-28T15:11:30+00:00","herramienta":"ui_comando","estado":"denegada"}
        {"ts":"2026-11-28T15:12:00+00:00","herramienta":"ui_abrir_modelo","estado":"error"}
        {"ts":"2026-11-28T15:12:30+00:00","herramienta":"ui_estado","estado":"ejecutada"}
        {"ts":"2026-11-28T15:13:00+00:00","herramienta":"personal_favorito","estado":"pendiente"}
        {"ts":"2026-11-28T15:20:00+00:00","herramienta":"estado","estado":"ejecutada"}
        {"ts":"2026-11-28T15:20:30+00:00","herramienta":"estado","estado":"ejecutada"}
        {"ts":"2026-11-28T15:21:00+00:00","herramienta":"estado","estado":"ejecutada"}
        """)
        let ejecutor = EjecutorDoble { orden in
            guard case .actividad = orden else { return nil }
            return respuestaFixture(orden, "actividad_exito")
        }
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 lector: LectorLocalDoble(auditoriaDatos: registros),
                                 ahora: { MarcaFrescura.parsear("2026-11-28T15:30:00+00:00") ?? Date() })
        await almacen.cargarActividad()
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            try escribirPNG(VistaActividad().environment(almacen).environment(SuperposicionesBrida()),
                            apariencia: apariencia, en: carpeta, nombre: "actividad-asistente-agrupada")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"] != nil))
    func escribeLosEstadosDelChatEnClaroYOscuro() async throws {
        let carpeta = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"]),
                          isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        for escena in await escenas() {
            for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
                try escribirPNG(VistaChatVLM(almacen: escena.almacen), apariencia: apariencia,
                                en: carpeta, nombre: escena.nombre)
            }
        }
        let personas = await almacenOmpCapturas(TransporteGuionCapturas([]))
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            try escribirPNG(VistaMemoriaPersonas(almacen: personas), apariencia: apariencia,
                            en: carpeta, nombre: "herramientas-por-areas", alto: 2200)
        }
    }

    @Test("La memoria dice dónde ha quedado un archivo dañado y qué se borra con ella",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"] != nil))
    func escribeLaMemoriaConCopiasApartadas() throws {
        let carpeta = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ASISTENTE"]),
                          isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let datos = FileManager.default.temporaryDirectory.appending(path: "memoria-capturas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: datos) }
        try FileManager.default.createDirectory(at: datos, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: datos.appending(path: DirectorioMemoriaPersonasAsistente.nombreArchivo))
        let memoria = AlmacenMemoriaPersonas(repositorio: DirectorioMemoriaPersonasAsistente(directorio: datos), legado: nil,
                                             anunciar: { _ in })
        #expect(memoria.recordar("Prefiere respuestas breves", origen: nil))
        let chat = AlmacenChatVLM(repositorio: RepositorioCapturasAsistente(), memoriaPersonas: memoria)
        for apariencia in [NSAppearance.Name.aqua, .darkAqua] {
            try escribirPNG(VistaMemoriaPersonas(almacen: chat, confirmandoBorrado: true), apariencia: apariencia,
                            en: carpeta, nombre: "memoria-con-copia", alto: 900)
        }
    }
}
