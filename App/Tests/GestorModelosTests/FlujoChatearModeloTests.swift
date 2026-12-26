//
//  FlujoChatearModeloTests — la vía real: «Chatear», «Generar» y «Benchmark» en un clic desde
//  una ficha de Hugging Face.
//
//  Los almacenes son reales; solo son dobles el ejecutor de órdenes del backend
//  (sirve los fixtures reales, registra cada orden y simula la instalación) y el
//  transporte del servicio VLM. Ninguna prueba toca el Llavero, el disco del usuario ni la red.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

/// Respuesta real de `modelos-control benchmark-ejecutar` cuando la confirmación no lanza
/// ningún trabajo (salida copiada del CLI, sin datos del usuario).
nonisolated private let confirmacionSinTrabajoReal = """
{"version_contrato": 1, "job_id": null, "tipo": "benchmark", "estado": "fallido", \
"progreso": {"hechos": null, "total": null, "unidad": null}, \
"red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": "local: sin red ni coste de API"}, \
"lee_llavero": false, "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false}, \
"cancelable": false, \
"error": {"codigo": "confirmacion", "mensaje": "confirme la carga temporal del modelo y la medida antes de empezar"}}
"""

/// Ejecutor de órdenes del backend. Sirve los fixtures reales de planificación, ejecución,
/// medida, datos del Estudio, inventario y estado de los trabajos. Cada plan abre un trabajo
/// propio. `completarInstalacion` termina los trabajos abiertos y deja instalado lo descargado:
/// a partir de ahí las lecturas del Estudio y del inventario ya ven el modelo nuevo.
nonisolated private final class EjecutorFlujoFalso: EjecutorBackend, @unchecked Sendable {
    private enum SituacionJob: Sendable { case enCurso, cancelando, cancelado, completado, fallido }
    private struct Estado {
        var ordenes: [OrdenBackend] = []
        var jobs: [String: SituacionJob] = [:]
        /// Confirmación retenida antes de crear el trabajo; la prueba la libera.
        var retenerConfirmacion = false
        var puerta: CheckedContinuation<Void, Never>?
        var cancelacionLenta = false
        var rechazarCancelacion = false
        var medidas = 0
        var planes = 0
        var siguienteJob = 0
        var instalado = false
        var recursosGenerar = "estudio_recursos_reales.json"
        /// Recursos del Estudio ya modificados por la prueba; si existen, sustituyen al fixture.
        var recursosDatos: Data?
        /// Próximas consultas de estado de trabajo que fallan (corte transitorio del servicio local).
        var consultasTransitorias = 0
        /// Como el CLI real: un trabajo que termina en fallo sale con código 1 y su JSON trae `error`.
        var fallidoConSalidaUno = false
        /// La respuesta a «cancelar» es la del trabajo ya fallido, con salida 1 (carrera con un fallo terminal).
        var cancelarDevuelveFallido = false
    }

    private let estado = Mutex(Estado())
    private let confirmacionSinTrabajo: Bool

    init(confirmacionSinTrabajo: Bool = false) {
        self.confirmacionSinTrabajo = confirmacionSinTrabajo
    }

    var registradas: [OrdenBackend] { estado.withLock { $0.ordenes } }

    /// Ids de trabajo que el backend ha abierto para planes, en orden.
    var trabajosAbiertos: [String] { estado.withLock { $0.jobs.keys.sorted() } }

    /// Una cancelación queda «cancelando» hasta que el backend la confirma con `completarCancelacion()`.
    func fijarCancelacionLenta(_ lenta: Bool) {
        estado.withLock { $0.cancelacionLenta = lenta }
    }

    func rechazarCancelaciones(_ rechazar: Bool) {
        estado.withLock { $0.rechazarCancelacion = rechazar }
    }

    func completarCancelacion() {
        estado.withLock { e in
            for job in Array(e.jobs.keys) where e.jobs[job] == .cancelando { e.jobs[job] = .cancelado }
        }
    }

    /// Los trabajos en curso fallan en el backend, con su causa en el estado.
    func fallarTrabajos() {
        estado.withLock { e in
            for job in Array(e.jobs.keys) where e.jobs[job] == .enCurso { e.jobs[job] = .fallido }
        }
    }

    /// Los trabajos que fallen salen con código 1, como el CLI real.
    func fallarConSalidaUno() {
        estado.withLock { $0.fallidoConSalidaUno = true }
    }

    /// La respuesta a «cancelar» es la del trabajo que ya había fallado: JSON de fallo con código 1.
    func cancelarDevuelveTrabajoFallido() {
        estado.withLock { $0.cancelarDevuelveFallido = true }
    }

    /// Las próximas `n` consultas de estado de trabajo fallan; después vuelven a responder.
    func fallarConsultasTransitorias(_ n: Int) {
        estado.withLock { $0.consultasTransitorias = n }
    }

    /// La próxima confirmación queda en vuelo, antes de que el backend cree su trabajo, hasta `liberarConfirmacion()`.
    func retenerConfirmacion() {
        estado.withLock { $0.retenerConfirmacion = true }
    }

    func liberarConfirmacion() {
        let puerta = estado.withLock { e -> CheckedContinuation<Void, Never>? in
            e.retenerConfirmacion = false
            let retenida = e.puerta
            e.puerta = nil
            return retenida
        }
        puerta?.resume()
    }

    /// Espera, por condición y sin tiempo fijo, a que una confirmación quede retenida.
    func esperarConfirmacionRetenida() async {
        _ = await esperarConPlazo(cada: .milliseconds(10)) { estado.withLock { $0.puerta != nil } }
    }

    /// Ids de los trabajos que se han pedido cancelar, en orden.
    var cancelados: [String] {
        registradas.compactMap { orden -> String? in
            if case let .trabajoCancelar(job) = orden { return job }
            return nil
        }
    }

    /// Número de consultas de estado de trabajo recibidas.
    var consultasDeEstado: Int {
        registradas.filter { orden in
            if case .trabajoEstado = orden { return true }
            return false
        }.count
    }

    /// La descarga termina: los trabajos abiertos pasan a completados y lo instalado ya es visible.
    func completarInstalacion() {
        estado.withLock { e in
            e.instalado = true
            for job in e.jobs.keys where e.jobs[job] == .enCurso { e.jobs[job] = .completado }
        }
    }

    /// Qué fixture de recursos del Estudio (o del Estudio de voz) devuelve la lectura `generar-recursos`.
    func fijarRecursosGenerar(_ nombre: String) {
        estado.withLock { $0.recursosGenerar = nombre }
    }

    /// Recursos del Estudio a medida de la prueba (p. ej. un modelo que solo admite un modo).
    func fijarRecursosGenerarDatos(_ datos: Data) {
        estado.withLock { $0.recursosDatos = datos }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let medida = estado.withLock { e -> Int in
            e.ordenes.append(orden)
            if case .benchmarkEjecutar = orden { e.medidas += 1 }
            return e.medidas
        }
        switch orden {
        case .planificar:
            let numero = estado.withLock { e -> Int in
                e.planes += 1
                return e.planes
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0,
                                   datos: try Self.conPlanId(try fixture("planificar-hf.json"),
                                                             "plan-prueba-\(numero)"))
        case .planEjecutar:
            await retenerSiCorresponde()
            let job = estado.withLock { e -> String in
                e.siguienteJob += 1
                let id = "job\(e.siguienteJob)"
                e.jobs[id] = .enCurso
                return id
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0,
                                   datos: try Self.conJob(try fixture("sint-plan-ejecutar-aceptado.json"), job))
        case .benchmarkEjecutar:
            let datos = confirmacionSinTrabajo && medida > 1
                ? Data(confirmacionSinTrabajoReal.utf8)
                : try fixture("sint-benchmark-ejecutar-aceptado.json")
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        case let .trabajoCancelar(job):
            if estado.withLock({ $0.rechazarCancelacion }) { throw ErrorFlujoFalso.cancelacionRechazada }
            let yaFallo = estado.withLock { e -> Bool in
                guard e.cancelarDevuelveFallido else { return false }
                e.jobs[job] = .fallido
                e.fallidoConSalidaUno = true
                return true
            }
            if yaFallo {
                return RespuestaRunner(orden: orden, codigoSalida: 1,
                                       datos: try Self.datosDeSituacion(.fallido, job))
            }
            let lenta = estado.withLock { e -> Bool in
                e.jobs[job] = e.cancelacionLenta ? .cancelando : .cancelado
                return e.cancelacionLenta
            }
            let datos = lenta
                ? try Self.conEstado(try fixture("trabajo-estado-descarga-en-curso.json"), job, "cancelando")
                : try Self.conJob(try fixture("trabajo-estado-descarga-cancelado.json"), job)
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        case let .trabajoEstado(job):
            let corte = estado.withLock { e -> Bool in
                guard e.consultasTransitorias > 0 else { return false }
                e.consultasTransitorias -= 1
                return true
            }
            if corte { throw ErrorFlujoFalso.corteTransitorio }
            let situacion = estado.withLock { $0.jobs[job] ?? .enCurso }
            let salida: Int32 = situacion == .fallido && estado.withLock({ $0.fallidoConSalidaUno }) ? 1 : 0
            return RespuestaRunner(orden: orden, codigoSalida: salida,
                                   datos: try Self.datosDeSituacion(situacion, job))
        case .generarRecursos:
            if let datos = estado.withLock({ $0.recursosDatos }) {
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
            }
            let nombre = estado.withLock { $0.recursosGenerar }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try fixture(nombre))
        case .estadoApp:
            // El inventario solo ve el modelo cuando la descarga ha terminado.
            guard estado.withLock({ $0.instalado }) else { throw ErrorFlujoFalso.ordenNoEsperada }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try fixture("estado_app_exito.json"))
        default:
            throw ErrorFlujoFalso.ordenNoEsperada
        }
    }

    /// Los fixtures traen su propio `job_id`; se sustituye por el del trabajo que se pide.
    private static func conJob(_ datos: Data, _ job: String) throws -> Data {
        var objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] ?? [:]
        objeto["job_id"] = job
        return try JSONSerialization.data(withJSONObject: objeto)
    }

    /// Estado de un trabajo tal como lo sirve el backend para esa situación.
    private static func datosDeSituacion(_ situacion: SituacionJob, _ job: String) throws -> Data {
        switch situacion {
        case .enCurso: return try conJob(try fixture("trabajo-estado-descarga-en-curso.json"), job)
        case .cancelando: return try conEstado(try fixture("trabajo-estado-descarga-en-curso.json"), job, "cancelando")
        case .cancelado: return try conJob(try fixture("trabajo-estado-descarga-cancelado.json"), job)
        case .completado: return try conJob(try fixture("trabajo-estado-descarga-completado.json"), job)
        case .fallido: return try conJob(try fixture("trabajo-estado-descarga-fallido.json"), job)
        }
    }

    private static func conEstado(_ datos: Data, _ job: String, _ estado: String) throws -> Data {
        var objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] ?? [:]
        objeto["job_id"] = job
        objeto["estado"] = estado
        return try JSONSerialization.data(withJSONObject: objeto)
    }

    /// Si la confirmación está retenida, espera aquí, antes de crear el trabajo, a que la prueba la libere.
    private func retenerSiCorresponde() async {
        guard estado.withLock({ $0.retenerConfirmacion }) else { return }
        await withCheckedContinuation { continuacion in
            estado.withLock { $0.puerta = continuacion }
        }
    }

    /// Cada planificación tiene su propio `plan_id`, como en el backend real.
    private static func conPlanId(_ datos: Data, _ planId: String) throws -> Data {
        var objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] ?? [:]
        objeto["plan_id"] = planId
        return try JSONSerialization.data(withJSONObject: objeto)
    }
}

