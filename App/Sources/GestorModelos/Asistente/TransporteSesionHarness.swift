//
//  TransporteSesionHarness.swift — transporte «sesión de harness» sobre omp en modo rpc.
//
//  Implementa `TransporteChat`: una sola sesión omp por chat, que sobrevive entre turnos.
//  Cada orden sale por stdin como línea JSON y cada marco de stdout se traduce a
//  `EventoChatVLM`.
//  - `preparar()` deja la sesión lista antes del primer mensaje y `calentar()` hace que el modelo, si ya está
//    cargado, tenga leídas las indicaciones y las herramientas.
//  - `detener()` aborta el turno en curso y conserva la sesión.
//  - Cancelar la tarea que consume la respuesta también aborta el turno.
//  - `cerrar()` termina el proceso y espera a que salga: no quedan procesos huérfanos.
//

import Foundation
import GestorModelosCore
import OSLog

nonisolated enum ErrorSesionHarness: Error, Equatable {
    case turnoEnCurso
    case sinMensajeUsuario
    case sesionTerminada
    case arranqueFallido
    /// omp arrancó, pero no llegó a tener las herramientas de Brida.
    case sinHerramientas
}

/// Lectura del inventario de herramientas que omp publica en la respuesta de `get_state`.
///
/// La señal fiable de que el saludo MCP de Brida ya terminó es que `dumpTools` contenga alguna
/// herramienta con el prefijo `mcp__brida_`. El encabezado `# Tool Inventory` del prompt de
/// sistema solo aparece en modo lista y sale aunque las herramientas MCP todavía no estén
/// registradas: no sirve para sincronizar.
nonisolated enum InventarioOmp {
    static let prefijoHerramientasBrida = "mcp__brida_"
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "asistente-omp")

    /// True solo si `linea` es la respuesta de `get_state` con alguna herramienta de Brida registrada.
    /// Una línea que no es JSON no es esa señal: se registra sin su contenido (es conversación) y se descarta.
    static func registraHerramientasDeBrida(_ linea: String) -> Bool {
        let leido: Any
        do {
            leido = try JSONSerialization.jsonObject(with: Data(linea.utf8))
        } catch {
            registro.error("Línea de omp ilegible al buscar el inventario de herramientas: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard let objeto = leido as? [String: Any],
              objeto["type"] as? String == "response",
              objeto["command"] as? String == "get_state",
              objeto["success"] as? Bool == true,
              let datos = objeto["data"] as? [String: Any],
              let herramientas = datos["dumpTools"] as? [[String: Any]] else {
            return false
        }
        return herramientas.contains { herramienta in
            (herramienta["name"] as? String)?.hasPrefix(prefijoHerramientasBrida) == true
        }
    }
}

/// Reenvía al primer turno de una sesión omp nueva la conversación previa del chat.
///
/// omp se abre con `--no-session` (sesión efímera), así que no queda fichero que reanudar tras
/// rehacer el proceso; el protocolo `prompt` solo admite un mensaje de texto. Los mensajes
/// previos son los del chat (usuario y modelo), nunca trazas de herramientas ya ejecutadas.
/// Se conservan los más recientes que quepan en `topeCaracteres`.
nonisolated enum ContextoSesionOmp {
    static let topeCaracteres = 12_000
    private static let topeMaximo = 240_000

    /// Lo que se puede reenviar sin llenar la ventana del modelo: un carácter por token es, por lo bajo, un cuarto de ella.
    static func tope(contexto: Int?) -> Int { min(max(topeCaracteres, contexto ?? 0), topeMaximo) }

    private static let cabecera = "Conversación anterior de este chat:\n"
    private static let pie = "\n[Fin de la conversación anterior]\n\n"

    static func mensaje(actual: String, previos: some Collection<MensajeSolicitudVLM>,
                        tope: Int = topeCaracteres) -> String {
        let disponible = tope - cabecera.count - pie.count
        guard !previos.isEmpty, disponible > 20 else { return actual }
        // Se recorre del más reciente al más antiguo y solo se formatea lo que cabe: al primer
        // mensaje que no entra se para, sin convertir en texto los anteriores.
        var elegidos: [String] = []
        var usados = 0
        for mensaje in previos.reversed() {
            let texto = mensaje.texto.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !texto.isEmpty else { continue }
            let bloque = "\(mensaje.rol == .usuario ? "Usuario" : "Asistente"): \(texto)"
            let separador = elegidos.isEmpty ? 0 : 2
            let hueco = disponible - usados - separador
            if bloque.count <= hueco {
                elegidos.append(bloque)
                usados += separador + bloque.count
            } else {
                if elegidos.isEmpty, hueco > 1 {
                    let marca = "…[recortado]"
                    let corte = max(0, hueco - marca.count)
                    if corte > 0 { elegidos.append(String(bloque.prefix(corte)) + marca) }
                }
                break
            }
        }
        guard !elegidos.isEmpty else { return actual }
        return cabecera + elegidos.reversed().joined(separator: "\n\n") + pie + actual
    }
}

actor TransporteSesionHarness {
    private let configuracion: ConfiguracionSesionOmp
    private var proceso: Process?
    private var entrada: FileHandle?
    private var lectorSalida: LectorLineasProceso?
    private var tareaLector: Task<Void, Never>?
    private var turno: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?
    /// Cuál es, para que cancelar uno no toque el siguiente.
    private var idTurno: UUID?
    /// Número del proceso omp actual. Cada arranque o cierre lo incrementa: lo que llegue del
    /// lector de un número anterior (texto, error o EOF) se descarta aunque su proceso siga vivo.
    private var numeroSesion: UInt64 = 0
    /// Los mensajes de la persona que omp tiene en su contexto, en orden. Vacío al arrancar; `nil` si lo que tiene no es
    /// esta conversación. Si no coincide con la del chat —la persona ha editado, regenerado o ramificado, o parte de ella
    /// se contestó sin herramientas—, el turno empieza una sesión limpia y reenvía la conversación. Un `response
    /// success:false` lo deja en `nil`; un error de decodificación posterior no, porque omp ya recibió el mensaje.
    private var enContexto: [String]? = []
    /// Las imágenes que omp ya tiene: no se le mandan otra vez en cada mensaje.
    private var imagenesEnContexto: Set<String> = []
    private var modeloEnUso: String?
    private var nivelEnUso: RazonamientoVLM?
    /// Cómo acabó el último mensaje del modelo en este turno.
    private var ultimoCierre: DecodificadorMarcosOmp.Cierre?
    /// Lo que ha tardado en escribir en este turno, si omp lo dice en todos sus mensajes.
    private var escribiendoS: Double? = 0
    /// Lo escrito antes de usar una herramienta y lo de después son párrafos distintos: omp los manda sin nada entre medias.
    private var parrafo = Parrafo.sinTexto
    private enum Parrafo { case sinTexto, abierto, cerrado }
    /// Hay una petición de calentamiento en curso; lo que conteste no es de nadie.
    private var calentando = false
    private var alCalentar: CheckedContinuation<Bool, Never>?
    /// Verdadero desde que se aborta un turno hasta que omp cierra ese turno con su `agent_end`. Ese cierre
    /// tardío no pertenece al turno siguiente: se descarta y el siguiente `prompt` espera a que llegue.
    private var abortoPendiente = false
    private var metricasTurno = AgregadorMetricasOmp()
    /// omp registra las herramientas MCP después del `ready`; hasta que `dumpTools` no publica una
    /// herramienta `mcp__brida_`, un primer turno puede acabar en «Tool … not found». El primer
    /// prompt espera esa señal.
    private var inventarioListo = false
    /// Verdadero desde que `comenzar` reserva el turno hasta que lo asigna a `turno` o falla. La
    /// reserva se hace sin suspender, antes de la primera espera, para que un segundo `responder`
    /// concurrente no pase la guarda mientras el primero espera el aborto anterior o el inventario.
    private var iniciando = false
    private var modeloPedido: String?

    /// Intentos de la espera del inventario (50 ms cada uno; por omisión, 15 s). Inyectable para
    /// que las pruebas del límite no tarden 15 s reales.
    private let maximoIntentosInventario: Int

    init(configuracion: ConfiguracionSesionOmp, maximoIntentosInventario: Int = 300) {
        self.configuracion = configuracion
        self.maximoIntentosInventario = maximoIntentosInventario
    }

    nonisolated func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            let id = UUID()
            let comienzo = Task { await self.comenzar(solicitud, continuacion, id: id) }
            continuacion.onTermination = { terminacion in
                guard case .cancelled = terminacion else { return }
                // Si aún no se ha mandado, ya no se manda; y si llega tarde, no corta el turno siguiente.
                comienzo.cancel()
                Task { await self.detener(id) }
            }
        }
    }

    /// Arranca omp y espera a que tenga las herramientas de Brida. No envía nada al modelo ni lo carga.
    func preparar() async throws {
        try arrancarSiHaceFalta()
        try await esperarInventario()
    }

    /// Hace leer al modelo las indicaciones y las herramientas, que son iguales en todas las conversaciones: el motor las
    /// guarda y el primer mensaje no las espera. Se corta en cuanto empieza a contestar. Con el modelo apagado, lo enciende:
    /// decidir cuándo es cosa de quien llama. Devuelve si el modelo ha llegado a contestar.
    @discardableResult
    func calentar(modelo: String, razonamiento: RazonamientoVLM) async -> Bool {
        guard turno == nil, !iniciando, !calentando, inventarioListo, enContexto == [], proceso?.isRunning == true else { return false }
        elegir(modelo: modelo, razonamiento: razonamiento)
        guard escribir(["type": "prompt", "message": "."]) else { return false }
        calentando = true
        enContexto = nil
        return await withCheckedContinuation { alCalentar = $0 }
    }

    private func avisarCaliente(_ contesta: Bool) {
        alCalentar?.resume(returning: contesta)
        alCalentar = nil
    }

    /// Está contestando, o a punto de hacerlo.
    var trabajando: Bool { turno != nil || iniciando }

    /// El modelo que contesta desde el siguiente mensaje.
    func usar(modelo: String) { modeloPedido = modelo }

    private func detener(_ id: UUID) async {
        guard idTurno == id else { return }
        await detener()
    }

    func detener() async {
        guard let turno else { return }
        escribir(["type": "abort"])
        emitirMetricasPendientes(a: turno)
        metricasTurno = AgregadorMetricasOmp()
        self.turno = nil
        abortoPendiente = true
        turno.finish()
    }

    /// Termina el proceso de omp y espera a que salga: SIGTERM, plazo de 2 s y SIGKILL si no sale.
    /// Lo que quedara en curso se cierra sin error de flujo. No deja procesos huérfanos.
    func cerrar() async {
        turno?.finish()
        turno = nil
        numeroSesion &+= 1
        olvidarContexto()
        abortoPendiente = false

        let lectorAnterior = tareaLector
        tareaLector = nil
        lectorAnterior?.cancel()
        let lectorCerrado = lectorSalida
        lectorSalida = nil
        lectorCerrado?.cancelar()
        if let entrada {
            cerrarHandle(entrada, nombre: "escritor stdin")
            self.entrada = nil
        }

        if let proceso, proceso.isRunning {
            proceso.terminate()
            var intentos = 0
            while proceso.isRunning, intentos < 40 {
                try? await Task.sleep(for: .milliseconds(50))
                intentos += 1
            }
            if proceso.isRunning { kill(proceso.processIdentifier, SIGKILL) }
        }
        proceso = nil
        inventarioListo = false
        await lectorCerrado?.esperarCierre()
    }

    private func comenzar(_ solicitud: SolicitudChatVLM, _ continuacion: AsyncThrowingStream<EventoChatVLM, Error>.Continuation,
                          id: UUID) async {
        guard turno == nil, !iniciando else {
            continuacion.finish(throwing: ErrorSesionHarness.turnoEnCurso)
            return
        }
        guard let indiceActual = solicitud.mensajes.lastIndex(where: { $0.rol == .usuario }) else {
            continuacion.finish(throwing: ErrorSesionHarness.sinMensajeUsuario)
            return
        }
        let actual = solicitud.mensajes[indiceActual]
        let previos = solicitud.mensajes[..<indiceActual]
        // Reserva atómica del turno: hasta el primer `await` el actor no admite reentrada, así que
        // esta asignación ya impide que otro `responder` concurrente pase la guarda durante las
        // esperas de abajo. `defer` la libera en todas las salidas, incluidas las de error.
        iniciando = true
        defer { iniciando = false }
        abortarCalentamiento()
        do {
            // Se puede dejar mientras se espera: ni se arranca omp para nadie ni se le manda lo que ya no se quiere.
            await esperarFinDeAbortoAnterior()
            try Task.checkCancellation()
            try arrancarSiHaceFalta()
            try await esperarInventario()
            try Task.checkCancellation()
            // Si omp murió durante la espera, no se le manda un prompt a un proceso que ya no está:
            // el turno se cierra con un error legible en lugar de quedarse sin respuesta.
            guard proceso?.isRunning == true else { throw ErrorSesionHarness.sesionTerminada }
            metricasTurno = AgregadorMetricasOmp()
            ultimoCierre = nil
            escribiendoS = 0
            parrafo = .sinTexto
            turno = continuacion
            idTurno = id
            let clavesPrevias = previos.filter { $0.rol == .usuario }.map(\.clave)
            let sigue = enContexto == clavesPrevias
            if !sigue, enContexto != [] {
                escribir(["type": "new_session"])
                imagenesEnContexto = []
            }
            elegir(modelo: modeloPedido ?? configuracion.modelo, razonamiento: solicitud.razonamiento)
            let mensaje = sigue ? actual.texto : ContextoSesionOmp.mensaje(
                actual: actual.texto, previos: previos, tope: ContextoSesionOmp.tope(contexto: configuracion.contexto))
            var orden: [String: Any] = ["type": "prompt", "message": mensaje]
            let nuevas = actual.imagenes.filter { !imagenesEnContexto.contains($0) }.compactMap(Self.imagen)
            if !nuevas.isEmpty { orden["images"] = nuevas }
            guard escribir(orden) else {
                // omp ya no lee: nadie respondería a este turno ni a los siguientes con esta sesión.
                turno = nil
                await cerrar()
                throw ErrorSesionHarness.sesionTerminada
            }
            enContexto = clavesPrevias + [actual.clave]
            imagenesEnContexto.formUnion(actual.imagenes)
        } catch {
            continuacion.finish(throwing: error)
        }
    }

    /// `data:image/png;base64,…` tal como lo espera omp.
    private static func imagen(_ dataURI: String) -> [String: String]? {
        guard dataURI.hasPrefix("data:"), let coma = dataURI.firstIndex(of: ","),
              let tipo = dataURI[..<coma].dropFirst("data:".count).split(separator: ";").first else { return nil }
        return ["type": "image", "mimeType": String(tipo), "data": String(dataURI[dataURI.index(after: coma)...])]
    }

    private func elegir(modelo: String, razonamiento: RazonamientoVLM) {
        let conNivel = razonamiento != .auto && configuracion.razonan.contains(modelo)
        let proveedor = conNivel ? AgenteOmpAislado.proveedorConNivel : AgenteOmpAislado.proveedor
        if modeloEnUso != "\(proveedor)/\(modelo)" {
            escribir(["type": "set_model", "provider": proveedor, "modelId": modelo])
            modeloEnUso = "\(proveedor)/\(modelo)"
            nivelEnUso = nil   // omp vuelve al nivel de ese modelo
        }
        if conNivel, nivelEnUso != razonamiento {
            escribir(["type": "set_thinking_level", "level": razonamiento.rawValue])
            nivelEnUso = razonamiento
        }
    }

    private func abortarCalentamiento() {
        guard calentando, !abortoPendiente else { return }
        avisarCaliente(false)
        escribir(["type": "abort"])
        abortoPendiente = true
    }

    private func olvidarContexto() {
        enContexto = []
        imagenesEnContexto = []
        modeloEnUso = "\(AgenteOmpAislado.proveedor)/\(configuracion.modelo)"
        nivelEnUso = nil
        calentando = false
        avisarCaliente(false)
    }

    /// Espera a que omp registre las herramientas MCP de Brida (plazo de 15 s).
    ///
    /// Sin ellas no se envía nada: el modelo diría que no puede hacer lo que sí puede. Con el plazo vencido lanza, y el
    /// chat contesta sin herramientas y dice por qué. Una persona a la que no se le ha permitido ninguna no espera. Se
    /// vuelve a pedir `get_state` cada 200 ms porque la primera respuesta puede llegar antes del registro.
    private func esperarInventario() async throws {
        guard configuracion.conHerramientas else { return }
        var intentos = 0
        while !inventarioListo, intentos < maximoIntentosInventario, proceso?.isRunning == true {
            if intentos > 0, intentos % 4 == 0 { escribir(["type": "get_state"]) }
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                break   // `Task.sleep` solo falla por cancelación: no queda nada que esperar
            }
            intentos += 1
        }
        guard proceso?.isRunning == true else { throw ErrorSesionHarness.sesionTerminada }
        guard inventarioListo else { throw ErrorSesionHarness.sinHerramientas }
    }

    /// Espera el `agent_end` del turno abortado, con plazo: si omp no lo envía, el turno nuevo no se queda colgado.
    ///
    /// El protocolo de omp no trae identificador de turno en `agent_end` (frame
    /// `{"type":"agent_end","messages":[],"isTerminal":true,"yielded":true}`), así que un cierre que
    /// llega después del plazo no se puede distinguir del del turno nuevo. Cuando vence, la sesión se
    /// considera no reutilizable: se cierra y el turno nuevo se abre sobre una sesión omp nueva. La
    /// conversación se conserva en el chat y el primer turno de la sesión nueva la reenvía.
    private func esperarFinDeAbortoAnterior() async {
        var intentos = 0
        while abortoPendiente, intentos < 60, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            intentos += 1
        }
        guard abortoPendiente, !Task.isCancelled else { return }
        await cerrar()
        abortoPendiente = false
    }

    private func arrancarSiHaceFalta() throws {
        if proceso?.isRunning == true { return }
        let argv = ArgumentosSesionOmp.argv(
            binario: configuracion.binario, carpetaTrabajo: configuracion.carpetaTrabajo, modelo: "\(AgenteOmpAislado.proveedor)/\(configuracion.modelo)",
            instrucciones: configuracion.instrucciones)
        let lanzado = Process()
        let salida = Pipe()
        let entradaPipe = Pipe()
        entradaPipe.fileHandleForWriting.evitarSIGPIPE()
        lanzado.executableURL = URL(fileURLWithPath: configuracion.binario)
        lanzado.arguments = Array(argv.dropFirst())
        lanzado.environment = configuracion.entorno
        lanzado.currentDirectoryURL = URL(fileURLWithPath: configuracion.carpetaTrabajo, isDirectory: true)
        lanzado.standardInput = entradaPipe
        lanzado.standardOutput = salida
        lanzado.standardError = FileHandle.nullDevice
        let lector: LectorLineasProceso
        do {
            try lanzado.run()
            lector = try LectorLineasProceso(salida: salida.fileHandleForReading)
        } catch {
            if lanzado.isRunning { lanzado.terminate() }
            throw ErrorSesionHarness.arranqueFallido
        }
        numeroSesion &+= 1
        let sesion = numeroSesion
        olvidarContexto()
        proceso = lanzado
        entrada = entradaPipe.fileHandleForWriting
        lectorSalida = lector
        tareaLector = Task { await self.leer(lector, sesion: sesion) }
        // El proceso ya heredó los extremos no usados por el actor.
        cerrarHandle(salida.fileHandleForWriting, nombre: "escritor stdout del padre")
        cerrarHandle(entradaPipe.fileHandleForReading, nombre: "lector stdin del padre")
        // `get_state` publica `dumpTools`, con las herramientas MCP ya registradas o no; pedirlo al
        // arrancar no altera ningún turno y su respuesta trae la señal que espera `esperarInventario`.
        inventarioListo = false
        // Cada trozo solo, sin repetir en cada marco todo lo escrito hasta entonces.
        escribir(["type": "set_event_filter", "events": NSNull(), "messageUpdates": "delta"])
        escribir(["type": "get_state"])
    }

    private func leer(_ salida: LectorLineasProceso, sesion: UInt64) async {
        defer {
            if sesion == numeroSesion, lectorSalida === salida {
                salida.cancelar()
                lectorSalida = nil
                tareaLector = nil
            }
        }
        do {
            for try await linea in salida.lineas {
                guard sesion == numeroSesion else { return }
                if !inventarioListo, InventarioOmp.registraHerramientasDeBrida(linea) {
                    inventarioListo = true
                }
                if turno != nil, let cierre = DecodificadorMarcosOmp.cierre(de: Data(linea.utf8)) { anotar(cierre) }
                do {
                    for evento in try DecodificadorMarcosOmp.eventos(desde: Data(linea.utf8)) {
                        emitir(evento, sesion: sesion)
                    }
                } catch {
                    emitir(.error(TextosZona02a.t("zona02a.asistentetransportesesionharness.001")),
                           sesion: sesion, marcoValido: false)
                }
            }
            fin(throwing: ErrorSesionHarness.sesionTerminada, sesion: sesion)
        } catch {
            fin(throwing: error, sesion: sesion)
        }
    }

    private func cerrarHandle(_ handle: FileHandle, nombre: String) {
        do {
            try handle.close()
        } catch {
            Logger(subsystem: IdentidadBrida.aplicacion, category: "asistente-omp")
                .error("No se pudo cerrar el descriptor \(nombre): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Un mensaje que se quedó sin sitio razonando no tiene respuesta: el turno acaba ahí y la persona decide si le da más,
    /// en vez de dejar que omp lo repita por su cuenta.
    private func anotar(_ cierre: DecodificadorMarcosOmp.Cierre) {
        guard !abortoPendiente else { return }
        ultimoCierre = cierre
        escribiendoS = escribiendoS.flatMap { suma in cierre.escribiendoS.map { suma + $0 } }
        guard cierre.cortado, !cierre.conContenido, let turno else { return }
        emitirMetricasPendientes(a: turno)
        turno.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: nil)))
        turno.finish()
        self.turno = nil
        escribir(["type": "abort"])
        abortoPendiente = true
    }

    private func emitir(_ evento: EventoChatVLM, sesion: UInt64, marcoValido: Bool = true) {
        guard sesion == numeroSesion else { return }
        if calentando {
            switch evento {
            case .fin, .error:
                avisarCaliente(false)
                calentando = false
                abortoPendiente = false
            case .texto, .razonamiento, .llamadaHerramienta:
                avisarCaliente(true)
                abortarCalentamiento()
            case .resultadoHerramienta, .metricas: break
            }
            return
        }
        if abortoPendiente {
            // Lo que llega tras el aborto pertenece al turno abortado. Su cierre termina la espera.
            switch evento {
            case .fin, .error: abortoPendiente = false
            default: break
            }
            return
        }
        guard let turno else { return }
        // Un `response success:false` (marco válido) rechaza el prompt: la conversación previa
        // sigue pendiente de reenviarse en el siguiente turno del mismo proceso. Un error de
        // decodificación (`marcoValido: false`) no la reinicia porque omp ya recibió el contexto.
        if marcoValido, case .error = evento { enContexto = nil }
        switch evento {
        case let .metricas(metricas):
            metricasTurno.registrar(metricas)
        case .fin:
            emitirMetricasPendientes(a: turno)
            metricasTurno = AgregadorMetricasOmp()
            if let motivo = ultimoCierre?.error {
                turno.yield(.error(motivo.isEmpty ? TextosZona02a.t("zona02a.asistentedecodificadormarcosomps.001") : motivo))
            } else {
                turno.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: ultimoCierre?.cortado ?? false,
                                                     modelo: nil)))
            }
            turno.finish()
            self.turno = nil
        case .error:
            emitirMetricasPendientes(a: turno)
            metricasTurno = AgregadorMetricasOmp()
            turno.yield(evento)
            turno.finish()
            self.turno = nil
        case let .texto(trozo) where trozo.contains(where: { !$0.isWhitespace }):
            if parrafo == .cerrado { turno.yield(.texto("\n\n")) }
            parrafo = .abierto
            turno.yield(evento)
        case .llamadaHerramienta:
            if parrafo == .abierto { parrafo = .cerrado }
            turno.yield(evento)
        default:
            turno.yield(evento)
        }
    }

    private func emitirMetricasPendientes(a turno: AsyncThrowingStream<EventoChatVLM, Error>.Continuation) {
        guard var metricas = metricasTurno.resultado else { return }
        // Con herramientas, el reloj de la app contaría como escritura lo que tardan ellas.
        if let escribiendoS, escribiendoS > 0, let salida = metricas.tokensSalida, salida > 0 {
            metricas.decodeTokS = Double(salida) / escribiendoS
        }
        turno.yield(.metricas(metricas))
    }

    private func fin(throwing error: Error, sesion: UInt64) {
        guard sesion == numeroSesion else { return }
        avisarCaliente(false)
        calentando = false
        turno?.finish(throwing: error)
        turno = nil
        abortoPendiente = false
    }

    /// Escribe una orden en la entrada de omp y devuelve si salió de verdad.
    @discardableResult
    private func escribir(_ orden: [String: Any]) -> Bool {
        guard let entrada,
              let datos = try? JSONSerialization.data(withJSONObject: orden, options: [.withoutEscapingSlashes]) else {
            return false
        }
        do {
            try entrada.write(contentsOf: datos + Data([0x0A]))
            return true
        } catch {
            // La entrada se cerró (proceso terminado o `cerrar()` en curso): la orden no salió.
            return false
        }
    }
}

/// En una extensión para que el inicializador no herede el actor principal del protocolo.
extension TransporteSesionHarness: TransporteChat {}

/// Lo que la app decide para una sesión: el binario de omp, la carpeta del agente aislado, el modelo elegido y el entorno.
nonisolated struct ConfiguracionSesionOmp: Sendable, Equatable {
    let binario: String
    let carpetaTrabajo: String
    let modelo: String
    let entorno: [String: String]
    /// Archivo con la persona, la memoria y las instrucciones de la conversación.
    var instrucciones: String?
    var contexto: Int?
    /// Los modelos a los que se les puede decir cuánto pensar.
    var razonan: Set<String> = []
    /// Falso para una persona a la que no se le ha permitido ninguna herramienta.
    var conHerramientas = true
}
