//
//  VozTests.swift — pestaña Voz contra el contrato real de `generar`
//
//  `recursos_voz_real.json` es una captura en solo lectura de
//  `modelos-control generar-recursos --json`. No se lanza ninguna generación:
//  el resto de respuestas son fixtures de contrato marcadas como sintéticas.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Voz — contrato real y lógica pura", .estadoDePruebaPropio)
struct VozTests {
    private func recursos() throws -> RespuestaRecursosVoz {
        try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
    }

    /// El inventario real todavía no trae el modelo Qwen3 de clonación
    /// instalado: se añade uno con la familia y la referencia de la plantilla
    /// para probar la vista sin depender de descargas.
    private func recursosConModeloClonacion() throws -> RespuestaRecursosVoz {
        let base = try recursos()
        let modelo = RecursoVoz(
            id: "hf:qwen3-base@rev", motor: "mlx-audio", nombre: "Qwen3-TTS Base", archivo: nil,
            bytes: 1_000, sha256: nil, revision: "rev", familia: "qwen3_tts_base",
            plantillas: ["qwen3tts-clonacion@v1"], voces: [], idiomas: ["auto", "spanish"], verificado: true)
        var motores = base.motores
        motores["mlx-audio"] = MotorVoz(instalado: true, version: "0.6.8")
        return RespuestaRecursosVoz(plantillas: base.plantillas, recursos: base.recursos + [modelo],
                                    motores: motores, limites: base.limites)
    }