nonisolated private enum ErrorFlujoFalso: Error { case ordenNoEsperada, cancelacionRechazada, corteTransitorio }

/// Servicio VLM que lista un modelo y lo arranca cuando se le pide. Con `modeloActivo`, ya sirve
/// otro modelo cuando empieza: Chatear no debe sustituirlo en silencio.
nonisolated private final class ServicioFlujoFalso: TransporteChat, ServicioModeloVLM, @unchecked Sendable {
    /// Id local con el que el servicio y el inventario conocen el modelo instalado.
    static let modelo = "qwen2.5-0.5b-instruct-gguf"
    private let activo: Mutex<String?>
    /// `false`: el servicio aún no lista el modelo; lo hace `publicarModelo()`, como tras una instalación.
    private let listado: Mutex<Bool>

    init(modeloActivo: String? = nil, modeloListado: Bool = true) {
        activo = Mutex(modeloActivo)
        listado = Mutex(modeloListado)
    }

    func publicarModelo() {
        listado.withLock { $0 = true }
    }

    private func estado(modeloActivo: String?) throws -> EstadoServicioVLM {
        let listadoAhora = listado.withLock { $0 }
        var modelos: [[String: Any]] = listadoAhora ? [["id": Self.modelo, "nombre": "Qwen2.5 0.5B", "pico_gib": 0.4]] : []
        if let otro = modeloActivo, otro != Self.modelo {
            modelos.append(["id": otro, "nombre": "Otro modelo", "pico_gib": 0.4])
        }
        var objeto: [String: Any] = [
            "version_contrato": 1,
            "estado": modeloActivo == nil ? "parado" : "activo",
            "url": "http://127.0.0.1:8765/v1/chat",
            "cabecera_token": "X-Gestor-Token",
            "token": "fixture-solo-pruebas",
            "modelos": modelos,
            "guarda_contenido": false,
        ]
        if let modeloActivo { objeto["modelo"] = modeloActivo }
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        try estado(modeloActivo: activo.withLock { $0 })
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        activo.withLock { $0 = Self.modelo }
        return try estado(modeloActivo: Self.modelo)
    }

    func pararServicio() async throws -> EstadoServicioVLM {
        activo.withLock { $0 = nil }
        return try estado(modeloActivo: nil)
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func detener() async {}
}

nonisolated private final class RepositorioFlujoVacio: RepositorioConversacionesVLM, @unchecked Sendable {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

/// Fixture real: primero los contratos de `ContratosReales`, luego los de la carpeta de fixtures.
nonisolated private func fixture(_ nombre: String) throws -> Data {
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let contrato = base.appendingPathComponent("Fixtures/ContratosReales/\(nombre)")
    if FileManager.default.fileExists(atPath: contrato.path) { return try Data(contentsOf: contrato) }
    return try Data(contentsOf: base.appendingPathComponent("Fixtures/\(nombre)"))
}

/// Recursos reales del Estudio (fixture de EstudioDisponibilidadTests): lo que el Estudio ve instalado.
private func recursosEstudioDeFixture() throws -> RespuestaRecursosGenerar {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/estudio_recursos_reales.json")
    return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Data(contentsOf: url))
}

private func item(modalidad: String, instalado: Bool, id: String? = nil) throws -> ItemCatalogo {
    let raiz = try JSONSerialization.jsonObject(with: fixture("explorar-hf-ficha.json")) as? [String: Any]
    guard var objeto = (raiz?["items"] as? [[String: Any]])?.first else {
        throw ErrorFlujoFalso.ordenNoEsperada
    }
    objeto["modalidad"] = modalidad
    objeto["instalado"] = instalado
    if let id { objeto["id"] = id }
    return try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: objeto))
}

