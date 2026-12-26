//
//  ManosLibresVozTTSServicioTests.swift · TTS caliente en voz-servicio
//
//  Opción A: la respuesta se pide a `/v1/audio/speech` del servicio caliente,
//  en loopback y con su token; el audio se decodifica en memoria. Sin red: el
//  transporte es un doble.
//

import AVFoundation
import Foundation
import Synchronization
@testable import GestorModelosCore
@testable import GestorModelos
import Testing

/// Transporte doble: responde un WAV en memoria o se queda esperando hasta
/// que lo cancelen (para el barge-in).
nonisolated final class TransporteTTSFalso: TransporteTTSVoz {
    private struct Estado: Sendable {
        var peticiones: [URLRequest] = []
        var cancelaciones = 0
        var espera: CheckedContinuation<Void, Never>?
    }

    private let estado = Mutex(Estado())
    private let estadoHTTP: Int
    private let bloquear: Bool

    init(estadoHTTP: Int = 200, bloquear: Bool = false) {
        self.estadoHTTP = estadoHTTP
        self.bloquear = bloquear
    }

    var peticiones: [URLRequest] { estado.withLock { $0.peticiones } }
    var cancelaciones: Int { estado.withLock { $0.cancelaciones } }

    func pedir(_ peticion: URLRequest) async throws -> (Data, HTTPURLResponse) {
        estado.withLock { $0.peticiones.append(peticion) }
        if bloquear {
            await withCheckedContinuation { continuacion in estado.withLock { $0.espera = continuacion } }
            throw CancellationError()
        }
        let url = peticion.url ?? URL(fileURLWithPath: "/")
        let respuesta = HTTPURLResponse(url: url, statusCode: estadoHTTP, httpVersion: nil, headerFields: nil)!
        return (TTSServicioPruebas.wavPCM16(muestras: 2_400), respuesta)
    }

    func cancelarTodo() async {
        let espera = estado.withLock { actual -> CheckedContinuation<Void, Never>? in
            actual.cancelaciones += 1
            defer { actual.espera = nil }
            return actual.espera
        }
        espera?.resume()
    }
}

@Suite("Manos libres · TTS caliente", .estadoDePruebaPropio)
struct TTSServicioPruebas {

