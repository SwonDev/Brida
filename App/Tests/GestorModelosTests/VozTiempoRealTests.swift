//
//  VozTiempoRealTests.swift — servicios locales y protocolos sin modelos reales
//
//  Las respuestas `*_real.json` son capturas en solo lectura del CLI del
//  backend. El canal WebSocket es un doble: ninguna prueba abre red, pide el
//  micrófono ni arranca un modelo.
//

import Foundation
import Synchronization
@testable import GestorModelosCore
@testable import GestorModelos
import Testing

private actor CanalSimulado: CanalRealtimeVoz, Sendable {
    private(set) var conectado: URL?
    private(set) var token: String?
    private(set) var enviados: [String] = []
    private(set) var binarios: Int = 0
    private var eventos: [EventoRealtimeVoz]

    init(_ eventos: [EventoRealtimeVoz] = []) { self.eventos = eventos }

    func conectar(url: URL, token: String, cabecera: String) async {
        conectado = url
        self.token = token
    }

    func enviar(texto: String) async { enviados.append(texto) }
    func enviar(audio: Data) async { binarios += 1 }

    func siguienteEvento() async -> EventoRealtimeVoz? {
        eventos.isEmpty ? nil : eventos.removeFirst()
    }

    private(set) var cerrado = false

    func cerrar() async {
        token = nil
        cerrado = true
    }
}

private final class EngancheSimulado: IndicadorVozTiempoReal, @unchecked Sendable {
    private let candado = NSLock()
    private(set) var niveles: [(Float, Float, String)] = []

    func actualizar(nivelEntrada: Float, nivelSalida: Float, fase: String) {
        candado.lock()
        niveles.append((nivelEntrada, nivelSalida, fase))
        candado.unlock()
    }

    var ultimo: (Float, Float, String)? {
        candado.lock(); defer { candado.unlock() }
        return niveles.last
    }
}

@Suite("Voz en tiempo real — contrato y cliente simulado", .estadoDePruebaPropio)
struct VozTiempoRealTests {
    private func estado(_ nombre: String) throws -> EstadoServicioVoz {
        try Fixture.decodificar(EstadoServicioVoz.self, nombre)
    }