/// Fila de inventario de un modelo de texto, como la que reciben las vistas.
private func filaInventario(_ id: String) -> FilaModelo {
    let snapshot = ModeloSnapshot(
        idBackend: id, nombre: "Qwen2.5 0.5B", motor: "mlx-lm", servidorPropio: false,
        activo: false, trabajando: false, ramGib: nil, usuarios: [],
        contexto: nil, vision: false, opcionesContexto: [],
        razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
        motores: [], motorElegido: nil, tokS: nil)
    return FilaModelo(
        resumen: ResumenModelo.construir(modelo: snapshot, medidas: nil, pruebas: []),
        medicion: nil,
        modalidades: ["texto"])
}

/// Catálogo de motores real de la fixture de `motores`.
private func respuestaMotoresDeFixture() throws -> RespuestaMotores {
    try JSONDecoder().decode(RespuestaMotores.self, from: fixture("motores.json"))
}

/// Espera con plazo de reloj monotónico a que la fase cumpla la condición; falla si no llega.
@MainActor
private func esperarFase(_ flujo: FlujoChatearModelo, _ descripcion: String,
                         _ condicion: (FaseFlujoModelo) -> Bool) async throws {
    await esperarConPlazo(cada: .milliseconds(100)) { condicion(flujo.fase) }
    #expect(condicion(flujo.fase), "Se esperaba \(descripcion); fase actual: \(flujo.fase); aviso: \(flujo.aviso ?? "ninguno")")
}

/// Confirma en Descargas el plan que el flujo dejó preparado, como hace la hoja «Confirmar y ejecutar».
@MainActor
private func confirmarPlan(_ plan: PlanEnCola, en descargas: AlmacenDescargas) async {
    await descargas.confirmarYEjecutar(
        plan.id,
        confirmacion: .trasClicExplicito(accion: AccionFirmableBrida.planEjecutar.rawValue,
                                         huella: plan.huellaBackend ?? ""))
}

@MainActor
private struct Escenario {
    let ejecutor: EjecutorFlujoFalso
    let entorno: EntornoFlujoModelo
    let estado: EstadoSecciones
    let motores: EstadoMotoresCompartido
    let descargas: AlmacenDescargas
    let chat: AlmacenChatVLM
    let benchmarks: AlmacenBenchmarks
    let app: AlmacenApp
    let estudio: AlmacenEstudio
    let estudioVoz: AlmacenEstudioVoz
    let explorador: AlmacenExplorador
    let servicio: ServicioFlujoFalso

    init(confirmacionSinTrabajo: Bool = false, modeloActivoChat: String? = nil,
         modeloListado: Bool = true) throws {
        ejecutor = EjecutorFlujoFalso(confirmacionSinTrabajo: confirmacionSinTrabajo)
        servicio = ServicioFlujoFalso(modeloActivo: modeloActivoChat, modeloListado: modeloListado)
        estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        // La sección inicial se restaura de las preferencias: se fija una conocida para que cada prueba
        // parta igual y ninguna herede «Motores» de otra (la aserción «no abre Motores» depende de ello).
        if let inicial = Seccion.todasPorId["asistente"] { estado.seccion = inicial }
        motores = EstadoMotoresCompartido()
        descargas = AlmacenDescargas(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        chat = AlmacenChatVLM(transporte: servicio, repositorio: RepositorioFlujoVacio())
        benchmarks = AlmacenBenchmarks(ejecutor: ejecutor, firmador: FirmadorFalsoBrida(), avisar: { _, _ in })
        estudio = AlmacenEstudio(cliente: BackendCliente(ejecutor: ejecutor),
                                 raizGaleria: FileManager.default.temporaryDirectory
                                     .appendingPathComponent("r6-02-generar-\(UUID().uuidString)"),
                                 firmador: FirmadorFalsoBrida())
        estudio.recursos = try recursosEstudioDeFixture()
        estudioVoz = AlmacenEstudioVoz(cliente: BackendCliente(ejecutor: ejecutor))
        app = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                         lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                         ahora: { Date() }, firmador: FirmadorFalsoBrida())
        app.inventario.valor = [filaInventario(ServicioFlujoFalso.modelo)]
        app.motoresCatalogo.valor = try respuestaMotoresDeFixture()
        explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: ejecutor))
        entorno = EntornoFlujoModelo(
            explorador: explorador, descargas: descargas, chat: chat, estudio: estudio,
            estudioVoz: estudioVoz, estado: estado, motores: motores, benchmarks: benchmarks, app: app)
    }
}

@Suite("Chatear, generar o benchmark en un clic", .estadoDePruebaPropio)
@MainActor
struct FlujoChatearModeloTests {
    @Test(arguments: [
        ("texto", [ObjetivoModelo.chatear, .benchmark]),
        ("multimodal", [.chatear, .benchmark]),
        ("imagen", [.generar]),
        ("video", [.generar]),
        ("audio_voz", [.generar]),
        ("musica", [.generar]),
        ("sfx", [.generar]),
        ("3d", []),
        ("codigo", []),
        ("embeddings", []),
    ])
    func soloOfreceLosDestinosDeLaModalidad(modalidad: String, esperados: [ObjetivoModelo]) {
        #expect(ReglasObjetivoModelo.objetivos(modalidad: modalidad) == esperados)
    }

    @Test("Una modalidad sin destino tiene un motivo verdadero: nunca dice «no ofrece» de lo que sí ofrece")
    func motivoSinDestinoEsVerdadero() {
        #expect(ReglasObjetivoModelo.motivoSinDestino(modalidad: "3d").contains("Estudio › 3D"))
        #expect(ReglasObjetivoModelo.motivoSinDestino(modalidad: "embeddings").contains("«Búsqueda por significado»"))
        #expect(ReglasObjetivoModelo.motivoSinDestino(modalidad: nil).contains("no está clasificada"))
    }