    static func servicio(urlHttp: String = "http://127.0.0.1:8743", token: String? = "token-de-prueba",
                         modelo: String? = "kokoro",
                         ficha: [String: Any]? = ["idioma": "e", "voz": "ef_dora"]) throws -> EstadoServicioVoz {
        var objeto: [String: Any] = [
            "version_contrato": 1, "estado": "activo", "url_tiempo_real": NSNull(), "url_http": urlHttp,
            "cabecera_token": "X-Gestor-Token", "modelo": "hf:mlx-community/Kokoro-82M-bf16@rev", "pid": 42,
            "reposo_s": 600, "aplazado": NSNull(), "error": NSNull(), "voces_tts": ["ef_dora", "em_alex"]]
        objeto["token"] = token ?? NSNull()
        objeto["modelo_tts"] = modelo ?? NSNull()
        if let modelo, let ficha {
            let comun: [String: Any] = ["alias": modelo, "modelo": "hf:prueba@rev", "nombre": "Voz de prueba", "voces": []]
            objeto["tts"] = comun.merging(ficha) { $1 }
        }
        return try JSONDecoder().decode(EstadoServicioVoz.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    nonisolated static func wavPCM16(muestras: Int, frecuencia: UInt32 = 24_000) -> Data {
        var datos = Data()
        for i in 0..<muestras {
            let valor = Int16((sin(Double(i) / 6) * 12_000).rounded())
            datos.append(contentsOf: withUnsafeBytes(of: valor.littleEndian) { Array($0) })
        }
        var wav = Data("RIFF".utf8)
        func u32(_ v: UInt32) { wav.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func u16(_ v: UInt16) { wav.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        u32(UInt32(36 + datos.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        u32(16); u16(1); u16(1); u32(frecuencia); u32(frecuencia * 2); u16(2); u16(16)
        wav.append(contentsOf: "data".utf8)
        u32(UInt32(datos.count))
        wav.append(datos)
        return wav
    }

    @Test("La frase se pide a /v1/audio/speech en loopback con el token y vuelve en memoria")
    func pideYDecodifica() async throws {
        let transporte = TransporteTTSFalso()
        let tts = try #require(SintetizadorTTSServicio(servicio: try Self.servicio(), transporte: transporte))
        let audio = try await tts.sintetizar(texto: "  Aquí está el informe.  ")
        #expect(audio.muestras.count == 2_400)
        #expect(audio.frecuencia == 24_000)
        let peticion = try #require(transporte.peticiones.first)
        #expect(peticion.url?.absoluteString == "http://127.0.0.1:8743/v1/audio/speech")
        #expect(peticion.httpMethod == "POST")
        #expect(peticion.value(forHTTPHeaderField: "X-Gestor-Token") == "token-de-prueba")
        let datosCuerpo = try #require(peticion.httpBody)
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: datosCuerpo) as? [String: Any])
        #expect(cuerpo["model"] as? String == "kokoro")
        #expect(cuerpo["input"] as? String == "Aquí está el informe.")
        #expect(cuerpo["voice"] as? String == "ef_dora")
        #expect(cuerpo["lang_code"] as? String == "e")
        #expect(cuerpo["response_format"] as? String == "wav")
        // El token no viaja en la URL ni en el cuerpo.
        #expect(!(peticion.url?.absoluteString.contains("token") ?? true))
        #expect(cuerpo.values.allSatisfy { ($0 as? String) != "token-de-prueba" })
    }

    @Test("La voz y el idioma salen de la ficha del modelo elegido, y no se inventan si no los tiene")
    func usaLaFichaElegida() async throws {
        let qwen = TransporteTTSFalso()
        let conVoz = try #require(SintetizadorTTSServicio(
            servicio: try Self.servicio(modelo: "qwen3-tts", ficha: ["voz": "serena", "idioma": "auto"]), transporte: qwen))
        _ = try await conVoz.sintetizar(texto: "Hola.")
        #expect(conVoz.modelo == "Voz de prueba")
        let phonon = TransporteTTSFalso()
        let sinVoz = try #require(SintetizadorTTSServicio(
            servicio: try JSONDecoder().decode(EstadoServicioVoz.self, from: Data(#"""
            {"version_contrato":1,"estado":"activo","url_http":"http://127.0.0.1:8743","cabecera_token":"X-Gestor-Token",
             "token":"t","modelo_tts":"phonon","voces_tts":[],
             "tts":{"alias":"phonon","modelo":"hf:p@r","nombre":"Phonon","voces":[],"voz":null,"idioma":null}}
            """#.utf8)), transporte: phonon))
        _ = try await sinVoz.sintetizar(texto: "Hola.")
        func cuerpo(_ transporte: TransporteTTSFalso) throws -> [String: Any] {
            let datos = try #require(transporte.peticiones.first?.httpBody)
            return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        }
        #expect(try cuerpo(qwen)["voice"] as? String == "serena")
        #expect(try cuerpo(qwen)["lang_code"] as? String == "auto")
        #expect(try cuerpo(phonon)["voice"] == nil)
        #expect(try cuerpo(phonon)["lang_code"] == nil)
    }

    @Test("Una respuesta HTTP de error no expone el token")
    func errorSinToken() async throws {
        let tts = try #require(SintetizadorTTSServicio(servicio: try Self.servicio(),
                                                       transporte: TransporteTTSFalso(estadoHTTP: 500)))
        do {
            _ = try await tts.sintetizar(texto: "Hola.")
            Issue.record("debía fallar")
        } catch {
            #expect(!String(describing: error).contains("token-de-prueba"))
        }
    }

    @Test("Sin loopback, sin token o sin alias no se crea el sintetizador")
    func soloLoopback() throws {
        #expect(SintetizadorTTSServicio(servicio: try Self.servicio(urlHttp: "http://ataque.example:8743")) == nil)
        #expect(SintetizadorTTSServicio(servicio: try Self.servicio(urlHttp: "https://127.0.0.1:8743")) == nil)
        #expect(SintetizadorTTSServicio(servicio: try Self.servicio(urlHttp: "http://127.0.0.1:8743/otra")) == nil)
        #expect(SintetizadorTTSServicio(servicio: try Self.servicio(token: nil)) == nil)
        #expect(SintetizadorTTSServicio(servicio: try Self.servicio(modelo: nil)) == nil)
    }

    @Test("El WAV en memoria se decodifica en PCM16 y float32 y rechaza basura")
    func decodificador() throws {
        let pcm = try DecodificadorWAVVoz.audio(Self.wavPCM16(muestras: 100, frecuencia: 22_050))
        #expect(pcm.muestras.count == 100)
        #expect(pcm.frecuencia == 22_050)
        #expect(pcm.muestras.allSatisfy { abs($0) <= 1 })
        var flotante = Data("RIFF".utf8)
        func u32(_ v: UInt32) { flotante.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func u16(_ v: UInt16) { flotante.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        u32(36 + 8); flotante.append(contentsOf: "WAVEfmt ".utf8)
        u32(16); u16(3); u16(1); u32(24_000); u32(96_000); u16(4); u16(32)
        flotante.append(contentsOf: "data".utf8); u32(8)
        for valor: Float in [0.25, -0.5] { u32(valor.bitPattern) }
        #expect(try DecodificadorWAVVoz.audio(flotante).muestras == [0.25, -0.5])
        #expect(throws: ErrorRespuestaHablada.self) { try DecodificadorWAVVoz.audio(Data("no es un wav".utf8)) }
    }

    @Test("El barge-in cancela la petición HTTP en curso")
    @MainActor
    func bargeInCancelaPeticion() async throws {
        let transporte = TransporteTTSFalso(bloquear: true)
        let tts = try #require(SintetizadorTTSServicio(servicio: try Self.servicio(), transporte: transporte))
        let control = ControladorBargeIn()
        let (almacen, _) = try almacenManosLibres(sintetizador: tts, reproductor: ReproductorRegistradoFalso(control: control))
        await almacen.recibir(.textoFinal("Una respuesta larga."))
        await esperarCondicion({ transporte.peticiones.count == 1 }, "No se pidió la frase")
        #expect(almacen.fase == .procesando)
        await almacen.interrumpir()
        await esperarCondicion({ transporte.cancelaciones >= 1 }, "No se canceló la petición")
        #expect(almacen.fase == .escuchando)
    }

    @Test("Manos libres arranca el TTS caliente y lo para al salir, sin conservar el token")
    @MainActor
    func almacenArrancaYParaTTS() async throws {
        let ordenes = Mutex([OrdenBackend]())
        let activo = """
        {"version_contrato":1,"estado":"activo","url_tiempo_real":null,"url_http":"http://127.0.0.1:8743",
         "cabecera_token":"X-Gestor-Token","token":"t","modelo":"hf:k@r","pid":1,"reposo_s":600,
         "aplazado":null,"error":null,"modelo_tts":"kokoro","voces_tts":["ef_dora"]}
        """
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            ordenes.withLock { $0.append(orden) }
            switch orden {
            case .vozServicioIniciarTTS: return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(activo.utf8)))
            case .vozServicioParar:
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0,
                                                datos: Data(#"{"version_contrato":1,"estado":"parado"}"#.utf8)))
            default: return nil
            }
        })
        let almacen = AlmacenVozTiempoReal(cliente: cliente, canal: CanalVozManosLibresFalso())
        almacen.modo = .manosLibres
        await almacen.prepararTTS()
        #expect(almacen.sintetizador is SintetizadorTTSServicio)
        #expect(almacen.servicioTTS?.modeloTts == "kokoro")
        await almacen.parar()
        #expect(ordenes.withLock { $0 }.contains(.vozServicioParar))
        #expect(almacen.servicioTTS == nil)
        #expect(almacen.sintetizador == nil)
    }

    @Test("Sin TTS caliente se avisa y se oye a Haru, sin cambiar la preferencia")
    @MainActor
    func sinTTSAvisa() async throws {
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            orden == .vozServicioIniciarTTS
                ? .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(#"{"version_contrato":1,"estado":"parado","error":{"codigo":"recurso","mensaje":"falta el modelo Kokoro en DiscoTrabajo"}}"#.utf8)))
                : nil
        })
        let almacen = AlmacenVozTiempoReal(cliente: cliente, canal: CanalVozManosLibresFalso())
        almacen.modo = .manosLibres
        await almacen.prepararTTS()
        #expect(almacen.sintetizador == nil)
        #expect(almacen.hablarRespuestas)
        #expect(almacen.aviso?.contains("Kokoro") == true)
    }

    @Test("La orden nueva es de la allowlist y sin stdin")
    func ordenTTS() {
        #expect(OrdenBackend(argv: ["voz-servicio", "iniciar-tts", "--json"]) == .vozServicioIniciarTTS)
        #expect(OrdenBackend.vozServicioIniciarTTS.argumentos == ["voz-servicio", "iniciar-tts", "--json"])
        #expect(OrdenBackend.vozServicioIniciarTTS.usaStdinJSON == false)
    }
}

/// Medición real (solo con `T37_KOKORO_URL` y `T37_KOKORO_TOKEN`, que pone
/// `scripts/medir-kokoro-t37.py` al lanzar su instancia propia): el almacén
/// de producción con el sintetizador HTTP real y el reproductor real por la
/// salida del Mac. Escribe el JSON en `T37_EVIDENCIA_PRIMERA_VOZ`.
@Suite("Manos libres · medición real con Kokoro", .serialized,
       .estadoDePruebaPropio,
       .enabled(if: ProcessInfo.processInfo.environment["T37_KOKORO_URL"] != nil))
struct MedicionKokoroRealTests {
    @Test("Primera voz desde el cierre del turno (frío y caliente) y corte, con Kokoro real")
    @MainActor
    func primeraVozYCorte() async throws {
        let entorno = ProcessInfo.processInfo.environment
        let url = try #require(entorno["T37_KOKORO_URL"])
        let token = try #require(entorno["T37_KOKORO_TOKEN"])
        let estado = """
        {"version_contrato":1,"estado":"activo","url_tiempo_real":null,"url_http":"\(url)",
         "cabecera_token":"X-Gestor-Token","token":"\(token)","modelo":"kokoro","pid":1,"reposo_s":600,
         "aplazado":null,"error":null,"modelo_tts":"kokoro","voces_tts":["ef_dora"]}
        """
        let servicio = try JSONDecoder().decode(EstadoServicioVoz.self, from: Data(estado.utf8))
        let tts = try #require(SintetizadorTTSServicio(servicio: servicio))
        let motor = AVAudioEngine()
        _ = motor.mainMixerNode
        motor.prepare()
        try motor.start()
        defer { motor.stop() }
        let (almacen, fuente) = try almacenManosLibres(sintetizador: tts, motor: motor)
        let reproductor = try #require(almacen.reproductorRespuesta as? ReproductorRespuestaBrida)
        reproductor.conectar(motor: motor, latenciaSalidaS: motor.outputNode.presentationLatency)
        let frases = ["Claro, lo tenemos aquí.", "He revisado el informe y faltan dos cifras.",
                      "La reunión es mañana a las diez.", "Perfecto, lo dejo apuntado.",
                      "Hay tres modelos cargados en memoria.", "Si quieres, te leo el resumen ahora."]
        for frase in frases {
            // Cierre del turno: la última voz de la persona entra por el tap.
            fuente.emitir(niveles: [0.4, 0.4, 0.01])
            await almacen.recibir(.textoFinal(frase))
            await esperarCondicion({ reproductor.hablando }, "No sonó: \(frase)", intentos: 1_000)
            await esperarCondicion({ !reproductor.hablando }, "No terminó: \(frase)", intentos: 1_000)
        }
        let latencias = almacen.latenciasRespuestaHabladaMs
        #expect(latencias.count == frases.count)
        // Corte en una respuesta real que está sonando.
        var cortes: [Double] = []
        for _ in 0..<5 {
            fuente.emitir(niveles: [0.4, 0.01])
            await almacen.recibir(.textoFinal("Esta es una respuesta larga para poder cortarla mientras suena por el altavoz."))
            await esperarCondicion({ reproductor.hablando }, "No sonó la respuesta larga", intentos: 1_000)
            try await Task.sleep(for: .milliseconds(300))
            fuente.emitir(niveles: [0.03, 0.03, 0.03, 0.03, 0.6, 0.6])
            await esperarCondicion({ almacen.respuestaInterrumpida && !reproductor.hablando }, "No cortó")
            if let ms = almacen.ultimaInterrupcionMs { cortes.append(ms) }
            try await Task.sleep(for: .milliseconds(200))
        }
        await almacen.parar()
        let caliente = Array(latencias.dropFirst()).sorted()
        #expect((caliente.last ?? 9_999) < 2_000)
        if let ruta = entorno["T37_EVIDENCIA_PRIMERA_VOZ"] {
            let r: (Double) -> Double = { ($0 * 10).rounded() / 10 }
            let informe: [String: Any] = [
                "metodo": "Almacén de producción (AlmacenVozTiempoReal) con SintetizadorTTSServicio real contra la instancia propia del ejecutor del borrador de backend (Kokoro-82M-bf16, ef_dora, carga perezosa) y ReproductorRespuestaBrida por la salida real del Mac. Primera voz: del cierre del turno (fin del último subbloque con voz entregado por el cierre del tap) al inicio de la reproducción; incluye HTTP, síntesis y decodificación en memoria, no el tiempo de Haru. Corte: del subbloque que confirma la voz al primer render en silencio más la latencia de salida, en respuestas reales sonando.",
                "primera_voz_ms": latencias.map(r),
                "frio_primera_respuesta_ms": r(latencias.first ?? -1),
                "caliente_mediana_ms": r(caliente.isEmpty ? -1 : caliente[caliente.count / 2]),
                "caliente_max_ms": r(caliente.last ?? -1),
                "corte_ms": cortes.map(r),
                "corte_max_ms": r(cortes.max() ?? -1),
                "presupuestos_ms": ["primera_voz_caliente": 2_000, "corte": 300]
            ]
            try JSONSerialization.data(withJSONObject: informe, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: ruta))
        }
    }
}
