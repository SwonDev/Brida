import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

/// Transporte directo de prueba: responde con texto fijo, guarda la última solicitud y
/// declara como gestor del servicio un máximo de tokens controlable.
private final class TransporteConTope: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private let solicitudGuardada = Mutex<SolicitudChatVLM?>(nil)
    private let tope: Int?

    init(tope: Int?) {
        self.tope = tope
    }

    var ultimaSolicitud: SolicitudChatVLM? { solicitudGuardada.withLock { $0 } }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        solicitudGuardada.withLock { $0 = solicitud }
        return AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Respuesta de prueba."))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil,
                                                        truncado: false, modelo: "qwen3.5-0.8b")))
            continuacion.finish()
        }
    }

    func detener() async {}

    func estadoServicio() async throws -> EstadoServicioVLM { try estadoActivo() }
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { try estadoActivo() }
    func pararServicio() async throws -> EstadoServicioVLM {
        try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"{"estado":"parado","modelos":[]}"#.utf8))
    }

    private func estadoActivo() throws -> EstadoServicioVLM {
        let tope = tope.map { ",\"max_tokens\":\($0)" } ?? ""
        let json = #"{"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8741/v1/chat","# +
            #""cabecera_token":"X-Gestor-Token","token":"t","modelo":"qwen3.5-0.8b","modelos":[]\#(tope)}"#
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
    }
}

