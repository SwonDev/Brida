//
//  EstudioAudioTests.swift — modalidad Audio (texto a audio y transformación)
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Estudio Audio — almacén", .serialized, .estadoDePruebaPropio)
@MainActor
struct EstudioAudioTests {
    private static let modeloId = "checkpoints/stable_audio_3_small_sfx.safetensors"
    private static let codificadorId = "text_encoders/t5gemma_b_b_ul2.safetensors"
    private static let respuestaAceptada = #"{"version_contrato":1,"estado":"aceptado","error":null}"#

    private func crear(_ ejecutor: EjecutorBackend = EjecutorTextoEstudioFalso(
        datos: EstudioAudioTests.respuestaAceptada), recursos: RespuestaRecursosGenerar? = nil,
                       conRecursos: Bool = true) throws -> (AlmacenEstudio, URL) {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("estudio-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let almacen = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor),
            raizGaleria: raiz.appendingPathComponent("galeria", isDirectory: true),
            firmador: FirmadorFalsoBrida(),
            deshacer: PilaDeshacer(),
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: AlmacenGlosarioPrompt(soloMemoria: true),
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: raiz.appendingPathComponent("cola", isDirectory: true)),
            preferenciasPrompt: PreferenciasPromptEstudioMemoria())
        almacen.suprimirSnapshot = true
        almacen.modalidad = .audio
        if conRecursos {
            almacen.recursos = try recursos ?? SemillaCapturaAudioTexto.respuesta()
        }
        almacen.carga = .listo
        return (almacen, raiz)
    }

    private func mutarRecursos(_ mutacion: ([String: Any]) -> [String: Any]) throws -> RespuestaRecursosGenerar {
        let base = try SemillaCapturaAudioTexto.respuesta()
        let datos = try JSONEncoder().encode(base)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let mutada = mutacion(raiz)
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                        from: JSONSerialization.data(withJSONObject: mutada))
    }

    private func respuestaSinCodificador() throws -> RespuestaRecursosGenerar {
        try mutarRecursos { raiz in
            var copia = raiz
            var recursos = copia["recursos"] as? [[String: Any]] ?? []
            recursos.removeAll { ($0["familia"] as? String) == "t5gemma" }
            copia["recursos"] = recursos
            return copia
        }
    }

    private func respuestaSinComfyUI() throws -> RespuestaRecursosGenerar {
        try mutarRecursos { raiz in
            var copia = raiz
            var motores = copia["motores"] as? [String: Any] ?? [:]
            var comfyui = motores["comfyui"] as? [String: Any] ?? [:]
            comfyui["instalado"] = false
            motores["comfyui"] = comfyui
            copia["motores"] = motores
            return copia
        }
    }

    private func prepararListo(_ almacen: AlmacenEstudio, modo: ModoGeneracion = .txt2audio) {
        almacen.elegirModoAudio(modo)
        almacen.elegirModeloAudio(Self.modeloId)
        almacen.prompt = "Lluvia suave sobre un tejado"
        almacen.semillaAudio = 424_242
        almacen.semillaAudioFija = true
    }

    @Test("El fixture publica los dos modos, un modelo y su codificador")
    func modosYModelos() throws {
        let (almacen, directorio) = try crear()
        defer { try? FileManager.default.removeItem(at: directorio) }
        #expect(almacen.modosAudioDisponibles == [.txt2audio, .audio2audio])
        #expect(almacen.modelosAudio.count == 1)
        #expect(almacen.modeloAudio == nil)
        #expect(almacen.plantillaAudio == nil)
        almacen.elegirModeloAudio(Self.modeloId)
        #expect(almacen.modeloAudio?.id == Self.modeloId)
        #expect(almacen.plantillaAudio?.id == "stable-audio-3-small-audio")
        #expect(almacen.duracionAudio == 8)
        #expect(almacen.pasosAudio == 8)
        #expect(almacen.codificadoresAudio.map(\.id) == [Self.codificadorId])
        #expect(almacen.codificadorAudio?.id == Self.codificadorId)
        #expect(almacen.componentesAudio()?.codificador?.id == Self.codificadorId)

        almacen.elegirModoAudio(.audio2audio)
        #expect(almacen.modoAudio == .audio2audio)
        #expect(almacen.plantillaAudio?.id == "stable-audio-3-small-audio-transform")
        #expect(almacen.plantillaAudio?.entradasRequeridas == ["audio"])
        #expect(almacen.plantillaAudio?.parametros["denoise"] != nil)
        #expect(almacen.denoiseAudio == 0.6)
        almacen.entradaAudioAudio = EntradaImagenEstudio(
            id: "entrada", ruta: "/Volumes/DiscoExterno/entrada.wav", nombre: "entrada.wav",
            bytes: 10, mime: "audio/wav", desdeGaleria: false)
        almacen.elegirModoAudio(.txt2audio)
        #expect(almacen.entradaAudioAudio == nil)
        #expect(almacen.plantillaAudio?.id == "stable-audio-3-small-audio")
    }

    @Test("Los bloqueos explican qué falta en cada estado del inventario")
    func bloqueos() throws {
        let (almacen, directorio) = try crear()
        defer { try? FileManager.default.removeItem(at: directorio) }
        #expect(almacen.motivoBloqueoAudio == "Elige un modelo de audio.")
        almacen.elegirModeloAudio(Self.modeloId)
        #expect(almacen.motivoBloqueoAudio == "Describe el audio o la transformación.")
        almacen.prompt = "Lluvia suave"
        #expect(almacen.motivoBloqueoAudio == nil)
        almacen.elegirModoAudio(.audio2audio)
        #expect(almacen.motivoBloqueoAudio == "Elige el audio que quieres transformar.")
        almacen.entradaAudioAudio = EntradaImagenEstudio(
            id: "entrada", ruta: "/Volumes/DiscoExterno/entrada.wav", nombre: "entrada.wav",
            bytes: 10, mime: "audio/wav", desdeGaleria: false)
        #expect(almacen.motivoBloqueoAudio == nil)

        almacen.carga = .cargando
        #expect(almacen.motivoBloqueoAudio == "Espera un momento: Brida está mirando qué modelos de audio tienes.")
        almacen.carga = .error("sin datos")
        #expect(almacen.motivoBloqueoAudio == "Brida no pudo ver qué modelos de audio tienes. Vuelve a intentarlo.")
        almacen.carga = .listo
        almacen.recursos = nil
        #expect(almacen.motivoBloqueoAudio == "Espera un momento: Brida está mirando qué modelos tienes.")
    }

    @Test("Sin ComfyUI, sin T5Gemma o con trabajo en curso se explica el motivo")
    func bloqueosDeMotorYComponente() throws {
        let (sinComfy, dir1) = try crear(recursos: try respuestaSinComfyUI())
        defer { try? FileManager.default.removeItem(at: dir1) }
        prepararListo(sinComfy)
        #expect(sinComfy.motivoBloqueoAudio == "Instala ComfyUI para generar audio.")

        let (sinCodificador, dir2) = try crear(recursos: try respuestaSinCodificador())
        defer { try? FileManager.default.removeItem(at: dir2) }
        prepararListo(sinCodificador)
        #expect(sinCodificador.codificadoresAudio.isEmpty)
        #expect(sinCodificador.componentesAudio() == nil)
        #expect(sinCodificador.motivoBloqueoAudio == "Falta T5Gemma para Stable Audio 3.")

        let (enCurso, dir3) = try crear()
        defer { try? FileManager.default.removeItem(at: dir3) }
        prepararListo(enCurso)
        let trabajo = TrabajoEstudio(
            jobId: "job-audio", estado: .ejecutando, paso: "generando", hechos: 1, total: 2,
            vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil, error: nil, cancelable: true)
        enCurso.trabajo = trabajo
        #expect(enCurso.motivoBloqueoAudio == trabajo.mensajeEnCurso)
        enCurso.trabajo = nil
        enCurso.enviando = true
        #expect(enCurso.motivoBloqueoAudio == "Enviando…")
    }

    @Test("Generar audio envía el contrato completo de texto a audio")
    func generarAudioEnviaPeticion() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: Self.respuestaAceptada)
        let (almacen, directorio) = try crear(ejecutor)
        defer { try? FileManager.default.removeItem(at: directorio) }
        prepararListo(almacen)
        await almacen.generarAudio()
        #expect(almacen.errorEnvio == "El trabajo de audio no se pudo crear.")
        #expect(almacen.trabajo == nil)
        #expect(ejecutor.ordenes == [.generar])
        let datos = try #require(ejecutor.entradas.first)
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["tipo"] as? String == "audio")
        #expect(objeto["modo"] as? String == "txt2audio")
        #expect(objeto["motor_id"] as? String == "comfyui")
        #expect(objeto["prompt"] as? String == "Lluvia suave sobre un tejado")
        let plantilla = try #require(objeto["plantilla"] as? [String: Any])
        #expect(plantilla["id"] as? String == "stable-audio-3-small-audio")
        #expect(plantilla["version"] as? Int == 1)
        let modelo = try #require(objeto["modelo"] as? [String: Any])
        #expect(modelo["id"] as? String == Self.modeloId)
        let parametros = try #require(objeto["parametros"] as? [String: Any])
        #expect(parametros["duracion"] as? Double == 8)
        #expect(parametros["pasos"] as? Int == 8)
        #expect(parametros["seed"] as? Int == 424_242)
        #expect(Set(parametros.keys) == ["duracion", "pasos", "seed"])
        let componentes = try #require(objeto["componentes"] as? [String: Any])
        let codificador = try #require(componentes["codificador"] as? [String: Any])
        #expect(codificador["id"] as? String == Self.codificadorId)
        let entradas = try #require(objeto["entradas"] as? [[String: Any]])
        #expect(entradas.isEmpty)
    }

    @Test("Transformar envía el audio de entrada y la fuerza de transformación")
    func transformarAudioEnviaEntrada() async throws {
        let ejecutor = EjecutorTextoEstudioFalso(datos: Self.respuestaAceptada)
        let (almacen, directorio) = try crear(ejecutor)
        defer { try? FileManager.default.removeItem(at: directorio) }
        prepararListo(almacen, modo: .audio2audio)
        almacen.entradaAudioAudio = EntradaImagenEstudio(
            id: "entrada", ruta: "/Volumes/DiscoExterno/lluvia.wav", nombre: "lluvia.wav",
            bytes: 10, mime: "audio/wav", desdeGaleria: false)
        await almacen.generarAudio()
        #expect(almacen.errorEnvio == "El trabajo de audio no se pudo crear.")
        let datos = try #require(ejecutor.entradas.first)
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["modo"] as? String == "audio2audio")
        let plantilla = try #require(objeto["plantilla"] as? [String: Any])
        #expect(plantilla["id"] as? String == "stable-audio-3-small-audio-transform")
        let parametros = try #require(objeto["parametros"] as? [String: Any])
        #expect(parametros["denoise"] as? Double == 0.6)
        #expect(Set(parametros.keys) == ["denoise", "duracion", "pasos", "seed"])
        let entradas = try #require(objeto["entradas"] as? [[String: Any]])
        #expect(entradas.count == 1)
        #expect(entradas.first?["rol"] as? String == "audio")
        #expect(entradas.first?["ruta"] as? String == "/Volumes/DiscoExterno/lluvia.wav")
    }

    @Test("Lo que no sale se cuenta en su modalidad: primero el envío y luego el trabajo")
    func falloAudio() throws {
        let (almacen, directorio) = try crear()
        defer { try? FileManager.default.removeItem(at: directorio) }
        almacen.modalidad = .audio
        #expect(almacen.fallo(en: .audio) == nil)
        almacen.errorEnvio = "El servicio de audio no respondió."
        #expect(almacen.fallo(en: .audio)?.causa == "El servicio de audio no respondió.")
        almacen.errorEnvio = nil
        almacen.trabajo = TrabajoEstudio(
            jobId: "job", estado: .fallido, paso: "fallido", hechos: 1, total: 1,
            vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
            error: "El motor no pudo completar la generación.", cancelable: false, modalidad: .audio)
        #expect(almacen.fallo(en: .audio)?.causa == "El motor no pudo completar la generación.")
        almacen.trabajo = TrabajoEstudio(
            jobId: "job", estado: .completado, paso: "completado", hechos: 1, total: 1,
            vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil, error: nil, cancelable: false, modalidad: .audio)
        #expect(almacen.fallo(en: .audio) == nil)
    }
}
