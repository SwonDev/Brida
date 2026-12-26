//
//  AsistenteSesionOmpTests — contrato de la sesión omp del Asistente.
//
//  Cubre argv y entorno (paridad con brida_mcp/sesion_omp.py), la traducción de marcos
//  del modo rpc a eventos del chat y el transporte completo sobre un omp falso que
//  habla el mismo protocolo: texto, razonamiento, herramienta, error, detención y cancelación.
//

import Foundation
import Darwin
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Asistente · sesión omp (transporte sesión de harness)", .estadoDePruebaPropio)
nonisolated struct AsistenteSesionOmpTests {

    @Test("Cada sesión aísla su configuración MCP del resto")
    func carpetaDelAgentePorConversacion() {
        let base = FileManager.default.temporaryDirectory.appending(path: "brida-agentes-\(UUID().uuidString)", directoryHint: .isDirectory)
        let primera = UUID(uuidString: "4D90F125-C1C5-4E6F-8FD8-26FF594B7E20")!
        let segunda = UUID(uuidString: "1DE7D0AA-7F14-4F40-8595-37CE900CB912")!

        let rutaPrimera = AgenteOmpAislado.carpetaSesion(base: base, sesion: primera)
        let rutaSegunda = AgenteOmpAislado.carpetaSesion(base: base, sesion: segunda)

        #expect(rutaPrimera != rutaSegunda)
        #expect(rutaPrimera.deletingLastPathComponent() == base)
        #expect(rutaPrimera.lastPathComponent == "\(ProcessInfo.processInfo.processIdentifier)-\(primera.uuidString)")
    }

    @Test("Al abrir se borran las carpetas de una Brida que se cerró de golpe, y las de otra abierta no")
    func barrerAbandonadas() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "brida-barrido-\(UUID().uuidString)/agente-omp", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base.deletingLastPathComponent()) }
        // El de la versión anterior era solo un identificador, aunque empiece por cifras.
        let vieja = base.appending(path: "11111111-7F14-4F40-8595-37CE900CB912")
        let muerta = AgenteOmpAislado.carpetaSesion(base: base, proceso: 22), viva = AgenteOmpAislado.carpetaSesion(base: base, proceso: 33)
        let registros = AgenteOmpAislado.carpetaOmp(base: base).appending(path: "logs")
        for carpeta in [vieja, muerta, viva, registros] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try Data("Mi memoria".utf8).write(to: carpeta.appending(path: "instrucciones.md"))
        }
        AgenteOmpAislado.barrerAbandonadas(base: base) { $0 != 22 }
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == [viva.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: registros.path))
    }

    @Test("Una respuesta más larga que el rato sin uso no se corta; al acabar, sí se cierra")
    func reposoConRespuestaEnMarcha() async {
        var miradas = 0
        let reposa = await SesionHerramientasChatVLM.reposar(.milliseconds(1)) { miradas += 1; return miradas < 3 }
        #expect(reposa && miradas == 3)
        let cancelada = Task { await SesionHerramientasChatVLM.reposar(.seconds(60)) { false } }
        cancelada.cancel()
        #expect(await cancelada.value == false)
    }

    // MARK: argv y entorno

    @Test("argv de la sesión coincide con brida_mcp/sesion_omp.py")
    func argvEsParidadConElContrato() {
        let argv = ArgumentosSesionOmp.argv(binario: "/x/omp", carpetaTrabajo: "/x/agente", modelo: "modelo-1")
        #expect(argv == [
            "/x/omp", "--mode", "rpc", "--no-session", "--no-title",
            "--no-extensions", "--no-skills", "--no-rules", "--no-context-files",
            "--no-lsp", "--no-pty", "--tools=",
            "--system-prompt=" + ArgumentosSesionOmp.indicaciones,
            "--cwd", "/x/agente", "--model", "modelo-1",
        ])
    }

    @Test("el entorno es una lista blanca: no hereda secretos del padre")
    func entornoNoHeredaSecretos() {
        let origen = [
            "HOME": "/Users/u", "LANG": "es_ES.UTF-8", "USER": "u", "TMPDIR": "/tmp/t",
            "OPENAI_API_KEY": "sk-secreto", "PATH": "/evil", "SSH_AUTH_SOCK": "/s",
        ]
        let entorno = ArgumentosSesionOmp.entorno(origen: origen, agenteDir: "/agente", carpetaOmp: "/Users/u/Library/Brida/omp",
                                                  dirBun: "/bun/bin")
        #expect(entorno["OPENAI_API_KEY"] == nil)
        #expect(entorno["SSH_AUTH_SOCK"] == nil)
        #expect(entorno["PATH"] == "/bun/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(entorno["PI_CODING_AGENT_DIR"] == "/agente")
        #expect(entorno["PI_AUTO_QA"] == "0")
        #expect(entorno["DO_NOT_TRACK"] == "1")
        #expect(entorno["HOME"] == "/Users/u")
        // omp cuelga su carpeta de la personal; sus catálogos de Internet no salen del Mac y el modelo, que está en él, contesta.
        #expect(entorno["PI_CONFIG_DIR"] == "Library/Brida/omp")
        #expect(["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"].allSatisfy { entorno[$0] == "http://127.0.0.1:9" })
        #expect(entorno["NO_PROXY"] == "127.0.0.1,localhost,::1")
        let enOtroDisco = ArgumentosSesionOmp.entorno(origen: origen, agenteDir: "/agente", carpetaOmp: "/Volumes/Datos/omp")
        #expect(enOtroDisco["PI_CONFIG_DIR"] == "../../Volumes/Datos/omp")
    }

    // MARK: marcos del modo rpc

    @Test("texto y razonamiento llegan como eventos de texto")
    func deltasDeMensaje() throws {
        let texto = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hola"}}"#.utf8))
        let razon = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"Pienso"}}"#.utf8))
        #expect(texto == [.texto("Hola")])
        #expect(razon == [.razonamiento("Pienso")])
    }

    @Test("el cierre de un mensaje asistente entrega el uso real y omite mensajes de usuario")
    func metricasEnCierreDeMensaje() throws {
        let asistente = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"message_end","message":{"role":"assistant","usage":{"input":3021,"output":80,"totalTokens":3101}}}"#.utf8))
        let usuario = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"message_end","message":{"role":"user","usage":{"input":900,"output":1}}}"#.utf8))
        #expect(asistente == [.metricas(MetricasRespuestaVLM(tokensEntrada: 3021, tokensSalida: 80))])
        #expect(usuario.isEmpty)
    }

    @Test("llamada y resultado de herramienta: args compactos y texto del resultado")
    func herramienta() throws {
        let inicio = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"tool_execution_start","toolName":"estado","args":{"b":1,"a":"x"}}"#.utf8))
        let fin = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"tool_execution_end","toolName":"estado","result":{"content":[{"type":"text","text":"3 cargados"}]}}"#.utf8))
        #expect(inicio == [.llamadaHerramienta(nombre: "estado", argumentos: #"{"a":"x","b":1}"#)])
        #expect(fin == [.resultadoHerramienta(nombre: "estado", resultado: "3 cargados")])
    }

    @Test("cada llamada y su resultado llevan el mismo id")
    func idDeLaLlamada() throws {
        func evento(_ json: String) throws -> [EventoChatVLM] { try DecodificadorMarcosOmp.eventos(desde: Data(json.utf8)) }
        #expect(try evento(#"{"type":"tool_execution_start","toolCallId":"c1","toolName":"x","args":{}}"#)
            == [.llamadaHerramienta(nombre: "x", argumentos: "{}", id: "c1")])
        #expect(try evento(#"{"type":"tool_execution_end","toolCallId":"c1","toolName":"x","result":{"content":[]}}"#)
            == [.resultadoHerramienta(nombre: "x", resultado: "", id: "c1")])
    }

    @Test("agent_end cierra el turno; response con fallo es un error; los marcos ajenos no producen eventos")
    func cierreYErroresYAjenos() throws {
        #expect(try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"agent_end"}"#.utf8))
            == [.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))])
        #expect(try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"response","command":"prompt","success":false,"error":"ocupado"}"#.utf8))
            == [.error("ocupado")])
        #expect(try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"response","command":"abort","success":true}"#.utf8)).isEmpty)
        #expect(try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"extension_ui_request","id":"1"}"#.utf8)).isEmpty)
    }

    @Test("un marco demasiado grande o que no es JSON se rechaza")
    func marcosNoValidos() {
        let grande = Data(repeating: 0x61, count: DecodificadorMarcosOmp.topeMarco + 1)
        #expect(throws: ErrorMarcoOmp.marcoDemasiadoGrande) { try DecodificadorMarcosOmp.eventos(desde: grande) }
        #expect(throws: ErrorMarcoOmp.marcoNoJSON) { try DecodificadorMarcosOmp.eventos(desde: Data("no json".utf8)) }
    }

    // MARK: transporte sobre un omp falso

    /// Omp falso: anuncia `ready`, responde a `prompt` con texto, herramienta y fin, y a `abort`
    /// con un `response`. Un turno con «lento» se queda sin fin para poder cancelarlo.
    /// Escribe su pid en el fichero indicado para comprobar que no queda huérfano.
    private func ejecutableFalso(pidArchivo: URL) throws -> URL {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-falso-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let ejecutable = directorio.appendingPathComponent("omp")
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"type":"abort"'*)
              echo '{"type":"response","command":"abort","success":true}'
              sleep 0.3
              echo '{"type":"agent_end"}' ;;
            *'"lento"'*) echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"parcial"}}' ;;
            *'"prompt"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"mirando"}}'
              echo '{"type":"tool_execution_start","toolName":"estado","args":{}}'
              echo '{"type":"tool_execution_end","toolName":"estado","result":{"content":[{"type":"text","text":"ok"}]}}'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hay 3"}}'
              echo '{"type":"message_end","message":{"role":"assistant","usage":{"input":8,"output":2}}}'
              echo '{"type":"message_end","message":{"role":"user","usage":{"input":999,"output":99}}}'
              echo '{"type":"message_end","message":{"role":"assistant","usage":{"input":10,"output":3}}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    private func configuracion(binario: URL) -> ConfiguracionSesionOmp {
        ConfiguracionSesionOmp(binario: binario.path,
                               carpetaTrabajo: binario.deletingLastPathComponent().path,
                               modelo: "modelo-1",
                               entorno: ["PATH": "/usr/bin:/bin", "HOME": binario.deletingLastPathComponent().path])
    }

    private func solicitud(_ texto: String) -> SolicitudChatVLM {
        SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: texto)], razonamiento: .off)
    }

    @Test("un turno emite texto, razonamiento, herramienta, resultado y fin en orden")
    func turnoCompleto() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableFalso(pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        var eventos: [EventoChatVLM] = []
        for try await evento in transporte.responder(solicitud("¿qué modelos tengo?")) {
            eventos.append(evento)
        }
        #expect(eventos == [
            .razonamiento("mirando"),
            .llamadaHerramienta(nombre: "estado", argumentos: "{}"),
            .resultadoHerramienta(nombre: "estado", resultado: "ok"),
            .texto("Hay 3"),
            .metricas(MetricasRespuestaVLM(tokensEntrada: 18, tokensSalida: 5)),
            .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)),
        ])
        await transporte.cerrar()
    }

    @Test("un turno llega entero aunque el hilo principal esté ocupado")
    func turnoConElHiloPrincipalOcupado() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableFalso(pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let (completo, duracion) = try await conHiloPrincipalRetenido { () -> (Bool, Duration) in
            let inicio = ContinuousClock.now
            var completo = false
            for try await evento in transporte.responder(solicitud("hola")) {
                if case .fin = evento { completo = true }
            }
            await transporte.cerrar()
            return (completo, ContinuousClock.now - inicio)
        }
        #expect(completo)
        #expect(duracion < .seconds(20), "el turno esperó a que se soltara el hilo principal")
    }

    @Test("detener aborta el turno y conserva lo ya recibido")
    func detener() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableFalso(pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let tarea = Task {
            var recibidos: [EventoChatVLM] = []
            for try await evento in transporte.responder(solicitud("lento")) {
                recibidos.append(evento)
                if case .texto = evento { await transporte.detener() }
            }
            return recibidos
        }
        let recibidos = try await tarea.value
        #expect(recibidos.contains(.texto("parcial")))
        await transporte.cerrar()
    }

    @Test("un agent_end tardío tras abort no cierra el turno siguiente")
    func agentEndTardioNoCierraElTurnoSiguiente() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableFalso(pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        var segundo: [EventoChatVLM] = []
        for try await evento in transporte.responder(solicitud("hola")) { segundo.append(evento) }
        #expect(segundo.contains(.texto("Hay 3")))
        #expect(segundo.contains { if case .llamadaHerramienta = $0 { true } else { false } })
        await transporte.cerrar()
    }

    /// Omp falso cuyo `agent_end` del turno abortado llega cuando ya corre la sesión siguiente (cambia el
    /// PID anotado), o nunca si `llega` es falso. Sin segundos fijos: con el Mac cargado, un retardo
    /// vencía antes de que el turno siguiente empezara y el cierre dejaba de ser tardío.
    private func ejecutableCierreTardio(llega: Bool, pidArchivo: URL) throws -> URL {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-falso-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let ejecutable = directorio.appendingPathComponent("omp")
        let cierre = llega
            ? "while [ \"$(cat '\(pidArchivo.path)')\" = $$ ]; do sleep 0.1; done\necho '{\"type\":\"agent_end\"}'" : ""
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"type":"abort"'*)
              echo '{"type":"response","command":"abort","success":true}'
              \(cierre)
              ;;
            *'"lento"'*) echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"parcial"}}' ;;
            *'"prompt"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hay 3"}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    /// El turno siguiente debe terminar con su propia respuesta en una sesión omp nueva: proceso
    /// distinto del anterior (la sesión se rehace) y exactamente su texto y su cierre.
    private func verificarTurnoSiguienteEnSesionNueva(_ transporte: TransporteSesionHarness, _ pid: URL, _ pidAnterior: String) async throws {
        var segundo: [EventoChatVLM] = []
        for try await evento in transporte.responder(solicitud("hola")) { segundo.append(evento) }
        #expect(segundo == [.texto("Hay 3"), .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))],
                "el turno nuevo termina con su propia respuesta")
        let pidNuevo = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pidNuevo != pidAnterior, "el turno nuevo corre en una sesión omp nueva, no en la del abort")
    }

    @Test("un cierre que nunca llega no deja al turno siguiente colgado", .timeLimit(.minutes(15)))
    func cierreAusenteNoDejaAlTurnoSiguienteColgado() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableCierreTardio(llega: false, pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try await verificarTurnoSiguienteEnSesionNueva(transporte, pid, pidAnterior)
        await transporte.cerrar()
    }

    @Test("un cierre que llega después de empezar el turno nuevo no lo termina", .timeLimit(.minutes(15)))
    func cierreQueLlegaDespuesNoTerminaAlTurnoSiguiente() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableCierreTardio(llega: true, pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try await verificarTurnoSiguienteEnSesionNueva(transporte, pid, pidAnterior)
        await transporte.cerrar()
    }

    /// El turno abortado no sigue vivo: el plazo lo cierra y lo reemplaza por una sesión nueva.
    @Test("el proceso del turno abortado no queda vivo tras rehacer la sesión", .timeLimit(.minutes(15)))
    func procesoDelTurnoAbortadoMuere() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableCierreTardio(llega: false, pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try await verificarTurnoSiguienteEnSesionNueva(transporte, pid, pidAnterior)
        let idAnterior = try #require(Int32(pidAnterior))
        var vivo = true
        _ = await esperarConPlazo(cada: .milliseconds(50)) {
            vivo = kill(idAnterior, 0) == 0
            return !vivo
        }
        #expect(!vivo, "el proceso del turno abortado sigue vivo tras rehacer la sesión")
        await transporte.cerrar()
    }

    @Test("cancelar la tarea de respuesta termina el proceso de omp: no queda huérfano")
    func cancelacionNoDejaProcesos() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let ejecutable = try ejecutableFalso(pidArchivo: pid)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        let tarea = Task {
            for try await _ in transporte.responder(solicitud("lento")) {}
        }
        // Barrera real: el guion falso escribe su PID al arrancar. Se espera al
        // archivo, no a un plazo fijo; el plazo amplio es solo una red de seguridad.
        // Con el proceso en marcha, cancelar lo cierra.
        _ = await esperarConPlazo(cada: .milliseconds(50)) { FileManager.default.fileExists(atPath: pid.path) }
        #expect(FileManager.default.fileExists(atPath: pid.path), "el proceso omp de prueba debe arrancar")
        tarea.cancel()
        _ = await tarea.result
        await transporte.cerrar()

        let texto = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let idProceso = try #require(Int32(texto))
        var vivo = true
        // La muerte del proceso es el hecho esperado (llega en milisegundos); el plazo
        // amplio solo evita que la prueba se cuelgue.
        _ = await esperarConPlazo(cada: .milliseconds(50)) {
            vivo = kill(idProceso, 0) == 0
            return !vivo
        }
        #expect(!vivo, "el proceso omp sigue vivo tras cancelar")
    }

    @Test("un turno sin mensaje del usuario falla sin lanzar omp")
    func sinMensajeUsuario() async {
        let transporte = TransporteSesionHarness(configuracion: ConfiguracionSesionOmp(
            binario: "/no/existe", carpetaTrabajo: "/tmp", modelo: "m", entorno: [:]))
        let solicitudVacia = SolicitudChatVLM(mensajes: [MensajeSolicitudVLM(rol: .modelo, texto: "x")], razonamiento: .off)
        do {
            for try await _ in transporte.responder(solicitudVacia) {}
            Issue.record("debía fallar")
        } catch {
            #expect(error as? ErrorSesionHarness == .sinMensajeUsuario)
        }
    }

    // MARK: inventario de herramientas MCP

    @Test("la señal del inventario es `dumpTools` con una herramienta de Brida, no el prompt de sistema")
    func senalDeInventario() {
        let conBrida = ##"{"type":"response","command":"get_state","success":true,"data":{"type":"get_state","systemPrompt":"# Herramientas\n","dumpTools":[{"name":"mcp__brida_ui_filtrar"},{"name":"read"}]}}"##
        let sinBrida = ##"{"type":"response","command":"get_state","success":true,"data":{"systemPrompt":"# Tool Inventory\nmcp__brida_ui_filtrar","dumpTools":[{"name":"read"}]}}"##
        let vacio = #"{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[]}}"#
        let fallo = #"{"type":"response","command":"get_state","success":false,"error":"ocupado"}"#

        #expect(InventarioOmp.registraHerramientasDeBrida(conBrida))
        // El encabezado `# Tool Inventory` sale aunque el MCP no esté registrado: no es la señal.
        #expect(!InventarioOmp.registraHerramientasDeBrida(sinBrida))
        #expect(!InventarioOmp.registraHerramientasDeBrida(vacio))
        #expect(!InventarioOmp.registraHerramientasDeBrida(fallo))
        #expect(!InventarioOmp.registraHerramientasDeBrida("no es json"))
    }

    /// Omp falso que responde a `get_state` con `dumpTools` y, si recibe un `prompt`, escribe en el
    /// fichero indicado: la prueba comprueba así si el turno esperó el inventario o no. Cada consulta
    /// de estado se anota en `<pid>.consultas`, para distinguir «salió por la señal» de «agotó el plazo».
    private func ejecutableConInventario(pidArchivo: URL, promptArchivo: URL,
                                         brida: Bool) throws -> URL {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-inv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let ejecutable = directorio.appendingPathComponent("omp")
        let herramientas = brida
            ? #"[{"name":"mcp__brida_ui_filtrar","description":"x","parameters":{}}]"#
            : #"[{"name":"read","description":"x","parameters":{}}]"#
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo x >> '\(pidArchivo.path).consultas'
              # Al arrancar, la primera respuesta aún no trae el MCP; las siguientes sí.
              if [ "$(wc -l < '\(pidArchivo.path).consultas' | tr -d ' ')" -gt 1 ]; then
                echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":\(herramientas)}}'
              else
                echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[]}}'
              fi ;;
            *'"prompt"'*)
              echo solicitado > '\(promptArchivo.path)'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hecho"}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    @Test("el primer turno espera a que `dumpTools` publique las herramientas de Brida")
    func esperaElInventarioAntesDelPrimerPrompt() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let marcador = FileManager.default.temporaryDirectory.appendingPathComponent("prompt-\(UUID().uuidString)")
        let ejecutable = try ejecutableConInventario(pidArchivo: pid, promptArchivo: marcador, brida: true)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
            try? FileManager.default.removeItem(atPath: pid.path + ".consultas")
            try? FileManager.default.removeItem(at: marcador)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))

        var eventos: [EventoChatVLM] = []
        for try await evento in transporte.responder(solicitud("hola")) { eventos.append(evento) }

        #expect(eventos.contains(.texto("hecho")))
        // El prompt solo se escribió después de ver `mcp__brida_`: con la señal vieja (`# Tool
        // Inventory`, que aquí no aparece nunca) el turno habría agotado el plazo sin reconsultar.
        #expect(FileManager.default.fileExists(atPath: marcador.path))
        let consultas = (try? String(contentsOfFile: pid.path + ".consultas", encoding: .utf8))?
            .split(separator: "\n").count ?? 0
        #expect(consultas >= 2, "hacen falta al menos dos consultas: la primera no trae el MCP")
        await transporte.cerrar()
    }

    /// Sin herramientas, el modelo diría que no puede hacer lo que sí puede: el chat contesta por su cuenta y lo explica.
    @Test("si el inventario nunca anuncia Brida, no se envía nada y el turno lo dice dentro del plazo")
    func sinInventarioNoSeEnviaNada() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let marcador = FileManager.default.temporaryDirectory.appendingPathComponent("prompt-\(UUID().uuidString)")
        let ejecutable = try ejecutableConInventario(pidArchivo: pid, promptArchivo: marcador, brida: false)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
            try? FileManager.default.removeItem(atPath: pid.path + ".consultas")
            try? FileManager.default.removeItem(at: marcador)
        }
        let transporte = TransporteSesionHarness(
            configuracion: configuracion(binario: ejecutable),
            maximoIntentosInventario: 8)

        await #expect(throws: ErrorSesionHarness.sinHerramientas) {
            for try await _ in transporte.responder(solicitud("hola")) {}
        }
        #expect(!FileManager.default.fileExists(atPath: marcador.path))
        await transporte.cerrar()
    }

    @Test("si omp muere durante la espera, el turno termina con error en vez de quedarse colgado")
    func procesoMuertoDuranteLaEspera() async throws {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-muere-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ejecutable = directorio.appendingPathComponent("omp")
        try """
        #!/bin/sh
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        # Sin saludo MCP: no responde `get_state` y termina, como un omp que se cae al arrancar.
        exit 1
        """.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))

        do {
            for try await _ in transporte.responder(solicitud("hola")) {}
            Issue.record("el turno debía cerrarse con error")
        } catch {
            #expect(error as? ErrorSesionHarness == .sesionTerminada)
        }
        await transporte.cerrar()
    }

    @Test("si omp cierra su entrada, el turno falla y la app sigue viva")
    func entradaCerradaNoCierraLaApp() async throws {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-sin-entrada-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directorio) }
        let ejecutable = directorio.appendingPathComponent("omp")
        // Sigue vivo sin leer: las consultas del inventario y el prompt escriben en una tubería rota.
        try """
        #!/bin/sh
        exec 0<&-
        exec sleep 30
        """.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable),
                                                 maximoIntentosInventario: 20)

        await #expect(throws: ErrorSesionHarness.sinHerramientas) {
            for try await _ in transporte.responder(solicitud("hola")) {}
        }
        await transporte.cerrar()
    }

    // MARK: turno único

    /// Omp falso cuya respuesta de inventario retiene una barrera: no responde a `get_state`
    /// hasta que la prueba crea el archivo `soltura`. Así el primer turno permanece esperando el
    /// inventario todo el tiempo que tarde la prueba en lanzar y resolver el segundo `responder`,
    /// sin ninguna ventana fija que el segundo pueda rebasar. Anota cada consulta en
    /// `<pidArchivo>.consultas`, cada `prompt` recibido en `promptsArchivo` y, al responder el
    /// inventario, la marca `soltada`/`limite` en `<pidArchivo>.estado` según la barrera se haya
    /// soltado o vencido su límite.
    ///
    /// Límite de seguridad: si la prueba muere sin soltar la barrera, a los 120 s el guion responde
    /// pase lo que pase y no retiene el inventario para siempre. El proceso también termina solo
    /// cuando se cierra su stdin (`cerrar()` o fin del runner): nunca queda huérfano.
    private func ejecutableConBarreraDeInventario(pidArchivo: URL, promptsArchivo: URL, soltura: URL) throws -> URL {
        let directorio = FileManager.default.temporaryDirectory.appendingPathComponent("omp-barrera-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        let ejecutable = directorio.appendingPathComponent("omp")
        let consultas = pidArchivo.path + ".consultas"
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        limite=$(( $(date +%s) + 120 ))
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo x >> '\(consultas)'
              while [ ! -f '\(soltura.path)' ] && [ "$(date +%s)" -lt "$limite" ]; do
                sleep 0.1
              done
              if [ -f '\(soltura.path)' ]; then echo soltada > '\(pidArchivo.path).estado'; else echo limite > '\(pidArchivo.path).estado'; fi
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"prompt"'*)
              echo turno >> '\(promptsArchivo.path)'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hecho"}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    /// Resultado del segundo `responder`, anotado desde su tarea para poder esperarlo con plazo sin
    /// colgar la prueba si el turno se colara.
    private actor ResultadoSegundoTurno {
        private(set) var termino = false
        private(set) var error: Error?

        func anotar(_ error: Error?) {
            self.error = error
            termino = true
        }
    }

    @Test("detener mientras omp aún se prepara: lo pedido ya no se manda, y el turno siguiente sí")
    func detenerAntesDeMandar() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("detener-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let pid = base.appendingPathComponent("pid"), prompts = base.appendingPathComponent("prompts"), soltura = base.appendingPathComponent("soltura")
        let ejecutable = try ejecutableConBarreraDeInventario(pidArchivo: pid, promptsArchivo: prompts, soltura: soltura)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: base)
        }
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable), maximoIntentosInventario: 2600)
        let primero = Task { for try await _ in transporte.responder(solicitud("borra ese modelo")) {} }
        #expect(await esperarConPlazo { FileManager.default.fileExists(atPath: pid.path + ".consultas") })
        primero.cancel()
        _ = await primero.result
        #expect(await esperarConPlazo { await !transporte.trabajando }, "el turno que se dejó libera su sitio")
        FileManager.default.createFile(atPath: soltura.path, contents: nil)
        var texto = ""
        for try await evento in transporte.responder(solicitud("hola")) { if case let .texto(trozo) = evento { texto += trozo } }
        await transporte.cerrar()
        #expect(texto == "hecho")
        #expect(try String(contentsOf: prompts, encoding: .utf8).split(separator: "\n").count == 1, "solo el segundo")
    }

    @Test("dos responder simultáneos: el turno se reserva y el segundo recibe turnoEnCurso")
    func dosIniciosSimultaneosNoCompartenSesion() async throws {
        let pid = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        let prompts = FileManager.default.temporaryDirectory.appendingPathComponent("prompts-\(UUID().uuidString)")
        let soltura = FileManager.default.temporaryDirectory.appendingPathComponent("soltura-\(UUID().uuidString)")
        let consultas = pid.path + ".consultas"
        let ejecutable = try ejecutableConBarreraDeInventario(pidArchivo: pid, promptsArchivo: prompts, soltura: soltura)
        defer {
            try? FileManager.default.removeItem(at: ejecutable.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pid)
            try? FileManager.default.removeItem(atPath: consultas)
            try? FileManager.default.removeItem(atPath: pid.path + ".estado")
            try? FileManager.default.removeItem(at: prompts)
            try? FileManager.default.removeItem(at: soltura)
        }
        // Plazo de inventario amplio: la barrera retiene la respuesta el tiempo que tarde la prueba
        // en soltarla (hasta 90 s con el Mac cargado); el plazo por defecto (15 s) es el del producto, no el de la prueba.
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable),
                                                 maximoIntentosInventario: 2600)

        do {
            let primero = Task { () -> [EventoChatVLM] in
                var eventos: [EventoChatVLM] = []
                do {
                    for try await evento in transporte.responder(solicitud("primera")) { eventos.append(evento) }
                } catch {
                    // El stream del turno reservado termina con `finish()` normal al cerrar o al
                    // llegar el `agent_end`; solo lanza si el proceso falso muere antes, y esa
                    // consecuencia la hacen visibles las aserciones del test (falla en rojo).
                }
                return eventos
            }
            // Hecho, no ventana: el guion anota la consulta antes de bloquearse en la barrera, así
            // que su aparición prueba que omp ya recibió el primer `get_state` y el turno quedó
            // reservado. El plazo es una red de seguridad amplia; el hecho llega en milisegundos.
            let primeraConsulta = await esperarConPlazo(cada: .milliseconds(50)) {
                FileManager.default.fileExists(atPath: consultas)
            }
            #expect(primeraConsulta, "el primer turno debía enviar su primera consulta de inventario")

            let registro = ResultadoSegundoTurno()
            let segundo = Task {
                do {
                    for try await _ in transporte.responder(solicitud("segunda")) {}
                    await registro.anotar(nil)
                } catch {
                    await registro.anotar(error)
                }
            }
            // El segundo responder se rechaza sin suspender: el hecho (su resultado anotado) llega
            // en milisegundos; el plazo solo evita que la prueba se cuelgue si algo lo retiene.
            let terminoSegundo = await esperarConPlazo(cada: .milliseconds(50)) { await registro.termino }
            #expect(terminoSegundo, "el segundo responder debía registrar su resultado sin quedarse colgado")
            let errorSegundo = await registro.error
            #expect(errorSegundo as? ErrorSesionHarness == .turnoEnCurso,
                    "el segundo responder concurrente debía rechazarse con turnoEnCurso")

            // La barrera se suelta cuando ya existe el resultado del segundo turno: el primero solo
            // puede terminar después de soltar, así que el segundo nunca llega «tarde» ni se cuela.
            FileManager.default.createFile(atPath: soltura.path, contents: nil)

            if errorSegundo as? ErrorSesionHarness == .turnoEnCurso {
                let eventos = await primero.value
                #expect(eventos.contains(.texto("hecho")), "el turno reservado sigue siendo el que recibe la respuesta")
                // El guion marca `soltada` si la barrera se soltó y `limite` si respondió por el
                // límite de 120 s: la marca prueba que el turno se liberó con la barrera, no por el
                // límite.
                let estado = (try? String(contentsOfFile: pid.path + ".estado", encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(estado == "soltada", "el primer turno debía liberarse con la barrera, no por el límite de 120 s")
            } else {
                // Estado inesperado (p. ej. una reserva fuera): se cancela todo y se cierra sin
                // esperarlo, para que la prueba termine con aserciones y no se cuelgue.
                primero.cancel()
                segundo.cancel()
                _ = await primero.result
                _ = await segundo.result
            }
            await transporte.cerrar()

            let enviados = (try? String(contentsOf: prompts, encoding: .utf8))?
                .split(separator: "\n").count ?? 0
            #expect(enviados == 1, "solo el turno reservado puede escribir un prompt en la sesión omp")
        } catch {
            // Ningún fallo deja el proceso falso huérfano: `cerrar()` lo termina (SIGTERM y, a los
            // 2 s, SIGKILL) en todas las salidas.
            await transporte.cerrar()
            throw error
        }
    }

    // MARK: eventos terminales y lectura ligada al proceso

    @Test("agent_end con isTerminal: false no cierra el turno; con true sí")
    func agentEndNoTerminalEnDecodificador() throws {
        let noTerminal = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"agent_end","isTerminal":false}"#.utf8))
        let terminal = try DecodificadorMarcosOmp.eventos(desde: Data(#"{"type":"agent_end","isTerminal":true}"#.utf8))
        let fin = EventoChatVLM.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))
        #expect(noTerminal.isEmpty, "un agent_end no terminal no produce fin de turno")
        #expect(terminal == [fin])
    }

    /// omp falso que manda un agent_end no terminal, texto después y el cierre terminal.
    private func ejecutableConAgentEndNoTerminal(directorio: URL, pidArchivo: URL) throws -> URL {
        let ejecutable = directorio.appendingPathComponent("omp")
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"prompt"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Antes"}}'
              echo '{"type":"agent_end","isTerminal":false}'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":" y después"}}'
              echo '{"type":"agent_end","isTerminal":true}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    @Test("un agent_end con isTerminal: false no cierra el turno: el texto siguiente y el cierre terminal llegan")
    func agentEndNoTerminalNoCierraElTurno() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-no-terminal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let pid = base.appendingPathComponent("pid")
        let transporte = TransporteSesionHarness(configuracion: configuracion(
            binario: try ejecutableConAgentEndNoTerminal(directorio: base, pidArchivo: pid)))
        var eventos: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(solicitud("hola")) { eventos.append(evento) }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(eventos == [
            .texto("Antes"),
            .texto(" y después"),
            .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)),
        ])
        await transporte.cerrar()
    }

    /// omp falso que al abortar deja un hijo vivo con la salida heredada. El hijo espera a que el
    /// turno nuevo esté activo (marca), escribe opcionalmente una línea tardía, cierra la salida
    /// vieja (EOF) y toca sello; hasta sello no responde el proceso nuevo.
    private func ejecutableConHijoQueRetieneSalida(directorio: URL, pidArchivo: URL, marca: URL, sello: URL,
                                                  lineaTardia: String?) throws -> URL {
        let ejecutable = directorio.appendingPathComponent("omp")
        let tarde = lineaTardia.map {
            "echo '{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"text_delta\",\"delta\":\"\($0)\"}}'"
        } ?? ":"
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"type":"abort"'*)
              echo '{"type":"response","command":"abort","success":true}'
              (
                trap '' HUP TERM PIPE
                i=0
                while [ ! -f '\(marca.path)' ] && [ "$i" -lt 2400 ]; do sleep 0.05; i=$((i+1)); done
                if [ -f '\(marca.path)' ]; then
                  \(tarde)
                fi
                exec 1>&-
                : > '\(sello.path)'
              ) </dev/null &
              echo $! > '\(pidArchivo.path).hijo' ;;
            *'"lento"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"parcial"}}' ;;
            *'"prompt"'*)
              : > '\(marca.path)'
              i=0
              while [ ! -f '\(sello.path)' ] && [ "$i" -lt 2400 ]; do sleep 0.05; i=$((i+1)); done
              sleep 0.5
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hay 3"}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    private func matarHijoDe(_ pidArchivo: URL) {
        let archivo = pidArchivo.path + ".hijo"
        guard let texto = try? String(contentsOfFile: archivo, encoding: .utf8),
              let id = Int32(texto.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        if kill(id, 0) == 0 { kill(id, SIGKILL) }
    }

    @Test("cerrar suelta el lector de salida aunque un hijo conserve el descriptor escritor")
    func cerrarSueltaElLectorDeSalida() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-fd-cierre-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let pid = base.appendingPathComponent("pid")
        let preparado = base.appendingPathComponent("preparado")
        let liberar = base.appendingPathComponent("liberar")
        let resultado = base.appendingPathComponent("resultado")
        for fifo in [preparado, liberar, resultado] {
            let creado = fifo.path.withCString { Darwin.mkfifo($0, mode_t(0o600)) }
            guard creado == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }

        let preparadoFD = preparado.path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK) }
        let liberarFD = liberar.path.withCString { Darwin.open($0, O_RDWR | O_NONBLOCK) }
        let resultadoFD = resultado.path.withCString { Darwin.open($0, O_RDONLY | O_NONBLOCK) }
        guard preparadoFD >= 0, liberarFD >= 0, resultadoFD >= 0 else {
            if preparadoFD >= 0 { Darwin.close(preparadoFD) }
            if liberarFD >= 0 { Darwin.close(liberarFD) }
            if resultadoFD >= 0 { Darwin.close(resultadoFD) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer {
            Darwin.close(preparadoFD)
            Darwin.close(liberarFD)
            Darwin.close(resultadoFD)
        }

        let ejecutable = base.appendingPathComponent("omp")
        try """
        #!/bin/sh
        echo $$ > '\(pid.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"lento"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"parcial"}}' ;;
            *'"type":"abort"'*)
              echo '{"type":"response","command":"abort","success":true}'
              (
                trap '' HUP TERM PIPE
                exec 3> '\(resultado.path)'
                printf 'preparado\\n' > '\(preparado.path)'
                IFS= read -r _ < '\(liberar.path)'
                if printf 'marco-viejo\\n' 2>/dev/null; then
                  printf 'lector-abierto\\n' >&3
                else
                  printf 'lector-cerrado\\n' >&3
                fi
              ) </dev/null &
              echo $! > '\(pid.path).hijo' ;;
          esac
        done
        """.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)

        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        defer { matarHijoDe(pid) }
        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value

        var barrera = pollfd(fd: preparadoFD, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&barrera, 1, 10_000) > 0 else {
            await transporte.cerrar()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
        }
        await transporte.cerrar()

        let senal = Array("liberar\n".utf8)
        let escritos = senal.withUnsafeBytes { Darwin.write(liberarFD, $0.baseAddress, $0.count) }
        guard escritos == senal.count else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

        var estado = pollfd(fd: resultadoFD, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&estado, 1, 10_000) > 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
        }
        var bytes = [UInt8](repeating: 0, count: 64)
        let leidos = bytes.withUnsafeMutableBytes { Darwin.read(resultadoFD, $0.baseAddress, $0.count) }
        let informe = leidos > 0 ? String(decoding: bytes.prefix(Int(leidos)), as: UTF8.self) : ""
        #expect(informe.contains("lector-cerrado\n") && !informe.contains("lector-abierto\n"),
                "salida del hijo: \(informe.debugDescription); el extremo lector debe quedar cerrado")
    }

    /// Primer turno lento y abortado (vencido el plazo se rehace la sesión); el turno siguiente debe
    /// recibir solo su propia respuesta sin que la salida vieja lo corte ni le añada texto.
    private func verificarSalidaViejaNoAlcanzaElTurnoNuevo(lineaTardia: String?) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-hijo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let pid = base.appendingPathComponent("pid")
        let marca = base.appendingPathComponent("marca")
        let sello = base.appendingPathComponent("sello")
        let ejecutable = try ejecutableConHijoQueRetieneSalida(
            directorio: base, pidArchivo: pid, marca: marca, sello: sello, lineaTardia: lineaTardia)
        let transporte = TransporteSesionHarness(configuracion: configuracion(binario: ejecutable))
        defer { matarHijoDe(pid) }

        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        var segundo: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(solicitud("hola")) { segundo.append(evento) }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(segundo == [.texto("Hay 3"),
                            .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))],
                "el turno nuevo termina con su propia respuesta, sin texto ni cierre del proceso viejo")
        let pidNuevo = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pidNuevo != pidAnterior, "el turno nuevo corre en una sesión omp nueva")
        await transporte.cerrar()
    }

    @Test("un hijo que retiene la salida vieja y la cierra durante el turno nuevo no lo corta", .timeLimit(.minutes(15)))
    func hijoQueRetieneLaSalidaNoCortaElTurnoNuevo() async throws {
        try await verificarSalidaViejaNoAlcanzaElTurnoNuevo(lineaTardia: nil)
    }

    @Test("las líneas tardías del proceso viejo no llegan al turno nuevo", .timeLimit(.minutes(15)))
    func lineasTardiasDelProcesoViejoNoLleganAlTurnoNuevo() async throws {
        try await verificarSalidaViejaNoAlcanzaElTurnoNuevo(lineaTardia: "tardío")
    }

    @Test("el contexto reenviado conserva los mensajes previos con texto y deja el actual al final")
    func contextoReenvioFormato() {
        let previos = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "   "),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
        ]
        let texto = ContextoSesionOmp.mensaje(actual: "¿Cuál es mi color favorito?", previos: previos)
        #expect(texto.hasPrefix("Conversación anterior de este chat:\n"))
        #expect(texto.contains("Usuario: Mi color favorito es el verde"))
        #expect(texto.contains("Asistente: Lo recordaré"))
        #expect(texto.contains("[Fin de la conversación anterior]"))
        #expect(texto.hasSuffix("¿Cuál es mi color favorito?"))
        #expect(ContextoSesionOmp.mensaje(actual: "hola", previos: [MensajeSolicitudVLM]()) == "hola")
    }

    @Test("el contexto reenviado respeta el tope y conserva los mensajes más recientes")
    func contextoReenvioTope() {
        let relleno = String(repeating: "x", count: 400)
        let previos = [
            MensajeSolicitudVLM(rol: .usuario, texto: "inicio-\(relleno)"),
            MensajeSolicitudVLM(rol: .modelo, texto: "medio-\(relleno)"),
            MensajeSolicitudVLM(rol: .usuario, texto: "reciente-\(relleno)"),
        ]
        let texto = ContextoSesionOmp.mensaje(actual: "actual", previos: previos, tope: 1000)
        #expect(texto.count <= 1000 + "actual".count)
        #expect(texto.contains("reciente-"))
        #expect(texto.contains("medio-"))
        #expect(!texto.contains("inicio-"), "se descartan los mensajes más antiguos que no caben")
        #expect(texto.hasSuffix("actual"))

        let enorme = String(repeating: "y", count: 2000)
        let recortado = ContextoSesionOmp.mensaje(actual: "actual",
                                                  previos: [MensajeSolicitudVLM(rol: .usuario, texto: enorme)],
                                                  tope: 400)
        #expect(recortado.count <= 400 + "actual".count)
        #expect(recortado.contains("…[recortado]"))
        #expect(recortado.hasSuffix("actual"))
    }

    /// omp falso que anota cada prompt recibido en el fichero indicado. Con «lento» no cierra el
    /// turno (vence la espera del aborto y la sesión se rehace); si el prompt contiene «rechazar»
    /// contesta con `response success:false`; si contiene «romper-marco» escribe una línea que no
    /// se decodifica; con el resto responde «hecho».
    private func ejecutableQueAnotaPrompts(directorio: URL, pidArchivo: URL, promptsArchivo: URL) throws -> URL {
        let ejecutable = directorio.appendingPathComponent("omp")
        let guion = """
        #!/bin/sh
        echo $$ > '\(pidArchivo.path)'
        echo '{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576}'
        while IFS= read -r linea; do
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_ui_filtrar"}]}}' ;;
            *'"type":"abort"'*)
              echo '{"type":"response","command":"abort","success":true}' ;;
            *'"lento"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"parcial"}}' ;;
            *'"prompt"'*)
              printf '%s\n' "$linea" >> '\(promptsArchivo.path)'
              case "$linea" in
                *rechazar*)
                  echo '{"type":"response","command":"prompt","success":false,"error":"ocupado"}' ;;
                *romper-marco*)
                  echo 'esto no es un marco' ;;
                *)
                  echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hecho"}}'
                  echo '{"type":"agent_end"}' ;;
              esac ;;
          esac
        done
        """
        try guion.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return ejecutable
    }

    @Test("tras rehacer la sesión, el primer turno reenvía la conversación previa con límite y solo una vez", .timeLimit(.minutes(15)))
    func sesionRehechaConservaLaConversacion() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let pid = base.appendingPathComponent("pid")
        let prompts = base.appendingPathComponent("prompts")
        let transporte = TransporteSesionHarness(configuracion: configuracion(
            binario: try ejecutableQueAnotaPrompts(directorio: base, pidArchivo: pid, promptsArchivo: prompts)))

        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        let previos = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Recuerda que mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
            MensajeSolicitudVLM(rol: .usuario, texto: "¿Cuál es mi color favorito?"),
        ]
        var segundo: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(SolicitudChatVLM(mensajes: previos, razonamiento: .off)) {
                segundo.append(evento)
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(segundo == [.texto("hecho"),
                            .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))])
        let pidNuevo = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pidNuevo != pidAnterior, "la sesión se rehízo en otro proceso")

        let lineas = try String(contentsOf: prompts, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lineas.count == 1)
        let objeto = try JSONSerialization.jsonObject(with: Data(lineas[0].utf8)) as? [String: Any]
        let reenviado = objeto?["message"] as? String ?? ""
        #expect(reenviado.contains("Usuario: Recuerda que mi color favorito es el verde"))
        #expect(reenviado.contains("Asistente: Lo recordaré"))
        #expect(reenviado.contains("¿Cuál es mi color favorito?"))
        #expect(reenviado.count <= ContextoSesionOmp.topeCaracteres + "¿Cuál es mi color favorito?".count)

        // Un segundo turno en la misma sesión nueva no repite la conversación previa.
        let terceros = previos + [
            MensajeSolicitudVLM(rol: .modelo, texto: "hecho"),
            MensajeSolicitudVLM(rol: .usuario, texto: "tercera pregunta"),
        ]
        do {
            for try await _ in transporte.responder(SolicitudChatVLM(mensajes: terceros, razonamiento: .off)) {}
        } catch {
            await transporte.cerrar()
            throw error
        }
        let lineasFinales = try String(contentsOf: prompts, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lineasFinales.count == 2)
        let segundoObjeto = try JSONSerialization.jsonObject(with: Data(lineasFinales[1].utf8)) as? [String: Any]
        #expect(segundoObjeto?["message"] as? String == "tercera pregunta")
        await transporte.cerrar()
    }

    @Test("un prompt rechazado tras rehacer la sesión no da el contexto por enviado: el turno siguiente lo reenvía", .timeLimit(.minutes(15)))
    func rechazoDelPrimerPromptReenviaElContexto() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let pid = base.appendingPathComponent("pid")
        let prompts = base.appendingPathComponent("prompts")
        let transporte = TransporteSesionHarness(configuracion: configuracion(
            binario: try ejecutableQueAnotaPrompts(directorio: base, pidArchivo: pid, promptsArchivo: prompts)))

        let primero = Task {
            for try await evento in transporte.responder(solicitud("lento")) {
                if case .texto = evento { await transporte.detener() }
            }
        }
        try await primero.value
        let pidAnterior = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        let rechazo = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Recuerda que mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
            MensajeSolicitudVLM(rol: .usuario, texto: "rechazar"),
        ]
        var rechazado: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(SolicitudChatVLM(mensajes: rechazo, razonamiento: .off)) {
                rechazado.append(evento)
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(rechazado == [.error("ocupado")], "omp rechaza el primer prompt de la sesión rehecha")
        let pidTrasRechazo = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pidTrasRechazo != pidAnterior, "la sesión rehecha corre en otro proceso")

        let siguiente = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Recuerda que mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
            MensajeSolicitudVLM(rol: .usuario, texto: "tercera pregunta"),
        ]
        var aceptado: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(SolicitudChatVLM(mensajes: siguiente, razonamiento: .off)) {
                aceptado.append(evento)
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(aceptado == [.texto("hecho"),
                             .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))])
        let pidSiguiente = try String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pidSiguiente == pidTrasRechazo, "el rechazo no rehace la sesión: el proceso sigue vivo")

        let lineas = try String(contentsOf: prompts, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lineas.count == 2)
        let segundoObjeto = try JSONSerialization.jsonObject(with: Data(lineas[1].utf8)) as? [String: Any]
        let reenviado = segundoObjeto?["message"] as? String ?? ""
        #expect(reenviado.contains("Conversación anterior de este chat:"))
        #expect(reenviado.contains("Usuario: Recuerda que mi color favorito es el verde"))
        #expect(reenviado.contains("Asistente: Lo recordaré"))
        #expect(reenviado.hasSuffix("tercera pregunta"))
        await transporte.cerrar()
    }

    @Test("un marco ilegible en el turno 1 no hace que el turno 2 reenvíe el contexto previo", .timeLimit(.minutes(15)))
    func marcoIlegibleNoReenviaElContexto() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let pid = base.appendingPathComponent("pid")
        let prompts = base.appendingPathComponent("prompts")
        let transporte = TransporteSesionHarness(configuracion: configuracion(
            binario: try ejecutableQueAnotaPrompts(directorio: base, pidArchivo: pid, promptsArchivo: prompts)))

        let primero = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Recuerda que mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
            MensajeSolicitudVLM(rol: .usuario, texto: "romper-marco"),
        ]
        var eventosPrimero: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(SolicitudChatVLM(mensajes: primero, razonamiento: .off)) {
                eventosPrimero.append(evento)
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(eventosPrimero == [.error(TextosZona02a.t("zona02a.asistentetransportesesionharness.001"))],
                "la línea ilegible cierra el turno 1 con el error de marco")

        let segundo = [
            MensajeSolicitudVLM(rol: .usuario, texto: "Recuerda que mi color favorito es el verde"),
            MensajeSolicitudVLM(rol: .modelo, texto: "Lo recordaré"),
            MensajeSolicitudVLM(rol: .usuario, texto: "romper-marco"),
            MensajeSolicitudVLM(rol: .usuario, texto: "segunda pregunta"),
        ]
        var eventosSegundo: [EventoChatVLM] = []
        do {
            for try await evento in transporte.responder(SolicitudChatVLM(mensajes: segundo, razonamiento: .off)) {
                eventosSegundo.append(evento)
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        #expect(eventosSegundo == [.texto("hecho"),
                                   .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))])
        await transporte.cerrar()

        let lineas = try String(contentsOf: prompts, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lineas.count == 2)
        let primeroObjeto = try JSONSerialization.jsonObject(with: Data(lineas[0].utf8)) as? [String: Any]
        let primerMensaje = primeroObjeto?["message"] as? String ?? ""
        #expect(primerMensaje.contains("Conversación anterior de este chat:"),
                "el turno 1 sí llevaba la conversación previa")
        let segundoObjeto = try JSONSerialization.jsonObject(with: Data(lineas[1].utf8)) as? [String: Any]
        #expect(segundoObjeto?["message"] as? String == "segunda pregunta",
                "tras un marco ilegible, el contexto ya cuenta como enviado y no se reenvía en el turno 2")
    }

    // MARK: la conversación que omp tiene en su contexto

    /// omp falso que anota lo que recibe. A «agota» responde quedándose sin sitio mientras razona.
    private func ejecutableQueAnota(en base: URL) throws -> (binario: URL, recibido: URL) {
        let ejecutable = base.appendingPathComponent("omp"), recibido = base.appendingPathComponent("recibido")
        try """
        #!/bin/sh
        while IFS= read -r linea; do
          printf '%s\\n' "$linea" >> '\(recibido.path)'
          case "$linea" in
            *'"get_state"'*)
              echo '{"type":"response","command":"get_state","success":true,"data":{"dumpTools":[{"name":"mcp__brida_estado"}]}}' ;;
            *'"set_event_filter"'*) echo '{"type":"response","command":"set_event_filter","success":false,"error":"no lo conozco"}' ;;
            *'"type":"abort"'*) echo '{"type":"agent_end"}' ;;
            # Lo que manda calentar sigue escribiendo hasta que lo cortan.
            *'"message":"."'*) echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hola"}}' ;;
            *agota*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"mmm"}}'
              echo '{"type":"message_end","message":{"role":"assistant","stopReason":"length","content":[{"type":"thinking","thinking":"mmm"}],"usage":{"input":5,"cacheRead":95,"output":9}}}' ;;
            *falla*)
              echo '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"No cabe en la memoria.","content":[]}}'
              echo '{"type":"agent_end"}' ;;
            *consulta*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Lo miro."}}'
              echo '{"type":"tool_execution_start","toolName":"mcp__brida_estado","args":{}}'
              echo '{"type":"tool_execution_end","toolName":"mcp__brida_estado","result":{"content":[]}}'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Tienes"}}'
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":" uno."}}'
              echo '{"type":"agent_end"}' ;;
            *'"type":"prompt"'*)
              echo '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Vale"}}'
              echo '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","duration":2500,"ttft":500,"content":[{"type":"text","text":"Vale"}],"usage":{"input":5,"cacheRead":95,"output":40}}}'
              echo '{"type":"agent_end"}' ;;
          esac
        done
        """.write(to: ejecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return (ejecutable, recibido)
    }

    private func conOmpQueAnota(razonan: Set<String> = ["modelo-1"],
                                _ cuerpo: (TransporteSesionHarness, _ ordenes: () throws -> [[String: Any]]) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-anota-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let (binario, recibido) = try ejecutableQueAnota(en: base)
        var ajustada = configuracion(binario: binario)
        ajustada.razonan = razonan
        let transporte = TransporteSesionHarness(configuracion: ajustada)
        do {
            try await cuerpo(transporte) {
                try String(contentsOf: recibido, encoding: .utf8).split(separator: "\n").compactMap {
                    try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
                }.filter { !["get_state", "set_event_filter"].contains($0["type"] as? String) }
            }
        } catch {
            await transporte.cerrar()
            throw error
        }
        await transporte.cerrar()
    }

    private func turno(_ transporte: TransporteSesionHarness, _ mensajes: [(RolSolicitudVLM, String)], imagenes: [String] = [],
                       _ nivel: RazonamientoVLM = .auto) async throws -> [EventoChatVLM] {
        var todos = mensajes.map { MensajeSolicitudVLM(rol: $0.0, texto: $0.1) }
        let ultimo = todos.removeLast()
        todos.append(MensajeSolicitudVLM(rol: .usuario, texto: ultimo.texto, imagenes: imagenes))
        var eventos: [EventoChatVLM] = []
        for try await evento in transporte.responder(SolicitudChatVLM(mensajes: todos, razonamiento: nivel)) { eventos.append(evento) }
        return eventos
    }

    private func tipos(_ ordenes: [[String: Any]]) -> [String] { ordenes.compactMap { $0["type"] as? String } }

    /// Sin esto, regenerar o editar dejaba en omp la respuesta vieja y el modelo seguía contestando a ella.
    @Test("Una conversación que sigue no se repite; editarla, regenerarla o ramificarla empieza otra limpia con lo que vale")
    func historialQueCambia() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            _ = try await turno(transporte, [(.usuario, "uno")])
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos")])
            #expect(try tipos(ordenes()) == ["prompt", "prompt"])
            #expect(try ordenes().last?["message"] as? String == "dos")

            // Editar «dos»: omp aún tiene la versión anterior.
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos, mejor")])
            #expect(try tipos(ordenes()).suffix(2) == ["new_session", "prompt"])
            let editado = try #require(try ordenes().last?["message"] as? String)
            #expect(editado.contains("Usuario: uno") && editado.hasSuffix("dos, mejor") && !editado.contains("dos\n"))

            // Regenerar: el mismo mensaje otra vez.
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos, mejor")])
            #expect(try tipos(ordenes()).suffix(2) == ["new_session", "prompt"])
        }
    }

    @Test("Las imágenes llegan a omp como imágenes, y una que ya tiene no se manda otra vez")
    func imagenes() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            let foto = "data:image/png;base64,QUJD"
            _ = try await turno(transporte, [(.usuario, "¿Qué ves?")], imagenes: [foto])
            #expect(try ordenes().last?["images"] as? [[String: String]] == [["type": "image", "mimeType": "image/png", "data": "QUJD"]])
            _ = try await turno(transporte, [(.usuario, "¿Qué ves?"), (.modelo, "Vale"), (.usuario, "¿Y el fondo?")], imagenes: [foto])
            #expect(try ordenes().last?["images"] == nil)
            _ = try await turno(transporte, [(.usuario, "¿Qué ves aquí?")], imagenes: [foto])
            #expect(try ordenes().last?["images"] != nil, "en una sesión nueva ya no la tiene")
        }
    }

    @Test("El nivel de razonamiento que elige la persona llega al modelo; en «Automático» no se le dice nada")
    func nivelElegido() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            _ = try await turno(transporte, [(.usuario, "uno")])
            #expect(try tipos(ordenes()) == ["prompt"])
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos")], .off)
            #expect(try tipos(ordenes()) == ["prompt", "set_model", "set_thinking_level", "prompt"])
            #expect(try ordenes()[1]["provider"] as? String == AgenteOmpAislado.proveedorConNivel)
            #expect(try ordenes()[2]["level"] as? String == "off")
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos"), (.usuario, "tres")], .off)
            #expect(try tipos(ordenes()).count == 5, "lo que no cambia no se repite")
        }
        try await conOmpQueAnota(razonan: []) { transporte, ordenes in
            _ = try await turno(transporte, [(.usuario, "uno")], .high)
            #expect(try tipos(ordenes()) == ["prompt"], "a un modelo que no lo entiende no se le manda")
        }
    }

    @Test("Cambiar de modelo no reabre la sesión")
    func otroModelo() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            _ = try await turno(transporte, [(.usuario, "uno")])
            await transporte.usar(modelo: "org/otro")
            _ = try await turno(transporte, [(.usuario, "uno"), (.modelo, "Vale"), (.usuario, "dos")])
            #expect(try tipos(ordenes()) == ["prompt", "set_model", "prompt"])
            #expect(try ordenes()[1]["modelId"] as? String == "org/otro")
        }
    }

    @Test("Calentar corta en cuanto el modelo contesta y no deja rastro en la conversación")
    func calentar() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            #expect(await transporte.calentar(modelo: "modelo-1", razonamiento: .auto) == false, "sin preparar no hay a quién")
            try await transporte.preparar()
            #expect(await transporte.calentar(modelo: "modelo-1", razonamiento: .auto))
            let eventos = try await turno(transporte, [(.usuario, "uno")])
            #expect(eventos.contains(.texto("Vale")))
            #expect(try tipos(ordenes()) == ["prompt", "abort", "new_session", "prompt"])
            #expect(try ordenes().last?["message"] as? String == "uno", "lo que manda calentar no pasa por ser de la persona")
        }
    }

    @Test("Quedarse sin sitio razonando acaba el turno y lo dice, en vez de dejar que omp lo repita")
    func sinSitioRazonando() async throws {
        try await conOmpQueAnota { transporte, ordenes in
            let eventos = try await turno(transporte, [(.usuario, "agota")])
            #expect(eventos.last == .fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: true, modelo: nil)))
            #expect(await esperarConPlazo { (try? tipos(ordenes())) == ["prompt", "abort"] })
        }
    }

    @Test("Un fallo del modelo se enseña con su causa, y las cifras no cuentan como escritura lo que tardan las herramientas")
    func falloYCifras() async throws {
        try await conOmpQueAnota { transporte, _ in
            #expect(try await turno(transporte, [(.usuario, "falla")]).last == .error("No cabe en la memoria."))
            let eventos = try await turno(transporte, [(.usuario, "uno")])
            #expect(eventos.contains(.metricas(MetricasRespuestaVLM(tokensEntrada: 100, tokensSalida: 40, decodeTokS: 20))))
        }
    }

    @Test("Lo que dice antes y después de usar una herramienta no sale pegado")
    func parrafosEntreHerramientas() async throws {
        try await conOmpQueAnota { transporte, _ in
            let texto = try await turno(transporte, [(.usuario, "consulta")]).reduce(into: "") { suma, evento in
                if case let .texto(trozo) = evento { suma += trozo }
            }
            #expect(texto == "Lo miro.\n\nTienes uno.")
        }
    }

    @Test("Una persona sin ninguna herramienta permitida no espera a que aparezcan")
    func personaSinHerramientas() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("omp-sin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        var ajustada = configuracion(binario: try ejecutableQueAnota(en: base).binario)
        ajustada.conHerramientas = false
        let transporte = TransporteSesionHarness(configuracion: ajustada, maximoIntentosInventario: 0)
        #expect(try await turno(transporte, [(.usuario, "uno")]).contains(.texto("Vale")))
        await transporte.cerrar()
    }

    @Test("El contexto que se reenvía crece con la ventana del modelo, con un tope")
    func topeSegunLaVentana() {
        #expect(ContextoSesionOmp.tope(contexto: nil) == 12_000 && ContextoSesionOmp.tope(contexto: 8_192) == 12_000)
        #expect(ContextoSesionOmp.tope(contexto: 131_072) == 131_072 && ContextoSesionOmp.tope(contexto: 1_048_576) == 240_000)
    }
}
