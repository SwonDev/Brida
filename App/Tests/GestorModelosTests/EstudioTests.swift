//
//  EstudioTests.swift — Estudio de generación contra la salida REAL de `generar`
//
//  Fixtures capturadas en solo lectura: `generar-recursos --json`, `trabajo
//  estado 24fb2415 --json` y dos `receta.json` de la biblioteca (ComfyUI y
//  MFLUX). Ninguna prueba lanza una generación.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Estudio — contrato real de `generar`", .estadoDePruebaPropio)
struct EstudioContratoTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
    }

    private func objeto(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("generar-recursos se lee entero: recursos, plantillas con reglas y motores")
    func leeRecursos() throws {
        let r = try recursos()
        #expect(r.motores["comfyui"]?.instalado == true)
        #expect(r.motores["mflux"]?.version == "0.24.0")
        let sdxl = try #require(r.plantilla("sdxl-txt2img@v1"))
        #expect(sdxl.admiteNegativo)
        #expect(sdxl.parametros["ancho"]?.multiplo == 8)
        #expect(sdxl.parametros["sampler"]?.valores.contains("dpmpp_2m") == true)
        #expect(sdxl.parametros["seed"]?.tipo == .semilla)
        #expect(sdxl.parametros["cfg"]?.defecto == .numero(6.5))
        #expect(r.plantilla("mflux-flux2@v1")?.parametros.keys.sorted() == ["alto", "ancho", "pasos", "seed"])
        #expect(OrdenBackend(argv: ["generar-recursos", "--json"]) == .generarRecursos)
        #expect(OrdenBackend.generarRecursos.argumentos == ["generar-recursos", "--json"])
        #expect(!OrdenBackend.generarRecursos.usaStdinJSON)
    }

    @Test("Los modelos salen de su propia plantilla y las LoRA van aparte")
    func modelosYLoRA() throws {
        let r = try recursos()
        let modelos = PlanEstudio.modelos(r)
        #expect(modelos.map(\.motor).sorted() == ["comfyui", "mflux"])
        #expect(PlanEstudio.loras(r).allSatisfy { $0.esLoRA })
        let flux2 = try #require(modelos.first { $0.motor == "mflux" })
        // FLUX.2 Klein declara mflux-flux2, no mflux-flux: nunca se elige por nombre.
        #expect(PlanEstudio.plantilla(para: flux2, en: r)?.id == "mflux-flux2")
        #expect(PresentacionEstudio.compatibilidad(LoRAGenerar(id: "x", baseModel: "sd15"),
                                                   con: PresentacionEstudio.perfil(modelo: "SDXL")) == .incompatible)
    }

    @Test("La entrada solo lleva claves que acepta la plantilla y la identidad de cada motor")
    func entradaReal() throws {
        let r = try recursos()
        let modelos = PlanEstudio.modelos(r)
        let comfy = try #require(modelos.first { $0.motor == "comfyui" })
        let pc = try #require(PlanEstudio.plantilla(para: comfy, en: r))
        let fc = PlanEstudio.inicial(pc, perfil: PlanEstudio.perfil(para: comfy))
        #expect(fc.sampler == "dpmpp_2m" && fc.scheduler == "karras")
        let e1 = PlanEstudio.entrada(modelo: comfy, plantilla: pc, prompt: "un faro\u{0007}", negativo: "borroso",
                                     parametros: fc, semilla: nil, loras: [])
        let j1 = try objeto(JSONEncoder().encode(e1))
        #expect(Set(j1.keys) == ["version_contrato", "tipo", "modo", "motor_id", "plantilla", "modelo", "prompt",
                                 "negativo", "parametros", "loras", "entradas", "contenido_adultos", "efimero"])
        #expect(j1["efimero"] as? Bool == true)
        #expect((j1["plantilla"] as? [String: Any])?.keys.sorted() == ["id", "version"])
        #expect((j1["modelo"] as? [String: Any])?.keys.sorted() == ["id", "sha256"])
        #expect(j1["prompt"] as? String == "un faro")
        let p1 = try #require(j1["parametros"] as? [String: Any])
        #expect(Set(p1.keys).isSubset(of: Set(pc.parametros.keys)))
        #expect(p1["seed"] == nil)

        let flux = try #require(modelos.first { $0.motor == "mflux" })
        let pf = try #require(PlanEstudio.plantilla(para: flux, en: r))
        let ff = PlanEstudio.inicial(pf, perfil: PlanEstudio.perfil(para: flux))
        #expect(ff.pasos == 4 && ff.cfg == nil && ff.sampler == nil)
        let e2 = PlanEstudio.entrada(modelo: flux, plantilla: pf, prompt: "faro", negativo: "no debe ir",
                                     parametros: ff, semilla: 7, loras: [])
        let j2 = try objeto(JSONEncoder().encode(e2))
        #expect((j2["modelo"] as? [String: Any])?.keys.sorted() == ["id", "revision"])
        #expect(j2["negativo"] as? String == "")
        #expect((j2["parametros"] as? [String: Any])?.keys.sorted() == ["alto", "ancho", "pasos", "seed"])
    }

    @Test("Las LoRA en bypass se conservan en la pila y no se envían al backend")
    func bypassNoSeEnvia() throws {
        let r = try recursos()
        let comfy = try #require(PlanEstudio.modelos(r).first { $0.motor == "comfyui" })
        let plantilla = try #require(PlanEstudio.plantilla(para: comfy, en: r))
        let parametros = PlanEstudio.inicial(plantilla, perfil: nil)
        let pausada = LoRAEnPila(id: "loras/pausada.safetensors", nombre: "Pausada",
                                 familia: "sdxl", base: "SDXL", sha256: nil,
                                 plantillas: [plantilla.referencia], bytes: 3 * 1024 * 1024 * 1024,
                                 compatibleCon: [comfy.id], palabras: ["no_incluir_bypass"], activo: false)
        let activa = LoRAEnPila(id: "loras/activa.safetensors", nombre: "Activa",
                                familia: "sdxl", base: "SDXL", sha256: nil,
                                plantillas: [plantilla.referencia], bytes: 2 * 1024 * 1024 * 1024,
                                compatibleCon: [comfy.id], palabras: ["Sulphur_Style", "detalle fino"], activo: true)
        let segunda = LoRAEnPila(id: "loras/segunda.safetensors", nombre: "Segunda",
                                 familia: "sdxl", base: "SDXL", sha256: nil,
                                 plantillas: [plantilla.referencia], compatibleCon: [comfy.id],
                                 palabras: ["sulphur_style", "otro trigger"], activo: true)
        let entrada = PlanEstudio.entrada(modelo: comfy, plantilla: plantilla, prompt: "prueba, SULPHUR_STYLE",
                                          negativo: "", parametros: parametros, semilla: nil,
                                          loras: [pausada, activa, segunda], aplicaLoRA: true)
        #expect(entrada.loras.map(\.id) == [activa.id, segunda.id])
        #expect(entrada.prompt == "prueba, SULPHUR_STYLE, detalle fino, otro trigger")
        let soloActivas = [pausada, activa, segunda].filter(\.activo).map(\.bytes)
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: 4 * 1024 * 1024 * 1024) !=
                PlanEstudio.estimacionMemoria(bytesModelo: 4 * 1024 * 1024 * 1024,
                                              loras: soloActivas))
        #expect(PlanEstudio.estimacionMemoria(bytesModelo: 4 * 1024 * 1024 * 1024,
                                              loras: [nil]) == nil)
        let sinLoRAs = PlanEstudio.entrada(modelo: comfy, plantilla: plantilla, prompt: "prueba",
                                            negativo: "", parametros: parametros, semilla: nil,
                                            loras: [activa], aplicaLoRA: false)
        #expect(sinLoRAs.prompt == "prueba")
    }

    @Test("La ficha de LoRA decodifica procedencia HF y el plan de `planificar`")
    func procedenciaLoRA() throws {
        let decoder = JSONDecoder()
        let procedencia = try decoder.decode(ProcedenciaRecursoGenerar.self, from: Data(#"""
        {"fuente":"hf","repo":"SulphurAI/Sulphur-3","revision":"988224b9913740d60ee54b5a53c7a892467edc76","archivo":"s3_raw_lora.safetensors","modelo_id":7331,"version_id":"hf-v1","licencia":"Apache-2.0"}
        """#.utf8))
        #expect(procedencia.fuente == "hf")
        #expect(procedencia.modeloId == "7331")
        #expect(procedencia.revision == "988224b9913740d60ee54b5a53c7a892467edc76")
        let requisito = try decoder.decode(LoRAPlantillaGenerar.self, from: Data(#"""
        {"id":"loras/huggingface/s3_raw_lora.safetensors","nombre":"Sulphur-3 · s3_raw_lora","base":"MiniMaxAI/MiniMax-H3","sha256":"9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f","origen":"hf","repo":"SulphurAI/Sulphur-3","revision":"988224b9913740d60ee54b5a53c7a892467edc76","archivo_b2":"s3_raw_lora.safetensors","peso_recomendado":1.0}
        """#.utf8))
        #expect(requisito.archivoB2 == "s3_raw_lora.safetensors")
        #expect(requisito.pesoRecomendado == 1)
    }

    @Test("Los triggers se insertan una vez y se conservan como fragmentos del prompt")
    func insertaTrigger() {
        let almacen = AlmacenEstudio()
        almacen.prompt = "casa azul, sulphur_style"
        almacen.insertarTriggerLoRA("sulphur_style")
        almacen.insertarTriggerLoRA("golden hour")
        #expect(almacen.prompt == "casa azul, sulphur_style, golden hour")
    }

    @Test("Los triggers conservan el token completo dentro del máximo de `generar`")
    func triggerCabeEnPromptMaximo() {
        let entrada = String(repeating: "x", count: 4000)
        let resultado = PlanEstudio.aplicarTriggers(["sulphur_style"], a: entrada)
        #expect(resultado.count == 4000)
        #expect(resultado.hasSuffix(", sulphur_style"))
    }

    @Test("Ajustes a la regla: múltiplo, límites y lista")
    func ajustes() {
        let regla = ReglaParametroGenerar(tipo: .entero, min: 512, max: 2048, multiplo: 8)
        #expect(PlanEstudio.ajustarEntero(1001, regla) == 1000)
        #expect(PlanEstudio.ajustarEntero(100, regla) == 512)
        #expect(PlanEstudio.ajustarEntero(9999, regla) == 2048)
        #expect(PlanEstudio.valorLista("DPM++ 2M", en: ["euler", "dpmpp_2m"]) == "dpmpp_2m")
        #expect(PlanEstudio.valorLista("Euler Ancestral", en: ["euler_ancestral"]) == "euler_ancestral")
        #expect(PlanEstudio.valorLista("Inventado", en: ["euler"]) == nil)
        #expect(PlanEstudio.sanear(String(repeating: "a", count: 5000)).count == 4000)
        #expect(PlanEstudio.sanear("a\u{200B}b\nc") == "ab\nc")
    }

    @Test("trabajo estado real: paso numérico, receta sin prompt, salidas y métricas")
    func estadoReal() throws {
        let e = try Fixture.decodificar(EstadoGenerar.self, "trabajo_estado_real")
        #expect(e.estado == .completado && e.jobId == "24fb2415")
        #expect(e.vistaPrevia?.paso == "6")
        #expect(e.progreso?.total == 6)
        #expect(e.receta?.prompt == nil)
        #expect(e.receta?.parametros.seed == 424_242)
        #expect(e.metricas?.segundosPorImagen == 19.68)
        #expect(e.salidas.first?.ruta?.hasSuffix("salida_00001_.png") == true)
    }
}

@Suite("Estudio — galería y almacén", .estadoDePruebaPropio)
struct EstudioGaleriaTests {
    /// Galería temporal con la forma real `imagen/<fecha>/<job>/`.
    private func galeria() throws -> URL {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("estudio-\(UUID().uuidString)", isDirectory: true)
        for (job, fixture) in [("aaa", "receta_comfyui_real"), ("bbb", "receta_mflux_real")] {
            let carpeta = raiz.appendingPathComponent("imagen/2026-11-24/\(job)", isDirectory: true)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            var json = try Fixture.objeto(fixture)
            let salida = carpeta.appendingPathComponent("salida.png")
            try Data([0x89, 0x50]).write(to: salida)
            json["salidas"] = [["ruta": salida.path, "mime": "image/png"]]
            try JSONSerialization.data(withJSONObject: json).write(to: carpeta.appendingPathComponent("receta.json"))
        }
        // Trabajo sin salidas (como 4884ea74) y carpeta oculta: no entran.
        let sin = raiz.appendingPathComponent("imagen/2026-11-24/ccc", isDirectory: true)
        try FileManager.default.createDirectory(at: sin, withIntermediateDirectories: true)
        try Data(#"{"tipo":"imagen","modo":"txt2img"}"#.utf8).write(to: sin.appendingPathComponent("receta.json"))
        try FileManager.default.createDirectory(at: raiz.appendingPathComponent(".mflux/cache"),
                                                withIntermediateDirectories: true)
        return raiz
    }

    @Test("Solo entran trabajos con salida, de la más reciente a la más antigua")
    func lectura() throws {
        let raiz = try galeria()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let entradas = GaleriaGeneraciones.leer(raiz: raiz)
        #expect(entradas.map(\.id) == ["aaa", "bbb"])
        #expect(entradas.first?.fechaTexto == "01/12/26 14:47")
        #expect(entradas.first?.receta.prompt?.contains("lighthouse") == true)
    }

    @Test("Ninguna ruta fuera de la raíz de generaciones se acepta")
    func rutas() {
        let raiz = URL(fileURLWithPath: "/volumen-simulado/AI/generaciones")
        #expect(GaleriaGeneraciones.dentro("/volumen-simulado/AI/generaciones/imagen/a.png", raiz: raiz) != nil)
        #expect(GaleriaGeneraciones.dentro("/volumen-simulado/AI/generaciones/../secreto", raiz: raiz) == nil)
        #expect(GaleriaGeneraciones.dentro("/etc/passwd", raiz: raiz) == nil)
        #expect(GaleriaGeneraciones.dentro("relativa.png", raiz: raiz) == nil)
    }

    @Test("Usar en Estudio acepta las cinco modalidades y reconstruye el modo de Voz")
    func modalidadesReutilizables() throws {
        func elemento(_ tipo: String, modo: String? = nil, modoReceta: String = "desconocido") throws -> ElementoGaleria {
            var json: [String: Any] = [
                "job_id": "prueba-\(tipo)",
                "tipo": tipo,
                "receta": [
                    "tipo": tipo,
                    "modo": modoReceta,
                    "parametros": [String: Any](),
                    "salidas": [Any](),
                ],
            ]
            if let modo { json["modo"] = modo }
            let datos = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(ElementoGaleria.self, from: datos)
        }

        for tipo in ["imagen", "video", "musica", "audio_voz"] {
            #expect(AlmacenEstudio.reutilizable(try elemento(tipo)))
        }
        let tresD = ElementoGaleria(jobId: "prueba-3d", tipo: "3d")
        #expect(AlmacenEstudio.reutilizable(tresD))
        for (tipo, modo) in [("imagen", "captura"), ("video", "ensamblado"), ("video", "suavizado")] {
            #expect(!AlmacenEstudio.reutilizable(try elemento(tipo, modo: modo)), "\(modo) no sale de una plantilla")
        }
        #expect(AlmacenEstudio.reutilizable(try elemento("video", modo: "img2vid", modoReceta: "img2vid")))

        let modoDelListado = try elemento("audio_voz", modo: "conversion")
        #expect(AlmacenEstudio.modoVozGaleria(elemento: modoDelListado,
                                               receta: try #require(modoDelListado.receta)) == "conversion")

        let modoDeReceta = try elemento("audio_voz", modoReceta: "clone")
        #expect(AlmacenEstudio.modoVozGaleria(elemento: modoDeReceta,
                                               receta: try #require(modoDeReceta.receta)) == "clonacion")
    }

    @Test("Receta de Civitai: rellena sin generar y avisa de lo no reconocido")
    func recetaCivitai() async throws {
        let raiz = try galeria()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let registro = Registro()
        let recursos = try Fixture.datos("generar_recursos_real")
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .generarRecursos: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursos)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }), raizGaleria: raiz)
        await almacen.cargar()
        let comfy = try #require(almacen.modelos.first { $0.motor == "comfyui" })
        almacen.elegirModelo(comfy.id)
        let shaModelo = try #require(comfy.sha256)
        let recetaJSON: [String: Any] = [
            "prompt": "castillo",
            "negativo": "feo",
            "seed": "1234",
            "sampler": "DPM++ 2M Karras",
            "pasos": "30",
            "cfg": "6,5",
            "modelo": comfy.nombre,
            "recursos": [["nombre": comfy.nombre, "tipo": "Checkpoint", "hash": shaModelo]],
        ]
        let recetaData = try JSONSerialization.data(withJSONObject: recetaJSON)
        let receta = try JSONDecoder().decode(RecetaMuestra.self, from: recetaData)
        let revision = almacen.aplicar(recetaCivitai: receta)
        #expect(almacen.prompt == "castillo" && almacen.negativo == "feo")
        #expect(almacen.semillaFija && almacen.semilla == 1234)
        #expect(almacen.parametros.pasos == 30 && almacen.parametros.cfg == 6.5)
        #expect(almacen.parametros.sampler == "dpmpp_2m" && almacen.parametros.scheduler == "karras")
        #expect(revision.clasificacion == .exacta)
        #expect(almacen.avisoReceta?.contains("No se descarga ni se genera nada") == true)
        #expect(almacen.galeria.count == 2)
        // Solo se leyó el inventario y qué componentes hay: ninguna generación.
        #expect(registro.snapshot().ordenes.allSatisfy { [.generarRecursos, .generarComponentes].contains($0) })

        // El fixture no publica `compatible_con`; una LoRA no verificada nunca
        // se ofrece ni se añade por inferencia de familia o nombre.
        #expect(almacen.lorasDisponibles.isEmpty)
        #expect(almacen.loras.isEmpty)

        let contexto = RecursoRecetaMuestra(
            nombre: comfy.nombre,
            tipo: "Checkpoint",
            peso: nil,
            hash: shaModelo,
            versionId: "128713"
        )
        let recetaSinRecursos = RecetaMuestra(
            prompt: "una tormenta",
            negativo: nil,
            seed: nil,
            sampler: nil,
            pasos: nil,
            cfg: nil
        )
        let revisionContextual = almacen.aplicar(recetaCivitai: recetaSinRecursos, recursoCivitai: contexto)
        #expect(revisionContextual.clasificacion == .exacta)
        #expect(almacen.modeloId == comfy.id)

        let recursoSinHash = RecursoRecetaMuestra(
            nombre: "Modelo remoto",
            tipo: "Checkpoint",
            peso: nil,
            hash: nil,
            versionId: "128713"
        )
        let recursosCombinados = AlmacenEstudio.recursosEfectivosCivitai(
            receta: recetaSinRecursos,
            contexto: recursoSinHash
        )
        let revisionIncompleta = almacen.aplicar(
            recetaCivitai: recetaSinRecursos,
            recursoCivitai: recursoSinHash
        )
        #expect(recursosCombinados.count == 1)
        #expect(revisionIncompleta.clasificacion == .incompleta)
        #expect(revisionIncompleta.faltantes.first?.versionId == "128713")
        #expect(registro.snapshot().ordenes.allSatisfy { [.generarRecursos, .generarComponentes].contains($0) })

        let recursoVersionExacta = RecursoRecetaMuestra(
            nombre: "DreamShaper_8_pruned.safetensors",
            tipo: "Checkpoint",
            peso: nil,
            hash: shaModelo,
            versionId: "128713"
        )
        let recetaConAliasDeArchivo = RecetaMuestra(
            prompt: "un retrato",
            negativo: nil,
            seed: nil,
            sampler: nil,
            pasos: nil,
            cfg: nil,
            modelo: "DreamShaper8_pruned",
            recursos: [RecursoRecetaMuestra(
                nombre: "DreamShaper8_pruned",
                tipo: "Checkpoint",
                peso: nil,
                hash: "879db523c3",
                versionId: nil
            )]
        )
        let aliasCombinado = AlmacenEstudio.recursosEfectivosCivitai(
            receta: recetaConAliasDeArchivo,
            contexto: recursoVersionExacta
        )
        #expect(aliasCombinado.count == 1)
        #expect(aliasCombinado[0].hash == shaModelo)
        #expect(aliasCombinado[0].versionId == "128713")

        let recetaDeOtroModelo = RecetaMuestra(
            prompt: nil,
            negativo: nil,
            seed: nil,
            sampler: nil,
            pasos: nil,
            cfg: nil,
            modelo: "OtroCheckpoint",
            recursos: [RecursoRecetaMuestra(
                nombre: "OtroCheckpoint",
                tipo: "Checkpoint",
                peso: nil,
                hash: nil,
                versionId: nil
            )]
        )
        let otroModeloCombinado = AlmacenEstudio.recursosEfectivosCivitai(
            receta: recetaDeOtroModelo,
            contexto: recursoVersionExacta
        )
        #expect(otroModeloCombinado.count == 1)
        #expect(otroModeloCombinado[0].nombre == "OtroCheckpoint")
    }

    @Test("Una LoRA sin su SHA instalado deja la receta incompleta y enlaza su versión `planificar`")
    func recetaCivitaiIncompleta() async throws {
        let raiz = try galeria()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let recursos = try Fixture.datos("generar_recursos_real")
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorRegistro(registro: Registro()) { orden in
            switch orden {
            case .generarRecursos: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursos)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        }), raizGaleria: raiz)
        await almacen.cargar()
        let json = Data(#"{"prompt":"un valle", "recursos":[{"nombre":"LoRA de prueba", "tipo":"lora", "version_id":"128713", "hash":"AutoV2", "peso":0.8}]}"#.utf8)
        let receta = try JSONDecoder().decode(RecetaMuestra.self, from: json)
        let resultado = almacen.aplicar(recetaCivitai: receta)
        #expect(resultado.clasificacion == .incompleta)
        #expect(resultado.faltantes.count == 1)
        #expect(SolicitudesCatalogo.versionCivitaiValida(resultado.faltantes.first?.versionId) == "128713")
        #expect(almacen.trabajo == nil)
    }
}
