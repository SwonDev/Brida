// El modelo seleccionado se carga solo y contesta al primer mensaje.
//
// Cada prueba verifica un comportamiento observable del turno completo del asistente con el
// servicio local parado (arranque en frío): el modelo elegido se autocarga sin pasos manuales
// previos, el mensaje queda registrado (nunca se pierde), la carga es visible en el propio
// hilo, la respuesta llega y persiste, un fallo de carga reporta el motivo del servicio con
// «Reintentar» accionable, y un fallo de inferencia deja el prompt intacto para recuperarlo.
//
// El fixture simula el servicio real (vivo, solo lectura): arranca parado con dos modelos y
// `guarda_contenido == false` (el token de loopback es necesario pero no decide la confianza;
// lo decide esa bandera). Los estados replican la forma de `_salida` del backend
// (`vlm_servicio.py`), incluidos los de error. Cero residuos: conversaciones y biblioteca en
// carpetas temporales.

import Foundation
import GestorModelosCore
import Synchronization
import Testing

@testable import GestorModelos

/// El objeto error del contrato del servicio (`error: {codigo, mensaje}`): la forma con que el
/// backend informa un fallo, tanto en la carga del modelo como en la inferencia.
private struct FalloServicioFixture: Sendable {
    let codigo: String
    let mensaje: String
}

