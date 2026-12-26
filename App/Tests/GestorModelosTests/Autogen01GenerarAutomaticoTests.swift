//
//  Autogen01GenerarAutomaticoTests.swift — «Generar» descarga y configura solo
//  lo que falta.
//
//  Pulsar «Generar» con un componente faltante es el consentimiento de esa
//  descarga; la confirmación explícita se reserva para lo que el diseño ya
//  exige.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("«Generar» descarga y configura lo que falta", .estadoDePruebaPropio)
@MainActor
struct Autogen01GenerarAutomaticoTests {
    private let h3Id = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
    private let vaeAudioId = "vae/huggingface/minimax_h3_audio_vae_fp32.safetensors"
    private let sdxlId = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"

    // MARK: - Fixtures derivados de los reales

    /// Inventario real de vídeo al que falta el VAE de audio: ese componente es
    /// el que «Generar» tiene que llegar a descargar solo.
    private func recursosVideoSinVaeAudio() throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        inventario.removeAll { $0["id"] as? String == vaeAudioId }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    /// Respuesta `componentes` «preparado» para MiniMax H3 con el VAE de audio
    /// como faltante, construida sobre la salida real preparando el mismo grupo
    /// de descarga.
    private func preparadoVideo() throws -> RespuestaComponentes {
        var objeto = try Fixture.objeto("componentes_preparado_real")
        let componente = [
            "rol": "vae_audio",
            "carpeta": "vae",
            "nombre": "minimax_h3_audio_vae_fp32.safetensors",
            "repo": "Comfy-Org/MiniMax-H3",
            "ruta": "minimax_h3_audio_vae_fp32.safetensors",
            "rama": "main",
            "flujo": "h3-t2v",
        ] as [String: Any]
        objeto["modelo"] = h3Id
        objeto["faltan"] = [componente]
        objeto["planes"] = [[
            "plan_id": "b29-h3-vae_audio",
            "huella": "sha256:" + String(repeating: "3", count: 64),
            "repo": "Comfy-Org/MiniMax-H3",
            "archivo": "minimax_h3_audio_vae_fp32.safetensors",
            "carpeta": "vae",
            "revision": String(repeating: "a", count: 40),
            "bytes": 605_254_808,
            "sha256": String(repeating: "b", count: 64),
        ] as [String: Any]]
        objeto["bytes"] = 605_254_808
        objeto["necesarios"] = [
            ["rol": "codificador", "carpeta": "text_encoders",
             "nombre": "qwen3vl_32b_minimax_h3_int8_convrot.safetensors",
             "instalado": "text_encoders/huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors",
             "equivalente": false],
            ["rol": "vae_video", "carpeta": "vae",
             "nombre": "minimax_h3_video_vae_fp16.safetensors",
             "instalado": "vae/huggingface/minimax_h3_video_vae_fp16.safetensors",
             "equivalente": false],
            componente,
        ] as [[String: Any]]
        return try JSONDecoder().decode(RespuestaComponentes.self, from: Fixture.datos(objeto))
    }

    /// `componentes` «completo» para MiniMax H3: la misma salida real con el
    /// modelo correcto, que es la que el sondeo devuelve cuando los planes
    /// terminaron.
    private func completoVideoH3() throws -> Data {
        var objeto = try Fixture.objeto("componentes_completo_real")
        objeto["modelo"] = h3Id
        return try Fixture.datos(objeto)
    }

    private func almacenVideo(conCliente cliente: BackendCliente? = nil) throws -> AlmacenEstudio {
        let almacen: AlmacenEstudio
        if let cliente {
            almacen = AlmacenEstudio(
                cliente: cliente,
                raizGaleria: FileManager.default.temporaryDirectory
                    .appendingPathComponent("autogen01-video-\(UUID().uuidString)"),
                firmador: FirmadorFalsoBrida())
        } else {
            almacen = AlmacenEstudio(
                raizGaleria: FileManager.default.temporaryDirectory
                    .appendingPathComponent("autogen01-video-\(UUID().uuidString)"),
                firmador: FirmadorFalsoBrida())
        }
        almacen.recursos = try recursosVideoSinVaeAudio()
        almacen.carga = .listo
        almacen.modoVideo = .txt2vid
        almacen.modeloVideoId = h3Id
        almacen.prompt = "Un faro con audio al amanecer"
        return almacen
    }

