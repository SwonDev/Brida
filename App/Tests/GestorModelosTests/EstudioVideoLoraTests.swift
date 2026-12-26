//
//  EstudioVideoLoraTests.swift — Estudio de vídeo contra el contrato real de `generar`
//
//  Fixture leída en solo lectura de `modelos-control generar-recursos --json`.
//  Ninguna prueba lanza una generación ni reproduce un archivo externo.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Contrato real de vídeo MiniMax H3", .estadoDePruebaPropio)
struct VideoLoraContratoTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_video_real")
    }

    private func recursosConRecomendadasH3() throws -> Data {
        let idModelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let idSulphur = "loras/huggingface/s3_raw_lora.safetensors"
        let idTurbo = "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        var raiz = try #require(JSONSerialization.jsonObject(
            with: Fixture.datos("generar_recursos_video_real")) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        guard let turbo = inventario.firstIndex(where: { $0["id"] as? String == idTurbo }) else {
            Issue.record("La fixture necesita la LoRA Turbo H3 verificada")
            return try Fixture.datos(raiz)
        }
        inventario[turbo]["compatible_con"] = [[
            "modelo": idModelo,
            "familia": "h3",
            "motivo": "Compatibilidad publicada para el modelo local H3."
        ]]
        inventario.append([
            "id": idSulphur,
            "carpeta": "loras",
            "motor": "comfyui",
            "nombre": "Sulphur-3 · s3_raw_lora",
            "archivo": "s3_raw_lora.safetensors",
            "bytes": 20_000_000,
            "sha256": String(repeating: "9", count: 64),
            "base": "MiniMaxAI/MiniMax-H3",
            "familia": "h3",
            "origen": "hf",
            "verificado": true,
            "palabras": ["sulphur_style"],
            "plantillas": ["h3-i2v@v1", "h3-t2v@v1"],
            "compatible_con": [[
                "modelo": idModelo,
                "familia": "h3",
                "motivo": "Compatibilidad publicada para MiniMax H3."
            ]]
        ])
        raiz["recursos"] = inventario

        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        guard let h3 = plantillas.firstIndex(where: { $0["id"] as? String == "h3-t2v" }) else {
            Issue.record("La fixture necesita la plantilla h3-t2v")
            return try Fixture.datos(raiz)
        }
        plantillas[h3]["loras_recomendadas"] = [
            [
                "id": idSulphur,
                "nombre": "Sulphur-3 · s3_raw_lora",
                "peso_recomendado": 0.8,
                "motivo": "Estilo recomendado para H3."
            ],
            [
                "id": idTurbo,
                "nombre": "Turbo H3 · 8 pasos",
                "peso_recomendado": 1.0,
                "pasos_sugeridos": 8,
                "motivo": "Aceleradora recomendada para H3."
            ]
        ]
        raiz["plantillas"] = plantillas
        return try Fixture.datos(raiz)
    }

    private func recursosConLorasH3Compatibles() throws -> RespuestaRecursosGenerar {
        let idModelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        var raiz = try #require(JSONSerialization.jsonObject(
            with: Fixture.datos("generar_recursos_video_real")) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        for indice in inventario.indices {
            guard let id = inventario[indice]["id"] as? String,
                  id == "loras/huggingface/H3_Motion_BoosterV2.safetensors"
                    || id == "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
            else { continue }
            inventario[indice]["compatible_con"] = [[
                "modelo": idModelo,
                "familia": "h3",
                "motivo": "Compatibilidad publicada para el modelo local H3."
            ]]
        }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    private func recursosConH3Int4() throws -> RespuestaRecursosGenerar {
        var raiz = try #require(JSONSerialization.jsonObject(
            with: Fixture.datos("generar_recursos_video_real")) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        guard var modeloInt8 = inventario.first(where: {
            ($0["carpeta"] as? String) == "diffusion_models"
                && ($0["id"] as? String)?.contains("minimax_h3_fl2va_pruned_int8_convrot") == true
        }), var codificadorInt8 = inventario.first(where: {
            ($0["carpeta"] as? String) == "text_encoders"
                && ($0["id"] as? String)?.contains("qwen3vl_32b_minimax_h3_int8_convrot") == true
        }) else {
            Issue.record("La fixture necesita el DiT y el codificador INT8 de H3")
            return try recursos()
        }

        modeloInt8["cuantizacion"] = "int8_convrot"
        modeloInt8["requisitos"] = ["cabe_ahora": false, "memoria_estimada_bytes": 90_000_000_000]
        codificadorInt8["cuantizacion"] = "int8_convrot"

        var modeloInt4 = modeloInt8
        modeloInt4["id"] = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int4_convrot.safetensors"
        modeloInt4["archivo"] = "minimax_h3_fl2va_pruned_int4_convrot.safetensors"
        modeloInt4["nombre"] = "minimax_h3_fl2va_pruned_int4_convrot.safetensors"
        modeloInt4["cuantizacion"] = "int4"
        modeloInt4["bytes"] = 11_300_000_000
        modeloInt4["sha256"] = String(repeating: "4", count: 64)
        modeloInt4["requisitos"] = ["cabe_ahora": true, "memoria_estimada_bytes": 65_000_000_000]

        var codificadorInt4 = codificadorInt8
        codificadorInt4["id"] = "text_encoders/huggingface/qwen3vl_32b_minimax_h3_int4_convrot.safetensors"
        codificadorInt4["archivo"] = "qwen3vl_32b_minimax_h3_int4_convrot.safetensors"
        codificadorInt4["nombre"] = "qwen3vl_32b_minimax_h3_int4_convrot.safetensors"
        codificadorInt4["cuantizacion"] = "int4"
        codificadorInt4["bytes"] = 15_000_000_000
        codificadorInt4["sha256"] = String(repeating: "5", count: 64)

        inventario = inventario.map { recurso in
            if recurso["id"] as? String == modeloInt8["id"] as? String { return modeloInt8 }
            if recurso["id"] as? String == codificadorInt8["id"] as? String { return codificadorInt8 }
            return recurso
        }
        inventario.append(contentsOf: [modeloInt4, codificadorInt4])
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    private func recursosConCodificadorH3Fallback() throws -> RespuestaRecursosGenerar {
        let base = try recursosConH3Int4()
        var raiz = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        for indice in inventario.indices where
            (inventario[indice]["id"] as? String)?.contains("qwen3vl_32b_minimax_h3_int4_convrot") == true {
            inventario[indice]["cuantizacion"] = "int8_convrot"
        }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                       from: JSONSerialization.data(withJSONObject: raiz))
    }

    @Test("Las plantillas de vídeo declaran modos, entradas, componentes y rejilla")
    func plantillas() throws {
        let r = try recursos()
        let t2v = try #require(r.plantilla("h3-t2v@v1"))
        let i2v = try #require(r.plantilla("h3-i2v@v1"))
        #expect(t2v.tipo == .video && t2v.modo == .txt2vid)
        #expect(i2v.modo == .img2vid && i2v.entradasRequeridas == ["imagen"])
        #expect(t2v.admiteNegativo == false)
        #expect(t2v.admiteLoras && t2v.loraClase == "LoraLoaderModelOnly")
        #expect(Set(Array(t2v.componentes?.keys ?? [:].keys)) == ["codificador", "vae_video", "vae_audio"])
        let regla = try #require(t2v.parametros["fotogramas"])
        #expect(regla.rejilla == [5, 17])
        #expect(regla.min == 22 && regla.max == 362)
        #expect(t2v.parametros["ancho"]?.multiplo == 32)
    }

    @Test("Los modelos y los componentes salen del inventario, no del nombre")
    func inventario() throws {
        let r = try recursos()
        let t2v = try #require(r.plantilla("h3-t2v@v1"))
        let modelos = PlanEstudio.modelosVideo(r, modo: .txt2vid)
        #expect(modelos.count == 1)
        #expect(modelos.first?.familia == "h3")
        #expect(PlanEstudio.modelosVideo(r, modo: .img2vid).count == 1)
        #expect(PlanEstudio.candidatosComponente("vae_video", plantilla: t2v, en: r).count == 1)
        let modelo = try #require(modelos.first)
        #expect(PlanEstudio.lorasVideo(para: t2v, modeloId: modelo.id, en: r).isEmpty,
                "Sin compatible_con publicado no se infiere compatibilidad por familia.")
    }

    @Test("Una LoRA declarada para otra base MiniMax H3 no se ofrece por compartir familia")
    func loraIncompatible() throws {
        let recursos = try Fixture.decodificar(
            RespuestaRecursosGenerar.self, "generar_recursos_video_lora_incompatible")
        let plantilla = try #require(recursos.plantilla("h3-t2v@v1"))
        let modelo = try #require(PlanEstudio.modelosVideo(recursos, modo: .txt2vid).first)
        let lora = try #require(recursos.recursos.first { $0.esLoRA })

        #expect(lora.familia == modelo.familia)
        #expect(lora.compatibleCon.map(\.modelo) == ["otro/checkpoint"])
        #expect(PlanEstudio.lorasVideo(para: plantilla, modeloId: modelo.id, en: recursos).isEmpty)
        #expect(PlanEstudio.textoLoRA(hayDisponibles: false)
                == "Sin LoRAs compatibles con este modelo")
    }

    @Test("Las LoRA locales de MiniMax H3 se ofrecen solo con compatibilidad publicada")
    func catalogoLorasH3() throws {
        let r = try recursosConLorasH3Compatibles()
        let plantilla = try #require(r.plantilla("h3-t2v@v1"))
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        let loras = PlanEstudio.lorasVideo(para: plantilla, modeloId: modelo.id, en: r)

        #expect(Set(loras.map(\.id)) == Set([
            "loras/huggingface/H3_Motion_BoosterV2.safetensors",
            "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        ]))
        #expect(PlanEstudio.puedeAnadirLoRA(actuales: 0, maximo: 5, hayDisponibles: !loras.isEmpty))
        #expect(PlanEstudio.puedeAnadirLoRA(actuales: 4, maximo: 5, hayDisponibles: !loras.isEmpty))
        #expect(PlanEstudio.puedeAnadirLoRA(actuales: 40, maximo: 5, hayDisponibles: !loras.isEmpty))
        let turbo = try #require(loras.first { $0.id.contains("turbo_8step") })
        #expect(turbo.sha256?.count == 64)
    }

    @Test("MiniMax MiniMax H3 aplica automáticamente Sulphur-3 y Turbo recomendadas con sus pesos")
    func recomendacionesAutomaticasH3() async throws {
        let raizGaleria = FileManager.default.temporaryDirectory
            .appendingPathComponent("estudio-h3-recomendadas-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raizGaleria) }
        let respuesta = try recursosConRecomendadasH3()
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .generarRecursos:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: respuesta)
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenEstudio(cliente: cliente, raizGaleria: raizGaleria)
        await almacen.cargar()
        almacen.elegirModeloVideo(
            "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors")

        #expect(almacen.lorasVideo.map(\.id) == [
            "loras/huggingface/s3_raw_lora.safetensors",
            "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        ])
        #expect(almacen.lorasVideo.map(\.peso) == [0.8, 1.0])
        #expect(almacen.parametrosVideo.pasos == 8)

        let entrada = PlanEstudio.entrada(
            modelo: almacen.modeloVideo, plantilla: try #require(almacen.plantillaVideo),
            prompt: almacen.prompt, negativo: "", parametros: almacen.parametrosVideo, semilla: nil,
            loras: almacen.lorasVideo, modo: .txt2vid, aplicaLoRA: true)
        #expect(entrada.prompt == "sulphur_style")
        #expect(entrada.loras.count == 2)
        #expect(almacen.prompt.isEmpty, "La inyección automática no modifica el texto editable.")
    }

    @Test("El preflight prefiere la variante MiniMax H3 que cabe y empareja su codificador INT4")
    func varianteH3QueCabeYEmparejaCodificador() throws {
        let r = try recursosConH3Int4()
        let mejor = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        #expect(mejor.cuantizacion == "int4")
        #expect(mejor.requisitos?.cabeAhora == true)

        let plantilla = try #require(r.plantilla("h3-t2v@v1"))
        let candidatos = PlanEstudio.candidatosComponente("codificador", plantilla: plantilla,
                                                           en: r, modelo: mejor)
        #expect(candidatos.count == 1)
        #expect(candidatos.first?.cuantizacion == "int4")
        let componentes = try #require(PlanEstudio.componentesVideo(
            plantilla: plantilla, en: r, elegidos: [:], modelo: mejor))
        #expect(componentes.codificador?.id.contains("int4_convrot") == true)
    }

    @Test("MiniMax H3 declara el fallback del codificador si no hay coincidencia de cuantización")
    func fallbackCodificadorH3Visible() throws {
        let r = try recursosConCodificadorH3Fallback()
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first { $0.cuantizacion == "int4" })
        let plantilla = try #require(r.plantilla("h3-t2v@v1"))
        let candidatos = PlanEstudio.candidatosComponente("codificador", plantilla: plantilla,
                                                           en: r, modelo: modelo)

        #expect(!candidatos.isEmpty)
        #expect(candidatos.allSatisfy { $0.verificado != false })
        #expect(candidatos.allSatisfy { $0.cuantizacion != "int4" })
        #expect(PlanEstudio.avisoPoliticaComponenteVideo("codificador", modelo: modelo,
                                                          candidatos: candidatos)?.contains("como alternativa") == true)
    }

    @Test("La ficha usa cuantización declarada y no la deduce del nombre")
    func cuantizacionDeclarada() throws {
        let recursosIncompatibles = try Fixture.decodificar(
            RespuestaRecursosGenerar.self, "generar_recursos_video_lora_incompatible")
        let modeloSintetico = try #require(
            PlanEstudio.modelosVideo(recursosIncompatibles, modo: .txt2vid).first)
        #expect(PlanEstudio.cuantizacionDeclarada(modeloSintetico) == "int8")

        let recursosReales = try recursos()
        let modeloReal = try #require(PlanEstudio.modelosVideo(recursosReales, modo: .txt2vid).first)
        #expect(modeloReal.nombre.localizedCaseInsensitiveContains("int8"))
        #expect(PlanEstudio.cuantizacionDeclarada(modeloReal) == nil)
    }

    @Test("La rejilla 5 + 17k y la duración a 24 fps son puras y acotadas")
    func rejilla() throws {
        let r = try recursos()
        let regla = try #require(r.plantilla("h3-t2v@v1")?.parametros["fotogramas"])
        #expect(PlanEstudio.fotogramasRejilla(20, regla: regla) == 22)
        #expect(PlanEstudio.fotogramasRejilla(124, regla: regla) == 124)
        #expect(PlanEstudio.fotogramasRejilla(400, regla: regla) == 362)
        #expect(PlanEstudio.fotogramas(segundos: 5, regla: regla) == 124)
        #expect(PlanEstudio.segundos(fotogramas: 124) == 124.0 / 24)
    }

    @Test("Ajustar la resolución a la proporción respeta múltiplo de 32")
    func resolucion() {
        let cuadrada = PlanEstudio.resolucion(proporcion: 1, ancho: nil, alto: nil)
        #expect(cuadrada.ancho == cuadrada.alto)
        #expect(cuadrada.ancho % 32 == 0)
        let ancha = PlanEstudio.resolucion(proporcion: 16.0 / 9, ancho: nil, alto: nil)
        #expect(ancha.ancho > ancha.alto)
        #expect(ancha.ancho % 32 == 0 && ancha.alto % 32 == 0)
    }

    @Test("La memoria orientativa usa la fórmula declarada y nunca inventa piezas")
    func memoria() {
        let gib = 1024 * 1024 * 1024
        let texto = PlanEstudio.estimacionMemoriaVideo(modelo: 20 * gib,
                                                       componentes: [25 * gib, 5 * gib, gib],
                                                       loras: [])
        #expect(texto?.hasPrefix("≈") == true)
        #expect(texto?.contains("GB") == true)
        #expect(PlanEstudio.estimacionMemoriaVideo(modelo: 20 * gib, componentes: [], loras: []) == nil)
    }

    @Test("La petición de vídeo lleva tipo, fotogramas y componentes")
    func serializacion() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("h3-i2v@v1"))
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .img2vid).first)
        var parametros = PlanEstudio.inicial(plantilla, perfil: nil)
        parametros.fotogramas = 124
        let entrada = PlanEstudio.entrada(
            modelo: modelo, plantilla: plantilla, prompt: "un faro con oleaje", negativo: "",
            parametros: parametros, semilla: 42, loras: [], modo: .img2vid,
            entradas: [EntradaImagenGenerar(rol: "imagen", ruta: "/volumen-simulado/AI/generaciones/entradas/x/imagen.png")],
            componentes: ComponentesGenerar(
                codificador: ComponenteGenerar(id: "cod", sha256: "abc"),
                vaeVideo: ComponenteGenerar(id: "vv", sha256: "def"),
                vaeAudio: ComponenteGenerar(id: "va", sha256: "ghi"))
        )
        let datos = try JSONEncoder().encode(entrada)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["tipo"] as? String == "video")
        #expect(json["modo"] as? String == "img2vid")
        let componentes = try #require(json["componentes"] as? [String: Any])
        #expect(componentes["vae_audio"] is [String: Any])
        let parametrosJson = try #require(json["parametros"] as? [String: Any])
        #expect(parametrosJson["fotogramas"] as? Int == 124)
        #expect(parametrosJson["ancho"] as? Int == 832)
    }
}