    @Test("Chatear con un modelo instalado carga el modelo y lo deja seleccionado en el chat y en el Asistente")
    func chatearInstaladoSeleccionaElModelo() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.fase == .listo(.chatear))
        #expect(escenario.estado.seccion.id == "asistente")
        #expect(escenario.chat.modelo == ServicioFlujoFalso.modelo)
        #expect(escenario.app.asistente.modeloConversacion == ServicioFlujoFalso.modelo)
        #expect(escenario.chat.servicio?.modelo == ServicioFlujoFalso.modelo)
        #expect(escenario.descargas.planes.isEmpty)
    }

    @Test("El id local de un modelo de Hugging Face es el nombre de su repo en minúsculas, o nada si no coincide")
    func idLocalDesdeRepo() {
        #expect(IdLocalModelo.desdeRepo("Qwen/Qwen3.5-0.8B", candidatos: ["inkling-2-mini", "qwen3.5-0.8b"])
            == "qwen3.5-0.8b")
        #expect(IdLocalModelo.desdeRepo("Qwen/Qwen3.5-0.8B", candidatos: ["inkling-2-mini"]) == nil)
    }

    @Test("Generar con un modelo instalado preselecciona su id local en el Estudio")
    func generarPreseleccionaElIdLocal() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "imagen", instalado: true, id: "mflux-community/flux2-klein-4b-mflux-q4")
        flujo.iniciar(.generar, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.fase == .listo(.generar))
        #expect(escenario.estudio.modalidad == .imagen)
        #expect(escenario.estudio.modeloId == "hf:mflux-community/flux2-klein-4b-mflux-q4@794cd159538149ad9830848508c31f0ea7088e58")
        #expect(escenario.estado.seccion.id == "estudio")
    }

    @Test("Generar con un modelo de voz instalado lo deja seleccionado en Voz del Estudio, no en imagen")
    func generarVozPreseleccionaElModelo() async throws {
        let escenario = try Escenario()
        escenario.ejecutor.fijarRecursosGenerar("recursos_voz_real.json")
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "audio_voz", instalado: true, id: "openai/whisper-small")
        flujo.iniciar(.generar, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.fase == .listo(.generar))
        #expect(escenario.estudio.modalidad == .voz)
        #expect(escenario.estudioVoz.modo == "stt")
        #expect(escenario.estudioVoz.modeloId == "hf:openai/whisper-small@973afd24965f72e36ca33b3055d56a652f456b4d")
        #expect(escenario.estado.seccion.id == "estudio")
    }

    @Test("Generar SFX desde una ficha usa el repo recomendado para elegir el archivo local")
    func generarSFXPreseleccionaElModeloRecomendado() async throws {
        let escenario = try Escenario()
        let recursos = try SemillaCapturaSFX.respuesta()
        let plantilla = try #require(recursos.plantillas.first { $0.tipo == .sfx && $0.modo == .txt2sfx })
        let repo = try #require(plantilla.modeloRecomendado?.repositorio)
        let modeloId = try #require(recursos.recursos.first { $0.familia == "stable_audio_3_sfx" }?.id)
        escenario.ejecutor.fijarRecursosGenerarDatos(try JSONEncoder().encode(recursos))

        let flujo = FlujoChatearModelo()
        let ficha = try item(modalidad: "sfx", instalado: true, id: repo)
        flujo.iniciar(.generar, item: ficha, entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.fase == .listo(.generar))
        #expect(escenario.estudio.modalidad == .sfx)
        #expect(escenario.estudio.modeloSFXId == modeloId)
        #expect(escenario.estado.seccion.id == "estudio")
    }

    @Test("Un id del Estudio con prefijo y revisión se empareja por su repo; uno ajeno no se elige")
    func idLocalDelEstudio() {
        let candidatos = ["hf:mflux-community/flux2-klein-4b-mflux-q4@794cd15", "qwen3.5-0.8b"]
        #expect(IdLocalModelo.desdeRepo("mflux-community/flux2-klein-4b-mflux-q4", candidatos: candidatos)
            == "hf:mflux-community/flux2-klein-4b-mflux-q4@794cd15")
        #expect(IdLocalModelo.desdeRepo("black-forest-labs/FLUX.2-klein-4B", candidatos: candidatos) == nil)
    }

    @Test("Generar tras una descarga abre el Estudio con el modelo recién instalado, aunque el Estudio cargado sea anterior")
    func generarTrasDescargaUsaElModeloRecienInstalado() async throws {
        let escenario = try Escenario()
        // El Estudio ya estaba cargado, sin el modelo que la descarga acaba de instalar.
        escenario.estudio.recursos = nil
        escenario.estudio.carga = .listo
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "imagen", instalado: false, id: "mflux-community/flux2-klein-4b-mflux-q4")
        flujo.iniciar(.generar, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()

        guard let plan = flujo.planParaConfirmar(escenario.descargas) else {
            Issue.record("Falta el plan para confirmar")
            return
        }
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        escenario.ejecutor.completarInstalacion()
        try await esperarFase(flujo, "listo para Generar") { $0 == .listo(.generar) }

        #expect(escenario.estudio.modalidad == .imagen)
        #expect(escenario.estudio.modeloId == "hf:mflux-community/flux2-klein-4b-mflux-q4@794cd159538149ad9830848508c31f0ea7088e58")
        #expect(escenario.estado.seccion.id == "estudio")
    }

    @Test("Benchmark tras una descarga mide el modelo recién instalado, no el inventario de antes")
    func benchmarkTrasDescargaUsaElInventarioVivo() async throws {
        let escenario = try Escenario()
        // El inventario cargado antes de la descarga no tiene el modelo.
        escenario.app.inventario.valor = []
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        flujo.iniciar(.benchmark, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()
        defer { escenario.benchmarks.detenerObservador() }

        guard let plan = flujo.planParaConfirmar(escenario.descargas) else {
            Issue.record("Falta el plan para confirmar")
            return
        }
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        escenario.ejecutor.completarInstalacion()
        try await esperarFase(flujo, "la medida lanzada") { $0 == .listo(.benchmark) }

        #expect(escenario.benchmarks.modelo == "qwen3.5-0.8b")
        #expect(escenario.benchmarks.fase == .ejecutando)
        #expect(escenario.estado.seccion.id == "motores")
    }

    @Test("Benchmark de un modelo instalado lanza la medida: prepara, firma con el clic y deja el trabajo en curso")
    func benchmarkLanzaLaMedida() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.benchmark, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()
        defer { escenario.benchmarks.detenerObservador() }

        #expect(flujo.fase == .listo(.benchmark))
        #expect(escenario.estado.seccion.id == "motores")
        #expect(escenario.motores.benchmarkModelo == ServicioFlujoFalso.modelo)
        #expect(escenario.benchmarks.fase == .ejecutando)
        #expect(escenario.benchmarks.modelo == ServicioFlujoFalso.modelo)
        #expect(escenario.benchmarks.trabajo?.jobId == "5d2f9c1e")
        // Dos órdenes de medida: la preparación y la ejecución firmada.
        let medidas = escenario.ejecutor.registradas.filter {
            if case .benchmarkEjecutar = $0 { return true }
            return false
        }
        #expect(medidas.count == 2)
        #expect(escenario.descargas.planes.isEmpty)
    }

    @Test("Si la confirmación no lanza trabajo, la medida queda en error con el motivo y no en ejecución")
    func confirmacionSinTrabajoDejaErrorConElMotivo() async throws {
        let escenario = try Escenario(confirmacionSinTrabajo: true)
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.benchmark, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()
        defer { escenario.benchmarks.detenerObservador() }

        #expect(escenario.benchmarks.fase == .error)
        #expect(escenario.benchmarks.trabajo == nil)
        #expect(escenario.benchmarks.errorTexto?.isEmpty == false)
        if case let .fallido(motivo) = flujo.fase {
            #expect(motivo == escenario.benchmarks.errorTexto)
        } else {
            Issue.record("Se esperaba el fallo con su motivo, no \(flujo.fase)")
        }
    }

    @Test("Sin catálogo de motores la medida no se da por lanzada: el flujo falla con el motivo")
    func benchmarkSinCatalogoDeMotoresFalla() async throws {
        let escenario = try Escenario()
        escenario.app.motoresCatalogo.valor = nil
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.benchmark, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()
        defer { escenario.benchmarks.detenerObservador() }

        #expect(escenario.benchmarks.trabajo == nil)
        // Sin medida no se abre Motores: no se muestra una pantalla de medida que no existe.
        #expect(escenario.estado.seccion.id != "motores")
        if case let .fallido(motivo) = flujo.fase {
            #expect(!motivo.isEmpty)
        } else {
            Issue.record("Se esperaba un fallo con su motivo, no \(flujo.fase)")
        }
    }

    @Test("Un fallo de confirmación se dice con palabras de la persona, sin «firma», «clave» ni «huella»")
    func fallosDeConfirmacionSinJerga() {
        for codigo in ["confirmacion", "firma"] {
            let texto = ErrorLegible.legible(codigo: codigo, mensaje: "la firma no corresponde a la clave de Brida, a esta acción o a esta huella")
            // Palabras completas: «confirmar» contiene la subcadena «firma» y no es jerga.
            let palabras = Set(texto.lowercased().split { !$0.isLetter }.map(String.init))
            for termino in ["firma", "clave", "huella"] {
                #expect(!palabras.contains(termino), "«\(termino)» aparece en: \(texto)")
            }
            // El texto no remite a un destino que el error no tiene (Motores también lo usa).
            #expect(!texto.contains("desde la ficha"))
        }
    }

    @Test("Confirmación y firma dan textos distintos y accionables, en lenguaje llano")
    func fallosDeConfirmacionYFirmaSonAccionablesYDistintos() {
        let cambio = ErrorLegible.legible(codigo: "confirmacion", mensaje: "la huella no es la de esta preparación")
        let copia = ErrorLegible.legible(codigo: "firma", mensaje: "la ranura de pruebas cambió durante la verificación")
        #expect(cambio != copia)
        #expect(cambio.contains("vuelve a prepararla"))
        #expect(copia.contains("Reinicia la app"))
    }

    @Test("Un id del flujo solo es de su modelo: el estado no se muestra en la ficha de otro modelo")
    func elEstadoSoloEsDelModeloQueLoInicio() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        let propio = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        let otro = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen2.5-0.5B")
        flujo.iniciar(.chatear, item: propio, entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.pertenece(propio))
        #expect(!flujo.pertenece(otro))
    }

    @Test("Un modelo no instalado prepara el plan y espera la confirmación; cancelar no ejecuta nada y retira el plan")
    func cancelarAntesDeConfirmarNoEjecuta() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()

        guard case .confirmando = flujo.fase else {
            Issue.record("Se esperaba la fase de confirmación, no \(flujo.fase)")
            return
        }
        #expect(escenario.descargas.planes.count == 1)
        #expect(escenario.descargas.planes.first?.estado == .pendiente)
        #expect(flujo.planParaConfirmar(escenario.descargas) != nil)

        await flujo.cancelar(entorno: escenario.entorno)

        #expect(flujo.fase == .cancelado)
        // El plan que nunca se confirmó no queda en la cola de Descargas.
        #expect(escenario.descargas.planes.isEmpty)
        let sinEjecutar = escenario.ejecutor.registradas.allSatisfy {
            if case .planificar = $0 { return true }
            return false
        }
        #expect(sinEjecutar)
        #expect(escenario.chat.modelo == nil)
    }

    @Test("Cancelar durante la ejecución pide al backend parar y el flujo termina cancelado")
    func cancelarDuranteLaEjecucionPara() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()

        guard let plan = flujo.planParaConfirmar(escenario.descargas) else {
            Issue.record("Falta el plan para confirmar")
            return
        }
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }

        await flujo.cancelar(entorno: escenario.entorno)

        try await esperarFase(flujo, "cancelado") { $0 == .cancelado }
        #expect(escenario.ejecutor.registradas.contains {
            if case .trabajoCancelar = $0 { return true }
            return false
        })
        #expect(escenario.descargas.planes.first?.estado == .cancelado)
        #expect(escenario.chat.modelo == nil)
    }

    @Test("Con dos planes en curso, cancelar uno no toca el trabajo del otro")
    func cancelarSoloAfectaAlPlanDelFlujo() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B"),
                      entorno: escenario.entorno)
        await flujo.esperar()
        guard let planA = flujo.planParaConfirmar(escenario.descargas) else {
            Issue.record("Falta el plan A para confirmar")
            return
        }
        await confirmarPlan(planA, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución del plan A") {
            if case .ejecutando = $0 { return true }
            return false
        }

        // Un plan B, de otro modelo, se prepara y se confirma en Descargas: pasa a ser el trabajo global.
        await escenario.explorador.planificar(proveedor: .hf,
                                              item: try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen2.5-0.5B"))
        let respuestaB = try #require(escenario.explorador.plan.respuesta)
        escenario.descargas.registrarPlan(respuestaB, titulo: "Modelo B")
        let planB = try #require(escenario.descargas.planes.first { $0.id == respuestaB.planId })
        await confirmarPlan(planB, en: escenario.descargas)

        #expect(escenario.descargas.ejecucion?.jobId == "job2")

        await flujo.cancelar(entorno: escenario.entorno)
        try await esperarFase(flujo, "cancelado") { $0 == .cancelado }

        let cancelados = escenario.ejecutor.registradas.compactMap { orden -> String? in
            if case let .trabajoCancelar(job) = orden { return job }
            return nil
        }
        #expect(cancelados == ["job1"])
        #expect(escenario.descargas.planes.first { $0.id == planA.id }?.estado == .cancelado)
        #expect(escenario.descargas.planes.first { $0.id == planB.id }?.estado == .ejecutando("job2"))
        #expect(escenario.descargas.ejecucion?.jobId == "job2")
    }

    @Test("Cerrar la hoja sin confirmar equivale a cancelar: el plan no se ejecuta")
    func cerrarHojaSinConfirmarCancela() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.benchmark, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()

        flujo.hojaCerrada(escenario.descargas)

        #expect(flujo.fase == .cancelado)
        #expect(escenario.descargas.planes.isEmpty)
        #expect(flujo.ocupado == false)
    }

    @Test("Cancelar justo después de confirmar para el trabajo, sin esperar al sondeo")
    func cancelarTrasConfirmarParaElTrabajo() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)

        await flujo.cancelar(entorno: escenario.entorno)

        #expect(escenario.ejecutor.cancelados == ["job1"])
        #expect(escenario.descargas.planes.first?.estado == .cancelado)
        #expect(flujo.fase == .cancelado)
    }

    @Test("«Cancelado» solo cuando el backend lo confirma: mientras para el trabajo, la ficha dice que cancela")
    func canceladoSoloCuandoElBackendLoConfirma() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        escenario.ejecutor.fijarCancelacionLenta(true)

        await flujo.cancelar(entorno: escenario.entorno)

        #expect(flujo.fase != .cancelado)
        #expect(escenario.descargas.planes.first?.estado == .ejecutando("job1"))

        escenario.ejecutor.completarCancelacion()
        try await esperarFase(flujo, "cancelado, confirmado por el backend") { $0 == .cancelado }
        #expect(escenario.descargas.planes.first?.estado == .cancelado)
    }

    @Test("Cancelar mientras la confirmación sigue en vuelo: el trabajo se cancela al aparecer y el plan no desaparece")
    func cancelarDuranteLaConfirmacionCancelaElTrabajoNuevo() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        escenario.ejecutor.retenerConfirmacion()
        let confirmacion = Task { await confirmarPlan(plan, en: escenario.descargas) }
        await escenario.ejecutor.esperarConfirmacionRetenida()

        await flujo.cancelar(entorno: escenario.entorno)
        escenario.ejecutor.liberarConfirmacion()
        await confirmacion.value

        #expect(escenario.descargas.planes.count == 1)
        #expect(escenario.ejecutor.cancelados == ["job1"])
        #expect(escenario.descargas.planes.first?.estado == .cancelado)
        try await esperarFase(flujo, "cancelado") { $0 == .cancelado }
    }

    @Test("Cerrar la hoja con la confirmación en vuelo no retira el plan: el trabajo se cancela al aparecer")
    func hojaCerradaDuranteLaConfirmacionNoRetiraElPlan() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        escenario.ejecutor.retenerConfirmacion()
        let confirmacion = Task { await confirmarPlan(plan, en: escenario.descargas) }
        await escenario.ejecutor.esperarConfirmacionRetenida()

        flujo.hojaCerrada(escenario.descargas)
        escenario.ejecutor.liberarConfirmacion()
        await confirmacion.value

        #expect(escenario.descargas.planes.count == 1)
        #expect(escenario.ejecutor.cancelados == ["job1"])
        try await esperarFase(flujo, "cancelado") { $0 == .cancelado }
    }

    @Test("Un cancelar que el backend rechaza deja su aviso, y el sondeo posterior no lo borra")
    func avisoDeCancelarFallidoNoSeBorra() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        escenario.ejecutor.rechazarCancelaciones(true)

        await flujo.cancelar(entorno: escenario.entorno)
        let aviso = try #require(flujo.aviso)
        let sondeos = escenario.ejecutor.consultasDeEstado
        try await esperarCondicion("un sondeo posterior al cancelar rechazado") {
            escenario.ejecutor.consultasDeEstado > sondeos
        }

        #expect(flujo.aviso == aviso)
        #expect(flujo.fase != .cancelado)
    }

    @Test("Un trabajo fallido que sale con código 1 se explica con su causa y enlace, no queda en «ejecutando»")
    func trabajoFallidoConSalidaUnoSeExplica() async throws {
        let escenario = try Escenario()
        escenario.ejecutor.fallarConSalidaUno()
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        flujo.iniciar(.chatear, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        escenario.ejecutor.fallarTrabajos()

        try await esperarFase(flujo, "el fallo del trabajo con salida 1") {
            if case .fallido = $0 { return true }
            return false
        }
        guard case let .fallido(motivo) = flujo.fase else { return }
        #expect(motivo == ErrorLegible.causaLicenciaHF)
        #expect(FlujoChatearModelo.enlaceDeCausa(motivo, repo: modelo.id)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen3.5-0.8B")
    }

    @Test("Cancelar cuando el trabajo ya había fallado (salida 1) deja la ficha en fallo con su causa y enlace, y el plan esperando la licencia, no en «ejecutando»")
    func cancelarConElTrabajoYaFallidoCierraEnFallo() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        flujo.iniciar(.chatear, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        // El plan sigue «ejecutando» para la app; el servicio ya lo da por fallido y responde así a «Cancelar».
        escenario.ejecutor.cancelarDevuelveTrabajoFallido()

        await flujo.cancelar(entorno: escenario.entorno)

        try await esperarFase(flujo, "el fallo tras cancelar") {
            if case .fallido = $0 { return true }
            return false
        }
        guard case let .fallido(motivo) = flujo.fase else { return }
        #expect(motivo == ErrorLegible.causaLicenciaHF)
        #expect(FlujoChatearModelo.enlaceDeCausa(motivo, repo: modelo.id)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen3.5-0.8B")
        #expect(flujo.aviso == nil)
        let estadoDelPlan = try #require(escenario.descargas.planes.first(where: { $0.id == plan.id })?.estado)
        guard case let .esperandoAccion(.licenciaHF(repo)) = estadoDelPlan else {
            Issue.record("El plan debía acabar esperando la licencia y está en \(estadoDelPlan)")
            return
        }
        // Un 403 con origen hf ya no es un fallo terminal; el plan espera la
        // acción (aceptar la licencia) con el repo del plan.
        #expect(repo == "bartowski/SmolLM2-135M-Instruct-GGUF")
        #expect(escenario.ejecutor.cancelados.count == 1)
    }

    @Test("Un fallo de descarga por 403 dice la licencia por aceptar, sin jerga, y enlaza a Hugging Face")
    func trabajoFallidoMuestraLaCausa() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        flujo.iniciar(.chatear, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        escenario.ejecutor.fallarTrabajos()

        try await esperarFase(flujo, "el fallo del trabajo") {
            if case .fallido = $0 { return true }
            return false
        }
        guard case let .fallido(motivo) = flujo.fase else { return }
        #expect(motivo == ErrorLegible.causaLicenciaHF)
        #expect(motivo.contains("exige aceptar la licencia de este modelo"))
        // Palabras completas: ni el estado («fallido»), ni la jerga del backend («alta», «el paso»), ni el código HTTP.
        let palabras = Set(motivo.lowercased().split { !$0.isLetter }.map(String.init))
        for jerga in ["fallido", "alta", "paso", "descarga"] {
            #expect(!palabras.contains(jerga), "«\(jerga)» aparece en: \(motivo)")
        }
        #expect(!motivo.contains("403"))
        #expect(FlujoChatearModelo.enlaceDeCausa(motivo, repo: modelo.id)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen3.5-0.8B")
    }

    @Test("El 403 solo es la licencia de Hugging Face: con origen «hf» tiene su texto y su enlace")
    func causaDeDescargaSoloConoceElAcceso() {
        let denegado = "Hugging Face deniega el acceso (403): puede ser un modelo restringido"
        #expect(ErrorLegible.causaDeDescarga(paso: nil, origen: "hf") == nil)
        #expect(ErrorLegible.causaDeDescarga(paso: "Error de red al leer el archivo", origen: "hf") == nil)
        #expect(ErrorLegible.causaDeDescarga(paso: denegado, origen: "hf") == ErrorLegible.causaLicenciaHF)
        #expect(FlujoChatearModelo.enlaceDeCausa("La descarga no se completó.", repo: "org/modelo") == nil)
    }

    @Test("El mismo 403 de otro proveedor no se atribuye a Hugging Face: sin licencia ni enlace")
    func causaDe403DeOtroProveedorNoEsLaLicencia() throws {
        let denegado = "Hugging Face deniega el acceso (403): puede ser un modelo restringido"
        #expect(ErrorLegible.causaDeDescarga(paso: denegado, origen: "civitai") == nil)
        #expect(ErrorLegible.causaDeDescarga(paso: denegado, origen: nil) == nil)

        // Con origen Civitai el motivo sale del caso genérico: ni nombra Hugging Face ni la licencia.
        let salida = try JSONDecoder().decode(RespuestaEjecucion.self,
                                              from: try fixture("trabajo-estado-descarga-fallido.json"))
        let motivo = AlmacenDescargas.motivoFallo(salida, origen: "civitai")
        #expect(!motivo.contains("Hugging Face"))
        #expect(!motivo.lowercased().contains("licencia"))
        #expect(motivo == "La descarga no se completó. Vuelve a intentarlo.")
        #expect(FlujoChatearModelo.enlaceDeCausa(motivo, repo: "org/modelo") == nil)
        // El mismo fallo con origen Hugging Face sí muestra la licencia.
        #expect(AlmacenDescargas.motivoFallo(salida, origen: "hf") == ErrorLegible.causaLicenciaHF)
    }

    @Test("Un fallo transitorio del sondeo no deja su aviso puesto cuando el sondeo siguiente vuelve a responder")
    func avisoDeSondeoTransitorioSeRetira() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        let modelo = try item(modalidad: "texto", instalado: false, id: "Qwen/Qwen3.5-0.8B")
        flujo.iniciar(.chatear, item: modelo, entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        escenario.ejecutor.fallarConsultasTransitorias(1)
        await confirmarPlan(plan, en: escenario.descargas)

        // Tras el corte (primera consulta) y al menos una consulta correcta posterior, el aviso ya no está.
        try await esperarCondicion("una consulta posterior al corte transitorio") {
            escenario.ejecutor.consultasDeEstado >= 3
        }
        #expect(flujo.aviso == nil)
        if case .ejecutando = flujo.fase {} else { Issue.record("El trabajo debía seguir en curso: \(flujo.fase)") }
    }

    @Test("Chatear tras una descarga recién terminada abre el chat con el modelo instalado, no con la lista anterior")
    func chatearTrasDescargaAbreElChat() async throws {
        let escenario = try Escenario(modeloListado: false)
        // El servicio ya está cargado sin el modelo que la descarga acaba de instalar.
        await escenario.chat.actualizarServicio()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        // La descarga termina y el servicio ya lista el modelo: ambas cosas ocurren antes de que el flujo sondee.
        escenario.ejecutor.completarInstalacion()
        escenario.servicio.publicarModelo()
        try await esperarFase(flujo, "listo para Chatear") { $0 == .listo(.chatear) }

        #expect(escenario.estado.seccion.id == "asistente")
        #expect(escenario.chat.modelo == ServicioFlujoFalso.modelo)
        #expect(escenario.app.asistente.modeloConversacion == ServicioFlujoFalso.modelo)
        #expect(escenario.chat.servicio?.modelo == ServicioFlujoFalso.modelo)
        #expect(flujo.aviso == nil)
    }

    @Test("Un aviso de cancelar rechazado no sobrevive a la descarga terminada")
    func avisoDeCancelarNoSobreviveALaDescarga() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: false), entorno: escenario.entorno)
        await flujo.esperar()
        let plan = try #require(flujo.planParaConfirmar(escenario.descargas))
        await confirmarPlan(plan, en: escenario.descargas)
        try await esperarFase(flujo, "la ejecución en curso") {
            if case .ejecutando = $0 { return true }
            return false
        }
        escenario.ejecutor.rechazarCancelaciones(true)
        await flujo.cancelar(entorno: escenario.entorno)
        #expect(flujo.aviso != nil)

        escenario.ejecutor.completarInstalacion()
        try await esperarFase(flujo, "listo para Chatear") { $0 == .listo(.chatear) }

        #expect(flujo.aviso == nil)
        #expect(escenario.chat.modelo == ServicioFlujoFalso.modelo)
    }

    @Test("Chatear con otro modelo activo no lo sustituye en silencio: la ficha lo dice")
    func chatearConOtroModeloActivoAvisa() async throws {
        let escenario = try Escenario(modeloActivoChat: "otro-modelo-activo")
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.chatear, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()

        #expect(escenario.chat.servicio?.modelo == "otro-modelo-activo")
        #expect(flujo.fase == .listo(.chatear))
        #expect(flujo.aviso != nil)
    }

    @Test("Generar elige el modo pedido del Estudio para cada modalidad generable, sin depender de otro modo",
          arguments: [
              ("imagen", ModoGeneracion.inpaint),
              ("imagen", .upscale),
              ("video", .img2vid),
              ("musica", .txt2music),
          ])
    func generarElijeModoYModeloDelEstudio(modalidad: String, modo: ModoGeneracion) async throws {
        let escenario = try Escenario()
        let repo: String
        let idLocal: String
        if modalidad == "musica" {
            idLocal = try #require(escenario.estudio.modelosMusica.first?.id)
            repo = IdLocalModelo.repoDe(idLocal)
        } else {
            // Un modelo real que solo admite `modo`: así el Estudio no puede elegir otro modo para él.
            let exclusivo = try recursosSoloEnModo(modo, video: modalidad == "video")
            escenario.ejecutor.fijarRecursosGenerarDatos(exclusivo.datos)
            repo = exclusivo.repo
            idLocal = exclusivo.idLocal
        }
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.generar, item: try item(modalidad: modalidad, instalado: true, id: repo), entorno: escenario.entorno)
        await flujo.esperar()

        #expect(flujo.fase == .listo(.generar))
        switch modalidad {
        case "video":
            #expect(escenario.estudio.modoVideo == modo)
            #expect(escenario.estudio.modeloVideoId == idLocal)
        case "musica":
            #expect(escenario.estudio.modoMusica == modo)
            #expect(escenario.estudio.modeloMusicaId == idLocal)
        default:
            #expect(escenario.estudio.modoImagen == modo)
            #expect(escenario.estudio.modeloId == idLocal)
        }
    }
}

