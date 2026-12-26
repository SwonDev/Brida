import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated final class EjecutorColaEstudioPrueba: EjecutorBackend, @unchecked Sendable {
    private let candado = NSLock()
    private let recursosJSON: Data
    private var registro: [OrdenBackend] = []
    private var solicitudes: [Data] = []
    private var solicitudesEfimeras: [Data] = []
    private var estados: [String: String] = [:]
    private var siguienteTrabajo = 1
    private var estadoComponentes = "completo"

    init(recursosJSON: Data) { self.recursosJSON = recursosJSON }

    var ordenes: [OrdenBackend] { candado.withLock { registro } }
    var generaciones: [Data] { candado.withLock { solicitudes } }
    var confirmacionesEfimeras: [Data] { candado.withLock { solicitudesEfimeras } }

    func fijarEstado(_ json: String, para jobId: String) {
        candado.withLock { estados[jobId] = json }
    }

    func fijarEstadoComponentes(_ estado: String) {
        candado.withLock { estadoComponentes = estado }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        switch orden {
        case .generarRecursos:
            candado.withLock { registro.append(orden) }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursosJSON)
        case .generar:
            let jobId = candado.withLock { () -> String in
                registro.append(orden)
                if let jsonStdin { solicitudes.append(jsonStdin) }
                defer { siguienteTrabajo += 1 }
                return String(format: "abcdef%02d", siguienteTrabajo)
            }
            let json = """
            {"version_contrato":1,"job_id":"\(jobId)","estado":"aceptado","cancelable":true,"error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        case .generarGuardar, .generarDescartar:
            let json = candado.withLock { () -> String in
                registro.append(orden)
                if let jsonStdin { solicitudesEfimeras.append(jsonStdin) }
                guard let jsonStdin,
                      let objeto = try? JSONSerialization.jsonObject(with: jsonStdin) as? [String: Any],
                      let jobId = objeto["job_id"] as? String,
                      let respuesta = estados[jobId] else {
                    return "{\"version_contrato\":1,\"job_id\":null,\"estado\":\"completado\",\"efimero\":true,\"salidas\":[],\"error\":null}"
                }
                return respuesta
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        case .trabajoEstado(let jobId):
            let json = candado.withLock { () -> String in
                registro.append(orden)
                return estados[jobId] ?? Self.estado(jobId: jobId, estado: "ejecutando")
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        case .trabajoCancelar(let jobId):
            let json = candado.withLock { () -> String in
                registro.append(orden)
                let resultado = Self.estado(jobId: jobId, estado: "cancelado", paso: "cancelado")
                estados[jobId] = resultado
                return resultado
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        case .generarComponentes:
            let estado = candado.withLock { () -> String in
                registro.append(orden)
                return estadoComponentes
            }
            let json = """
            {"version_contrato":1,"estado":"\(estado)","exacto":true,"necesarios":[],"faltan":[],"planes":[],"bytes":0,"plantillas":[],"trabajos":[],"error":null}
            """
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
        default:
            candado.withLock { registro.append(orden) }
            throw ErrorBackend.datosNoValidos("Orden inesperada en la prueba de cola.")
        }
    }

    static func estado(jobId: String, estado: String, paso: String? = nil,
                       espera: String? = nil, aplazado: String? = nil,
                       efimero: Bool = false, huella: String? = nil,
                       salida: String? = nil, guardada: String? = nil,
                       descartada: String? = nil) -> String {
        let pasoJSON = paso.map { ",\"paso\":\"\($0)\"" } ?? ""
        let esperaJSON = espera.map { ",\"espera\":\($0)" } ?? ""
        let aplazadoJSON = aplazado.map { ",\"aplazado\":{\"motivo\":\"\($0)\"}" } ?? ""
        let salidaJSON = salida.map { ",\"salidas\":[{\"ruta\":\"\($0)\",\"mime\":\"image/png\",\"bytes\":4,\"sha256\":null}]" }
            ?? ",\"salidas\":[]"
        let huellaJSON = huella.map { ",\"efimera_huella\":\"\($0)\"" } ?? ""
        let guardadaJSON = guardada.map { ",\"guardada\":\"\($0)\"" } ?? ""
        let descartadaJSON = descartada.map { ",\"descartada\":\"\($0)\"" } ?? ""
        return """
        {"version_contrato":1,"job_id":"\(jobId)","tipo":"generar","estado":"\(estado)","cancelable":false,"efimero":\(efimero)\(pasoJSON)\(esperaJSON)\(aplazadoJSON)\(salidaJSON)\(huellaJSON)\(guardadaJSON)\(descartadaJSON),"error":null}
        """
    }
}

@Suite("Ejecución serial de la cola del Estudio", .estadoDePruebaPropio)
struct ColaEstudioEjecucionTests {
    private struct EntornoPrueba {
        let recursos: RespuestaRecursosGenerar
        let ejecutor: EjecutorColaEstudioPrueba
        let almacen: AlmacenEstudio
        let raiz: URL
    }

    private func nuevoEntorno(cargarCola: Bool = true) throws -> EntornoPrueba {
        let datos = Data(#"""
        {
          "version_contrato": 1,
          "recursos": [
            {"id":"modelo-imagen","carpeta":"checkpoints","motor":"cola-prueba","nombre":"Modelo de imagen","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","familia":"cola","plantillas":["imagen-cola@v1"],"verificado":true},
            {"id":"modelo-retoque","carpeta":"checkpoints","motor":"cola-prueba","nombre":"Modelo de retoque","sha256":"abababababababababababababababababababababababababababababababab","familia":"retoque","plantillas":["retoque-cola@v1"],"verificado":true},
            {"id":"modelo-video","carpeta":"checkpoints","motor":"cola-prueba","nombre":"Modelo de vídeo","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","familia":"cola","plantillas":["video-cola@v1"],"verificado":true},
            {"id":"modelo-musica","carpeta":"checkpoints","motor":"cola-prueba","nombre":"Modelo de música","sha256":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","familia":"cola","plantillas":["musica-cola@v1"],"verificado":true},
            {"id":"modelo-comfy","carpeta":"checkpoints","motor":"comfyui","nombre":"Modelo ComfyUI","sha256":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","familia":"cola","plantillas":["imagen-comfy@v1"],"verificado":true},
            {"id":"checkpoints/stable_audio_3_small_sfx.safetensors","carpeta":"checkpoints","motor":"comfyui","nombre":"Stable Audio 3 Small-SFX","sha256":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","familia":"stable_audio_3_sfx","plantillas":["stable-audio-3-small-sfx@v1"],"verificado":true},
            {"id":"text_encoders/t5gemma_b_b_ul2.safetensors","carpeta":"text_encoders","motor":"comfyui","nombre":"T5Gemma","sha256":"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff","familia":"t5gemma","componente_de":[{"plantilla":"stable-audio-3-small-sfx@v1","componente":"codificador"}],"verificado":true}
          ],
          "plantillas": [
            {"id":"imagen-cola","version":1,"motor":"cola-prueba","tipo":"imagen","modo":"txt2img","familias":["cola"],"requiere_modelo":true,"requiere_prompt":true,"parametros":{"seed":{},"lote":{}}},
            {"id":"retoque-cola","version":1,"motor":"cola-prueba","tipo":"imagen","modo":"inpaint","familias":["retoque"],"requiere_modelo":true,"requiere_prompt":true,"entradas_requeridas":["imagen","mascara"],"parametros":{"seed":{},"lote":{}}},
            {"id":"video-cola","version":1,"motor":"cola-prueba","tipo":"video","modo":"txt2vid","familias":["cola"],"requiere_modelo":true,"requiere_prompt":true,"parametros":{"seed":{},"lote":{}}},
            {"id":"musica-cola","version":1,"motor":"cola-prueba","tipo":"musica","modo":"txt2music","familias":["cola"],"requiere_modelo":true,"requiere_prompt":true,"parametros":{"seed":{},"lote":{}}},
            {"id":"imagen-comfy","version":1,"motor":"comfyui","tipo":"imagen","modo":"txt2img","familias":["cola"],"requiere_modelo":true,"requiere_prompt":true,"parametros":{"seed":{},"lote":{}}},
            {"id":"stable-audio-3-small-sfx","version":1,"motor":"comfyui","tipo":"sfx","modo":"txt2sfx","familias":["stable_audio_3_sfx"],"requiere_modelo":true,"requiere_prompt":true,"componentes":{"codificador":{"carpeta":"text_encoders","familia":"t5gemma","oficiales":["t5gemma_b_b_ul2.safetensors"]}},"parametros":{"duracion":{"min":1,"max":120,"defecto":6},"pasos":{"min":1,"max":30,"defecto":8},"seed":{}}}
          ],
          "motores": {"cola-prueba":{"instalado":true,"aplica_lora":false},"comfyui":{"instalado":true,"aplica_lora":false}}
        }
        """#.utf8)
        let recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: datos)
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("cola-estudio-prueba-\(UUID().uuidString)", isDirectory: true)
        let directorioCola = raiz.appendingPathComponent("estado-cola", isDirectory: true)
        let almacen = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz,
            firmador: FirmadorFalsoBrida(),
            repositorioColaEstudio: RepositorioColaEstudio(directorio: directorioCola)
        )
        if cargarCola { almacen.cargarColaEstudio() }
        almacen.recursos = recursos
        return EntornoPrueba(recursos: recursos, ejecutor: ejecutor, almacen: almacen, raiz: raiz)
    }

    private func prepararImagen(_ entorno: EntornoPrueba, prompt: String) throws {
        let plantilla = try #require(entorno.recursos.plantillas.first {
            $0.tipo == .imagen && $0.modo == .txt2img
        })
        let modelo = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantilla.referencia) && $0.verificado != false
        })
        entorno.almacen.modalidad = .imagen
        entorno.almacen.modoImagen = plantilla.modo
        entorno.almacen.modeloId = modelo.id
        entorno.almacen.prompt = prompt
        entorno.almacen.negativo = ""
        if modelo.motor == "comfyui" {
            entorno.almacen.respuestaComponentes = try JSONDecoder().decode(
                RespuestaComponentes.self,
                from: Data("{\"version_contrato\":1,\"estado\":\"completo\",\"exacto\":true}".utf8)
            )
        }
    }

    /// Repintado de una foto de la Galería, con un trazo ya pintado.
    private func prepararRetoque(_ entorno: EntornoPrueba) throws {
        let foto = entorno.raiz.appendingPathComponent("foto.png")
        try FileManager.default.createDirectory(at: entorno.raiz, withIntermediateDirectories: true)
        try MascaraEstudio().png(ancho: 90, alto: 60).write(to: foto)
        let almacen = entorno.almacen
        almacen.modalidad = .imagen
        almacen.modoImagen = .inpaint
        almacen.modeloId = "modelo-retoque"
        almacen.prompt = "Un cielo despejado"
        almacen.entradaImagen = EntradaImagenEstudio(id: "foto", ruta: foto.path, nombre: "foto.png", bytes: 1,
                                                     mime: "image/png", desdeGaleria: true)
        pintar(almacen, y: 0.3)
    }

    private func pintar(_ almacen: AlmacenEstudio, y: Double) {
        for x in [0.2, 0.4, 0.6, 0.8] { almacen.mascara.pintar(x: x, y: y) }
        almacen.mascara.terminarTrazo()
    }

    private func mascaraGuardada(_ almacen: AlmacenEstudio) -> EntradaArchivoEstudio? {
        almacen.colaEstudio.borradorImagen.nucleo.entradas.first { $0.rol == "mascara" }
    }

    private func prepararVideo(_ entorno: EntornoPrueba, prompt: String) throws -> RecursoGenerar {
        let plantilla = try #require(entorno.recursos.plantillas.first { $0.tipo == .video })
        let modelo = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantilla.referencia) && $0.verificado != false
        })
        entorno.almacen.modalidad = .video
        entorno.almacen.modoVideo = plantilla.modo
        entorno.almacen.modeloVideoId = modelo.id
        entorno.almacen.prompt = prompt
        return modelo
    }

    private func prepararMusica(_ entorno: EntornoPrueba, prompt: String) throws {
        let plantilla = try #require(entorno.recursos.plantillas.first { $0.tipo == .musica })
        let modelo = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantilla.referencia) && $0.verificado != false
        })
        entorno.almacen.modalidad = .musica
        entorno.almacen.modoMusica = plantilla.modo
        entorno.almacen.modeloMusicaId = modelo.id
        entorno.almacen.prompt = prompt
    }

    private func prepararSFX(_ entorno: EntornoPrueba, prompt: String) throws {
        let plantilla = try #require(entorno.recursos.plantillas.first { $0.tipo == .sfx && $0.modo == .txt2sfx })
        let modelo = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantilla.referencia) && $0.verificado != false
                && $0.familia == "stable_audio_3_sfx"
        })
        entorno.almacen.modalidad = .sfx
        entorno.almacen.modoSFX = plantilla.modo
        entorno.almacen.elegirModeloSFX(modelo.id)
        entorno.almacen.prompt = prompt
        entorno.almacen.carga = .listo
        entorno.almacen.duracionSFX = 4
        entorno.almacen.pasosSFX = 8
        entorno.almacen.semillaSFXFija = true
        entorno.almacen.semillaSFX = 71
    }

    private func comprobarPeticionSFX(_ datos: Data) throws {
        let solicitud = try peticion(datos)
        #expect(solicitud["tipo"] as? String == "sfx")
        #expect(solicitud["modo"] as? String == "txt2sfx")
        #expect(solicitud["motor_id"] as? String == "comfyui")
        #expect((solicitud["plantilla"] as? [String: Any])?["id"] as? String == "stable-audio-3-small-sfx")
        #expect((solicitud["plantilla"] as? [String: Any])?["version"] as? Int == 1)
        #expect((solicitud["modelo"] as? [String: Any])?["id"] as? String
                == "checkpoints/stable_audio_3_small_sfx.safetensors")
        #expect(solicitud["prompt"] as? String == "Una campana pequeña, golpe seco y cola breve")
        let parametros = try #require(solicitud["parametros"] as? [String: Any])
        #expect((parametros["duracion"] as? NSNumber)?.doubleValue == 4)
        #expect(parametros["pasos"] as? Int == 8)
        #expect(parametros["seed"] as? Int == 71)
        #expect(Set(parametros.keys) == ["duracion", "pasos", "seed"])
        let componentes = try #require(solicitud["componentes"] as? [String: Any])
        let codificador = try #require(componentes["codificador"] as? [String: Any])
        #expect(codificador["id"] as? String == "text_encoders/t5gemma_b_b_ul2.safetensors")
    }

    private func peticion(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @MainActor
    @Test("Generar SFX desde el botón del Estudio envía `generar` con su modelo, codificador y parámetros")
    func generarSFXDirecto() async throws {
        let entorno = try nuevoEntorno(cargarCola: false)
        defer {
            entorno.almacen.detenerObservador()
            entorno.almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: entorno.raiz)
        }
        try prepararSFX(entorno, prompt: "Una campana pequeña, golpe seco y cola breve")
        #expect(entorno.almacen.motivoBloqueoSFX == nil)

        await entorno.almacen.generarSFX()
        entorno.almacen.detenerObservador()

        #expect(entorno.almacen.errorEnvio == nil)
        #expect(entorno.ejecutor.generaciones.count == 1)
        try comprobarPeticionSFX(try #require(entorno.ejecutor.generaciones.first))
        #expect(entorno.almacen.trabajo?.modalidad == .sfx)
    }

    @MainActor
    @Test("Generar SFX con la cola cargada congela el borrador y despacha el mismo contrato")
    func generarSFXEnCola() async throws {
        let entorno = try nuevoEntorno()
        defer {
            entorno.almacen.detenerObservador()
            entorno.almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: entorno.raiz)
        }
        try prepararSFX(entorno, prompt: "Una campana pequeña, golpe seco y cola breve")
        #expect(entorno.almacen.motivoBloqueoSFX == nil)

        await entorno.almacen.generarSFX()
        entorno.almacen.detenerObservador()

        #expect(entorno.almacen.errorEnvio == nil)
        #expect(entorno.ejecutor.generaciones.count == 1)
        try comprobarPeticionSFX(try #require(entorno.ejecutor.generaciones.first))
        #expect(entorno.almacen.colaEstudio.elementos.first?.modalidad == .sfx)
        #expect(entorno.almacen.colaEstudio.elementos.first?.contenido.resumen
                == "Una campana pequeña, golpe seco y cola breve")
    }

    @MainActor
    @Test("SFX queda bloqueado mientras el inventario está sin leer, cargando o en error")
    func bloqueadoSiInventarioNoEstaListoSFX() async throws {
        let estados: [(AlmacenEstudio.Carga, String)] = [
            (.sinLeer, "Espera un momento: Brida está mirando qué modelos de efectos de sonido tienes."),
            (.cargando, "Espera un momento: Brida está mirando qué modelos de efectos de sonido tienes."),
            (.error("inventario no disponible"), "Brida no pudo ver qué modelos de efectos de sonido tienes. Vuelve a intentarlo.")
        ]
        for (carga, motivo) in estados {
            let entorno = try nuevoEntorno(cargarCola: false)
            defer {
                entorno.almacen.detenerObservador()
                entorno.almacen.tareaGuardadoCola?.cancel()
                try? FileManager.default.removeItem(at: entorno.raiz)
            }
            try prepararSFX(entorno, prompt: "Una campana pequeña, golpe seco y cola breve")
            entorno.almacen.carga = carga
            #expect(entorno.almacen.motivoBloqueoSFX == motivo)
            await entorno.almacen.generarSFX()
            #expect(entorno.ejecutor.generaciones.isEmpty)
        }
    }

    @MainActor
    @Test("La captura SFX sin motor ofrece el estado de instalación sin iniciar una generación")
    func capturaSFXSinMotor() async throws {
        let entorno = try nuevoEntorno(cargarCola: false)
        defer {
            entorno.almacen.detenerObservador()
            entorno.almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: entorno.raiz)
        }

        await entorno.almacen.prepararCaptura("sfx-sin-motor")

        #expect(entorno.almacen.modalidad == .sfx)
        #expect(entorno.almacen.recursos?.motores["comfyui"]?.instalado == false)
        #expect(entorno.ejecutor.generaciones.isEmpty)
    }

    @MainActor
    @Test("La captura SFX de error de generación conserva la causa y no envía trabajo")
    func capturaErrorGeneracionSFX() async throws {
        let entorno = try nuevoEntorno(cargarCola: false)
        defer {
            entorno.almacen.detenerObservador()
            entorno.almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: entorno.raiz)
        }
        entorno.almacen.trabajo = TrabajoEstudio(
            jobId: "trabajo-anterior", estado: .completado, paso: "completado",
            hechos: 1, total: 1, vistaPrevia: nil, salidas: [], semilla: 1,
            metricas: nil, error: nil, cancelable: false)

        await entorno.almacen.prepararCaptura("sfx-error-generacion")

        #expect(entorno.almacen.trabajo?.jobId == "sfx-error-generacion")
        #expect(entorno.almacen.trabajo?.estado == .fallido)
        #expect(entorno.almacen.trabajo?.error == "El motor no pudo completar la generación del efecto.")
        #expect(entorno.almacen.fallo(en: .sfx)?.causa == "El motor no pudo completar la generación del efecto.")
        #expect(entorno.ejecutor.generaciones.isEmpty)
    }

    @MainActor
    @Test("Las capturas SFX de estado no heredan el resultado anterior")
    func capturasEstadosSFXReinicianResultado() async throws {
        for escenario in ["sfx", "sfx-vacio", "sfx-error", "sfx-cargando", "sfx-sin-motor"] {
            let entorno = try nuevoEntorno(cargarCola: false)
            defer {
                entorno.almacen.detenerObservador()
                entorno.almacen.tareaGuardadoCola?.cancel()
                try? FileManager.default.removeItem(at: entorno.raiz)
            }
            entorno.almacen.trabajo = TrabajoEstudio(
                jobId: "trabajo-anterior", estado: .completado, paso: "completado",
                hechos: 1, total: 1, vistaPrevia: nil, salidas: [], semilla: 1,
                metricas: nil, error: nil, cancelable: false)

            await entorno.almacen.prepararCaptura(escenario)

            #expect(entorno.almacen.trabajo == nil)
            #expect(entorno.ejecutor.generaciones.isEmpty)
        }
    }

    @MainActor
    @Test("Los elementos congelan el prompt y el reordenamiento decide el siguiente `generar`")
    func instantaneaReordenYDespacho() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "A fijada")
        await almacen.generar()
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 1)

        let modeloVideo = try prepararVideo(entorno, prompt: "B congelada")
        almacen.semillaFija = true
        almacen.semilla = 71
        await almacen.generarVideo()
        almacen.detenerObservador()
        almacen.semilla = 99
        almacen.modeloVideoId = "modelo-cambiado-despues-de-encolar"
        try prepararMusica(entorno, prompt: "C congelada")
        await almacen.generarMusica()
        let activos = almacen.colaEstudio.activos
        let pendientes = almacen.colaEstudio.pendientes
        #expect(activos.count == 1)
        #expect(pendientes.count == 2)
        #expect(entorno.ejecutor.generaciones.count == 1)
        #expect(pendientes.first?.modalidad == .video)
        #expect(pendientes.first?.contenido.resumen == "B congelada")
        #expect(pendientes.first?.contenido.nucleo.modelo?.id == modeloVideo.id)
        #expect(pendientes.first?.contenido.nucleo.parametros.seed == 71)
        #expect(pendientes.first?.contenido.nucleo.parametros.lote == 1)
        #expect(pendientes.last?.modalidad == .musica)
        #expect(pendientes.last?.contenido.resumen == "C congelada")

        try almacen.reordenarElementoColaEstudio(pendientes[1].id, aIndicePendiente: 0)
        let completado = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(completado)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(try peticion(entorno.ejecutor.generaciones[1])["prompt"] as? String == "C congelada")
        #expect(try peticion(entorno.ejecutor.generaciones[1])["tipo"] as? String == "musica")
        #expect(almacen.colaEstudio.activos.count == 1)
        #expect(almacen.colaEstudio.pendientes.first?.contenido.resumen == "B congelada")
    }

    @MainActor
    @Test("Cancelar un pendiente es local y el activo espera confirmación del motor")
    func cancelarPendienteYActivo() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Trabajo activo")
        await almacen.generar()
        almacen.detenerObservador()
        almacen.prompt = "Pendiente cancelable"
        await almacen.generar()
        almacen.detenerObservador()
        almacen.prompt = "Pendiente siguiente"
        await almacen.generar()
        almacen.detenerObservador()

        let ids = almacen.colaEstudio.elementos.map(\.id)
        #expect(ids.count == 3)
        await almacen.cancelarElementoColaEstudio(ids[1])
        almacen.detenerObservador()
        #expect(almacen.colaEstudio.elemento(ids[1])?.estado == .cancelado)
        #expect(entorno.ejecutor.generaciones.count == 1)
        #expect(!entorno.ejecutor.ordenes.contains { if case .trabajoCancelar = $0 { true } else { false } })

        await almacen.cancelarElementoColaEstudio(ids[0])
        almacen.detenerObservador()
        #expect(entorno.ejecutor.ordenes.contains { if case .trabajoCancelar("abcdef01") = $0 { true } else { false } })
        #expect(almacen.colaEstudio.elemento(ids[0])?.estado == .cancelado)
        #expect(almacen.colaEstudio.activos.first?.id == ids[2])
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(try peticion(entorno.ejecutor.generaciones[1])["prompt"] as? String == "Pendiente siguiente")
    }

    @MainActor
    @Test("Los formularios de Imagen, Vídeo y Música se guardan por separado al cambiar de modalidad")
    func borradoresIndependientes() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Prompt de Imagen")

        let plantillaVideo = try #require(entorno.recursos.plantillas.first { $0.tipo == .video })
        let modeloVideo = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantillaVideo.referencia) && $0.verificado != false
        })
        almacen.modalidad = .video
        almacen.modoVideo = plantillaVideo.modo
        almacen.modeloVideoId = modeloVideo.id
        almacen.prompt = "Prompt de Vídeo"

        let plantillaMusica = try #require(entorno.recursos.plantillas.first { $0.tipo == .musica })
        let modeloMusica = try #require(entorno.recursos.recursos.first {
            $0.plantillas.contains(plantillaMusica.referencia) && $0.verificado != false
        })
        almacen.modalidad = .musica
        almacen.modoMusica = plantillaMusica.modo
        almacen.modeloMusicaId = modeloMusica.id
        almacen.prompt = "Descripción de Música"
        almacen.letra = "Letra de prueba"

        almacen.modalidad = .imagen
        try await almacen.persistirColaEstudioAhora()
        #expect(almacen.prompt == "Prompt de Imagen")
        #expect(almacen.colaEstudio.borradorVideo.prompt == "Prompt de Vídeo")
        #expect(almacen.colaEstudio.borradorMusica.descripcion == "Descripción de Música")
        #expect(almacen.colaEstudio.borradorMusica.letra == "Letra de prueba")
        #expect(entorno.ejecutor.generaciones.isEmpty)
    }

    @MainActor
    @Test("Cambiar el prompt o el pincel guarda el borrador sin volver a dibujar la máscara; un trazo sí la dibuja")
    func promptSinRedibujarMascara() async throws {
        let entorno = try nuevoEntorno()
        let almacen = entorno.almacen
        defer { almacen.detenerObservador(); almacen.tareaGuardadoCola?.cancel(); try? FileManager.default.removeItem(at: entorno.raiz) }
        try prepararRetoque(entorno)
        try await almacen.persistirColaEstudioAhora()
        let primera = try #require(mascaraGuardada(almacen))
        #expect(await almacen.archivoMascara.dibujadas == 1)

        almacen.prompt = "Un cielo con nubes"
        almacen.mascara.radioPincel = 0.2
        try await almacen.persistirColaEstudioAhora()
        #expect(almacen.colaEstudio.borradorImagen.prompt == "Un cielo con nubes")
        #expect(mascaraGuardada(almacen) == primera)
        #expect(await almacen.archivoMascara.dibujadas == 1)

        pintar(almacen, y: 0.7)
        try await almacen.persistirColaEstudioAhora()
        #expect(await almacen.archivoMascara.dibujadas == 2)
        #expect(mascaraGuardada(almacen) != primera)
    }

    @MainActor
    @Test("La máscara se dibuja fuera del hilo principal, tanto al guardar el borrador como al generar")
    func mascaraFueraDelHiloPrincipal() async throws {
        let entorno = try nuevoEntorno()
        let almacen = entorno.almacen
        defer { almacen.detenerObservador(); almacen.tareaGuardadoCola?.cancel(); try? FileManager.default.removeItem(at: entorno.raiz) }
        try prepararRetoque(entorno)
        try await almacen.persistirColaEstudioAhora()
        #expect(await almacen.archivoMascara.dibujadas == 1)
        pintar(almacen, y: 0.7)
        await almacen.generar()
        #expect(await almacen.archivoMascara.dibujadas == 2)
        #expect(await almacen.archivoMascara.dibujadasEnElHiloPrincipal == 0)
    }

    @MainActor
    @Test("Una máscara recién pintada no se pierde al cambiar de modalidad y viaja en la petición al generar")
    func mascaraAlCambiarYAlGenerar() async throws {
        let entorno = try nuevoEntorno()
        let almacen = entorno.almacen
        defer { almacen.detenerObservador(); almacen.tareaGuardadoCola?.cancel(); try? FileManager.default.removeItem(at: entorno.raiz) }
        try prepararRetoque(entorno)
        almacen.modalidad = .video
        await almacen.tareaMascaraCola?.value
        #expect(mascaraGuardada(almacen) != nil)

        almacen.modalidad = .imagen
        #expect(almacen.mascara.puedeDeshacer, "al volver, la máscara conserva su historial")
        await almacen.encolarGeneracionEstudio()
        let enviada = try peticion(try #require(entorno.ejecutor.generaciones.first))
        let entradas = try #require(enviada["entradas"] as? [[String: Any]])
        #expect(entradas.compactMap { $0["rol"] as? String } == ["imagen", "mascara"])
        let ruta = try #require(entradas.last?["ruta"] as? String)
        #expect(MascaraEstudio.medidaVisible(ruta) == CGSize(width: 90, height: 60))
    }

    @MainActor
    @Test("Volver a Imagen antes de que se guarde la máscara no la pierde")
    func mascaraAlIrYVolver() async throws {
        let entorno = try nuevoEntorno()
        let almacen = entorno.almacen
        defer { almacen.detenerObservador(); almacen.tareaGuardadoCola?.cancel(); try? FileManager.default.removeItem(at: entorno.raiz) }
        try prepararRetoque(entorno)
        almacen.modalidad = .video
        almacen.modalidad = .imagen
        #expect(!almacen.mascara.estaVacia)
        try await almacen.persistirColaEstudioAhora()
        #expect(mascaraGuardada(almacen) != nil)
    }

    @MainActor
    @Test("Cambiar solo el modo de Imagen activa la persistencia del borrador")
    func modoImagenActivaGuardado() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Imagen")
        almacen.tareaGuardadoCola?.cancel()
        almacen.tareaGuardadoCola = nil

        almacen.modoImagen = .img2img

        #expect(almacen.tareaGuardadoCola != nil)
        try await almacen.persistirColaEstudioAhora()
        let reabierto = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: entorno.ejecutor), raizGaleria: entorno.raiz,
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: entorno.raiz.appendingPathComponent("estado-cola", isDirectory: true)
            )
        )
        reabierto.cargarColaEstudio()
        #expect(reabierto.colaEstudio.borradorImagen.nucleo.modo == .img2img)
    }

    @MainActor
    @Test("Un lote de ocho guarda semillas consecutivas y envía lote uno por `generar`")
    func loteOchoYSemillas() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Lote de prueba")
        almacen.semillaFija = true
        almacen.semilla = 40
        await almacen.encolarGeneracionEstudio(lote: 8)
        almacen.detenerObservador()

        #expect(almacen.colaEstudio.elementos.count == 8)
        #expect(almacen.colaEstudio.elementos.map(\.contenido.nucleo.parametros.seed) == (40...47).map(Optional.some))
        #expect(almacen.colaEstudio.elementos.allSatisfy { $0.contenido.nucleo.parametros.lote == 1 })
        #expect(entorno.ejecutor.generaciones.count == 1)
        let parametros = try #require(try peticion(entorno.ejecutor.generaciones[0])["parametros"] as? [String: Any])
        #expect(parametros["lote"] as? Int == 1)
        #expect(parametros["seed"] as? Int == 40)
    }

    @MainActor
    @Test("`componentes` incompleto requiere revisión y nunca genera ni descarga sin confirmación")
    func componentesIncompletos() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let modelo = try #require(entorno.recursos.recursos.first {
            $0.motor == "comfyui" && $0.verificado != false &&
                $0.plantillas.contains(where: { referencia in
                    entorno.recursos.plantilla(referencia)?.tipo == .imagen &&
                        entorno.recursos.plantilla(referencia)?.modo == .txt2img
                })
        })
        let plantilla = try #require(modelo.plantillas.compactMap(entorno.recursos.plantilla)
            .first { $0.tipo == .imagen && $0.modo == .txt2img })
        entorno.almacen.modeloId = modelo.id
        entorno.almacen.prompt = "Prueba"
        entorno.almacen.modoImagen = plantilla.modo
        entorno.almacen.respuestaComponentes = try JSONDecoder().decode(
            RespuestaComponentes.self,
            from: Data("{\"version_contrato\":1,\"estado\":\"completo\",\"exacto\":true}".utf8)
        )
        entorno.ejecutor.fijarEstadoComponentes("preparado")
        await entorno.almacen.generar()
        #expect(entorno.ejecutor.generaciones.isEmpty)
        #expect(entorno.ejecutor.ordenes.contains { if case .generarComponentes = $0 { true } else { false } })
        let id = try #require(entorno.almacen.colaEstudio.elementos.first?.id)
        #expect(entorno.almacen.colaEstudio.elemento(id)?.estado == .requiereRevision)

        entorno.ejecutor.fijarEstadoComponentes("completo")
        try await entorno.almacen.reintentarElementoRevisadoColaEstudio(id)
        entorno.almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 1)
    }

    @MainActor
    @Test("Esperar memoria y aplazar son estados terminales distintos, sin reintento automático")
    func esperaMemoriaYAplazamiento() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Espera")
        await almacen.generar()
        almacen.detenerObservador()
        let espera = #"{"desde":1,"motivo":"poca memoria","necesita_gib":3.1,"libre_gib":0,"ocupantes":[]}"#
        let esperando = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "ejecutando",
                                                        paso: "esperando memoria", espera: espera).utf8)
        )
        await almacen.procesarEstadoTrabajoCola(esperando)
        #expect(almacen.colaEstudio.elementos.first?.estado == .esperandoMotor)

        let completado = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(completado)
        #expect(almacen.colaEstudio.elementos.first?.estado == .completado)

        try prepararImagen(entorno, prompt: "Aplazado")
        await almacen.generar()
        almacen.detenerObservador()
        let aplazado = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado",
                                                        aplazado: "esperando memoria o motor libre").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(aplazado)
        #expect(almacen.colaEstudio.elementos.last?.estado == .aplazado)
        #expect(entorno.ejecutor.generaciones.count == 2)
    }

    @MainActor
    @Test("Al reabrir se consulta el jobId persistido sin duplicar `generar` y se conserva la salida efímera")
    func reconciliarYConservarEfimero() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Salida efímera")
        await almacen.generar()
        almacen.detenerObservador()
        let primero = try #require(almacen.colaEstudio.elementos.first?.id)
        almacen.prompt = "Siguiente trabajo"
        await almacen.generar()
        almacen.detenerObservador()
        almacen.suspenderColaEstudio()

        let reabierto = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: entorno.ejecutor), raizGaleria: entorno.raiz,
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: entorno.raiz.appendingPathComponent("estado-cola", isDirectory: true)
            )
        )
        reabierto.recursos = entorno.recursos
        reabierto.cargarColaEstudio()
        let cuentaAntes = entorno.ejecutor.generaciones.count
        await reabierto.reanudarColaEstudio()
        reabierto.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == cuentaAntes)
        #expect(entorno.ejecutor.ordenes.contains { if case .trabajoEstado("abcdef01") = $0 { true } else { false } })

        let salida = entorno.raiz.appendingPathComponent("salida.png")
        try FileManager.default.createDirectory(at: entorno.raiz, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: salida)
        let terminal = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado",
                                                        efimero: true, huella: "firma-efimera",
                                                        salida: salida.path).utf8)
        )
        await reabierto.procesarEstadoTrabajoCola(terminal)
        reabierto.detenerObservador()
        let resultado = try #require(reabierto.resultadosColaEstudio[primero])
        #expect(resultado.efimeraHuella == "firma-efimera")
        #expect(resultado.salidas == [salida.path])
        #expect(entorno.ejecutor.generaciones.count == cuentaAntes + 1)
    }

    @MainActor
    @Test("Reencolar conserva contenido y grupo de aplazados y fallidos sin alterar el historial")
    func reencolarAplazadoYFallido() async throws {
        for (estadoFinal, esperado) in [("completado", EstadoElementoCola.aplazado),
                                        ("fallido", EstadoElementoCola.fallido)] {
            let entorno = try nuevoEntorno()
            defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
            let almacen = entorno.almacen
            try prepararImagen(entorno, prompt: "Instantánea \(estadoFinal)")
            almacen.semillaFija = true
            almacen.semilla = 184
            await almacen.encolarGeneracionEstudio(lote: 2)
            almacen.detenerObservador()
            almacen.suspenderColaEstudio()
            let originalId = try #require(almacen.colaEstudio.elementos.first?.id)
            let jobId = "abcdef01"
            let cierre: EstadoGenerar
            if esperado == .aplazado {
                cierre = try JSONDecoder().decode(
                    EstadoGenerar.self,
                    from: Data(EjecutorColaEstudioPrueba.estado(
                        jobId: jobId, estado: estadoFinal, aplazado: "memoria ocupada"
                    ).utf8)
                )
            } else {
                cierre = try JSONDecoder().decode(
                    EstadoGenerar.self,
                    from: Data(EjecutorColaEstudioPrueba.estado(jobId: jobId, estado: estadoFinal).utf8)
                )
            }
            await almacen.procesarEstadoTrabajoCola(cierre)
            almacen.detenerObservador()
            let original = try #require(almacen.colaEstudio.elemento(originalId))
            #expect(original.estado == esperado)
            let contenido = original.contenido
            let grupo = original.grupo
            let indice = original.indiceEnGrupo
            let loteOriginal = try #require(almacen.colaEstudio.grupos.first { $0.id == grupo })

            let nuevoId = try await almacen.reencolarElementoColaEstudio(originalId)
            let nuevo = try #require(almacen.colaEstudio.elemento(nuevoId))
            #expect(nuevo.id != originalId)
            #expect(nuevo.grupo == grupo)
            #expect(nuevo.indiceEnGrupo == indice)
            #expect(nuevo.contenido == contenido)
            #expect(nuevo.contenido.nucleo.parametros.seed == 184)
            #expect(nuevo.estado == .pendiente)
            #expect(nuevo.jobId == nil)
            #expect(almacen.colaEstudio.elemento(originalId) == original)
            #expect(almacen.colaEstudio.elementos.last?.id == nuevoId)
            #expect(almacen.colaEstudio.grupos.first { $0.id == grupo } == loteOriginal)
            #expect(entorno.ejecutor.generaciones.count == 1)

            let restaurado = AlmacenEstudio(
                cliente: BackendCliente(ejecutor: entorno.ejecutor), raizGaleria: entorno.raiz,
                repositorioColaEstudio: RepositorioColaEstudio(
                    directorio: entorno.raiz.appendingPathComponent("estado-cola", isDirectory: true)
                )
            )
            restaurado.cargarColaEstudio()
            let recuperado = try #require(restaurado.colaEstudio.elemento(nuevoId))
            #expect(recuperado.contenido == contenido)
            #expect(recuperado.estado == .pendiente)
            #expect(recuperado.grupo == grupo)
            #expect(recuperado.indiceEnGrupo == indice)
        }
    }

    @MainActor
    @Test("Reencolar persiste y delega el inicio al despachador serial")
    func reencolarDespachaPorOrquestador() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Reintento explícito")
        await almacen.generar()
        almacen.detenerObservador()
        let originalId = try #require(almacen.colaEstudio.elementos.first?.id)
        let terminal = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(
                jobId: "abcdef01", estado: "completado", aplazado: "memoria ocupada"
            ).utf8)
        )
        await almacen.procesarEstadoTrabajoCola(terminal)
        almacen.detenerObservador()

        let nuevoId = try await almacen.reencolarElementoColaEstudio(originalId)
        almacen.detenerObservador()
        #expect(nuevoId != originalId)
        #expect(almacen.colaEstudio.elemento(originalId)?.estado == .aplazado)
        #expect(almacen.colaEstudio.elemento(nuevoId)?.estado.esActivo == true)
        #expect(almacen.colaEstudio.activos.count == 1)
        #expect(entorno.ejecutor.generaciones.count == 2)
    }

    @MainActor
    @Test("Reencolar rechaza revisión, pendiente y activo; con la cola suspendida no despacha")
    func reencolarEstadosNoPermitidosYSuspendida() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Activo")
        await almacen.generar()
        almacen.detenerObservador()
        let activo = try #require(almacen.colaEstudio.elementos.first?.id)
        almacen.prompt = "Pendiente"
        await almacen.generar()
        almacen.detenerObservador()
        let pendiente = try #require(almacen.colaEstudio.elementos.last?.id)

        let errorActivo = await errorAlReencolar(activo, en: almacen)
        let errorPendiente = await errorAlReencolar(pendiente, en: almacen)
        #expect(errorActivo == .elementoNoReencolable)
        #expect(errorPendiente == .elementoNoReencolable)
        try almacen.colaEstudio.marcar(pendiente, estado: .requiereRevision,
                                       motivo: "entrada modificada")
        let errorRevision = await errorAlReencolar(pendiente, en: almacen)
        #expect(errorRevision == .elementoNoReencolable)

        almacen.suspenderColaEstudio()
        let aplazado = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(
                jobId: "abcdef01", estado: "completado", aplazado: "memoria ocupada"
            ).utf8)
        )
        await almacen.procesarEstadoTrabajoCola(aplazado)
        almacen.detenerObservador()
        let reintentado = try await almacen.reencolarElementoColaEstudio(activo)
        #expect(almacen.colaEstudio.elemento(reintentado)?.estado == .pendiente)
        #expect(almacen.colaEstudio.colaSuspendida)
        #expect(entorno.ejecutor.generaciones.count == 1)
    }

    @MainActor
    @Test("La gestión firmada por fila actualiza solo su resultado y conserva la firma efímera")
    func gestionarEfimeraPorElemento() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Resultado para guardar")
        await almacen.generar()
        almacen.detenerObservador()
        let primero = try #require(almacen.colaEstudio.elementos.first?.id)
        almacen.prompt = "Resultado para descartar"
        await almacen.generar()
        almacen.detenerObservador()
        let segundo = try #require(almacen.colaEstudio.elementos.last?.id)

        let rutaPrimera = entorno.raiz.appendingPathComponent("primera.png").path
        let rutaSegunda = entorno.raiz.appendingPathComponent("segunda.png").path
        let resultadoPrimero = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(
                jobId: "abcdef01", estado: "completado", efimero: true,
                huella: "huella-primera", salida: rutaPrimera
            ).utf8)
        )
        await almacen.procesarEstadoTrabajoCola(resultadoPrimero)
        almacen.detenerObservador()
        let resultadoSegundo = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(
                jobId: "abcdef02", estado: "completado", efimero: true,
                huella: "huella-segunda", salida: rutaSegunda
            ).utf8)
        )
        await almacen.procesarEstadoTrabajoCola(resultadoSegundo)
        almacen.detenerObservador()
        let trabajoGlobal = try #require(almacen.trabajo)
        let otroAntes = try #require(almacen.resultadosColaEstudio[segundo])

        entorno.ejecutor.fijarEstado(
            EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado",
                                             efimero: true, huella: "huella-primera",
                                             salida: rutaPrimera, guardada: "firma-servidor-guardar"),
            para: "abcdef01"
        )
        let guardar = ConfirmacionHumana.trasClicExplicito(
            accion: AccionGeneracionEfimera.guardar.verboFirmable, huella: "huella-primera")
        try await almacen.gestionarEfimeraElementoColaEstudio(primero, accion: .guardar,
                                                              confirmacion: guardar)
        #expect(almacen.trabajo == trabajoGlobal)
        #expect(almacen.resultadosColaEstudio[segundo] == otroAntes)
        let guardado = try #require(almacen.resultadosColaEstudio[primero])
        #expect(guardado.guardada)
        #expect(guardado.efimero)
        #expect(guardado.efimeraHuella == "huella-primera")
        #expect(almacen.resultadosColaEstudio[primero]?.salidas == [rutaPrimera])
        let solicitudGuardar = try #require(entorno.ejecutor.confirmacionesEfimeras.first)
        let payloadGuardar = try #require(JSONSerialization.jsonObject(with: solicitudGuardar) as? [String: Any])
        let confirmacionGuardar = try #require(payloadGuardar["confirmacion"] as? [String: Any])
        let firmaGuardar = try #require(confirmacionGuardar["firma"] as? [String: Any])
        #expect(payloadGuardar["job_id"] as? String == "abcdef01")
        #expect(confirmacionGuardar["huella"] as? String == "huella-primera")
        #expect(firmaGuardar["nonce"] as? String == "nonce-prueba-0001")
        #expect(firmaGuardar["valor"] != nil)

        entorno.ejecutor.fijarEstado(
            EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado",
                                             efimero: true, huella: "huella-segunda",
                                             salida: rutaSegunda, descartada: "firma-servidor-descartar"),
            para: "abcdef02"
        )
        let descartar = ConfirmacionHumana.trasClicExplicito(
            accion: AccionGeneracionEfimera.descartar.verboFirmable, huella: "huella-segunda")
        try await almacen.gestionarEfimeraElementoColaEstudio(segundo, accion: .descartar,
                                                              confirmacion: descartar)
        #expect(almacen.trabajo?.descartada == true && almacen.trabajo?.salidas.isEmpty == true,
                "es lo que hay en el lienzo: el pie no puede seguir ofreciendo guardarlo")
        #expect(almacen.resultadosColaEstudio[primero] == guardado)
        let descartado = try #require(almacen.resultadosColaEstudio[segundo])
        #expect(descartado.descartada)
        #expect(descartado.efimero)
        #expect(descartado.efimeraHuella == "huella-segunda")
        #expect(descartado.salidas.isEmpty)
        let solicitudDescartar = try #require(entorno.ejecutor.confirmacionesEfimeras.last)
        let payloadDescartar = try #require(JSONSerialization.jsonObject(with: solicitudDescartar) as? [String: Any])
        let confirmacionDescartar = try #require(payloadDescartar["confirmacion"] as? [String: Any])
        let firmaDescartar = try #require(confirmacionDescartar["firma"] as? [String: Any])
        #expect(payloadDescartar["job_id"] as? String == "abcdef02")
        #expect(confirmacionDescartar["huella"] as? String == "huella-segunda")
        #expect(firmaDescartar["nonce"] as? String == "nonce-prueba-0001")
        #expect(firmaDescartar["valor"] != nil)
        let errorRepetido = await errorGestionEfimera(segundo, almacen: almacen, accion: .descartar,
                                                      confirmacion: descartar)
        #expect(errorRepetido == .resultadoEfimeroYaGestionado)
    }

    @MainActor
    @Test("La gestión efímera rechaza elementos sin resultado")
    func gestionarEfimeraSinResultado() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        try prepararImagen(entorno, prompt: "Trabajo en curso")
        await entorno.almacen.generar()
        entorno.almacen.detenerObservador()
        let id = try #require(entorno.almacen.colaEstudio.elementos.first?.id)
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: AccionGeneracionEfimera.guardar.verboFirmable, huella: "huella-ausente")
        let errorSinResultado = await errorGestionEfimera(id, almacen: entorno.almacen, accion: .guardar,
                                                          confirmacion: confirmacion)
        #expect(errorSinResultado == .resultadoEfimeroNoDisponible)
        #expect(entorno.ejecutor.confirmacionesEfimeras.isEmpty)
    }


    @MainActor
    @Test("Hacer esta ahora saca ese pendiente con la cola en pausa, deja el resto esperando y persiste la pausa")
    func hacerEstaAhoraConColaSuspendida() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Primera")
        await almacen.generar()
        almacen.detenerObservador()
        let primera = try #require(almacen.colaEstudio.elementos.first?.id)
        almacen.prompt = "Segunda"
        await almacen.generar()
        almacen.detenerObservador()
        let segunda = try #require(almacen.colaEstudio.elementos.last?.id)
        await almacen.encolarGeneracionEstudio(lote: 1)
        almacen.detenerObservador()
        let tercera = try #require(almacen.colaEstudio.elementos.last?.id)
        almacen.suspenderColaEstudio()
        let cierre = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierre)
        almacen.detenerObservador()
        #expect(almacen.colaEstudio.pendientes.map(\.id) == [segunda, tercera])
        #expect(almacen.colaEstudio.colaSuspendida)
        #expect(entorno.ejecutor.generaciones.count == 1)

        await almacen.hacerElementoColaEstudioAhora(segunda)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(almacen.colaEstudio.elemento(segunda)?.estado.esActivo == true)
        #expect(almacen.colaEstudio.elemento(tercera)?.estado == .pendiente)
        #expect(almacen.colaEstudio.colaSuspendida)

        let finSegunda = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(finSegunda)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(almacen.colaEstudio.elemento(segunda)?.estado == .completado)
        #expect(almacen.colaEstudio.elemento(tercera)?.estado == .pendiente)
        #expect(almacen.colaEstudio.colaSuspendida)

        let reabierto = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: entorno.ejecutor), raizGaleria: entorno.raiz,
            repositorioColaEstudio: RepositorioColaEstudio(
                directorio: entorno.raiz.appendingPathComponent("estado-cola", isDirectory: true)
            )
        )
        reabierto.cargarColaEstudio()
        #expect(reabierto.colaEstudio.colaSuspendida)
        #expect(reabierto.colaEstudio.elemento(tercera)?.estado == .pendiente)
        #expect(reabierto.colaEstudio.elementos.first { $0.id == primera }?.estado == .completado)
    }

    @MainActor
    private func tresElementos(_ entorno: EntornoPrueba) async throws -> (primera: UUID, segunda: UUID, tercera: UUID) {
        let almacen = entorno.almacen
        try prepararImagen(entorno, prompt: "Primera")
        await almacen.generar()
        almacen.detenerObservador()
        let primera = try #require(almacen.colaEstudio.elementos.first?.id)
        almacen.prompt = "Segunda"
        await almacen.generar()
        almacen.detenerObservador()
        let segunda = try #require(almacen.colaEstudio.elementos.last?.id)
        almacen.prompt = "Tercera"
        await almacen.generar()
        almacen.detenerObservador()
        let tercera = try #require(almacen.colaEstudio.elementos.last?.id)
        return (primera, segunda, tercera)
    }

    @MainActor
    @Test("Hacer esta ahora con la cola en marcha no la pausa y al terminar sigue con el resto")
    func hacerEstaAhoraConColaEnMarcha() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        let (primera, segunda, tercera) = try await tresElementos(entorno)
        #expect(entorno.ejecutor.generaciones.count == 1, "solo la primera está en marcha")
        // Mientras se envía aún no hay trabajo, y ya se sabe de qué modalidad es.
        let enMarcha = almacen.trabajo
        almacen.trabajo = nil
        almacen.enviando = true
        almacen.modalidad = .video
        #expect(almacen.modalidadEnMarcha == .imagen)
        almacen.modalidad = .imagen
        almacen.enviando = false
        almacen.trabajo = enMarcha
        #expect(!almacen.colaEstudio.colaSuspendida)
        #expect(almacen.colaEstudio.pendientes.map(\.id) == [segunda, tercera])

        await almacen.hacerElementoColaEstudioAhora(tercera)
        almacen.detenerObservador()
        #expect(!almacen.colaEstudio.colaSuspendida, "«Hacer esta ahora» no pausa una cola en marcha")
        #expect(almacen.colaEstudio.pendientes.map(\.id) == [tercera, segunda])
        #expect(entorno.ejecutor.generaciones.count == 1)

        let cierrePrimera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierrePrimera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2, "al acabar la primera arranca la urgente")
        #expect(almacen.colaEstudio.elemento(tercera)?.estado.esActivo == true)
        #expect(almacen.colaEstudio.elemento(segunda)?.estado == .pendiente)
        #expect(!almacen.colaEstudio.colaSuspendida)

        let cierreTercera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierreTercera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 3, "y después sigue con el resto")
        #expect(almacen.colaEstudio.elemento(segunda)?.estado.esActivo == true)
        _ = primera
    }

    @MainActor
    @Test("Dos pulsaciones de Hacer esta ahora con la cola en marcha: gana la última sin perder ninguna")
    func dosHacerEstaAhoraConColaEnMarcha() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        let (_, segunda, tercera) = try await tresElementos(entorno)

        await almacen.hacerElementoColaEstudioAhora(segunda)
        await almacen.hacerElementoColaEstudioAhora(tercera)
        almacen.detenerObservador()
        #expect(!almacen.colaEstudio.colaSuspendida)
        #expect(almacen.colaEstudio.pendientes.map(\.id) == [tercera, segunda])
        #expect(entorno.ejecutor.generaciones.count == 1)

        let cierrePrimera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierrePrimera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(almacen.colaEstudio.elemento(tercera)?.estado.esActivo == true, "gana la última pulsada")
        #expect(almacen.colaEstudio.elemento(segunda)?.estado == .pendiente)

        let cierreTercera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierreTercera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 3)
        #expect(almacen.colaEstudio.elemento(segunda)?.estado.esActivo == true, "la otra no se pierde")
    }

    @MainActor
    @Test("Dos pulsaciones de Hacer esta ahora con la cola en pausa: corre la última y sigue en pausa")
    func dosHacerEstaAhoraConColaEnPausa() async throws {
        let entorno = try nuevoEntorno()
        defer { entorno.almacen.detenerObservador(); entorno.almacen.tareaGuardadoCola?.cancel() }
        let almacen = entorno.almacen
        let (_, segunda, tercera) = try await tresElementos(entorno)
        almacen.suspenderColaEstudio()
        #expect(almacen.colaEstudio.colaSuspendida)

        await almacen.hacerElementoColaEstudioAhora(segunda)
        await almacen.hacerElementoColaEstudioAhora(tercera)
        almacen.detenerObservador()
        #expect(almacen.colaEstudio.colaSuspendida)
        #expect(almacen.colaEstudio.pendientes.map(\.id) == [tercera, segunda])
        #expect(entorno.ejecutor.generaciones.count == 1)

        let cierrePrimera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef01", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierrePrimera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2)
        #expect(almacen.colaEstudio.elemento(tercera)?.estado.esActivo == true, "gana la última pulsada")
        #expect(almacen.colaEstudio.elemento(segunda)?.estado == .pendiente)
        #expect(almacen.colaEstudio.colaSuspendida)

        let cierreTercera = try JSONDecoder().decode(
            EstadoGenerar.self,
            from: Data(EjecutorColaEstudioPrueba.estado(jobId: "abcdef02", estado: "completado").utf8)
        )
        await almacen.procesarEstadoTrabajoCola(cierreTercera)
        almacen.detenerObservador()
        #expect(entorno.ejecutor.generaciones.count == 2, "la pausa sigue mandando para el resto")
        #expect(almacen.colaEstudio.elemento(segunda)?.estado == .pendiente)
        #expect(almacen.colaEstudio.colaSuspendida)
    }

    @MainActor
    private func errorAlReencolar(_ id: UUID, en almacen: AlmacenEstudio) async -> ErrorColaEstudio? {
        do { try await almacen.reencolarElementoColaEstudio(id); return nil }
        catch { return error as? ErrorColaEstudio }
    }

    @MainActor
    private func errorGestionEfimera(
        _ id: UUID, almacen: AlmacenEstudio, accion: AccionGeneracionEfimera,
        confirmacion: ConfirmacionHumana
    ) async -> ErrorColaEstudio? {
        do {
            try await almacen.gestionarEfimeraElementoColaEstudio(id, accion: accion,
                                                                  confirmacion: confirmacion)
            return nil
        } catch { return error as? ErrorColaEstudio }
    }
}
