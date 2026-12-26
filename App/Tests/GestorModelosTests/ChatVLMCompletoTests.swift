//
//  ChatVLMCompletoTests.swift — chat completo: métricas por respuesta, Markdown,
//  resaltado, regeneración, detención y anuncios de estado
//
//  Las expectativas salen de valores escritos a mano (contrato del servicio,
//  texto de la interfaz), no de la misma lógica que se prueba.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

/// Transporte de prueba: una respuesta fija con sus cifras, sin red ni modelo.
private final class ClienteFlujoFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private let estado: EstadoServicioVLM

    init() throws {
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}
        """#.utf8))
    }

    func estadoServicio() async throws -> EstadoServicioVLM { estado }
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { estado }
    func pararServicio() async throws -> EstadoServicioVLM { estado }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Completa"))
            continuacion.yield(.metricas(MetricasRespuestaVLM(tokensEntrada: 1200, tokensSalida: 2, prefillTokS: 412.7,
                                                              decodeTokS: 38.2, memoriaModeloGib: 5.1)))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)))
            continuacion.finish()
        }
    }

    func detener() async {}
}

/// Respuesta que emite un trozo con sus cifras y espera hasta que la detengan.
private final class ClienteDeteniblesFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private let estado: EstadoServicioVLM
    private let cancelado = Mutex(false)
    private let esperando = Mutex(false)

    var estaEsperando: Bool { esperando.withLock { $0 } }

    init() throws {
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}
        """#.utf8))
    }

    func estadoServicio() async throws -> EstadoServicioVLM { estado }
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { estado }
    func pararServicio() async throws -> EstadoServicioVLM { estado }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            let trabajo = Task {
                do {
                    continuacion.yield(.texto("Parte"))
                    continuacion.yield(.metricas(MetricasRespuestaVLM(decodeTokS: 38.2)))
                    self.esperando.withLock { $0 = true }
                    _ = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(120)) { self.cancelado.withLock { $0 } }
                    if self.cancelado.withLock({ $0 }) { throw CancellationError() }
                    continuacion.finish()
                } catch {
                    continuacion.finish(throwing: error)
                }
            }
            continuacion.onTermination = { _ in trabajo.cancel() }
        }
    }

    func detener() async { cancelado.withLock { $0 = true } }
}