    @Test("El WebSocket no reutiliza proxy, cookies, caché ni credenciales persistentes")
    func configuracionWebSocketAislada() {
        let configuracion = ClienteWebSocketRealtimeVoz.configuracionEfimeraSinProxy()
        #expect(configuracion.connectionProxyDictionary != nil)
        #expect(configuracion.connectionProxyDictionary?.isEmpty == true)
        #expect(configuracion.httpCookieStorage == nil)
        #expect(configuracion.httpShouldSetCookies == false)
        #expect(configuracion.httpCookieAcceptPolicy == .never)
        #expect(configuracion.urlCache == nil)
        #expect(configuracion.urlCredentialStorage == nil)
        #expect(configuracion.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test("Los verbos de servicio están en la allowlist con su forma exacta")
    func allowlist() {
        #expect(OrdenBackend(argv: ["voz-servicio", "estado", "--json"]) == .vozServicioEstado)
        #expect(OrdenBackend(argv: ["voz-servicio", "iniciar", "--json"]) == .vozServicioIniciar)
        #expect(OrdenBackend(argv: ["voz-servicio", "parar", "--json"]) == .vozServicioParar)
        #expect(OrdenBackend(argv: ["haru-servicio", "estado", "--json"]) == .haruServicioEstado)
        #expect(OrdenBackend(argv: ["haru-servicio", "parar", "--json"]) == .haruServicioParar)
        #expect(OrdenBackend(argv: ["haru-servicio", "iniciar", "--json-stdin"]) == .haruServicioIniciar)
        #expect(OrdenBackend.haruServicioIniciar.argumentos == ["haru-servicio", "iniciar", "--json-stdin"])
        #expect(OrdenBackend.haruServicioIniciar.usaStdinJSON)
        #expect(OrdenBackend.vozServicioIniciar.usaStdinJSON == false)
        #expect(OrdenBackend.vozServicioIniciar.familiaTrabajo == nil)
        #expect(OrdenBackend(argv: ["haru-servicio", "iniciar", "--json"]) == nil)
        for (orden, argv) in [(OrdenBackend.vozServicioOpciones, ["voz-servicio", "opciones", "--json"]),
                              (.vozServicioElegir, ["voz-servicio", "elegir", "--json-stdin"]),
                              (.vozServicioMedir, ["voz-servicio", "medir", "--json-stdin"])] {
            #expect(OrdenBackend(argv: argv) == orden)
            #expect(orden.argumentos == argv)
            #expect(orden.usaStdinJSON == (argv.last == "--json-stdin"))
        }
        #expect(OrdenBackend.vozServicioMedir.familiaTrabajo == "B10")
        #expect(OrdenBackend.esDenegada(["voz-servicio", "estado", "--json"]) == false)
    }

    @Test("La app espera más que el servicio a que cargue un modelo, y si no llega lo dice")
    func plazos() {
        for orden in [OrdenBackend.vozServicioIniciar, .vozServicioIniciarTTS] { #expect(orden.tiempoMaximo ?? .zero > .seconds(180)) }
        for orden in [OrdenBackend.haruServicioIniciar, .vlmServicioIniciar] { #expect(orden.tiempoMaximo ?? .zero > .seconds(300)) }
        #expect(AlmacenVozTiempoReal.texto(RunnerError.tiempoAgotado) == TextosZona02d.t("voz.tarda-demasiado"))
    }

    @Test("La respuesta real del CLI se decodice sin inventar campos")
    func estadosReales() throws {
        let voxtral = try estado("voz_servicio_estado_real")
        let haru = try estado("haru_servicio_estado_real")
        #expect(voxtral.estado == "parado")
        #expect(voxtral.cabeceraToken == "X-Gestor-Token")
        #expect(voxtral.reposo_s == 600)
        #expect(haru.muestreoHz == 24_000)
        #expect(haru.muestrasPorTrama == 3200)
        #expect(haru.token == nil)
        let activo = try estado("voz_servicio_activo_sintetico")
        #expect(activo.activo && activo.url?.lastPathComponent == "realtime")
        let aplazado = try estado("servicio_aplazado_sintetico")
        #expect(aplazado.aplazadoMotivo?.contains("memoria") == true)
    }

    @Test("El protocolo traduce el dictado (OpenAI Realtime) y Haru")
    func protocolo() {
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"type":"session.created"}"#) == .listo)
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"type":"conversation.item.input_audio_transcription.delta","delta":"hola"}"#)
                == .textoParcial("hola"))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"hola mundo"}"#)
                == .textoFinal("hola mundo"))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"listo"}"#) == .listo)
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"texto","texto":"sí"}"#) == .textoFinal("sí"))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"fin"}"#) == .fin)
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"error","codigo":"contenido"}"#) == .error("contenido"))
        #expect(ProtocoloRealtimeVoz.evento(texto: "no es json") == nil)
        #expect(ProtocoloRealtimeVoz.eventoInicioDictado.contains("audio/pcm"))
        #expect(ProtocoloRealtimeVoz.eventoInicioDictado.contains("turn_detection"))
        #expect(ProtocoloRealtimeVoz.eventoFin == #"{"tipo":"fin"}"#)
    }

    @Test("El cliente solo usa los verbos de servicio y el consentimiento exacto")
    func cliente() async throws {
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .vozServicioEstado, .vozServicioIniciar, .vozServicioParar:
                return try respuestaFixture(orden, "voz_servicio_estado_real").get()
            case .haruServicioEstado, .haruServicioParar:
                return try respuestaFixture(orden, "haru_servicio_estado_real").get()
            case .haruServicioIniciar:
                return try respuestaFixture(orden, "haru_servicio_activo_sintetico").get()
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let estado = try await cliente.vozServicioEstado()
        #expect(estado.estado == "parado")
        let haru = try await cliente.haruServicioIniciar(
            EntradaHaruServicio(referencia: "/volumen-simulado/AI/generaciones/entradas/voz.wav",
                                consentimiento: "autorizada", sistema: "Responde breve"))
        #expect(haru.activo)
        let instantanea = registro.snapshot()
        #expect(instantanea.ordenes.contains(.vozServicioEstado))
        #expect(instantanea.ordenes.contains(.haruServicioIniciar))
        let json = try #require(instantanea.stdin.first)
        let objeto = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(objeto["consentimiento"] as? String == "autorizada")
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["sistema"] as? String == "Responde breve")
    }

    @Test("El dictado acumula texto y publica niveles al enganche del Voice Pixel")
    @MainActor
    func dictadoSimulado() async throws {
        let canal = CanalSimulado([
            .listo, .textoParcial("Buenas"), .textoFinal("Buenas tardes"), .fin,
        ])
        let almacen = AlmacenVozTiempoReal(
            cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
                try respuestaFixture(orden, "voz_servicio_estado_real").get()
            }), canal: canal)
        let enganche = EngancheSimulado()
        almacen.enganche = enganche
        almacen.servicio = try estado("voz_servicio_activo_sintetico")
        almacen.fase = .escuchando
        almacen.nivelEntrada = 0.4
        for evento in [EventoRealtimeVoz.listo, .textoParcial("Buenas"), .textoFinal("Buenas tardes")] {
            await almacen.recibir(evento)
        }
        #expect(almacen.turnos.map(\.texto) == ["Buenas tardes"])
        #expect(almacen.transcripcion == "Buenas tardes")
        #expect(almacen.textoParcial.isEmpty)
        #expect(enganche.ultimo?.2 == AlmacenVozTiempoReal.Fase.escuchando.rawValue)
        await almacen.parar()
        #expect(almacen.fase == .parado)
        #expect(almacen.nivelEntrada == 0)
        #expect(enganche.ultimo?.2 == AlmacenVozTiempoReal.Fase.parado.rawValue)
    }

    @Test("El texto parcial del dictado se acumula: el servicio envía solo lo nuevo")
    @MainActor
    func parcialAcumulado() async {
        let almacen = AlmacenVozTiempoReal(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), canal: CanalSimulado())
        for trozo in ["Buenas", " tardes", ", equipo"] { await almacen.recibir(.textoParcial(trozo)) }
        #expect(almacen.textoParcial == "Buenas tardes, equipo")
        await almacen.recibir(.textoFinal(""))
        #expect(almacen.textoParcial.isEmpty)
        #expect(almacen.turnos.isEmpty)
    }

    @Test("El turno se cierra una sola vez, tras el silencio que sigue a la voz")
    func cierreTrasSilencio() {
        var cierre = CierreTurnoVoz()
        let cierre1 = cierre.cerrar(ahoraNs: 9_000, silencioNs: 100)
        #expect(!cierre1)
        cierre.registrar(nivel: 0.5, finNs: 1_000, reproduciendo: false)
        let cierre2 = cierre.cerrar(ahoraNs: 1_099, silencioNs: 100)
        #expect(!cierre2)
        let cierre3 = cierre.cerrar(ahoraNs: 1_100, silencioNs: 100)
        #expect(cierre3)
        let cierre4 = cierre.cerrar(ahoraNs: 2_000, silencioNs: 100)
        #expect(!cierre4)
    }

    @Test("Al detener el dictado se cierra el turno y se espera su texto antes de soltar el canal")
    @MainActor
    func detenerNoPierdeElUltimoTurno() async throws {
        let canal = CanalSimulado()
        let fuente = FuenteAudioFalsa()
        let almacen = AlmacenVozTiempoReal(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), canal: canal,
            fabricaFuente: { ajustes, formato, entrega in
                fuente.preparar(ajustes: ajustes, formato: formato, entrega: entrega)
                return fuente
            })
        almacen.fase = .escuchando
        almacen.grabando = true
        try almacen.iniciarCaptura()
        let enviar = try #require(fuente.entrega)
        enviar(TramaCapturadaVoz(niveles: [0.5], finesNs: [RelojHost.ahoraNs()], pcm: Data(count: 960)))
        await esperarCondicion({ almacen.nivelEntrada > 0 })
        let parada = Task { await almacen.parar() }
        await esperarCondicion({ almacen.fase == .procesando })
        #expect(await canal.enviados.last == ProtocoloRealtimeVoz.eventoCierreDictado)
        #expect(await canal.cerrado == false)
        await almacen.recibir(.textoFinal("Lo último que dije"))
        await parada.value
        #expect(almacen.transcripcion == "Lo último que dije")
        #expect(almacen.fase == .parado)
        #expect(await canal.cerrado)
    }

    @Test("La elección se guarda, vuelve a la automática y sigue el banco que ya estaba en marcha")
    @MainActor
    func eleccionYBanco() async throws {
        let consultas = Mutex(0)
        let entradas = Registro()
        let almacen = AlmacenEleccionVoz(cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: entradas) { orden in
            func respuesta(_ json: String) -> RespuestaRunner {
                RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
            }
            let modelo = #""alias":"qwen3-tts","modelo":"hf:q@r","nombre":"Qwen3-TTS","voces":["serena","ryan"],"voz":"serena","idioma":"auto""#
            switch orden {
            case .vozServicioOpciones, .vozServicioElegir:
                let elegida = orden == .vozServicioElegir
                return respuesta("""
                {"version_contrato":1,"idioma":"es","medido":null,"medidas_vigentes":false,"error":null,
                 "midiendo":\(consultas.withLock { $0 } == 0 ? "\"b1\"" : "null"),
                 "tts":{"elegido":{\(modelo),"motivo_texto":"Porque sí"},"automatico":\(!elegida),
                        "instalados":[{\(modelo),"habla_idioma":true,"reserva":false,"medidas":{}}]},
                 "dictado":{"elegido":null,"automatico":true,"instalados":[]}}
                """)
            case .trabajoEstado("b1"):
                // Cada estado dura bastantes lecturas: la prueba lo busca cada 10 ms.
                let vuelta = consultas.withLock { $0 += 1; return $0 }
                return respuesta("""
                {"version_contrato":1,"job_id":"b1","estado":"\(vuelta < 40 ? "ejecutando" : "completado")","error":null,
                 "modelo":{"numero":2,"total":4,"nombre":"Qwen3-TTS"},"cancelable":\(vuelta < 40),
                 "aplazado":\(vuelta < 20 ? #"{"motivo":"La voz está en uso."}"# : "null"),
                 "saltados":[{"nombre":"Voxtral","motivo":"no cabe en memoria"}]}
                """)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }), pausa: .milliseconds(5))
        await almacen.cargar()
        #expect(almacen.seleccion(.tts) == .automatica)
        await esperarCondicion({ almacen.banco?.aplazadoMotivo == "La voz está en uso." })
        await esperarCondicion({ almacen.banco?.terminado == true })
        #expect(almacen.banco?.aplazadoMotivo == nil)
        #expect(almacen.banco?.fraccion == 0.25)
        #expect(almacen.banco?.saltados.first?.motivo == "no cabe en memoria")
        #expect(!almacen.midiendo)
        await almacen.elegir(voz: "ryan")
        #expect(almacen.seleccion(.tts) == .modelo("hf:q@r"))
        await almacen.elegir(.tts, .automatica)
        let enviadas = try entradas.snapshot().stdin.map {
            try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        #expect(enviadas.first?["voz"] as? String == "ryan")
        #expect(enviadas.first?["modelo"] as? String == "hf:q@r")
        #expect(enviadas.last?["modelo"] is NSNull)
        #expect(PanelEleccionVoz.nombre(voz: "ef_dora") == "Dora")
        #expect(PanelEleccionVoz.nombre(voz: "serena") == "Serena")
    }

    @Test("La conversación envía fin al parar y no guarda el token")
    @MainActor
    func conversacionSimulada() async throws {
        let canal = CanalSimulado([.listo, .textoFinal("Aquí estoy"), .audio(Data([0, 0, 128, 63])), .fin])
        let registro = Registro()
        let almacen = AlmacenVozTiempoReal(
            cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
                if case .haruServicioParar = orden {
                    return try respuestaFixture(orden, "haru_servicio_estado_real").get()
                }
                return try respuestaFixture(orden, "haru_servicio_activo_sintetico").get()
            }), canal: canal)
        almacen.modo = .conversacion
        almacen.conversador = .haru
        almacen.servicio = try estado("haru_servicio_activo_sintetico")
        almacen.fase = .escuchando
        await almacen.recibir(.textoFinal("Aquí estoy"))
        await almacen.recibir(.audio(Data([0, 0, 128, 63])))
        #expect(almacen.turnos.first?.origen == "Haru")
        #expect(almacen.nivelSalida > 0)
        #expect(almacen.fase == .hablando)
        await almacen.parar()
        let enviados = await canal.enviados
        #expect(enviados.contains(ProtocoloRealtimeVoz.eventoFin))
        #expect(registro.snapshot().ordenes.contains(.haruServicioParar))
        let token = await canal.token
        #expect(token == nil)
    }

    @Test("El nivel de audio se mide de las muestras reales")
    func nivel() {
        var silencio = Data()
        for _ in 0..<100 { silencio.append(contentsOf: [0, 0, 0, 0]) }
        #expect(AlmacenVozTiempoReal.nivel(silencio) == 0)
        var tono = Data()
        for _ in 0..<100 { tono.append(contentsOf: [0, 0, 0x80, 0x3F]) }  // 1,0 en float32 LE
        #expect(AlmacenVozTiempoReal.nivel(tono) > 0.9)
        #expect(AlmacenVozTiempoReal.nivel(Data([0, 0, 0])) == 0)
    }
}
