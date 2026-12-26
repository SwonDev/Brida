import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

private final class ServicioDirectoFixture: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private struct Operaciones {
        var estado: EstadoServicioVLM
        var paradas = 0
        var inicios = 0
        var envios = 0
        var consultas = 0
        /// Consulta absoluta en la que el servicio cambia a `cambio` (p. ej. otro modelo activo entre dos preparaciones).
        var cambioEn: Int?
        var cambio: EstadoServicioVLM?
    }

    private let estadosActivos: [String: EstadoServicioVLM]
    private let estadoParado: EstadoServicioVLM
    private let operaciones: Mutex<Operaciones>

    init() throws {
        func decodificar(_ estado: String, modelo: String?) throws -> EstadoServicioVLM {
            var objeto: [String: Any] = [
                "version_contrato": 1,
                "estado": estado,
                "url": "http://127.0.0.1:8765/v1/chat",
                "cabecera_token": "X-Gestor-Token",
                "token": "fixture-solo-pruebas",
                "modelos": [
                    ["id": "inkling-2-mini", "nombre": "Inkling 2 Mini", "pico_gib": 18.2],
                    ["id": "qwen3.5-0.8b", "nombre": "Qwen 3.5 0.8B", "pico_gib": 2.4],
                ],
                "guarda_contenido": false,
            ]
            if let modelo { objeto["modelo"] = modelo }
            let datos = try JSONSerialization.data(withJSONObject: objeto)
            return try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
        }

        let inkling = try decodificar("activo", modelo: "inkling-2-mini")
        let qwen = try decodificar("activo", modelo: "qwen3.5-0.8b")
        let parado = try decodificar("parado", modelo: nil)
        estadosActivos = [inkling.modelo!, qwen.modelo!].reduce(into: [:]) { resultado, id in
            resultado[id] = id == inkling.modelo ? inkling : qwen
        }
        estadoParado = parado
        operaciones = Mutex(Operaciones(estado: inkling))
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        operaciones.withLock { o in
            o.consultas += 1
            if o.cambioEn == o.consultas, let cambio = o.cambio { o.estado = cambio }
            return o.estado
        }
    }

    func fijarParado() {
        operaciones.withLock { $0.estado = estadoParado }
    }

    func activo(_ modelo: String) -> EstadoServicioVLM? { estadosActivos[modelo] }

    /// Desde la siguiente consulta de estado, la segunda a partir de ahora devuelve `estado`.
    func cambiarEnSegundaConsulta(a estado: EstadoServicioVLM) {
        operaciones.withLock {
            $0.cambioEn = $0.consultas + 2
            $0.cambio = estado
        }
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        guard let estado = estadosActivos[modelo] else { throw ErrorServicioFixture.modeloDesconocido }
        return operaciones.withLock {
            $0.inicios += 1
            $0.estado = estado
            return $0.estado
        }
    }

    func pararServicio() async throws -> EstadoServicioVLM {
        operaciones.withLock {
            $0.paradas += 1
            $0.estado = estadoParado
            return $0.estado
        }
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        operaciones.withLock { $0.envios += 1 }
        return AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Respuesta de fixture"))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil,
                                                        truncado: false, modelo: nil)))
            continuacion.finish()
        }
    }

    func detener() async {}

    var recuento: (paradas: Int, inicios: Int, envios: Int) {
        operaciones.withLock { ($0.paradas, $0.inicios, $0.envios) }
    }
}

private enum ErrorServicioFixture: Error {
    case modeloDesconocido
}

@Suite("Chat VLM: confirmación del servicio directo", .estadoDePruebaPropio)
struct ChatVLMConfirmacionServicioTests {
    @MainActor
    @Test("Enviar con otro modelo activo no lo sustituye ni transmite antes de confirmar")
    func enviarSinConfirmacionNoTocaServicioNiEnvia() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-confirmacion-directa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Espera mi confirmación antes de cargarlo"

        await chat.enviar()