/// Respuesta que falla con un error del servicio.
private final class ClienteFallaFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private let estado: EstadoServicioVLM

    init() throws {
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(#"""
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"inkling-2-mini","guarda_contenido":false}
        """#.utf8))
    }

    func estadoServicio() async throws -> EstadoServicioVLM { estado }
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM { estado }
    func pararServicio() async throws -> EstadoServicioVLM { estado }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            continuacion.yield(.error("El servicio no respondió."))
            continuacion.finish()
        }
    }

    func detener() async {}
}

/// Transporte sin servicio local: solo responde. El almacén no le exige arrancar nada.
private final class ClienteSinServicioFalso: TransporteChat, @unchecked Sendable {
    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Hola"))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)))
            continuacion.finish()
        }
    }

    func detener() async {}
}

@Suite("Chat completo — métricas, Markdown y regeneración", .estadoDePruebaPropio)
struct ChatVLMCompletoTests {
    @Test("Las cifras del motor se decodifican; una cifra que el motor no da queda sin valor")
    func metricasDelServicio() throws {
        let respuesta = try JSONDecoder().decode(RespuestaChatVLM.self, from: Data(#"""
        {"version_contrato":0,"estado":"ok","respuesta":"Hola","razonamiento":null,"truncado":false,
         "guarda_contenido":false,"error":null,
         "metricas":{"tokens":312,"tok_s":38.2,"prefill_tok_s":412.7,"prompt_tokens":1200,"generacion_s":8.4,
                     "memoria_modelo_gib":5.1,"pico_gib":1.6}}
        """#.utf8))
        let metricas = try #require(respuesta.metricas)
        #expect(metricas.tokensSalida == 312)
        #expect(metricas.decodeTokS == 38.2)
        #expect(metricas.prefillTokS == 412.7)
        #expect(metricas.tokensEntrada == 1200)
        #expect(metricas.memoriaModeloGib == 5.1)
        #expect(metricas.memoriaPicoGib == 1.6)
        #expect(metricas.primerTokenS == nil)
    }

    @Test("Un mensaje guardado antes de las métricas sigue leyéndose sin ellas ni marca de detención")
    func mensajeAnteriorSinMetricas() throws {
        let codificado = try JSONEncoder().encode(MensajeConversacionVLM(rol: .modelo, texto: "Hola"))
        var objeto = try #require(JSONSerialization.jsonObject(with: codificado) as? [String: Any])
        objeto.removeValue(forKey: "metricas")
        objeto.removeValue(forKey: "detenido")
        let sinMetricas = try JSONSerialization.data(withJSONObject: objeto)
        let mensaje = try JSONDecoder().decode(MensajeConversacionVLM.self, from: sinMetricas)
        #expect(mensaje.texto == "Hola")
        #expect(mensaje.metricas == nil)
        #expect(mensaje.detenido == false)
    }

    @Test("Las siete cifras tienen un lugar fijo y el dato ausente se identifica con «sin dato»")
    func filasDeMetricas() {
        let metricas = MetricasRespuestaVLM(primerTokenS: 0.42, tokensEntrada: 1200, tokensSalida: 312,
                                            prefillTokS: 412.7, decodeTokS: 38.2, memoriaModeloGib: 5.1,
                                            memoriaPicoGib: 1.6)
        let filas = FilasMetricasChatVLM.filas(metricas)
        #expect(filas.map(\.etiqueta) == ["Primera respuesta", "Velocidad de entrada (tok/s)", "Velocidad de salida (tok/s)", "Tokens de entrada",
                                          "Tokens de salida", "Memoria del modelo", "Memoria pico"])
        #expect(filas.map(\.valor) == ["0,42 s", "412,7 tok/s", "38,2 tok/s", "1200 tokens", "312 tokens",
                                       "5,1 GB", "1,6 GB"])
        #expect(FilasMetricasChatVLM.descripcionAccesible(filas).contains("Velocidad de entrada (tok/s): 412,7 tok/s"))
        #expect(FilasMetricasChatVLM.muestranEn(harness: .omp))
    }

    @Test("Las cifras del motor que faltan se muestran como «sin dato»")
    func cifrasMedidasYSinMedir() {
        let metricas = MetricasRespuestaVLM(decodeTokS: 38.2)
        #expect(FilasMetricasChatVLM.medidas(metricas).map(\.etiqueta) == ["Velocidad de salida (tok/s)"])
        #expect(FilasMetricasChatVLM.sinMedir(metricas) == [
            "Primera respuesta", "Velocidad de entrada (tok/s)", "Tokens de entrada", "Tokens de salida", "Memoria del modelo", "Memoria pico",
        ])
        #expect(FilasMetricasChatVLM.filas(metricas).map(\.valor)
                == ["sin dato", "sin dato", "38,2 tok/s", "sin dato", "sin dato", "sin dato", "sin dato"])
    }

    @Test("Sin métricas, todas las filas dicen «sin dato» y se mantienen visibles para OMP")
    func sinMetricasTodoNoMedido() {
        let filas = FilasMetricasChatVLM.filas(nil)
        #expect(filas.allSatisfy { $0.valor == "sin dato" })
        #expect(FilasMetricasChatVLM.medidas(nil).isEmpty)
        #expect(FilasMetricasChatVLM.muestranEn(harness: .omp))
    }

    @Test("El analizador reconoce tablas GFM y la alineación declarada")
    func tablaMarkdown() {
        #expect(AnalizadorMarkdownChatVLM.bloques("""
        | Métrica | Valor |
        |:--------|------:|
        | TTFT | 0,42 s |
        | Salida | sin dato |
        | Texto | Leer \\| probar |
        """) == [
            .tabla(encabezados: ["Métrica", "Valor"],
                   alineaciones: [.izquierda, .derecha],
                   filas: [["TTFT", "0,42 s"], ["Salida", "sin dato"], ["Texto", "Leer | probar"]]),
        ])
    }

    @Test("TTFT empieza con el primer fragmento no vacío")
    func ttftIgnoraFragmentosVacios() {
        var medidor = MedidorRespuestaChatVLM(comienzo: 10)
        medidor.registrar(.texto(""), en: 12)
        #expect(medidor.metricas.primerTokenS == nil)
        medidor.registrar(.razonamiento("motivo"), en: 13)
        #expect(medidor.metricas.primerTokenS == 3)
    }

    @Test("el cliente calcula tok/s con el uso del gateway y lo identifica como cálculo de Brida")
    func tokSPorBrida() throws {
        var medidor = MedidorRespuestaChatVLM(comienzo: 100)
        medidor.registrar(.texto("Respuesta"), en: 100.5)
        medidor.registrar(.metricas(MetricasRespuestaVLM(tokensEntrada: 120, tokensSalida: 80)), en: 101)
        medidor.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)), en: 102.5)

        let metricas = medidor.metricas
        #expect(metricas.tokensEntrada == 120)
        #expect(metricas.tokensSalida == 80)
        #expect(metricas.decodeTokS == 40)
        #expect(metricas.decodeTokSCalculado == true)
        #expect(metricas.primerTokenS == 0.5)
        let fila = try #require(FilasMetricasChatVLM.filas(metricas).first { $0.etiqueta.contains("Velocidad de salida") })
        #expect(fila.etiqueta == "Velocidad de salida (tok/s) · calculado por Brida")
        #expect(fila.valor == "40 tok/s")
    }

    @MainActor
    @Test("Editar el último mensaje sustituye ese turno y regenera sin conservar la respuesta antigua")
    func editarUltimoMensaje() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-edicion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repositorio = DirectorioConversacionesVLM(directorio: raiz)
        let usuario = MensajeConversacionVLM(rol: .usuario, texto: "Texto anterior")
        let conversacion = ConversacionVLM(modelo: "inkling-2-mini", mensajes: [
            usuario,
            MensajeConversacionVLM(rol: .modelo, texto: "Respuesta anterior"),
        ])
        try repositorio.guardar(conversacion)
        let chat = AlmacenChatVLM(transporte: try ClienteFlujoFalso(), repositorio: repositorio)
        await chat.cargar()
        chat.abrir(conversacion.id)
        chat.texto = "Borrador previo"
        chat.iniciarEdicion(usuario.id)
        #expect(chat.texto == "Texto anterior")
        chat.cancelarEdicion()
        #expect(chat.texto == "Borrador previo")

        chat.iniciarEdicion(usuario.id)
        chat.texto = "Texto corregido"
        await chat.enviar()
        let mensajes = try #require(chat.conversacionActiva?.mensajes)
        #expect(mensajes.map(\.rol) == [.usuario, .modelo])
        #expect(mensajes.map(\.texto) == ["Texto corregido", "Completa"])
    }

    @Test("El analizador separa párrafos, encabezados, listas, citas y bloques de código")
    func bloquesMarkdown() {
        let texto = """
        # Plan

        Primer párrafo
        con dos líneas.

        - uno
        - dos

        1. primero
        2. segundo

        > nota

        ```swift
        let a = 1

        let b = 2
        ```
        """
        #expect(AnalizadorMarkdownChatVLM.bloques(texto) == [
            .encabezado(nivel: 1, texto: "Plan"),
            .parrafo("Primer párrafo\ncon dos líneas."),
            .lista(.init(["uno", "dos"])),
            .lista(.init(inicio: 1, ["primero", "segundo"])),
            .cita([.parrafo("nota")]),
            .codigo(lenguaje: "swift", contenido: "let a = 1\n\nlet b = 2"),
        ])
    }

    @Test("Un bloque sin cerrar mientras llega el texto se muestra como código hasta el final")
    func bloqueSinCerrarEnStreaming() {
        #expect(AnalizadorMarkdownChatVLM.bloques("Antes\n```py\nprint(1)") == [
            .parrafo("Antes"),
            .codigo(lenguaje: "py", contenido: "print(1)"),
        ])
    }

    @Test("El código sin cercar y con sangría se muestra como bloque y conserva sus sangrías")
    func codigoSinCercarConSangria() {
        #expect(AnalizadorMarkdownChatVLM.bloques("Así:\n\n    def suma(a, b):\n        return a + b\n\nFin") == [
            .parrafo("Así:"),
            .codigo(lenguaje: nil, contenido: "def suma(a, b):\n    return a + b"),
            .parrafo("Fin"),
        ])
    }

    @Test("El código copiado conserva sus sangrías y tabulaciones")
    func codigoConservaSangrias() {
        let bloques = AnalizadorMarkdownChatVLM.bloques("```\n  x\n\ty\n```")
        #expect(bloques == [.codigo(lenguaje: nil, contenido: "  x\n\ty")])
    }

    @Test("El texto en línea conserva negrita y código sin los símbolos de formato")
    func textoEnLinea() {
        let texto = TextoInlineChatVLM.atribuido("**negrita** y `codigo`")
        #expect(String(texto.characters) == "negrita y codigo")
    }

    @Test("Cada cambio de estado relevante se anuncia con su texto; la carga inicial no anuncia nada")
    func anunciosDeEstado() {
        #expect(AnunciosChatVLM.texto(anterior: .listo, actual: .enviando) == "Generando respuesta")
        #expect(AnunciosChatVLM.texto(anterior: .enviando, actual: .listo) == "Respuesta lista")
        #expect(AnunciosChatVLM.texto(anterior: .cargando, actual: .listo) == nil)
        #expect(AnunciosChatVLM.texto(anterior: .enviando, actual: .detenido)
                == "Respuesta detenida. Se conserva lo que el modelo había escrito.")
        #expect(AnunciosChatVLM.texto(anterior: .enviando, actual: .error("No respondió el servicio VLM local."))
                == "Error: No respondió el servicio VLM local.")
        #expect(AnunciosChatVLM.texto(anterior: .enviando, actual: .truncado)
                == "La respuesta alcanzó el límite de tokens.")
    }

    @MainActor
    @Test("Cada respuesta guarda sus métricas: primer token medido y cifras del motor")
    func metricasPorRespuesta() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-metricas-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let chat = AlmacenChatVLM(transporte: try ClienteFlujoFalso(),
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        chat.texto = "Di azul"
        await chat.enviar()
        let metricas = try #require(chat.conversacionActiva?.mensajes.last?.metricas)
        #expect(metricas.primerTokenS != nil)
        #expect(metricas.decodeTokS == 38.2)
        #expect(metricas.prefillTokS == 412.7)
        #expect(metricas.memoriaModeloGib == 5.1)
    }

    @MainActor
    @Test("Regenerar sustituye la última respuesta sin duplicar el historial")
    func regenerarSustituye() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-regenerar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteFlujoFalso()
        let repositorio = DirectorioConversacionesVLM(directorio: raiz)
        var conversacion = ConversacionVLM(titulo: "Prueba", modelo: "inkling-2-mini")
        conversacion.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: "¿Qué ves?"),
            MensajeConversacionVLM(rol: .modelo, texto: "Respuesta vieja"),
        ]
        try repositorio.guardar(conversacion)
        let chat = AlmacenChatVLM(transporte: cliente, repositorio: repositorio)
        await chat.cargar()
        chat.abrir(conversacion.id)
        await chat.regenerar()
        #expect(chat.conversacionActiva?.mensajes.map(\.texto) == ["¿Qué ves?", "Completa"])
        let guardada = try #require(try repositorio.cargar().first { $0.id == conversacion.id })
        #expect(guardada.mensajes.map(\.texto) == ["¿Qué ves?", "Completa"])
    }

    @MainActor
    @Test("Si la nueva respuesta falla, la anterior sigue guardada y visible")
    func regenerarFallidaConservaAnterior() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-regenerar-fallo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repositorio = DirectorioConversacionesVLM(directorio: raiz)
        var conversacion = ConversacionVLM(titulo: "Prueba", modelo: "inkling-2-mini")
        conversacion.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: "¿Qué ves?"),
            MensajeConversacionVLM(rol: .modelo, texto: "Respuesta vieja"),
        ]
        try repositorio.guardar(conversacion)
        let chat = AlmacenChatVLM(transporte: try ClienteFallaFalso(), repositorio: repositorio)
        await chat.cargar()
        chat.abrir(conversacion.id)
        await chat.regenerar()
        #expect(chat.conversacionActiva?.mensajes.map(\.texto) == ["¿Qué ves?", "Respuesta vieja"])
        let guardada = try #require(try repositorio.cargar().first { $0.id == conversacion.id })
        #expect(guardada.mensajes.map(\.texto) == ["¿Qué ves?", "Respuesta vieja"])
    }

    @MainActor
    @Test("Regenerar no hace nada si el último mensaje es del usuario")
    func regenerarSinRespuestaNoHaceNada() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-regenerar-nada-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repositorio = DirectorioConversacionesVLM(directorio: raiz)
        var conversacion = ConversacionVLM(titulo: "Prueba", modelo: "inkling-2-mini")
        conversacion.mensajes = [MensajeConversacionVLM(rol: .usuario, texto: "¿Qué ves?")]
        try repositorio.guardar(conversacion)
        let chat = AlmacenChatVLM(transporte: try ClienteFlujoFalso(), repositorio: repositorio)
        await chat.cargar()
        chat.abrir(conversacion.id)
        await chat.regenerar()
        #expect(chat.conversacionActiva?.mensajes.map(\.texto) == ["¿Qué ves?"])
    }

    @MainActor
    @Test("Detener conserva las cifras ya medidas y marca la respuesta como detenida, no como truncada")
    func detenerConservaMedidas() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-detener-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteDeteniblesFalso()
        var controlesParados = 0
        let chat = AlmacenChatVLM(transporte: cliente, repositorio: DirectorioConversacionesVLM(directorio: raiz),
                                  pararControlMac: { controlesParados += 1 })
        await chat.cargar()
        chat.texto = "Escribe largo"
        let tarea = Task { await chat.enviar() }
        _ = await esperarConPlazo(cada: .milliseconds(10)) { cliente.estaEsperando }
        await chat.detener()
        await tarea.value
        let ultimo = try #require(chat.conversacionActiva?.mensajes.last)
        #expect(ultimo.texto == "Parte")
        #expect(ultimo.detenido)
        #expect(!ultimo.truncado)
        #expect(ultimo.metricas?.decodeTokS == 38.2)
        #expect(ultimo.metricas?.primerTokenS != nil)
        #expect(chat.estado == .detenido)
        #expect(controlesParados == 1, "detener también corta lo que se estuviera haciendo en otra app")
        await chat.cerrarSesion()
        #expect(controlesParados == 2)
    }

    @Test("El primer token se mide desde el primer evento de texto o razonamiento; las cifras del motor se conservan")
    func medidorDesdeEventos() throws {
        var medidor = MedidorRespuestaChatVLM(comienzo: 100)
        medidor.registrar(.razonamiento("Pienso"), en: 100.3)
        medidor.registrar(.texto("Hola"), en: 101.5)
        medidor.registrar(.metricas(MetricasRespuestaVLM(tokensEntrada: 1200, tokensSalida: 3, prefillTokS: 412.7,
                                                         decodeTokS: 38.2, memoriaModeloGib: 5.1)), en: 102)
        medidor.registrar(.fin(FinRespuestaChatVLM(texto: "Hola", razonamiento: "Pienso",
                                                   truncado: false, modelo: nil)), en: 102)
        let ttft = try #require(medidor.metricas.primerTokenS)
        #expect(abs(ttft - 0.3) < 0.000_001)
        #expect(medidor.metricas.tokensEntrada == 1200)
        #expect(medidor.metricas.prefillTokS == 412.7)
        #expect(medidor.metricas.decodeTokS == 38.2)
        #expect(medidor.metricas.decodeTokSCalculado != true)
    }

    @Test("Sin fragmento visible, se conserva el TTFT que publica el motor")
    func medidorSinTokens() {
        var medidor = MedidorRespuestaChatVLM(comienzo: 100)
        medidor.registrar(.metricas(MetricasRespuestaVLM(primerTokenS: 0.7, decodeTokS: 38.2)), en: 101)
        #expect(medidor.metricas.primerTokenS == 0.7)
        #expect(medidor.metricas.decodeTokS == 38.2)
    }

    @Test("Sin modelo elegido el envío se rechaza antes de tocar el servicio ni guardar nada")
    @MainActor
    func sinModeloNoEnvia() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-sin-modelo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let chat = AlmacenChatVLM(transporte: try ClienteFallaFalso(),
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        chat.texto = "¿Qué ves?"
        await chat.enviar()
        #expect(chat.estado == .error("Elige un modelo antes de enviar."))
        #expect(chat.conversacionActiva == nil)
        #expect(chat.servicio == nil)
    }

    @Test("Un transporte sin servicio local responde igual: el almacén no le exige arrancar nada")
    @MainActor
    func transporteSinServicioResponde() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-sin-servicio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let chat = AlmacenChatVLM(transporte: ClienteSinServicioFalso(),
                                  repositorio: DirectorioConversacionesVLM(directorio: raiz))
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Hola"
        await chat.enviar()
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Hola")
        #expect(chat.servicio == nil)
    }
}