@Suite("Límites, edición, búsqueda y errores del chat", .estadoDePruebaPropio)
struct ChatAdjuntosTests {
    private static func directorioTemporal() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("r416-r2-\(UUID().uuidString)", isDirectory: true)
    }

    @MainActor
    private static func almacenDirecto(transporte: TransporteConTope, directorio: URL) -> AlmacenChatVLM {
        AlmacenChatVLM(
            transporte: transporte,
            repositorio: DirectorioConversacionesVLM(directorio: directorio.appendingPathComponent("conversaciones", isDirectory: true)),
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(directorio: directorio.appendingPathComponent("biblioteca", isDirectory: true))
        )
    }

    @MainActor
    private static func almacenHarness(transporte: TransporteConTope, directorio: URL) -> AlmacenChatVLM {
        AlmacenChatVLM(
            repositorio: DirectorioConversacionesVLM(directorio: directorio.appendingPathComponent("conversaciones", isDirectory: true)),
            harnessesAptos: [.omp], modoDeSerie: { .omp },
            transporteHarness: transporte,
            modelosHarness: ["qwen3.5-0.8b"],
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(directorio: directorio.appendingPathComponent("biblioteca", isDirectory: true))
        )
    }

    private static func ajustes(maxTokens: Int) -> AjustesConversacionChatVLM {
        AjustesConversacionChatVLM(systemPrompt: "", temperature: 0.4, topP: 0.95, maxTokens: maxTokens)
    }

    @Test("El máximo que declara el servicio recorta el límite del chat en modo directo")
    @MainActor
    func topeDelServicioRecortaEnDirecto() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = Self.almacenDirecto(transporte: TransporteConTope(tope: 2_048), directorio: directorio)
        await almacen.cargar()
        almacen.nuevaConversacion()
        almacen.actualizarAjustesChat(Self.ajustes(maxTokens: 3_072))

        #expect(almacen.servicio?.maxTokens == 2_048)
        #expect(almacen.limiteTokensActual == 2_048)
    }

    @Test("Sin tope declarado el límite del chat se usa tal cual")
    @MainActor
    func sinTopeDeclaradoNoRecorta() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = Self.almacenDirecto(transporte: TransporteConTope(tope: nil), directorio: directorio)
        await almacen.cargar()
        almacen.nuevaConversacion()
        almacen.actualizarAjustesChat(Self.ajustes(maxTokens: 3_072))

        #expect(almacen.limiteTokensActual == 3_072)
    }

    @Test("El máximo del servicio no recorta un turno de harness, que tiene su propio servidor")
    @MainActor
    func topeNoRigeEnHarness() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = Self.almacenHarness(transporte: TransporteConTope(tope: 2_048), directorio: directorio)
        await almacen.cargar()
        await almacen.elegirHarness(.omp)
        almacen.nuevaConversacion()
        almacen.actualizarAjustesChat(Self.ajustes(maxTokens: 3_072))

        #expect(almacen.limiteTokensActual == 3_072)
    }

    @Test("La subida de «Continuar» vale una sola petición y el turno siguiente vuelve al ajuste del chat")
    @MainActor
    func subidaPuntualNoAnulaAjuste() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let transporte = TransporteConTope(tope: nil)
        let almacen = Self.almacenHarness(transporte: transporte, directorio: directorio)
        await almacen.cargar()
        await almacen.elegirHarness(.omp)
        almacen.modelo = "qwen3.5-0.8b"
        almacen.nuevaConversacion()
        almacen.actualizarAjustesChat(Self.ajustes(maxTokens: 1_024))

        almacen.texto = "Primera pregunta"
        await almacen.enviar()
        #expect(transporte.ultimaSolicitud?.maxTokens == 1_024)

        almacen.aplicarLimiteTokensSesion(4_096)
        #expect(almacen.limiteTokensActual == 4_096)
        almacen.texto = "Segunda pregunta"
        await almacen.enviar()
        #expect(transporte.ultimaSolicitud?.maxTokens == 4_096)

        #expect(almacen.limiteTokensActual == 1_024)
        almacen.texto = "Tercera pregunta"
        await almacen.enviar()
        #expect(transporte.ultimaSolicitud?.maxTokens == 1_024)
    }

    @Test("Ramificar desde otro turno cierra la edición abierta y limpia el compositor")
    @MainActor
    func ramificarCierraEdicion() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let almacen = Self.almacenHarness(transporte: TransporteConTope(tope: nil), directorio: directorio)
        await almacen.cargar()
        await almacen.elegirHarness(.omp)
        almacen.modelo = "qwen3.5-0.8b"
        almacen.texto = "Primera"
        await almacen.enviar()
        almacen.texto = "Segunda"
        await almacen.enviar()

        let conversacion = try #require(almacen.conversacionActiva)
        let primera = try #require(conversacion.mensajes.first { $0.rol == .usuario })
        let ultima = try #require(conversacion.mensajes.last { $0.rol == .usuario })
        almacen.iniciarEdicion(ultima.id)
        #expect(almacen.mensajeEnEdicion == ultima.id)

        #expect(almacen.ramificar(desde: primera.id))
        #expect(almacen.mensajeEnEdicion == nil)
        #expect(almacen.texto.isEmpty)
    }

    @Test("La búsqueda encuentra una conversación por el texto de un documento adjunto")
    @MainActor
    func busquedaIncluyeDocumentos() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let repositorio = DirectorioConversacionesVLM(directorio: directorio.appendingPathComponent("conversaciones", isDirectory: true))
        var conversacion = ConversacionVLM(modelo: "qwen3.5-0.8b", razonamiento: .off, harness: nil)
        conversacion.titulo = "Revisión"
        conversacion.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: "Revisa el anexo",
                                   documentos: [AdjuntoDocumentoConversacionVLM(nombre: "contrato.txt", tipo: .texto,
                                                                                contenido: "cláusula novena de rescisión")])
        ]
        try repositorio.guardar(conversacion)
        let almacen = AlmacenChatVLM(
            repositorio: repositorio,
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(directorio: directorio.appendingPathComponent("biblioteca", isDirectory: true))
        )
        await almacen.cargar()

        almacen.busquedaConversaciones = "rescisión"
        #expect(almacen.conversacionesFiltradas.map(\.id) == [conversacion.id])
        almacen.busquedaConversaciones = "contrato.txt"
        #expect(almacen.conversacionesFiltradas.map(\.id) == [conversacion.id])
        almacen.busquedaConversaciones = "inexistente"
        #expect(almacen.conversacionesFiltradas.isEmpty)
    }

    @Test("El servicio publica su máximo de tokens y el campo es opcional")
    func estadoServicioLeeMaxTokens() throws {
        let con = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(
            #"{"estado":"activo","modelos":[],"max_tokens":2048}"#.utf8))
        #expect(con.maxTokens == 2_048)
        let sin = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(
            #"{"estado":"parado","modelos":[]}"#.utf8))
        #expect(sin.maxTokens == nil)
        let cero = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(
            #"{"estado":"activo","modelos":[],"max_tokens":0}"#.utf8))
        #expect(cero.maxTokens == nil)
    }

    @Test("El error del servicio explica qué hacer y conserva el detalle técnico")
    func mensajeDeErrorDelServicio() {
        let modelo = TransporteModeloDirectoVLM.mensajeErrorServicio(codigo: "modelo",
                                                                     mensaje: "el modelo falló (TypeError)")
        #expect(modelo.hasPrefix("El modelo no pudo generar la respuesta."))
        #expect(modelo.contains("Detalle técnico: el modelo falló (TypeError)"))

        let limites = TransporteModeloDirectoVLM.mensajeErrorServicio(codigo: "entrada",
                                                                      mensaje: "max_tokens: 1..2048")
        #expect(limites.contains("Baja el límite de tokens en Ajustes"))

        let otro = TransporteModeloDirectoVLM.mensajeErrorServicio(codigo: nil, mensaje: "sin causa conocida")
        #expect(otro == "sin causa conocida")
    }

    @Test("Al cambiar de conversación los ajustes mostrados son siempre los guardados de la activa")
    @MainActor
    func ajustesSiguenALaConversacionActiva() async throws {
        let directorio = Self.directorioTemporal()
        defer { try? FileManager.default.removeItem(at: directorio) }
        let repositorio = DirectorioConversacionesVLM(directorio: directorio.appendingPathComponent("conversaciones", isDirectory: true))
        var a = ConversacionVLM(modelo: "qwen3.5-0.8b", razonamiento: .off, harness: nil)
        a.titulo = "Chat A"
        a.ajustesChat = AjustesConversacionChatVLM(systemPrompt: "A", temperature: 0.4, topP: 0.95, maxTokens: 3_072)
        a.mensajes = [MensajeConversacionVLM(rol: .usuario, texto: "hola A")]
        var b = ConversacionVLM(modelo: "qwen3.5-0.8b", razonamiento: .off, harness: nil)
        b.titulo = "Chat B"
        b.ajustesChat = AjustesConversacionChatVLM(systemPrompt: "B", temperature: 0.9, topP: 0.5, maxTokens: 1_024)
        b.mensajes = [MensajeConversacionVLM(rol: .usuario, texto: "hola B")]
        var heredada = ConversacionVLM(modelo: "qwen3.5-0.8b", razonamiento: .off, harness: nil)
        heredada.titulo = "Chat heredado"
        heredada.ajustesChat = nil
        heredada.mensajes = [MensajeConversacionVLM(rol: .usuario, texto: "hola")]
        try repositorio.guardar(a)
        try repositorio.guardar(b)
        try repositorio.guardar(heredada)

        let almacen = AlmacenChatVLM(
            repositorio: repositorio,
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(directorio: directorio.appendingPathComponent("biblioteca", isDirectory: true))
        )
        await almacen.cargar()

        almacen.abrir(a.id)
        #expect(almacen.ajustesChatActuales.systemPrompt == "A")
        #expect(almacen.ajustesChatActuales.temperature == 0.4)
        #expect(almacen.ajustesChatActuales.maxTokens == 3_072)

        almacen.abrir(b.id)
        #expect(almacen.ajustesChatActuales.systemPrompt == "B")
        #expect(almacen.ajustesChatActuales.temperature == 0.9)
        #expect(almacen.ajustesChatActuales.topP == 0.5)
        #expect(almacen.ajustesChatActuales.maxTokens == 1_024)

        almacen.abrir(a.id)
        #expect(almacen.ajustesChatActuales.temperature == 0.4)
        #expect(almacen.ajustesChatActuales.maxTokens == 3_072)

        almacen.abrir(heredada.id)
        #expect(almacen.ajustesChatActuales.systemPrompt.isEmpty)
        #expect(almacen.ajustesChatActuales.temperature == 0.7)
        #expect(almacen.ajustesChatActuales.maxTokens == 4_096)
    }
}