@Suite("Métricas de vídeo", .estadoDePruebaPropio)
struct VideoLoraMetricasTests {
    @Test("Las métricas video se leen con todos sus campos y sin inventarlos")
    func metricas() throws {
        let json = """
        {"tipo":"video","duracion_s":96.4,"arranque_s":1.2,"carga_s":22.6,
         "generacion_s":68.1,"pasos":6,"segundos_por_paso":11.35,"fotogramas":124,
         "fps":24,"duracion_clip_s":5.17,"segundos_por_segundo_de_video":13.1,
         "resolucion":"832x480","bytes":1843200,"motor":"comfyui","motor_version":"v0.46.0"}
        """
        let m = try JSONDecoder().decode(MetricasGenerar.self, from: Data(json.utf8))
        #expect(m.esVideo)
        #expect(m.fotogramas == 124 && m.fps == 24)
        #expect(m.duracionClipS == 5.17)
        #expect(m.segundosPorPaso == 11.35)
        #expect(m.resolucion == "832x480")
        let imagen = try JSONDecoder().decode(MetricasGenerar.self, from: Data(#"{"segundos_por_imagen":19.68}"#.utf8))
        #expect(!imagen.esVideo && imagen.segundosPorImagen == 19.68)
    }
}

@Suite("Cierres seguros y contrato real del CLI", .estadoDePruebaPropio)
struct ReglasComunesTests {
    private func raizBorrador() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // GestorModelosTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // App
            .deletingLastPathComponent() // borrador
    }

    @Test("Las hojas de vídeo descartan sin terminar Brida")
    func hojasUsanDismiss() throws {
        let url = raizBorrador().appendingPathComponent("App/Sources/GestorModelos/VistaEstudioVideo.swift")
        let fuente = try String(contentsOf: url, encoding: .utf8)
        let inicioGaleria = try #require(fuente.range(of: "struct GaleriaEntradasVideo: View {"))
        let inicioConfirmacion = try #require(fuente.range(of: "struct ConfirmacionFotograma: View {",
                                                          range: inicioGaleria.lowerBound..<fuente.endIndex))
        let finConfirmacion = try #require(fuente.range(of: "// MARK: - Barra fija",
                                                        range: inicioConfirmacion.lowerBound..<fuente.endIndex))
        let galeria = String(fuente[inicioGaleria.lowerBound..<inicioConfirmacion.lowerBound])
        let confirmacion = String(fuente[inicioConfirmacion.lowerBound..<finConfirmacion.lowerBound])

        #expect(galeria.contains("@Environment(\\.dismiss) private var dismiss"))
        #expect(galeria.contains("Button(TextosZona02d.t(\"comun.cancelar\")) { dismiss() }"))
        #expect(galeria.contains("almacen.usarImagenDeGaleriaVideo(entrada, rol: rol)"))
        #expect(confirmacion.contains("@Environment(\\.dismiss) private var dismiss"))
        #expect(confirmacion.contains("Button(TextosZona02d.t(\"comun.cancelar\")) { almacen.cancelarArchivo(); dismiss() }"))
        for panel in [galeria, confirmacion] {
            #expect(!panel.contains("cerrarBrida"))
            #expect(!panel.contains("NSApp.terminate("))
            #expect(!panel.contains("exit("))
        }
        let urlRanuras = raizBorrador().appendingPathComponent("App/Sources/GestorModelos/Video/RanurasFLF2V.swift")
        let fuenteRanuras = try String(contentsOf: urlRanuras, encoding: .utf8)
        #expect(fuenteRanuras.contains("GaleriaEntradasVideo(almacen: almacen, rol: rol)"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRIDA_R4_RUN_REAL_CLI"] == "1",
                   "Requires the isolated Runner-to-draft-CLI harness"))
    func runnerContraCliDelBorrador() async throws {
        let raiz = raizBorrador()
        let cli = raiz.appendingPathComponent("capturas/modelos-control.py")
        #expect(FileManager.default.isExecutableFile(atPath: cli.path))
        let runner = BackendProcessRunner(configuracion: .init(
            binario: cli,
            entornoBase: [
                "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
                "TMPDIR": raiz.appendingPathComponent("tmp").path,
                "PYTHONDONTWRITEBYTECODE": "1"
            ],
            limiteTiempo: .seconds(60),
            raizTrabajo: raiz.appendingPathComponent("tmp/r4-runner-cli"),
            reenviaAislamientoPrueba: false
        ))

        let lectura = try await runner.ejecutar(.generarRecursos)
        #expect(lectura.codigoSalida == 0)
        #expect(lectura.contrato?.versionContrato.valor == 1)
        #expect(lectura.contrato?.error == .ninguno)

        let entrada = EntradaGenerar(
            tipo: .imagen, modo: .txt2img, motorId: "comfyui",
            plantilla: PlantillaGenerar(id: "r4-no-existe", version: 1),
            modelo: ModeloGenerar(id: "r4-no-existe"), prompt: "comprobación local"
        )
        let datos = try JSONEncoder().encode(entrada)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["version_contrato"] as? Int == 1)

        let rechazo = try await runner.ejecutar(.generar, jsonStdin: datos)
        #expect(rechazo.codigoSalida == 1)
        #expect(rechazo.contrato?.versionContrato.valor == 1)
        if case let .fallo(codigo, _) = rechazo.contrato?.error {
            #expect(codigo == "plantilla")
        } else {
            Issue.record("El CLI del borrador no devolvió el rechazo tipado esperado.")
        }
    }
}
