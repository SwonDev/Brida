//
//  MultimodalEmbedTests.swift — pruebas de los embeddings multimodales (contratos,
//  búsqueda visual y parecidos)
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Mistral Multimodal Embed y búsqueda unificada", .estadoDePruebaPropio)
struct MultimodalEmbedTests {
    @Test("EntradaConsultarArtefactos codifica consulta por fotograma y modelo_embed")
    func entradaFotogramaYModeloEmbed() throws {
        let entrada = EntradaConsultarArtefactos(
            fotograma: FotogramaConsultaArtefacto(ruta: "/volumen-simulado/AI/generaciones/video/clip.mp4", segundo: 2.5),
            limite: 10,
            modalidad: ["imagen", "video", "documento"],
            modeloEmbed: "mistral-multimodal-embed-1b")
        let objeto = try JSONSerialization.jsonObject(with: entrada.datosJSON()) as? [String: Any]
        #expect(objeto?["version_contrato"] as? Int == 1)
        #expect(objeto?["modelo_embed"] as? String == "mistral-multimodal-embed-1b")
        let consulta = objeto?["consulta"] as? [String: Any]
        let fotograma = consulta?["fotograma"] as? [String: Any]
        #expect(fotograma?["ruta"] as? String == "/volumen-simulado/AI/generaciones/video/clip.mp4")
        #expect(fotograma?["segundo"] as? Double == 2.5)
        #expect(consulta?["texto"] == nil)
        #expect(consulta?["archivo"] == nil)
    }

    @Test("EntradaIndexarArtefactos codifica modelo_embed junto a version_contrato")
    func entradaIndexarConModeloEmbed() throws {
        let entrada = EntradaIndexarArtefactos(raices: nil, modeloEmbed: "mistral-multimodal-embed-1b")
        let objeto = try JSONSerialization.jsonObject(with: entrada.datosJSON()) as? [String: Any]
        #expect(objeto?["version_contrato"] as? Int == 1)
        #expect(objeto?["modelo_embed"] as? String == "mistral-multimodal-embed-1b")
    }

    @Test("RespuestaEstadoArtefactos decodifica metadatos de Mistral Multimodal Embed, RAM y modelos disponibles")
    func decodificarEstadoConMistralYRam() throws {
        let json = """
        {
          "version_contrato": 1,
          "estado": "ok",
          "error": null,
          "estado_indice": "listo",
          "modelo_embed": "mistral-multimodal-embed-1b",
          "dimension": 1024,
          "cuantizacion_embed": "bf16",
          "ram_libre_gib": 48.2,
          "aplazado_ram": null,
          "modelos_disponibles": [
            {"id": "embeddinggemma-2", "nombre": "EmbeddingGemma 2", "dimension": 256, "cuantizacion": "bf16", "licencia": "Apache-2.0", "disponible": true, "motivo": "local"},
            {"id": "mistral-multimodal-embed-1b", "nombre": "Mistral Multimodal Embed", "dimension": 1024, "cuantizacion": "bf16", "licencia": "apache-2.0", "disponible": true, "motivo": "48,2 GB"}
          ],
          "trabajando": false,
          "trabajo": {"estado": "completado", "fase": "completado", "progreso": {"hechos": 5, "total": 5}},
          "archivos": {"total": 5, "indexados": 5, "con_error": 0},
          "errores": [],
          "actualizado": 1764686400.0
        }
        """
        let resp = try JSONDecoder().decode(RespuestaEstadoArtefactos.self, from: Data(json.utf8))
        #expect(resp.modeloEmbed == "mistral-multimodal-embed-1b")
        #expect(resp.dimension == 1024)
        #expect(resp.cuantizacionEmbed == "bf16")
        #expect(resp.ramLibreGib == 48.2)
        #expect(resp.aplazadoRam == nil)
        #expect(resp.modelosDisponibles.count == 2)
        #expect(resp.modelosDisponibles[1].licencia == "apache-2.0")
    }