/// Compuerta de prueba: sostiene la carga del modelo hasta recibir permiso para terminarla.
/// Sostenerla mantiene el estado «cargando» observable. La prueba sondea el estado que fija
/// `enviar()` (mensaje registrado + `.iniciando`), no la señal de la compuerta, para no depender
/// de cuánto tarda la tarea interna de carga en obtener su turno en el actor principal bajo la
/// suite completa.
private actor CompuertaCarga {
    private var finAutorizado = false

    /// Llamado por el fixture cuando la carga arranca: sostiene hasta el permiso de fin.
    func cargar() async {
        while !finAutorizado {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Autoriza el fin de la carga.
    func autorizarFin() {
        finAutorizado = true
    }
}

/// Fixture del servicio VLM que arranca PARADO, como el servicio real tras un reinicio:
/// la primera acción de carga del usuario parte de aquí. `iniciarServicio` deja el servicio
/// activo sirviendo el modelo pedido; `errorPrimeraCarga` hace que la primera carga falle con
/// el error tal como lo devuelve el backend (`estado: "parado"` + `error.{codigo,mensaje}`) y
/// las siguientes succeedan; `errorPrimeraInferencia` hace fallar la primera inferencia con ese
/// mismo objeto error y las siguientes responden bien; `compuerta` permite congelar la carga
/// para observar el estado visible mientras dura.
private final class ServicioParadoFixture: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    private struct Operaciones {
        var inicios = 0
        var paradas = 0
        var envios = 0
        var estadoServicio: EstadoServicioVLM?
    }

    private let operaciones: Mutex<Operaciones>
    private let modelos: [[String: Any]]
    /// Error de carga para la primera `iniciarServicio` (después el servicio carga bien).
    var errorPrimeraCarga: FalloServicioFixture?
    /// Error de inferencia para la primera llamada a `responder` (las siguientes responden bien),
    /// con la forma del objeto error del backend (`error: {codigo, mensaje}`).
    var errorPrimeraInferencia: FalloServicioFixture?
    /// Compuerta opcional: si está, cada carga espera su permiso (para observar la carga en curso).
    private(set) var compuerta: CompuertaCarga?

    init(modelos: [[String: Any]]) {
        self.modelos = modelos
        operaciones = Mutex(Operaciones(estadoServicio: try! Self.estado(modelos: modelos, estado: "parado")))
    }

    /// Replica la forma de `_salida` del backend: siempre lleva `modelos` y `guarda_contenido`.
    private static func estado(modelos: [[String: Any]], estado: String,
                               modeloServido: String? = nil, fallo: FalloServicioFixture? = nil) throws -> EstadoServicioVLM {
        var objeto: [String: Any] = [
            "version_contrato": 1,
            "estado": estado,
            "url": "http://127.0.0.1:8765/v1/chat",
            "cabecera_token": "X-Gestor-Token",
            "token": "fixture-solo-pruebas",
            "modelos": modelos,
            "guarda_contenido": false,
        ]
        if let modeloServido { objeto["modelo"] = modeloServido }
        if let fallo { objeto["error"] = ["codigo": fallo.codigo, "mensaje": fallo.mensaje] }
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
    }

    private func estadoParado() throws -> EstadoServicioVLM {
        try Self.estado(modelos: modelos, estado: "parado")
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        try operaciones.withLock { try $0.estadoServicio ?? estadoParado() }
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        await compuerta?.cargar()
        let primerIntento = operaciones.withLock { $0.inicios == 0 }
        let fallo = primerIntento ? errorPrimeraCarga : nil
        if let fallo {
            // Primer intento: el servicio rechaza la carga con su motivo real.
            let estado = try Self.estado(modelos: modelos, estado: "parado", fallo: fallo)
            operaciones.withLock { $0.inicios += 1; $0.estadoServicio = estado }
            return estado
        }
        let estado = try Self.estado(modelos: modelos, estado: "activo", modeloServido: modelo)
        operaciones.withLock { $0.inicios += 1; $0.estadoServicio = estado }
        return estado
    }

    func pararServicio() async throws -> EstadoServicioVLM {
        operaciones.withLock {
            $0.paradas += 1
            $0.estadoServicio = nil
        }
        return try estadoParado()
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            Task {
                let numeroEnvio = operaciones.withLock { $0.envios += 1; return $0.envios }
                if numeroEnvio == 1, let fallo = errorPrimeraInferencia {
                    // Primera inferencia: el turno termina con el objeto error {codigo, mensaje}
                    // del servicio, entregado a `responder` igual que lo haría el transporte real
                    // al recibir un `event: error` (TransporteModeloDirectoVLM.swift:133).
                    continuacion.finish(throwing: ErrorChatVLM.detalle(
                        TransporteModeloDirectoVLM.mensajeErrorServicio(codigo: fallo.codigo,
                                                                        mensaje: fallo.mensaje)))
                    return
                }
                continuacion.yield(.texto("Respuesta de fixture"))
                continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil,
                                                             truncado: false, modelo: nil)))
                continuacion.finish()
            }
        }
    }

    func detener() async {}

    func conteoInicios() -> Int { operaciones.withLock { $0.inicios } }
    func conteoParadas() -> Int { operaciones.withLock { $0.paradas } }
    func conteoEnvios() -> Int { operaciones.withLock { $0.envios } }

    /// Coloca la compuerta ANTES del primer envío.
    func usarCompuerta(_ compuerta: CompuertaCarga) {
        self.compuerta = compuerta
    }
}

@MainActor
private struct AsistenteAuto01Fixture {
    let chat: AlmacenChatVLM
    let servicio: ServicioParadoFixture
    let raiz: URL

    init(con compuerta: CompuertaCarga? = nil, errorPrimeraCarga: FalloServicioFixture? = nil,
         errorPrimeraInferencia: FalloServicioFixture? = nil) async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("asistente-auto-01-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let servicio = ServicioParadoFixture(modelos: [
            ["id": "inkling-2-mini", "nombre": "Inkling 2 Mini", "pico_gib": 18.2],
            ["id": "qwen3.5-0.8b", "nombre": "Qwen 3.5 0.8B", "pico_gib": 2.4],
        ])
        if let compuerta { servicio.usarCompuerta(compuerta) }
        servicio.errorPrimeraCarga = errorPrimeraCarga
        servicio.errorPrimeraInferencia = errorPrimeraInferencia
        let chat = AlmacenChatVLM(
            transporte: servicio,
            repositorio: DirectorioConversacionesVLM(directorio: raiz),
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(
                directorio: raiz.appendingPathComponent("biblioteca", isDirectory: true)))
        await chat.cargar()
        self.chat = chat
        self.servicio = servicio
        self.raiz = raiz
    }

    func limpiar() { try? FileManager.default.removeItem(at: raiz) }
}