    private func seguimiento(id: String, archivo: String, estado: String,
                             hechos: Int64, total: Int64) -> SeguimientoComponenteEstudio {
        SeguimientoComponenteEstudio(
            id: id, archivo: archivo, carpeta: "vae", repo: "Comfy-Org/MiniMax-H3",
            estado: estado, bytesHechos: hechos, bytesTotal: total,
            sha256Esperado: nil, sha256Verificado: estado == "completado", error: nil)
    }

    private static func respuestaEjecucionCompletada() throws -> Data {
        var objeto = try Fixture.objeto("ejecucion_exito")
        objeto["estado"] = "completado"
        objeto["paso"] = "alta"
        if var archivos = objeto["archivos"] as? [[String: Any]], !archivos.isEmpty {
            archivos[0]["bytes_hechos"] = archivos[0]["bytes_total"]
            archivos[0]["sha256_verificado"] = true
            objeto["archivos"] = archivos
        }
        return try Fixture.datos(objeto)
    }

    // MARK: - El motivo señala la acción automática, no los pasos manuales

    @Test("El bloqueo de vídeo por componentes señala «Generar», no los pasos manuales")
    func motivoVideoOfreceGenerarAutomatico() throws {
        let almacen = try almacenVideo()
        almacen.estadoComponentesVideo.respuesta = try preparadoVideo()
        let motivo = almacen.motivoBloqueoVideo
        #expect(motivo?.contains("Faltan componentes") == true)
        #expect(motivo?.contains("«Generar»") == true,
                "El motivo debe señalar la acción automática: \(motivo ?? "nil")")
        #expect(motivo?.contains("Descargar lo que falta") == false,
                "No debe exigir pasos manuales: \(motivo ?? "nil")")
    }

    @Test("El bloqueo de imagen por componentes señala «Generar», no los pasos manuales")
    func motivoImagenOfreceGenerarAutomatico() throws {
        let almacen = AlmacenEstudio(
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen01-imagen-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "generar_recursos_real")
        almacen.carga = .listo
        almacen.modeloId = sdxlId
        almacen.prompt = "Un faro sobre un acantilado al atardecer"
        almacen.respuestaComponentes = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_preparado_real")
        let motivo = almacen.motivoBloqueo
        #expect(motivo?.contains("Faltan componentes") == true)
        #expect(motivo?.contains("«Generar»") == true,
                "El motivo debe señalar la acción automática: \(motivo ?? "nil")")
        #expect(motivo?.contains("confirma una vez") == false,
                "No debe exigir pasos manuales: \(motivo ?? "nil")")
    }

    @Test("El motivo muestra el progreso mientras los componentes se descargan")
    func motivoMuestraProgresoDescarga() throws {
        let almacen = try almacenVideo()
        almacen.estadoComponentesVideo.respuesta = try Fixture.decodificar(
            RespuestaComponentes.self, "componentes_aceptado_real")
        almacen.estadoComponentesVideo.trabajos = [
            seguimiento(id: "b29-job-1", archivo: "clip_g.safetensors", estado: "completado",
                         hechos: 10, total: 10),
            seguimiento(id: "b29-job-2", archivo: "sdxl_vae.safetensors", estado: "descargando",
                         hechos: 4, total: 10),
        ]
        #expect(almacen.motivoBloqueoVideo == "Descargando componentes (1 de 2).")
    }

    // MARK: - «Generar» descarga y configura solo (integración con cliente falso)

    @Test("«Generar» en Imagen descarga y configura solo lo que falta, sin hoja de confirmación")
    func imagenGenerarDescargaAutomatica() async throws {
        let registro = RegistroAutogen()
        let avance = AvanceAutogen()
        let terminado = try Self.respuestaEjecucionCompletada()
        let cliente = BackendCliente(ejecutor: EjecutorAutogen(registro: registro) { orden, stdin in
            switch orden {
            case .generarComponentes:
                let entrada = stdin.flatMap(objetoAutogen) ?? [:]
                if entrada["grupo_id"] != nil {
                    return try respuestaAutogen(orden, "componentes_aceptado_real")
                }
                let fixture = avance.trabajosTerminados >= 2
                    ? "componentes_completo_real"
                    : "componentes_preparado_real"
                return try respuestaAutogen(orden, fixture)
            case let .trabajoEstado(jobId):
                if jobId.hasPrefix("b29-job") {
                    avance.registrarTrabajoTerminado()
                    return RespuestaRunner(orden: orden, codigoSalida: 0, datos: terminado)
                }
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_estado_provisional"))
            case .generarRecursos:
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_recursos_real"))
            case .generar:
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_aceptado_provisional"))
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenEstudio(
            cliente: cliente,
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen01-imagen-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "generar_recursos_real")
        almacen.carga = .listo
        almacen.prompt = "Un faro sobre un acantilado al atardecer"
        almacen.elegirModelo(sdxlId)
        await almacen.tareaComponentes?.value
        #expect(almacen.respuestaComponentes?.estado == .preparado)
        #expect(almacen.accionAutomaticaComponentes == true)
        #expect(almacen.motivoBloqueo?.contains("«Generar»") == true)

        await almacen.generar()

        // La descarga se firmó con la marca del propio clic en «Generar»:
        // FirmadorFalsoBrida habría lanzado sin confirmación válida.
        let confirmaciones = registro.snapshot().stdin.filter { datos in
            guard let obj = objetoAutogen(datos) else { return false }
            return obj["grupo_id"] != nil
        }
        #expect(confirmaciones.count == 1, "Debe haber una sola confirmación firmada (la del clic)")
        #expect(almacen.trabajosComponentes.allSatisfy { $0.estado == "completado" })
        #expect(almacen.respuestaComponentes?.estado == .completo)
        #expect(registro.snapshot().ordenes.contains(.generar))
        #expect(almacen.trabajo?.jobId == "gen-91")
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.mostrandoConfirmacionComponentes == false,
                "La hoja de confirmación no debe abrirse: el clic ya es el consentimiento")
        almacen.detenerObservador()
    }

    @Test("«Generar» en Vídeo descarga el VAE de audio que falta y genera solo")
    func videoGenerarDescargaAutomatica() async throws {
        let registro = RegistroAutogen()
        let terminado = try Self.respuestaEjecucionCompletada()
        let completo = try completoVideoH3()
        let cliente = BackendCliente(ejecutor: EjecutorAutogen(registro: registro) { orden, stdin in
            switch orden {
            case .generarComponentes:
                let entrada = stdin.flatMap(objetoAutogen) ?? [:]
                if entrada["grupo_id"] != nil {
                    return try respuestaAutogen(orden, "componentes_aceptado_real")
                }
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: completo)
            case let .trabajoEstado(jobId):
                if jobId.hasPrefix("b29-job") {
                    return RespuestaRunner(orden: orden, codigoSalida: 0, datos: terminado)
                }
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_estado_provisional"))
            case .generarRecursos:
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_recursos_video_real"))
            case .generar:
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("generar_aceptado_provisional"))
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = try almacenVideo(conCliente: cliente)
        almacen.estadoComponentesVideo.respuesta = try preparadoVideo()
        #expect(almacen.accionAutomaticaComponentesVideo == true)
        #expect(almacen.motivoBloqueoVideo?.contains("«Generar»") == true)

        await almacen.generarVideo()

        let confirmaciones = registro.snapshot().stdin.filter { datos in
            guard let obj = objetoAutogen(datos) else { return false }
            return obj["grupo_id"] != nil
        }
        #expect(confirmaciones.count == 1, "Debe haber una sola confirmación firmada (la del clic)")
        #expect(almacen.estadoComponentesVideo.respuesta?.estado == .completo)
        #expect(almacen.componentesGenerar != nil,
                "El inventario refrescado debe incluir el VAE de audio descargado")
        #expect(registro.snapshot().ordenes.contains(.generar))
        #expect(almacen.trabajo?.jobId == "gen-91")
        #expect(almacen.errorEnvio == nil)
        #expect(almacen.estadoComponentesVideo.mostrandoConfirmacion == false,
                "La hoja de confirmación no debe abrirse: el clic ya es el consentimiento")
        almacen.detenerObservador()
    }

    // MARK: - El veredicto «no cabe» se responde con una acción

    @Test("El veredicto «no cabe» se responde aligerando la receta, no con un mensaje muerto")
    func noCabeSeRespondeAligerandoLaReceta() throws {
        // Vídeo: MiniMax H3 con veredicto «no cabe» inyectado en el inventario
        // real.
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        let indice = try #require(inventario.firstIndex { $0["id"] as? String == h3Id })
        inventario[indice]["requisitos"] = [
            "plantilla": "h3-t2v", "familia_memoria": "sin-medir-video", "factor_pesos": 1.15,
            "memoria_base_bytes": 2_147_483_648, "memoria_por_mpx_bytes": 730_144_440,
            "cabe_ahora": false, "motivo_cabe": "No cabe con la memoria libre actual.",
            "con_componentes": [],
        ] as [String: Any]
        raiz["recursos"] = inventario
        let almacen = try almacenVideo()
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                                    from: Fixture.datos(raiz))
        #expect(almacen.cabeAhoraVideo == false)
        #expect(almacen.motivoCabeVideo != nil)

        let aviso = almacen.ajustarParaQueQuepaVideo()
        #expect(aviso != nil, "El ajuste debe decir qué cambió")
        let esperadoVideo = "Bajamos la receta a \(almacen.parametrosVideo.ancho)×\(almacen.parametrosVideo.alto) y \(almacen.parametrosVideo.pasos) pasos"
        #expect(aviso?.contains(esperadoVideo) == true,
                "El aviso debe nombrar los valores reales de la receta: \(aviso ?? "nil")")
        #expect(aviso?.contains("Pulsa «Generar»") == true,
                "El aviso debe decir qué hacer después: \(aviso ?? "nil")")
        #expect(almacen.parametrosVideo.ancho < 832)
        #expect(almacen.parametrosVideo.ancho % 32 == 0)
        #expect(almacen.parametrosVideo.ancho >= 256)
        #expect(almacen.parametrosVideo.pasos < 20)
        let aviso2 = almacen.ajustarParaQueQuepaVideo()
        #expect(aviso2 != nil, "Un segundo «no cabe» también tiene respuesta")
        let esperadoVideo2 = "Bajamos la receta a \(almacen.parametrosVideo.ancho)×\(almacen.parametrosVideo.alto) y \(almacen.parametrosVideo.pasos) pasos"
        #expect(aviso2?.contains(esperadoVideo2) == true,
                "El segundo aviso debe reflejar sus propios valores: \(aviso2 ?? "nil")")

        // Imagen: la misma respuesta con la receta de 1024×1024 y 20 pasos.
        var raizImagen = try Fixture.objeto("generar_recursos_real")
        var inventarioImagen = try #require(raizImagen["recursos"] as? [[String: Any]])
        let indiceImagen = try #require(inventarioImagen.firstIndex { $0["id"] as? String == sdxlId })
        inventarioImagen[indiceImagen]["requisitos"] = [
            "plantilla": "sdxl-txt2img", "familia_memoria": "sin-medir", "factor_pesos": 1.0,
            "memoria_base_bytes": 2_147_483_648, "memoria_por_mpx_bytes": 400_000_000,
            "cabe_ahora": false, "motivo_cabe": "No cabe con la memoria libre actual.",
            "con_componentes": [],
        ] as [String: Any]
        raizImagen["recursos"] = inventarioImagen
        let almacenImagen = AlmacenEstudio(
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen01-imagen-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacenImagen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                                          from: Fixture.datos(raizImagen))
        almacenImagen.carga = .listo
        almacenImagen.modeloId = sdxlId
        almacenImagen.prompt = "Un faro"
        #expect(almacenImagen.cabeAhoraImagen == false)
        let avisoImagen = almacenImagen.ajustarParaQueQuepa()
        #expect(avisoImagen != nil)
        let esperadoImagen = "Bajamos la receta a \(almacenImagen.parametros.ancho)×\(almacenImagen.parametros.alto) y \(almacenImagen.parametros.pasos) pasos"
        #expect(avisoImagen?.contains(esperadoImagen) == true,
                "El aviso de imagen debe nombrar los valores reales: \(avisoImagen ?? "nil")")
        #expect(avisoImagen?.contains("Pulsa «Generar»") == true)
        #expect(almacenImagen.parametros.ancho < 1024)
        #expect(almacenImagen.parametros.pasos < 20)
    }

    @Test("Wan mantiene pasos_alto < pasos tras ajustes sucesivos")
    func wanMantienePasosAltoMenosQuePasos() throws {
        let idWan = "diffusion_models/huggingface/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"
        let almacen = AlmacenEstudio(
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("autogen01-wan-\(UUID().uuidString)"),
            firmador: FirmadorFalsoBrida())
        almacen.recursos = try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                                   "estudio_recursos_reales")
        almacen.carga = .listo
        almacen.modoVideo = .txt2vid
        almacen.modeloVideoId = idWan
        #expect(almacen.plantillaVideo?.parametros["pasos_alto"] != nil,
                "La plantilla Wan publica la regla de pasos altos")

        var receta = almacen.parametrosVideo
        receta.ancho = 1280
        receta.alto = 1280
        receta.pasos = 20
        receta.pasosAlto = 10
        almacen.parametrosVideo = receta

        var ajustes = 0
        while almacen.parametrosVideo.pasos > 2, ajustes < 6 {
            let aviso = almacen.ajustarParaQueQuepaVideo()
            ajustes += 1
            #expect(aviso != nil)
            #expect(almacen.parametrosVideo.pasosAlto < almacen.parametrosVideo.pasos,
                    "Tras \(ajustes) ajustes: pasos_alto=\(almacen.parametrosVideo.pasosAlto), pasos=\(almacen.parametrosVideo.pasos)")
        }
        #expect(ajustes >= 3, "La receta de 20 pasos debe aligerarse varias veces")
    }

    @Test("masLigero respeta la rejilla y el rango de la plantilla")
    func masLigeroRespetaLaRejilla() {
        let rejilla32 = ReglaParametroGenerar(tipo: .entero, min: 256, max: 2048, multiplo: 32)
        #expect(PlanEstudio.masLigero(832, rejilla32) == 416)
        #expect(PlanEstudio.masLigero(256, rejilla32) == nil, "Ya está en el mínimo")
        #expect(PlanEstudio.masLigero(1024, rejilla32) == 512)
        let pasosRegla = ReglaParametroGenerar(tipo: .entero, min: 1, max: 50)
        #expect(PlanEstudio.masLigero(20, pasosRegla) == 10)
        #expect(PlanEstudio.masLigero(1, pasosRegla) == nil)
    }
}

// MARK: - Dobles del backend

nonisolated private func respuestaAutogen(_ orden: OrdenBackend, _ fixture: String) throws -> RespuestaRunner {
    RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(fixture))
}

nonisolated private func objetoAutogen(_ datos: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
}

nonisolated private final class RegistroAutogen: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var ordenes: [OrdenBackend] = []
    private var stdin: [Data] = []

    func registrar(_ orden: OrdenBackend, _ datos: Data?) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        ordenes.append(orden)
        if let datos { stdin.append(datos) }
    }

    func snapshot() -> (ordenes: [OrdenBackend], stdin: [Data]) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return (ordenes, stdin)
    }
}

nonisolated private struct EjecutorAutogen: EjecutorBackend, Sendable {
    let registro: RegistroAutogen
    let responder: @Sendable (OrdenBackend, Data?) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        registro.registrar(orden, jsonStdin)
        return try responder(orden, jsonStdin)
    }
}

nonisolated private final class AvanceAutogen: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var terminados = 0

    var trabajosTerminados: Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return terminados
    }

    func registrarTrabajoTerminado() {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        terminados += 1
    }
}