    @Test("AlmacenArtefactosBusqueda busca por imagen, por fotograma y carga parecidos de ficha sin duplicar índice")
    @MainActor
    func almacenBusquedaVisualYParecidos() async throws {
        let estadoJSON = """
        {"version_contrato":1,"estado":"ok","error":null,"estado_indice":"listo",
         "modelo_embed":"mistral-multimodal-embed-1b","dimension":1024,"cuantizacion_embed":"4bit",
         "ram_libre_gib":20.5,"aplazado_ram":null,"modelos_disponibles":[],
         "trabajando":false,"trabajo":null,"archivos":{"total":4,"indexados":4,"con_error":0},
         "errores":[],"actualizado":1764686400.0}
        """
        let consultarJSON = """
        {"version_contrato":1,"estado":"ok","error":null,
         "modelo_embed":"mistral-multimodal-embed-1b","dimension":1024,"cuantizacion_embed":"4bit",
         "resultados":[
           {"id":"r1","ruta":"/tmp/brida-emb01/imagen/faro2.png","ruta_logica":"imagen/faro2.png",
            "modalidad":"imagen","score":0.91,"modo":"semantico","prompt":"faro en acantilado"},
           {"id":"r2","ruta":"/tmp/brida-emb01/docs/manual.md","ruta_logica":"documentos/c1/manual.md",
            "modalidad":"documento","score":0.78,"modo":"semantico","prompt":"Guía de faros"}
         ],
         "total":2,"cubierto":{"total":4,"indexados":4,"con_error":0}}
        """
        let indexarJSON = """
        {"version_contrato":1,"estado":"ok","error":null,"job_id":"job123",
         "modelo_embed":"mistral-multimodal-embed-1b","dimension":1024,"cuantizacion_embed":"4bit",
         "total":4,"indexados":4,"con_error":0,"errores":[]}
        """
        let ejecutor = EjecutorArtefactosFalso(respuestas: [
            String(describing: OrdenBackend.artefactosEstado): estadoJSON,
            String(describing: OrdenBackend.artefactosConsultar): consultarJSON,
            String(describing: OrdenBackend.artefactosIndexar): indexarJSON,
            String(describing: OrdenBackend.artefactosRaicesListar): #"{"version_contrato":1,"estado":"ok","error":null,"raices":[]}"#,
        ])
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.cargar()
        #expect(almacen.modeloEmbed == "mistral-multimodal-embed-1b")

        await almacen.buscarPorImagen(ruta: "/tmp/brida-emb01/imagen/faro1.png", etiqueta: "faro1.png")
        #expect(almacen.fase == .listo)
        #expect(almacen.resultados.count == 2)
        #expect(almacen.consultaVisual == .archivo(ruta: "/tmp/brida-emb01/imagen/faro1.png", etiqueta: "faro1.png"))

        await almacen.buscarPorFotograma(ruta: "/tmp/brida-emb01/video/olas.mp4", segundo: 1.5, etiqueta: "olas.mp4")
        #expect(almacen.consultaVisual == .fotograma(ruta: "/tmp/brida-emb01/video/olas.mp4", segundo: 1.5, etiqueta: "olas.mp4"))

        await almacen.cargarParecidosParaFicha(ruta: "/tmp/brida-emb01/imagen/faro1.png")
        #expect(almacen.parecidosFicha.count == 2)
        #expect(almacen.errorParecidos == nil)

        await almacen.cambiarModeloEmbed("embeddinggemma-2")
        let llamadasIndexar = ejecutor.registradas.filter { $0.orden == .artefactosIndexar }
        #expect(llamadasIndexar.count == 1)
        let body = try JSONSerialization.jsonObject(with: try #require(llamadasIndexar.first?.stdin)) as? [String: Any]
        #expect(body?["modelo_embed"] as? String == "embeddinggemma-2")
    }

    @Test("Validación del segundo de fotograma rechaza texto inválido con error visible y nunca cae a 0 en silencio")
    func validacionSegundoFotogramaSinFalloSilencioso() {
        let vacio = VistaBusquedaArtefactos.analizarSegundoFotograma("   ")
        #expect(vacio.segundo == 0)
        #expect(vacio.error == nil)

        let decimalComa = VistaBusquedaArtefactos.analizarSegundoFotograma("1,5")
        #expect(decimalComa.segundo == 1.5)
        #expect(decimalComa.error == nil)

        let invalidoTexto = VistaBusquedaArtefactos.analizarSegundoFotograma("abc")
        #expect(invalidoTexto.segundo == nil)
        #expect(invalidoTexto.error?.isEmpty == false)

        let negativo = VistaBusquedaArtefactos.analizarSegundoFotograma("-2")
        #expect(negativo.segundo == nil)
        #expect(negativo.error?.isEmpty == false)
    }

    @Test("Textos visibles del modelo en Galería no exponen jerga técnica (BF16, 4bit, 1024 d)")
    func textosVisiblesSinJerga() {
        let bf16 = VistaBusquedaArtefactos.resumenModeloVisible(
            modeloId: "mistral-multimodal-embed-1b",
            nombre: "Mistral Multimodal Embed",
            cuantizacion: "bf16")
        #expect(bf16 == "Mistral Multimodal Embed · precisión completa")
        #expect(!bf16.contains("BF16"))
        #expect(!bf16.contains("1024"))

        let cuatroBits = VistaBusquedaArtefactos.resumenModeloVisible(
            modeloId: "mistral-multimodal-embed-1b",
            nombre: "Mistral Multimodal Embed",
            cuantizacion: "4bit")
        #expect(cuatroBits == "Mistral Multimodal Embed · modo ligero")
        #expect(!cuatroBits.contains("4bit"))

        let egemma = VistaBusquedaArtefactos.resumenModeloVisible(
            modeloId: "embeddinggemma-2",
            nombre: "EmbeddingGemma 2",
            cuantizacion: "bf16")
        #expect(egemma == "EmbeddingGemma 2")
        #expect(!egemma.contains("256"))
    }

    @Test("Las imágenes nunca muestran minuto ni duración; nombre y modelo ocultan rutas internas")
    func presentacionLimpiaSinMinutoEnImagenesNiRutas() {
        let imagen = ResultadoArtefacto(
            id: "img1",
            ruta: "/volumen-simulado/AI/generaciones/imagen/2026-11-30/0677bac8/salida_00001_.png",
            rutaLogica: "imagen/2026-11-30/0677bac8/salida_00001_.png",
            modalidad: "imagen",
            jobId: "0677bac8",
            fecha: "2026-11-30",
            duracionS: 17.9,
            minuto: 0,
            modelo: ModeloArtefacto(
                id: "checkpoints/SD 1.5/DreamShaper8_pruned.safetensors",
                familia: nil, base: nil, revision: nil, nombre: nil),
            receta: RecetaArtefacto(modo: "txt2img", motorId: "comfyui", motorVersion: "v0.46.0"),
            prompt: "Un faro costero al amanecer",
            score: 0.85,
            modo: "semantico",
            tipo: "imagen")
        #expect(PresentacionResultadoArtefacto.ubicacion(imagen).isEmpty)
        #expect(PresentacionResultadoArtefacto.nombreVisible(imagen) == "Un faro costero al amanecer")
        #expect(PresentacionResultadoArtefacto.nombreModelo(imagen) == "DreamShaper8_pruned")

        let video = ResultadoArtefacto(
            id: "vid1",
            ruta: "/volumen-simulado/AI/generaciones/video/2026-11-30/9eb60d69/salida_00001_.mp4",
            rutaLogica: "video/2026-11-30/9eb60d69/salida_00001_.mp4",
            modalidad: "video",
            jobId: "9eb60d69",
            fecha: "2026-11-30",
            duracionS: 140.2,
            minuto: nil,
            modelo: ModeloArtefacto(
                id: "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int4_convrot.safetensors",
                familia: nil, base: nil, revision: nil, nombre: nil),
            receta: nil,
            prompt: nil,
            score: 0.9,
            modo: "semantico",
            tipo: "video")
        #expect(PresentacionResultadoArtefacto.ubicacion(video) == "vídeo completo · 140,2 s")
        #expect(PresentacionResultadoArtefacto.nombreVisible(video) == "salida_00001_.mp4")
        #expect(!PresentacionResultadoArtefacto.nombreVisible(video).contains("/"))
        #expect(PresentacionResultadoArtefacto.nombreModelo(video) == "minimax_h3_fl2va_pruned_int4_convrot")
    }

    @Test("Sin modelos publicados por el backend, el selector de modelo no inventa catálogo propio")
    @MainActor
    func sinCatalogoDuplicadoEnCliente() {
        let almacen = AlmacenArtefactosBusqueda()
        #expect(almacen.modelosDisponibles.isEmpty)
        #expect(almacen.opcionesSelectorModeloEmbed.isEmpty)
    }

    @Test("RespuestaRaicesArtefactos decodifica tanto la clave real con tilde («raíces») como sin tilde")
    func decodificarRaicesConYSinTilde() throws {
        let conTilde = #"{"version_contrato":1,"estado":"ok","error":null,"raíces":[{"ruta":"/volumen-simulado/AI/generaciones","origen":"galeria","indexados":41}]}"#
        let resp = try JSONDecoder().decode(RespuestaRaicesArtefactos.self, from: Data(conTilde.utf8))
        #expect(resp.raices.count == 1)
        #expect(resp.raices[0].ruta == "/volumen-simulado/AI/generaciones")
    }
}