/// Recursos reales del Estudio en los que un modelo de Hugging Face admite solo `modo`: se elige un
/// modelo que tenga una plantilla de ese modo y se le quitan las demás. Así la prueba no depende de un
/// modelo exclusivo de la fixture, que no existe: el modo pedido es el único que el flujo puede elegir.
private func recursosSoloEnModo(_ modo: ModoGeneracion, video: Bool) throws
    -> (repo: String, idLocal: String, datos: Data) {
    var raiz = try JSONSerialization.jsonObject(with: fixture("estudio_recursos_reales.json")) as? [String: Any] ?? [:]
    let tipo = video ? "video" : "imagen"
    let plantillas = raiz["plantillas"] as? [[String: Any]] ?? []
    // Los recursos referencian cada plantilla como «id@vN» (`PlantillaRecursoGenerar.referencia`).
    let porId = Dictionary(plantillas.compactMap { p -> (String, [String: Any])? in
        guard let id = p["id"] as? String, let version = p["version"] as? Int else { return nil }
        return ("\(id)@v\(version)", p)
    }, uniquingKeysWith: { primera, _ in primera })
    func admite(_ ref: String, _ recurso: [String: Any]) -> Bool {
        guard let p = porId[ref], p["modo"] as? String == modo.rawValue, p["tipo"] as? String == tipo else {
            return false
        }
        guard video else { return true }
        return (p["familias"] as? [String])?.contains(recurso["familia"] as? String ?? "") == true
    }
    var recursos = raiz["recursos"] as? [[String: Any]] ?? []
    guard let indice = recursos.firstIndex(where: { recurso in
        guard recurso["id"] is String, (recurso["verificado"] as? Bool) != false,
              let refs = recurso["plantillas"] as? [String] else { return false }
        return refs.contains { admite($0, recurso) }
    }), let idLocal = recursos[indice]["id"] as? String,
        let refs = recursos[indice]["plantillas"] as? [String] else {
        throw ErrorFlujoFalso.ordenNoEsperada
    }
    let recurso = recursos[indice]
    recursos[indice]["plantillas"] = refs.filter { admite($0, recurso) }
    raiz["recursos"] = recursos
    return (IdLocalModelo.repoDe(idLocal), idLocal, try JSONSerialization.data(withJSONObject: raiz))
}

