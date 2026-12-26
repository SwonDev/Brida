//
//  AsistenteSinModeloPorDefectoTests — con qué modelo se empieza y qué servicio lo carga.
//

import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Asistente · con qué modelo se empieza", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AsistenteSinModeloPorDefectoTests {

    final class RepositorioMemoria: RepositorioConversacionesVLM, @unchecked Sendable {
        func cargar() throws -> [ConversacionVLM] { [] }
        func guardar(_ conversacion: ConversacionVLM) throws {}
        func borrar(id: UUID) throws {}
    }

    /// Hace de transporte directo y de servicio VLM a la vez. Cuenta cuántas veces se le pide responder.
    final class ServicioFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
        var respuestas = 0
        let modeloServido: String?
        let instalados: [String]

        init(modeloServido: String?, instalados: [String] = []) {
            self.modeloServido = modeloServido
            self.instalados = instalados
        }

        func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
            respuestas += 1
            return AsyncThrowingStream { $0.finish() }
        }
        func detener() async {}
        func estadoServicio() async throws -> EstadoServicioVLM { try estado() }
        func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { try estado() }
        func pararServicio() async throws -> EstadoServicioVLM { try estado() }

        private func estado() throws -> EstadoServicioVLM {
            let modelo = modeloServido.map { "\"\($0)\"" } ?? "null"
            let modelos = instalados.map { #"{"id":"\#($0)","nombre":"\#($0)"}"# }.joined(separator: ",")
            let json = #"{"version_contrato":1,"estado":"\#(modeloServido == nil ? "parado" : "activo")","modelo":\#(modelo),"modelos":[\#(modelos)]}"#
            return try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
        }
    }

    @Test("en modo directo el modelo activo del servicio sigue rellenando la selección (comportamiento previo)")
    func directoRellena() async {
        let almacen = AlmacenChatVLM(transporte: ServicioFalso(modeloServido: "vlm-1"),
                                     repositorio: RepositorioMemoria(), harnessesAptos: [.omp])
        await almacen.actualizarServicio()
        #expect(almacen.modelo == "vlm-1")
    }

    @Test("con un solo modelo instalado ya está elegido; con varios elige la persona", arguments: [
        ([], nil), (["gema"], "gema"), (["gema", "otro"], nil),
    ] as [([String], String?)])
    func unSoloModeloInstalado(instalados: [String], elegido: String?) async {
        let almacen = AlmacenChatVLM(transporte: ServicioFalso(modeloServido: nil, instalados: instalados),
                                     repositorio: RepositorioMemoria(), harnessesAptos: [.omp])
        await almacen.actualizarServicio()
        #expect(almacen.modelo == elegido)
    }

    /// El inventario no responde mientras dura la prueba: la lectura sigue en curso.
    private nonisolated struct LecturaLenta: EjecutorBackend {
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            try await Task.sleep(for: .seconds(3_600))   // más que la prueba, aunque el Mac vaya cargado
            throw CancellationError()
        }
    }

    @Test("Al abrir el Asistente queda elegido el modelo cargado, aunque los modelos lleguen después de la vista")
    func eligeAlLlegarLosModelos() async throws {
        _ = NSApplication.shared
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("asistente-\(UUID().uuidString)")
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta, ejecutor: LecturaLenta())
        let filas = entorno.almacen.inventario.valor
        entorno.almacen.inventario = EstadoSeccionDatos()
        let chat = AlmacenChatVLM(
            transporte: ServicioFalso(modeloServido: nil, instalados: ["google/gemma-4-12b", "Qwen/Qwen3.5-9B"]),
            repositorio: RepositorioMemoria(), harnessesAptos: [])
        let vista = NSHostingView(rootView: entorno.raiz { VistaAsistente(almacenChat: chat) })
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 700),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = vista
        ventana.orderBack(nil)
        defer { ventana.contentView = nil; ventana.close() }
        _ = await esperarConPlazo(cada: .milliseconds(50)) { vista.layoutSubtreeIfNeeded(); return chat.servicio?.modelos.count == 2 }
        for _ in 0..<6 { vista.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
        #expect(chat.servicio?.modelos.count == 2 && chat.modelo == nil, "sin saber cuál está cargado no se elige")

        entorno.almacen.inventario.valor = filas
        entorno.almacen.inventario.fase = .listo
        _ = await esperarConPlazo(cada: .milliseconds(50)) { vista.layoutSubtreeIfNeeded(); return chat.modelo != nil }
        #expect(chat.modelo == "Qwen/Qwen3.5-9B")
    }

    @Test("con herramientas, el modelo activo del servicio de conversar solo se elige si no hay ninguno")
    func conHerramientasNoCambiaElElegido() async {
        let almacen = AlmacenChatVLM(transporte: ServicioFalso(modeloServido: "vlm-1"),
                                     repositorio: RepositorioMemoria(), harnessesAptos: [.omp])
        await almacen.elegirHarness(.omp)
        await almacen.actualizarServicio()
        #expect(almacen.harness == .omp && almacen.modelo == "vlm-1")
        almacen.modelo = "otro"
        await almacen.actualizarServicio()
        #expect(almacen.modelo == "otro")
    }

    @Test("con omp elegido, enviar sin modelo da el aviso y no pide respuesta a ningún transporte")
    func ompEnviarSinModelo() async {
        let servicio = ServicioFalso(modeloServido: "vlm-1")
        let almacen = AlmacenChatVLM(transporte: servicio, repositorio: RepositorioMemoria(), harnessesAptos: [.omp])
        await almacen.elegirHarness(.omp)
        almacen.texto = "¿qué modelos tengo cargados?"
        await almacen.enviar()
        #expect(almacen.estado == .error("Elige un modelo antes de enviar."))
        #expect(servicio.respuestas == 0)
    }

    @Test("con herramientas, el modelo lo sirve el servidor común: el servicio de conversar ni arranca ni contesta")
    func conHerramientasNoArrancaElServicio() async {
        let servicio = ServicioFalso(modeloServido: nil, instalados: ["m"])
        let almacen = AlmacenChatVLM(transporte: servicio, repositorio: RepositorioMemoria(), harnessesAptos: [.omp],
                                     modoDeSerie: { .omp }, transporteHarness: ChatDeMuestra(), modelosHarness: ["m"])
        almacen.modelo = "m"
        almacen.texto = "hola"
        await almacen.enviar()
        #expect(almacen.estado == .listo && almacen.conversacionActiva?.mensajes.last?.texto == "Hecho.")
        #expect(servicio.respuestas == 0 && almacen.confirmacionServicioPendiente == nil)
    }
}