@Suite(.estadoDePruebaPropio)
struct AsistenteAuto01Tests {
    @Test("El primer prompt autocarga el modelo sin confirmación previa")
    func primerPromptAutocarga() async throws {
        let fixture = try await AsistenteAuto01Fixture()
        defer { fixture.limpiar() }
        let chat = fixture.chat
        chat.modelo = "inkling-2-mini"
        chat.texto = "¿Qué ves?"
        await chat.enviar()

        // El modelo se autocargó y funcionó: un único arranque, sin parada, sin diálogo pendiente.
        #expect(fixture.servicio.conteoInicios() == 1)
        #expect(fixture.servicio.conteoParadas() == 0)
        #expect(fixture.servicio.conteoEnvios() == 1)
        #expect(chat.confirmacionServicioPendiente == nil)
        #expect(chat.estado == .listo)
        let mensajes = try #require(chat.conversacionActiva).mensajes
        #expect(mensajes.count == 2)
        #expect(mensajes.first?.rol == .usuario)
        #expect(mensajes.first?.texto == "¿Qué ves?")
        #expect(mensajes.last?.rol == .modelo)
        #expect(mensajes.last?.texto == "Respuesta de fixture")
        #expect(chat.texto.isEmpty)
    }

    @Test("La carga es visible en el propio hilo mientras dura")
    func cargaVisibleMientrasDura() async throws {
        let compuerta = CompuertaCarga()
        let fixture = try await AsistenteAuto01Fixture(con: compuerta)
        defer { fixture.limpiar() }
        let chat = fixture.chat
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "Resume la imagen"

        let tareaEnvio = Task { await chat.enviar() }
        // La compuerta sostiene la carga, así que el estado «cargando» persiste hasta
        // `autorizarFin`. Espero el estado que `enviar()` fija de forma síncrona (mensaje
        // registrado + `.iniciando`) en vez de la señal de la compuerta: la tarea interna de
        // carga puede tardar en obtener su turno en el actor principal bajo la suite completa,
        // pero el estado visible ya quedó fijado por `enviar()`.
        let limite = Date().addingTimeInterval(90)
        while chat.conversacionActiva == nil && Date() < limite {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        // Durante la carga: mensaje registrado (no se pierde), estado «cargando» y sin diálogo.
        let conversacion = try #require(chat.conversacionActiva)
        #expect(conversacion.mensajes.last?.rol == .usuario)
        #expect(conversacion.mensajes.last?.texto == "Resume la imagen")
        #expect(chat.estado == .iniciando)
        #expect(chat.streaming)
        #expect(chat.confirmacionServicioPendiente == nil)

        await compuerta.autorizarFin()
        await tareaEnvio.value

        #expect(chat.estado == .listo)
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .modelo)
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Respuesta de fixture")
        #expect(fixture.servicio.conteoInicios() == 1)
    }

    @Test("La respuesta llega al hilo y persiste en disco")
    func respuestaLlegaYPersiste() async throws {
        let fixture = try await AsistenteAuto01Fixture()
        defer { fixture.limpiar() }
        let chat = fixture.chat
        chat.modelo = "inkling-2-mini"
        chat.texto = "Describe la pieza azul"
        await chat.enviar()

        let primera = try #require(chat.conversacionActiva)
        #expect(primera.mensajes.count == 2)
        #expect(primera.mensajes.last?.texto == "Respuesta de fixture")

        // Persistencia: al recargar el repositorio temporal, la respuesta sigue ahí.
        let reabierto = AlmacenChatVLM(
            transporte: fixture.servicio,
            repositorio: DirectorioConversacionesVLM(directorio: fixture.raiz),
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(
                directorio: fixture.raiz.appendingPathComponent("biblioteca", isDirectory: true)))
        await reabierto.cargar()
        reabierto.abrir(primera.id)
        let restaurada = try #require(reabierto.conversacionActiva)
        #expect(restaurada.mensajes.map(\.id) == primera.mensajes.map(\.id))
        #expect(restaurada.mensajes.last?.rol == .modelo)
    }