/// Espera, por condición y con plazo de reloj monotónico, a que se cumpla; falla si no llega.
@MainActor
private func esperarCondicion(_ descripcion: String, _ condicion: () -> Bool) async throws {
    await esperarConPlazo(cada: .milliseconds(100)) { condicion() }
    #expect(condicion(), "Se esperaba \(descripcion)")
}

/// Referencia débil al almacén para que el firmador de la prueba pueda pedir una cancelación mientras firma.
nonisolated private final class RefAlmacenDescargas: @unchecked Sendable {
    weak var almacen: AlmacenDescargas?
}

/// Firmador que recibe una cancelación durante la firma y después falla la firma.
nonisolated private struct FirmadorCancelaYFalla: FirmadorConfirmacionesBrida {
    let ref: RefAlmacenDescargas

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { nil }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.confirmacionHumanaAusente }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.confirmacionHumanaAusente }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { false }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}
    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        throw ErrorFirmaBrida.confirmacionHumanaAusente
    }

    func firmar(accion: String, huella: String,
                confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        await MainActor.run {
            guard let almacen = ref.almacen, let id = almacen.planConfirmandose else { return }
            _ = almacen.cancelarAntesDeEjecutar(id)
        }
        throw ErrorFirmaBrida.confirmacionHumanaAusente
    }
}