        let operaciones = servicio.recuento
        let confirmacion = try #require(chat.confirmacionServicioPendiente)
        #expect(confirmacion.modeloDestino == "qwen3.5-0.8b")
        #expect(confirmacion.modeloADescargar == "inkling-2-mini")
        #expect(confirmacion.estimacionMemoriaGib == 2.4)
        #expect(confirmacion.mensaje.contains("Inkling 2 Mini"))
        #expect(confirmacion.mensaje.contains("2,4 GB"))
        #expect(confirmacion.mensaje.contains("Otro servicio compartido puede estar en uso"))
        #expect(operaciones.paradas == 0)
        #expect(operaciones.inicios == 0)
        #expect(operaciones.envios == 0)
        #expect(chat.conversacionActiva == nil)
        #expect(chat.texto == "Espera mi confirmación antes de cargarlo")

        chat.cancelarConfirmacionServicio()
        #expect(chat.confirmacionServicioPendiente == nil)
        #expect(servicio.recuento.paradas == 0)
        #expect(servicio.recuento.inicios == 0)
        #expect(servicio.recuento.envios == 0)
        #expect(chat.texto == "Espera mi confirmación antes de cargarlo")
    }

    @MainActor
    @Test("La aprobación carga el modelo indicado y solo entonces envía el borrador")
    func confirmarCargaYEnvio() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-confirmacion-aprobada-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Enviar después de aprobar la carga"

        await chat.enviar()
        let tarea = try #require(chat.confirmarPreparacionServicio())
        await tarea.value

        #expect(chat.confirmacionServicioPendiente == nil)
        #expect(servicio.recuento.paradas == 1)
        #expect(servicio.recuento.inicios == 1)
        #expect(servicio.recuento.envios == 1)
        #expect(chat.conversacionActiva?.mensajes.first?.texto == "Enviar después de aprobar la carga")
        #expect(chat.texto.isEmpty)
    }

    @MainActor
    @Test("Si la solicitud cambia entre las dos preparaciones, la carga devuelve «no cargado» y deja la confirmación nueva")
    func cargaElegidaPropagaConfirmacionNueva() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-carga-elegida-cambio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        // Sin modelo activo la primera preparación pide confirmación sin descarga; antes de la segunda,
        // otro modelo pasa a estar activo: la solicitud cambia y debe volver a pedirse.
        servicio.fijarParado()
        servicio.cambiarEnSegundaConsulta(a: try #require(servicio.activo("inkling-2-mini")))

        let cargado = await chat.cargarModeloElegido("qwen3.5-0.8b")

        #expect(cargado == false)
        let confirmacion = try #require(chat.confirmacionServicioPendiente)
        #expect(confirmacion.modeloDestino == "qwen3.5-0.8b")
        #expect(confirmacion.modeloADescargar == "inkling-2-mini")
        #expect(servicio.recuento.paradas == 0)
        #expect(servicio.recuento.inicios == 0)
    }

    @MainActor
    @Test("«Cargar y continuar» tras una carga desde Chatear, sin continuación, carga el modelo aprobado")
    func cargarYContinuarSinContinuacionCarga() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-cargar-continuar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        servicio.fijarParado()
        servicio.cambiarEnSegundaConsulta(a: try #require(servicio.activo("inkling-2-mini")))
        #expect(await chat.cargarModeloElegido("qwen3.5-0.8b") == false)

        let tarea = try #require(chat.confirmarPreparacionServicio())
        await tarea.value

        #expect(chat.confirmacionServicioPendiente == nil)
        #expect(servicio.recuento.paradas == 1)
        #expect(servicio.recuento.inicios == 1)
    }

    @MainActor
    @Test("El modelo directo que ya está activo no pide una confirmación de carga")
    func modeloActivoNoNecesitaConfirmacion() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-confirmacion-modelo-activo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.texto = "Usa el modelo que ya está cargado"

        await chat.enviar()

        #expect(chat.confirmacionServicioPendiente == nil)
        #expect(servicio.recuento.paradas == 0)
        #expect(servicio.recuento.inicios == 0)
        #expect(servicio.recuento.envios == 1)
    }

    @MainActor
    @Test("La confirmación sembrada para una captura nunca usa el servicio real")
    func capturaNoCargaNiEnvia() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-confirmacion-captura-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let servicio = try ServicioDirectoFixture()
        let chat = AlmacenChatVLM(transporte: servicio,
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        chat.prepararCapturaT33("confirmacion")
        let tarea = try #require(chat.confirmarPreparacionServicio())
        await tarea.value

        #expect(servicio.recuento.paradas == 0)
        #expect(servicio.recuento.inicios == 0)
        #expect(servicio.recuento.envios == 0)
    }
}