    @Test("Un fallo de carga reporta el motivo del servicio y deja «Reintentar» accionable")
    func falloDeCargaReportaMotivoYPermiteReintentar() async throws {
        let fixture = try await AsistenteAuto01Fixture(
            errorPrimeraCarga: FalloServicioFixture(codigo: "motor", mensaje: "mlx-vlm no está instalado"))
        defer { fixture.limpiar() }
        let chat = fixture.chat
        chat.modelo = "qwen3.5-0.8b"
        chat.texto = "¿Qué ves?"
        await chat.enviar()

        // Error accionable con el motivo real del servicio y el modelo, nunca un texto muerto.
        guard case .error(let aviso) = chat.estado else {
            Issue.record("Se esperaba un error de carga con motivo; estado: \(chat.estado)")
            return
        }
        let mensaje = aviso.texto
        #expect(mensaje.contains("mlx-vlm no está instalado"))
        #expect(mensaje.contains("Qwen 3.5 0.8B"))
        // El mensaje NO se pierde: queda registrado y «Reintentar» es posible.
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .usuario)
        #expect(!chat.streaming)
        #expect(chat.confirmacionServicioPendiente == nil)

        // Acción: sin tocar nada más, reintento y ahora la carga sale bien.
        await chat.reintentar()
        #expect(chat.estado == .listo)
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .modelo)
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Respuesta de fixture")
        #expect(fixture.servicio.conteoInicios() == 2)
    }

    @Test("Un fallo de inferencia reporta el motivo del servicio y «Reintentar» lo recupera")
    func falloDeInferenciaReportaMotivoYReintentarExito() async throws {
        let fixture = try await AsistenteAuto01Fixture(
            errorPrimeraInferencia: FalloServicioFixture(codigo: "modelo",
                                                         mensaje: "el ejecutor VLM agotó la memoria"))
        defer { fixture.limpiar() }
        let chat = fixture.chat
        chat.modelo = "inkling-2-mini"
        chat.texto = "¿Qué ves?"
        await chat.enviar()

        // La autocarga funcionó; quien falla es la inferencia. El error visible (el que muestra la
        // burbuja, VistaChatVLM.swift:537) lleva el motivo real del servicio y la guía de acción.
        guard case .error(let aviso) = chat.estado else {
            Issue.record("Se esperaba un error de inferencia con motivo; estado: \(chat.estado)")
            return
        }
        let mensaje = aviso.texto
        #expect(mensaje.contains("el ejecutor VLM agotó la memoria"))
        #expect(mensaje.contains("El modelo no pudo generar la respuesta"))
        #expect(!chat.streaming)
        // El prompt NO se pierde: queda como último mensaje del usuario, que es lo que hace
        // aparecer «Reintentar» en la burbuja de error (VistaChatVLM.swift:540-546).
        #expect(chat.conversacionActiva?.mensajes.last?.rol == .usuario)
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "¿Qué ves?")
        #expect(chat.confirmacionServicioPendiente == nil)
        // Una única carga (la del primer prompt) y un único intento de inferencia hasta ahora.
        #expect(fixture.servicio.conteoInicios() == 1)
        #expect(fixture.servicio.conteoEnvios() == 1)

        // Acción: «Reintentar» sin tocar nada más y el segundo intento tiene éxito.
        await chat.reintentar()
        #expect(chat.estado == .listo)
        let mensajes = try #require(chat.conversacionActiva).mensajes
        // Sin duplicados: el mismo prompt una sola vez y la respuesta que faltaba.
        #expect(mensajes.count == 2)
        #expect(mensajes.filter { $0.rol == .usuario }.count == 1)
        #expect(mensajes.last?.rol == .modelo)
        #expect(mensajes.last?.texto == "Respuesta de fixture")
        // Sin trabajo duplicado: exactamente dos envíos (el fallido y el bueno) y una única carga.
        #expect(fixture.servicio.conteoEnvios() == 2)
        #expect(fixture.servicio.conteoInicios() == 1)
        #expect(fixture.servicio.conteoParadas() == 0)
    }
}