@Suite("Cancelación y confirmación", .estadoDePruebaPropio)
struct CancelacionConfirmacionTests {
    @MainActor
    @Test("Una cancelación pedida mientras se firma no sobrevive a una firma fallida: el reintento no se cancela solo")
    func cancelacionDuranteFirmaFallidaNoSobrevive() async throws {
        let ref = RefAlmacenDescargas()
        let almacen = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorFlujoFalso()),
                                       firmador: FirmadorCancelaYFalla(ref: ref))
        ref.almacen = almacen

        var objeto = try JSONSerialization.jsonObject(with: fixture("planificar-hf.json")) as? [String: Any] ?? [:]
        objeto["plan_id"] = "plan-r6-02-firma"
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: JSONSerialization.data(withJSONObject: objeto))
        almacen.registrarPlan(plan, entrada: nil, titulo: "Plan de prueba")
        let planId = try #require(almacen.planes.first?.id)
        let huella = almacen.planes[0].huellaBackend ?? ""

        await almacen.confirmarYEjecutar(planId, confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: huella))

        #expect(almacen.cancelacionPedida(planId) == false)
        #expect(almacen.planConfirmandose == nil)
        #expect(almacen.planes.first?.estado == .pendiente)
        #expect(almacen.errorAccion != nil)
    }

    @MainActor
    @Test("Confirmar un plan que el servicio acepta sin abrir trabajo lo deja como fallo, no como pendiente")
    func planSinTrabajoQuedaFallido() async throws {
        var objeto = try JSONSerialization.jsonObject(with: fixture("sint-plan-ejecutar-aceptado.json")) as? [String: Any] ?? [:]
        objeto["job_id"] = NSNull()
        let sinTrabajo = try JSONSerialization.data(withJSONObject: objeto)
        let almacen = AlmacenDescargas(
            cliente: BackendCliente(ejecutor: EjecutorRespuestaFija(codigo: 0, datos: sinTrabajo)),
            firmador: FirmadorFalsoBrida())
        var plan = try JSONSerialization.jsonObject(with: fixture("planificar-hf.json")) as? [String: Any] ?? [:]
        plan["plan_id"] = "plan-r6-02-sin-trabajo"
        almacen.registrarPlan(try JSONDecoder().decode(RespuestaPlan.self,
                                                       from: JSONSerialization.data(withJSONObject: plan)),
                              entrada: nil, titulo: "Plan de prueba")
        let planEnCola = try #require(almacen.planes.first)

        await confirmarPlan(planEnCola, en: almacen)

        guard case let .fallido(motivo) = almacen.planes.first?.estado else {
            Issue.record("El plan debía quedar fallido, no \(String(describing: almacen.planes.first?.estado))")
            return
        }
        #expect(motivo.contains("no abrió"))
    }
}