    private func objeto(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("El inventario real publica tts, clonacion, stt y conversion")
    func plantillas() throws {
        let r = try recursos()
        let modos = PlanVoz.modos(r)
        #expect(modos == ["tts", "clonacion", "stt", "conversion"])
        let tts = try #require(r.plantilla("qwen3tts-tts@v1"))
        #expect(tts.tipo == "audio_voz" && tts.modo == "tts" && tts.motor == "mlx-audio")
        #expect(tts.admiteInstrucciones)
        #expect(tts.parametros["voz"]?.esDelModelo == true)
        #expect(tts.parametros["voz"]?.lista == "voces")
        #expect(tts.parametros["voz"]?.preferidos == ["serena", "ryan"])
        #expect(tts.parametros["velocidad"]?.defecto == .numero(1.0))
        #expect(tts.parametros["velocidad"]?.max == 2.0)
        let clon = try #require(r.plantilla("qwen3tts-clonacion@v1"))
        #expect(clon.requiereConsentimiento)
        #expect(clon.consentimientos == ["propia", "autorizada"])
        #expect(clon.requiereTextoReferencia)
        #expect(clon.entradasRequeridas == ["referencia"])
        let conversion = try #require(r.plantilla("seedvc-conversion@v1"))
        #expect(conversion.modo == "conversion" && conversion.motor == "seed-vc")
        #expect(Set(conversion.entradasRequeridas) == Set(["audio", "referencia"]))
        #expect(Set(conversion.parametros.keys) == Set(["pasos", "ajuste_longitud", "cfg"]))
        #expect(conversion.requiereConsentimiento)
        let whisper = try #require(r.plantilla("whisper-stt@v1"))
        #expect(whisper.parametros["idioma"]?.valores.contains("auto") == true)
        #expect(whisper.parametros["idioma"]?.defecto == .texto("auto"))
        #expect(r.motores["seed-vc"]?.instalado == false)
    }

    @Test("Voces, idiomas y valores iniciales salen del modelo y la plantilla")
    func valoresIniciales() throws {
        let r = try recursos()
        let qwen = try #require(r.plantilla("qwen3tts-tts@v1"))
        let modelo = RecursoVoz(
            id: "hf:modelo@rev", motor: "mlx-audio", nombre: "Qwen3-TTS", archivo: nil,
            bytes: 1_000, sha256: nil, revision: "rev", familia: "qwen3_tts_custom",
            plantillas: ["qwen3tts-tts@v1"], voces: ["ryan", "serena", "otra"],
            idiomas: ["auto", "spanish"], verificado: true)
        #expect(PlanVoz.voces(plantilla: qwen, modelo: modelo) == ["serena", "ryan", "otra"])
        #expect(PlanVoz.idiomas(plantilla: qwen, modelo: modelo) == ["spanish", "auto"])
        let inicial = PlanVoz.inicial(plantilla: qwen, modelo: modelo)
        #expect(inicial.texto("voz") == "serena")
        #expect(inicial.texto("idioma") == "spanish")
        #expect(inicial.numero("velocidad") == 1.0)
        #expect(inicial.numero("temperatura") == 0.9)
        #expect(inicial.numero("seed") == nil)
        // La lista real del modelo manda sobre los preferidos de la plantilla.
        let otro = RecursoVoz(
            id: "hf:otro@rev", motor: "mlx-audio", nombre: "Otro", archivo: nil,
            bytes: 1, sha256: nil, revision: "rev", familia: "qwen3_tts_custom",
            plantillas: ["qwen3tts-tts@v1"], voces: ["soloEsta"], idiomas: [], verificado: true)
        #expect(PlanVoz.voces(plantilla: qwen, modelo: otro) == ["soloEsta"])
    }

    @Test("La entrada codifica audio_voz, clonacion y el consentimiento exacto")
    func entradaClonacion() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("qwen3tts-clonacion@v1"))
        // La fixture real aún no trae el modelo de Qwen instalado: se describe
        // aquí con la familia y la referencia que declara la propia plantilla.
        let modelo = RecursoVoz(
            id: "hf:qwen3-base@rev", motor: "mlx-audio", nombre: "Qwen3-TTS Base", archivo: nil,
            bytes: 1_000, sha256: nil, revision: "rev", familia: "qwen3_tts_base",
            plantillas: ["qwen3tts-clonacion@v1"], voces: [], idiomas: ["auto", "spanish"], verificado: true)
        #expect(PlanVoz.modelos(r, plantilla: plantilla).isEmpty)
        let entrada = PlanVoz.entrada(
            plantilla: plantilla, modelo: modelo, prompt: "Texto de prueba",
            parametros: PlanVoz.inicial(plantilla: plantilla, modelo: modelo),
            archivos: [("referencia", "/volumen-simulado/AI/generaciones/entradas/ref.wav")],
            textoReferencia: "Transcripción exacta", instrucciones: nil,
            consentimiento: .autorizada)
        let json = try #require(entrada)
        let objeto = try objeto(JSONEncoder().encode(json))
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["tipo"] as? String == "audio_voz")
        #expect(objeto["modo"] as? String == "clonacion")
        #expect(objeto["motor_id"] as? String == "mlx-audio")
        #expect(objeto["consentimiento"] as? String == "autorizada")
        #expect(objeto["consentimiento_confirmado"] == nil)
        #expect(objeto["texto_referencia"] as? String == "Transcripción exacta")
        #expect(objeto["instrucciones"] == nil)
        let plantillaJson = try #require(objeto["plantilla"] as? [String: Any])
        #expect(Set(plantillaJson.keys) == Set(["id", "version"]))
        let parametros = try #require(objeto["parametros"] as? [String: Any])
        #expect(Set(parametros.keys).isSubset(of: Set(plantilla.parametros.keys)))
        let identidad = try #require(objeto["modelo"] as? [String: Any])
        #expect(identidad["revision"] != nil)
    }

    @Test("Sin consentimiento válido no se construye la entrada")
    func consentimiento() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("qwen3tts-clonacion@v1"))
        let base = { (consentimiento: ConsentimientoVoz?) in
            PlanVoz.entrada(
                plantilla: plantilla, modelo: nil, prompt: "Texto", parametros: ParametrosVoz(),
                archivos: [("referencia", "/volumen-simulado/AI/generaciones/entradas/ref.wav")],
                textoReferencia: "Transcripción", instrucciones: nil, consentimiento: consentimiento)
        }
        #expect(base(nil) == nil)
        #expect(base(.propia) != nil)
        #expect(base(.autorizada) != nil)
        #expect(PlanVoz.consentimientoValido("fuera-del-lista", plantilla: plantilla) == false)
        let tts = try #require(r.plantilla("qwen3tts-tts@v1"))
        #expect(PlanVoz.consentimientoValido(nil, plantilla: tts))
        #expect(PlanVoz.consentimientoValido("propia", plantilla: tts) == false)
        let entradaTTS = PlanVoz.entrada(
            plantilla: tts, modelo: nil, prompt: "Texto", parametros: ParametrosVoz(),
            archivos: [], textoReferencia: nil, instrucciones: nil, consentimiento: nil)
        let json = try #require(entradaTTS)
        let objeto = try objeto(JSONEncoder().encode(json))
        #expect(objeto["consentimiento"] == nil)
    }

    @Test("STT y conversión usan las claves y roles del contrato final")
    func sttYConversion() throws {
        let r = try recursos()
        let stt = try #require(r.plantilla("voxtral-stt@v1"))
        let entradaSTT = try #require(PlanVoz.entrada(
            plantilla: stt, modelo: nil, prompt: "", parametros: ParametrosVoz(),
            archivos: [("audio", "/volumen-simulado/AI/generaciones/entradas/audio.wav")],
            textoReferencia: nil, instrucciones: nil, consentimiento: nil))
        let j1 = try objeto(JSONEncoder().encode(entradaSTT))
        #expect(j1["modo"] as? String == "stt")
        #expect(j1["prompt"] == nil)
        #expect((j1["entradas"] as? [[String: Any]])?.first?["rol"] as? String == "audio")
        let conversion = try #require(r.plantilla("seedvc-conversion@v1"))
        let entrada = try #require(PlanVoz.entrada(
            plantilla: conversion, modelo: nil, prompt: "", parametros: PlanVoz.inicial(plantilla: conversion, modelo: nil),
            archivos: [("audio", "/a.wav"), ("referencia", "/r.wav")],
            textoReferencia: nil, instrucciones: nil, consentimiento: .propia))
        let j2 = try objeto(JSONEncoder().encode(entrada))
        #expect(j2["modo"] as? String == "conversion")
        #expect(j2["consentimiento"] as? String == "propia")
        let roles = ((j2["entradas"] as? [[String: Any]]) ?? []).compactMap { $0["rol"] as? String }.sorted()
        #expect(roles == ["audio", "referencia"])
        let claves = (j2["parametros"] as? [String: Any]).map { Array($0.keys) } ?? []
        #expect(Set(claves) == Set(["pasos", "ajuste_longitud", "cfg"]))
    }

    @Test("Solo WAV, FLAC y MP3 reales; Ogg y M4A se rechazan con motivo")
    func formatos() throws {
        let wav = Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x41, 0x56, 0x45,
                        0x66, 0x6D, 0x74, 0x20])
        #expect(PlanVoz.FormatoAudio.detectar(wav) == .wav)
        #expect(PlanVoz.FormatoAudio.detectar(Data("fLaC...".utf8)) == .flac)
        #expect(PlanVoz.FormatoAudio.detectar(Data("ID3....".utf8)) == .mp3)
        #expect(PlanVoz.FormatoAudio.detectar(Data([0xFF, 0xFB, 0x00])) == .mp3)
        #expect(PlanVoz.FormatoAudio.detectar(Data("OggS....".utf8)) == nil)
        #expect(PlanVoz.FormatoAudio.detectar(Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41])) == nil)
        let url = URL(fileURLWithPath: "/tmp/voz.ogg")
        let motivo = PlanVoz.motivoArchivo(url, bytes: 100, firma: nil, limite: PlanVoz.maxTamanoAudio)
        #expect(motivo?.contains("Solo WAV, FLAC y MP3") == true)
        let wavURL = URL(fileURLWithPath: "/tmp/voz.wav")
        #expect(PlanVoz.motivoArchivo(wavURL, bytes: 100, firma: .wav, limite: PlanVoz.maxTamanoAudio) == nil)
        #expect(PlanVoz.motivoArchivo(wavURL, bytes: PlanVoz.maxTamanoAudio + 1, firma: .wav,
                                      limite: PlanVoz.maxTamanoAudio)?.contains("Supera el límite") == true)
    }

    @Test("La onda y la duración salen del WAV real con el componente común")
    func formaDeOnda() throws {
        guard let url = Bundle.module.url(forResource: "voz_muestra", withExtension: "wav") else {
            throw FixtureError.faltaFixture("voz_muestra.wav")
        }
        let onda = try #require(FormaOndaAudio.leer(url, cubos: 32))
        #expect(onda.muestreo == 24_000)
        #expect(abs(onda.duracion - 1.0) < 0.01)
        #expect(onda.valores.count == 32)
        #expect(onda.valores.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect((onda.valores.max() ?? 0) > 0.5)
    }

    @Test("El cliente usa los verbos ya permitidos y lee métricas de voz")
    func cliente() async throws {
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .generar: return try respuestaFixture(orden, "voz_aceptado").get()
            case .trabajoEstado(_): return try respuestaFixture(orden, "voz_estado_completado").get()
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let entrada = EntradaVozGenerar(
            modo: "tts", motorId: "mlx-audio",
            plantilla: EntradaPlantillaVoz(id: "qwen3tts-tts", version: 1),
            modelo: EntradaModeloVoz(id: "modelo", sha256: nil, revision: "rev"),
            prompt: "Texto", parametros: ["velocidad": .numero(1)], entradas: [])
        let aceptado = try await cliente.generarVoz(entrada)
        #expect(aceptado.jobId == "voz-914" && aceptado.estado == "aceptado")
        let estado = try await cliente.estadoVoz(jobId: "voz-914")
        #expect(estado.estado == "completado")
        #expect(estado.metricas?.duracionAudioS == 1.5)
        #expect(estado.metricas?.muestreoHz == 24_000)
        #expect(estado.metricas?.factorTiempoReal == 9.6)
        #expect(estado.salidas.first?.hasSuffix("salida.wav") == true)
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes.contains(.generar))
        #expect(ordenes.contains { if case .trabajoEstado = $0 { return true } else { return false } })
        #expect(OrdenBackend(argv: ["generar-recursos", "--json"]) == .generarRecursos)
    }

    @Test("La referencia de clonación es una sola entrada con rol referencia")
    @MainActor
    func referenciaClonacion() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try recursosConModeloClonacion()
        almacen.elegir(modo: "clonacion")
        almacen.prompt = "Texto autorizado"
        almacen.textoReferencia = "Transcripción exacta"
        almacen.consentimiento = .autorizada
        #expect(almacen.motivoBloqueo != nil)
        almacen.archivo = ArchivoAudioVozState(id: "r", ruta: "/volumen-simulado/AI/generaciones/entradas/r.wav",
                                               nombre: "r.wav", bytes: 48_000, formato: .wav,
                                               desdeGaleria: false, temporal: false)
        #expect(almacen.motivoBloqueo == nil)
        let entrada = try #require(almacen.entradaActual())
        #expect(entrada.modo == "clonacion")
        #expect(entrada.entradas.count == 1)
        #expect(entrada.entradas.first?.rol == "referencia")
        #expect(entrada.consentimiento == "autorizada")
    }

    @Test("Sin consentimiento la clonación sigue bloqueada aunque haya referencia")
    @MainActor
    func consentimientoBloqueaLaVista() throws {
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = try recursosConModeloClonacion()
        almacen.elegir(modo: "clonacion")
        almacen.prompt = "Texto"
        almacen.textoReferencia = "Transcripción"
        almacen.archivo = ArchivoAudioVozState(id: "r", ruta: "/volumen-simulado/AI/generaciones/entradas/r.wav",
                                               nombre: "r.wav", bytes: 48_000, formato: .wav,
                                               desdeGaleria: false, temporal: false)
        #expect(almacen.motivoBloqueo?.contains("autorización") == true)
        almacen.consentimiento = .propia
        #expect(almacen.motivoBloqueo == nil)
    }

    @Test("Aplazado y error conservan su causa real")
    func estados() throws {
        let aplazado = try Fixture.decodificar(EstadoVoz.self, "voz_estado_aplazado")
        #expect(aplazado.aplazadoMotivo == "esperando memoria o motor libre")
        let error = try Fixture.decodificar(EstadoVoz.self, "voz_estado_error")
        #expect(error.errorCodigo == "memoria")
        #expect(error.errorMensaje?.contains("memoria libre") == true)
        #expect(error.terminado)
    }

    @Test("Parakeet se elige junto a Whisper MLX y la comparación solo se pinta si se midió")
    @MainActor
    func parakeetSeleccionableYComparativaMedida() throws {
        let pendiente = """
        {"plantillas": [
          {"id": "parakeet-stt", "version": 1, "motor": "parakeet-mlx", "nombre": "Parakeet MLX",
           "tipo": "audio_voz", "modo": "stt", "familias": ["parakeet"], "requiere_modelo": true,
           "entradas_requeridas": ["audio"], "parametros": {}},
          {"id": "whisper-stt", "version": 1, "motor": "mlx-audio", "tipo": "audio_voz", "modo": "stt",
           "familias": ["whisper"], "requiere_modelo": true, "entradas_requeridas": ["audio"],
           "parametros": {"idioma": {"tipo": "lista", "valores": ["auto", "es"], "defecto": "auto"}}}
        ], "recursos": [], "motores": {"parakeet-mlx": {"instalado": false}},
        "comparativa_stt": {"estado": "pendiente", "motivo": "faltan motores"}}
        """
        let r = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(pendiente.utf8))
        #expect(PlanVoz.plantillas(r, modo: "stt").count == 2)
        #expect(PlanVoz.plantillas(r, modo: "stt").first?.nombre == "Parakeet MLX")
        #expect(r.comparativaStt?.medido == false)
        let almacen = AlmacenEstudioVoz()
        almacen.recursos = r
        almacen.modo = "stt"
        #expect(almacen.muestraSelectorMotor)
        #expect(almacen.motorFaltante == "mlx-audio")
        almacen.elegir(plantilla: "parakeet-stt")
        #expect(almacen.motorFaltante == "parakeet-mlx")
        #expect(almacen.motivoMotor?.contains("Parakeet MLX") == true)
        #expect(almacen.textoComparativa == nil)

        let medido = """
        {"plantillas": [], "recursos": [], "motores": {},
         "comparativa_stt": {"estado": "medido",
           "motores": {"parakeet": {"motor": "parakeet-mlx", "wer": 0.04, "factor_tiempo_real": 3.1},
                       "whisper": {"motor": "whisper-mlx", "wer": 0.12, "factor_tiempo_real": 1.4}}}}
        """
        let m = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(medido.utf8))
        #expect(m.comparativaStt?.medido == true)
        let almacenMedido = AlmacenEstudioVoz()
        almacenMedido.recursos = m
        #expect(almacenMedido.textoComparativa?.contains("tasa de error (WER) 4,0 %") == true)
        #expect(almacenMedido.textoComparativa?.contains("Whisper MLX") == true)
        #expect(almacenMedido.textoComparativa?.contains("whisper.cpp") == false)
        #expect(almacenMedido.tituloPlantilla(PlanVoz.plantillas(r, modo: "stt").first!) == "Parakeet MLX")

        // Una medición guardada que ya no corresponde a lo instalado se marca como histórica.
        let historica = """
        {"plantillas": [], "recursos": [], "motores": {},
         "comparativa_stt": {"estado": "historica", "fecha": "2026-12-07 10:00:00",
           "cambios": ["Parakeet MLX ya no está instalado"],
           "motores": {"parakeet": {"motor": "parakeet-mlx", "version": "0.8.0", "wer": 0.04, "factor_tiempo_real": 3.1},
                       "whisper": {"motor": "whisper-mlx", "version": "0.4", "wer": 0.12, "factor_tiempo_real": 1.4}}}}
        """
        let h = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(historica.utf8))
        #expect(h.comparativaStt?.historica == true)
        #expect(h.comparativaStt?.medido == false)
        #expect(h.comparativaStt?.fecha == "2026-12-07 10:00:00")
        let almacenHistorica = AlmacenEstudioVoz()
        almacenHistorica.recursos = h
        let textoHistorica = almacenHistorica.textoComparativa ?? ""
        #expect(textoHistorica.hasPrefix(
            "Medición histórica (07/12/26 10:00), no vigente.\nParakeet MLX ya no está instalado.\n"))
        #expect(textoHistorica.contains("Parakeet MLX 0.8.0: tasa de error (WER) 4,0 % · 3,1× tiempo real"))
        #expect(textoHistorica.contains("Whisper MLX 0.4: tasa de error (WER) 12,0 %"))
        #expect(textoHistorica.split(separator: "\n").count == 4)
        #expect(!textoHistorica.contains("Medido:"))

        // Pendiente (o invalidada) nunca enseña cifras, aunque haya motores con datos.
        let invalidada = """
        {"plantillas": [], "recursos": [], "motores": {},
         "comparativa_stt": {"estado": "pendiente", "fecha": "2026-12-07 10:00:00",
           "motivo": "la medición ya no corresponde a ningún motor instalado",
           "motores": {"parakeet": {"motor": "parakeet-mlx", "wer": 0.04}, "whisper": {"motor": "whisper-mlx", "wer": 0.12}}}}
        """
        let i = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(invalidada.utf8))
        #expect(i.comparativaStt?.historica == false)
        let almacenInvalidada = AlmacenEstudioVoz()
        almacenInvalidada.recursos = i
        #expect(almacenInvalidada.textoComparativa == nil)

        let tts = """
        {"plantillas": [
          {"id": "kokoro-tts", "version": 1, "motor": "mlx-audio", "tipo": "audio_voz", "modo": "tts",
           "familias": ["kokoro"], "requiere_modelo": true, "parametros": {}},
          {"id": "qwen3tts-tts", "version": 1, "motor": "mlx-audio", "tipo": "audio_voz", "modo": "tts",
           "familias": ["qwen3_tts_custom"], "requiere_modelo": true, "parametros": {}}
        ], "recursos": [], "motores": {}}
        """
        let t = try JSONDecoder().decode(RespuestaRecursosVoz.self, from: Data(tts.utf8))
        let almacenTTS = AlmacenEstudioVoz()
        almacenTTS.recursos = t
        almacenTTS.modo = "tts"
        #expect(almacenTTS.plantillas.count == 2)
        #expect(almacenTTS.muestraSelectorMotor)
    }

    /// Inventario sintético con las plantillas de Transcripción; `modelos` son las familias con pesos.
    private func inventarioSTT(mlxAudio: Bool, parakeet: Bool, modelos: [String]) -> Data {
        let motorDe = ["qwen3_asr": "mlx-audio", "voxtral_realtime": "mlx-audio", "whisper": "mlx-audio", "parakeet": "parakeet-mlx"]
        let plantillaDe = ["qwen3_asr": "qwen3asr-stt", "voxtral_realtime": "voxtral-stt", "whisper": "whisper-stt", "parakeet": "parakeet-stt"]
        let plantillas = ["parakeet", "qwen3_asr", "voxtral_realtime", "whisper"].map { familia in
            """
            {"id": "\(plantillaDe[familia]!)", "version": 1, "motor": "\(motorDe[familia]!)", "tipo": "audio_voz",
             "modo": "stt", "familias": ["\(familia)"], "requiere_modelo": true, "parametros": {}}
            """
        }
        let recursos = modelos.map { familia in
            """
            {"id": "hf:\(familia)", "motor": "\(motorDe[familia]!)", "familia": "\(familia)",
             "plantillas": ["\(plantillaDe[familia]!)@v1"]}
            """
        }
        return Data("""
        {"version_contrato": 1, "error": null,
         "plantillas": [\(plantillas.joined(separator: ","))], "recursos": [\(recursos.joined(separator: ","))],
         "motores": {"mlx-audio": {"instalado": \(mlxAudio)}, "parakeet-mlx": {"instalado": \(parakeet)}}}
        """.utf8)
    }

    nonisolated struct CasoSTT: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let mlxAudio: Bool
        let parakeet: Bool
        let modelos: [String]
        let esperada: String
        let motorAInstalar: String?
    }

    nonisolated static let casosSTT: [CasoSTT] = [
        .init(testDescription: "solo Whisper instalado", mlxAudio: true, parakeet: false,
              modelos: ["whisper"], esperada: "whisper-stt", motorAInstalar: nil),
        .init(testDescription: "Whisper y Parakeet instalados", mlxAudio: true, parakeet: true,
              modelos: ["whisper", "parakeet"], esperada: "whisper-stt", motorAInstalar: nil),
        .init(testDescription: "ninguno instalado: se ofrece el recomendado", mlxAudio: false, parakeet: false,
              modelos: [], esperada: "qwen3asr-stt", motorAInstalar: "mlx-audio"),
        .init(testDescription: "pesos en disco sin motores", mlxAudio: false, parakeet: false,
              modelos: ["voxtral_realtime", "parakeet"], esperada: "qwen3asr-stt", motorAInstalar: "mlx-audio"),
        .init(testDescription: "Qwen3-ASR ganó la comparación: va delante de Voxtral", mlxAudio: true, parakeet: true,
              modelos: ["voxtral_realtime", "qwen3_asr"], esperada: "qwen3asr-stt", motorAInstalar: nil),
        .init(testDescription: "Voxtral va delante de Whisper", mlxAudio: true, parakeet: true,
              modelos: ["voxtral_realtime", "whisper", "parakeet"], esperada: "voxtral-stt", motorAInstalar: nil),
        .init(testDescription: "motor de audio sin modelo de transcripción y Parakeet listo", mlxAudio: true,
              parakeet: true, modelos: ["parakeet"], esperada: "parakeet-stt", motorAInstalar: nil),
        .init(testDescription: "solo el motor Parakeet, aún sin modelo", mlxAudio: false, parakeet: true,
              modelos: [], esperada: "parakeet-stt", motorAInstalar: nil),
    ]

    @Test("Transcripción abre en un motor instalado según la preferencia", arguments: casosSTT)
    @MainActor
    func transcripcionAbreEnUnMotorInstalado(caso: CasoSTT) async {
        let datos = inventarioSTT(mlxAudio: caso.mlxAudio, parakeet: caso.parakeet, modelos: caso.modelos)
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        })
        let galeria = FileManager.default.temporaryDirectory.appendingPathComponent("voz-stt-\(UUID().uuidString)")

        // Lectura del inventario estando ya en Transcripción.
        let alCargar = AlmacenEstudioVoz(cliente: cliente, raizGaleria: galeria)
        alCargar.modo = "stt"
        await alCargar.cargar()
        #expect(alCargar.plantillaId == caso.esperada)
        #expect(alCargar.motorFaltante == caso.motorAInstalar)

        // Entrada a Transcripción desde Texto a voz, que es el recorrido de la pantalla.
        let alElegir = AlmacenEstudioVoz(cliente: cliente, raizGaleria: galeria)
        await alElegir.cargar()
        alElegir.elegir(modo: "stt")
        #expect(alElegir.plantillaId == caso.esperada)

        // Una plantilla que ya no se publica cae en la misma elección.
        alElegir.plantillaId = "retirada-stt"
        #expect(alElegir.plantilla?.id == caso.esperada)

        // La elección explícita de la persona manda sobre la preferencia.
        alElegir.elegir(plantilla: "parakeet-stt")
        #expect(alElegir.plantilla?.id == "parakeet-stt")
    }
}