/// Ejecutor que devuelve siempre la misma respuesta: para comprobar cómo interpreta el cliente el código y el sobre.
nonisolated private final class EjecutorRespuestaFija: EjecutorBackend, @unchecked Sendable {
    let codigo: Int32
    let datos: Data

    init(codigo: Int32, datos: Data) {
        self.codigo = codigo
        self.datos = datos
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: codigo, datos: datos)
    }
}

@Suite("Interpretación de la respuesta de trabajos", .estadoDePruebaPropio)
struct InterpretacionTrabajoTests {
    @Test("Un trabajo que terminó en fallo llega como dato con salida 0 y con salida 1 (el CLI real sale con 1)")
    func trabajoFallidoEsDato() async throws {
        let fallido = try fixture("trabajo-estado-descarga-fallido.json")
        for codigo: Int32 in [0, 1] {
            let cliente = BackendCliente(ejecutor: EjecutorRespuestaFija(codigo: codigo, datos: fallido))
            let salida = try await cliente.estadoEjecucion(jobId: "job1")
            #expect(salida.estado == .fallido)
        }
    }

    @Test("Un sobre de error sin campos de trabajo lanza el error con salida 1, no un dato vacío")
    func sobreDeErrorLanza() async throws {
        let sobre = Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"confirmacion","mensaje":"firma rechazada"}}"#.utf8)
        let cliente = BackendCliente(ejecutor: EjecutorRespuestaFija(codigo: 1, datos: sobre))
        await #expect(throws: (any Error).self) {
            _ = try await cliente.cancelarTrabajo(jobId: "job1")
        }
    }
}

@Suite("Preparación de la medida", .estadoDePruebaPropio)
struct PreparacionMedidaTests {
    @MainActor
    @Test("Medir mientras otra preparación está en vuelo se une a ella: sin error falso")
    func medirSeUneAPreparacionEnVuelo() async throws {
        let escenario = try Escenario()
        let benchmarks = escenario.benchmarks
        defer { benchmarks.detenerObservador() }

        async let enVuelo: Void = benchmarks.preparar()
        await benchmarks.lanzarDesdeFicha(modelo: ServicioFlujoFalso.modelo,
                                          inventario: escenario.app.inventario.valor ?? [],
                                          motores: escenario.app.motoresCatalogo.valor?.motores ?? [])
        await enVuelo

        #expect(benchmarks.errorTexto == nil)
        #expect(benchmarks.fase == .ejecutando)
        #expect(benchmarks.trabajo?.jobId == "5d2f9c1e")
    }

    @MainActor
    @Test("Preparar con una medida en curso conserva su seguimiento")
    func prepararConservaElSeguimiento() async throws {
        let escenario = try Escenario()
        let flujo = FlujoChatearModelo()
        flujo.iniciar(.benchmark, item: try item(modalidad: "texto", instalado: true), entorno: escenario.entorno)
        await flujo.esperar()
        let benchmarks = escenario.benchmarks
        defer { benchmarks.detenerObservador() }
        #expect(benchmarks.trabajo?.jobId == "5d2f9c1e")

        await benchmarks.preparar()

        #expect(benchmarks.trabajo?.jobId == "5d2f9c1e")
        #expect(benchmarks.fase == .ejecutando)
        #expect(benchmarks.errorTexto == nil)
    }
}
