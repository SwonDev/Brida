//
//  AlmacenEstudio+Capturas.swift — escenarios de captura `--estudio=<escenario>` para pruebas y evidencias.
//
//  Troceo estructural de AlmacenEstudio.swift: mismas propiedades, mismas funciones y misma documentación;
//  solo cambia el fichero. Las propiedades almacenadas y el init siguen en AlmacenEstudio.swift.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

#if !BRIDA_SIN_CAPTURAS
extension AlmacenEstudio {

    // MARK: Capturas (`--estudio=<escenario>`)

    /// `true` si esta sesión es una captura FLF2V (`--seccion` y `--estudio=video-flf2v*`).
    /// Determinista desde los argumentos: `cargar` y `refrescarCabeAhora` deben
    /// respetar el inventario sembrado aunque su consulta asíncrona llegue tarde.
    nonisolated static func capturaFLF2VActiva(en argumentos: [String] = CommandLine.arguments) -> Bool {
        ArgumentosCaptura.esCaptura(en: argumentos)
            && argumentos.contains { $0.hasPrefix("--estudio=video-flf2v") }
    }

    func prepararCaptura(_ escenario: String) async {
        if escenario.hasPrefix("componentes") {
            await prepararCapturaComponentes(escenario)
            return
        }
        let capturaAudioTextoSembrada: Bool
        let capturaSFXSembrada: Bool
        #if DEBUG
        capturaAudioTextoSembrada = (escenario.hasPrefix("audio") || escenario.hasPrefix("texto"))
            && SemillaCapturaAudioTexto.aplicar(en: self)
        capturaSFXSembrada = escenario.hasPrefix("sfx") && SemillaCapturaSFX.aplicar(en: self)
        #else
        capturaAudioTextoSembrada = false
        capturaSFXSembrada = false
        #endif
        if !capturaAudioTextoSembrada && !capturaSFXSembrada { await cargar() }
        switch escenario {
        case "txt2img", "parametros":
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.001")
            if plantilla?.admiteNegativo == true { negativo = TextosZona02a.t("zona02a.almacenestudiocapturasswift.002") }
            semilla = 424_242
            semillaFija = true
            if admiteLoRA, let lora = lorasDisponibles.first { anadirLoRA(lora) }
        case "img2img", "inpaint", "upscale", "upscale-simple", "loras":
            let modo: ModoGeneracion = escenario == "img2img" ? .img2img
                : (escenario == "inpaint" ? .inpaint : (escenario == "loras" ? .txt2img : .upscale))
            elegirModo(modo)
            if escenario == "upscale-simple" { modeloId = "" }
            if let ultima = galeria.first { usarImagenDeGaleria(ultima) }
            prompt = escenario == "upscale" || escenario == "upscale-simple"
                ? "" : TextosZona02a.t("zona02a.almacenestudiocapturasswift.003")
            if escenario == "inpaint" {
                for x in stride(from: 0.36, through: 0.66, by: 0.05) {
                    mascara.pintar(x: x, y: 0.45)
                }
                mascara.terminarTrazo()
            }
            if escenario == "loras" || escenario == "img2img" {
                if let lora = lorasDisponibles.first { anadirLoRA(lora) }
            }
            semilla = 424_242
            semillaFija = true
        case "congelado", "congelado-vacio":
            // Instantánea idéntica en claro y oscuro: misma semilla, sin
            // trabajo en curso ni galería elegida y sin avisos de receta.
            if escenario == "congelado" {
                prompt = "Un faro sobre un acantilado al atardecer, óleo con pinceladas gruesas, luz cálida"
                if plantilla?.admiteNegativo == true {
                    negativo = TextosZona02a.t("zona02a.almacenestudiocapturasswift.016")
                }
            } else {
                // Estado vacío reproducible: «Generar» deshabilitado y su motivo.
                prompt = ""
                negativo = ""
            }
            semilla = 424_242
            semillaFija = true
            avisoReceta = nil
            seleccionGaleria = nil
            trabajo = nil
        case "resultado":
            if let ultima = galeria.first {
                aplicar(entrada: ultima)
                avisoReceta = nil
                seleccionGaleria = ultima.id
            }
        case "cola-cargando":
            // La cola se lee de forma síncrona y no deja un fotograma que capturar: se devuelve el
            // almacén al estado previo a la lectura, que pinta «Leyendo la cola…». Sin guardar nada.
            colaEstudioCargada = false
            colaEstudio = .vacia()
        case "imagen-cola", "imagen-cargando", "imagen-error":
            // Estados de la generación para capturas: no lanzan trabajo ni tocan
            // el backend; solo pintan el trabajo tipado que ya devolvería
            // `generar`.
            modalidad = .imagen
            elegirModo(.txt2img)
            let krea2 = "diffusion_models/krea2_turbo_int8_convrot.safetensors"
            if modelos.contains(where: { $0.id == krea2 }) { elegirModelo(krea2) }
            prompt = "Un faro sobre un acantilado al atardecer, óleo con pinceladas gruesas, luz cálida"
            semilla = 424_242
            semillaFija = true
            if escenario == "imagen-cola" {
                var t = TrabajoEstudio(
                    jobId: "cola-ejemplo", estado: .ejecutando,
                    paso: TextosZona02a.t("zona02a.almacenestudiocapturasswift.004"), hechos: 0, total: 25,
                    vistaPrevia: nil, salidas: [], semilla: 424_242, metricas: nil,
                    error: nil, cancelable: true)
                t.espera = EsperaGenerar(
                    desde: Date().timeIntervalSince1970 - 125, causa: "memoria", motivo: TextosZona02a.t("zona02a.almacenestudiocapturasswift.005"),
                    necesitaGib: 12.1, libreGib: 2.1,
                    ocupantes: [OcupanteEspera(id: "inkling-2-mini", nombre: "Inkling 2 Mini", ocupaGib: 46.7,
                                               crecimientoGib: 32.2)],
                    apagar: ["inkling-2-mini"])
                trabajo = t
            } else if escenario == "imagen-error" {
                trabajo = TrabajoEstudio(
                    jobId: "error-ejemplo", estado: .fallido, paso: "fallido",
                    hechos: 13, total: 25, vistaPrevia: nil, salidas: [], semilla: 424_242,
                    metricas: nil, error: TextosZona02a.t("zona02a.almacenestudiocapturasswift.006"),
                    cancelable: false)
            } else {
                trabajo = TrabajoEstudio(
                    jobId: "cargando-ejemplo", estado: .ejecutando, paso: TextosZona02a.t("zona02a.almacenestudiocapturasswift.007"),
                    hechos: 14, total: 25, vistaPrevia: nil, salidas: [], semilla: 424_242,
                    metricas: nil, error: nil, cancelable: true)
            }
        case "video-sulphur", "video-sin-sulphur":
            // La LoRA Sulphur-3 real, enlazada al modelo. El modelo la añade
            // sola (recomendadas/obligatorias); «sin» la retira para capturar
            // el bloqueo y el plan de `planificar`.
            modalidad = .video
            elegirModoVideo(.txt2vid)
            if let h3 = modelosVideo.first(where: { $0.familia == "h3" }) {
                modeloVideoId = h3.id
                elegirModeloVideo(h3.id)
            }
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.008")
            semilla = 424_242
            semillaFija = true
            if escenario == "video-sulphur",
               let sulphur = lorasVideoDisponibles.first(where: { $0.id.contains("s3_raw_lora") }),
               !lorasVideo.contains(where: { $0.id == sulphur.id }) {
                anadirLoRAVideo(sulphur)
            }
            if escenario == "video-sin-sulphur" {
                for lora in lorasVideo where lora.id.contains("s3_raw_lora") {
                    quitarLoRAVideo(lora.id)
                }
            }
        case "video", "video-t2v", "video-i2v":
            modalidad = .video
            elegirModoVideo(escenario == "video-i2v" ? .img2vid : .txt2vid)
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.captura.prompt-video")
            semilla = 424_242
            semillaFija = true
            if escenario == "video-i2v", let ultima = galeria.first {
                usarImagenDeGaleriaVideo(ultima)
            }
        case "video-flf2v", "video-flf2v-lleno", "video-flf2v-validacion", "video-flf2v-continuado",
             "video-flf2v-sin-modelo", "video-flf2v-galeria", "video-flf2v-cargando", "video-flf2v-error":
            prepararCapturaFLF2V(escenario)
        case "video-resultado", "video-aplazado", "video-error", "video-cargando":
            modalidad = .video
            elegirModoVideo(.txt2vid)
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.captura.prompt-video")
            semilla = 424_242
            semillaFija = true
            aplicarCapturaVideo(escenario)
        case "video-lora":
            // Semilla solo de capturas: no hay LoRA de vídeo instalada en el Mac de pruebas. Una fila de
            // muestra deja visible «Quitar LoRA» para comprobar su foco de teclado.
            modalidad = .video
            elegirModoVideo(.txt2vid)
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.captura.prompt-video")
            semilla = 424_242
            semillaFija = true
            lorasVideo = [SemillaCapturaVideo.loraMuestra]
        case "musica", "musica-resultado", "musica-cover", "musica-hoja", "musica-error", "musica-yue2", "musica-acestep", "musica-aceflash":
            modalidad = .musica
            if escenario == "musica-cover" || escenario == "musica-hoja" {
                elegirModoMusica(.cover)
                elegirModeloMusica(modelosMusica.first?.id ?? "")
            } else if escenario == "musica-yue2" {
                elegirModoMusica(.txt2music)
                elegirModeloMusica(modelosMusica.first { $0.familia == "yue2" }?.id ?? "")
            } else if escenario == "musica-acestep" {
                elegirModoMusica(.txt2music)
                elegirModeloMusica(modelosMusica.first { $0.familia == "ace_step15" }?.id ?? "")
            } else if escenario == "musica-aceflash" {
                elegirModoMusica(.txt2music)
                elegirModeloMusica(modelosMusica.first { $0.familia == "ace_music_flash" }?.id ?? "")
            } else {
                elegirModoMusica(.txt2music)
                elegirModeloMusica(modelosMusica.first { $0.familia == "minimax_music3" }?.id ?? "")
            }
            prompt = TextosZona02a.t("zona02a.almacenestudiocapturasswift.009")
            if escenario == "musica-aceflash" {
                letra = ""
                instrumentalMusica = "sí"
            } else {
                letra = TextosZona02a.t("zona02a.almacenestudiocapturasswift.011")
            }
            semillaMusica = 424_242
            semillaMusicaFija = true
            if let wav = ArgumentosCaptura.valor("audioFixture"), !wav.isEmpty {
                entradaAudioMusica = EntradaImagenEstudio(
                    id: "cover-fixture", ruta: wav, nombre: (wav as NSString).lastPathComponent,
                    bytes: (try? FileManager.default.attributesOfItem(atPath: wav)[.size] as? NSNumber)?.intValue ?? 0,
                    mime: "audio/wav", desdeGaleria: false)
            }
            if escenario == "musica-resultado" || escenario == "musica-cover" {
                aplicarCapturaMusica()
            }
            // Fallo de envío sin trabajo: la semilla fija el error que devuelve el envío real.
            if escenario == "musica-error" {
                errorEnvio = TextosZona02a.t("zona02a.almacenestudiocapturasswift.012")
            }
            if escenario == "musica-hoja" {
                archivoPorConfirmar = SemillaCapturaMusicaHoja.archivo()
            }
        case "audio", "audio-vacio", "audio-transform", "audio-error", "audio-cargando",
             "audio-sin-motor", "audio-sin-modelo", "audio-error-generacion":
            modalidad = .audio
            detenerObservador()
            trabajo = nil
            errorEnvio = nil
            errorGestionEfimera = nil
            errorEntrada = nil
            entradaAudioAudio = nil
            elegirModoAudio(escenario == "audio-transform" ? .audio2audio : .txt2audio)
            if let modelo = modelosAudio.first { elegirModeloAudio(modelo.id) }
            prompt = escenario == "audio-vacio" ? ""
                : "Lluvia suave sobre un tejado, con un trueno lejano y goteo constante"
            duracionAudio = 8
            pasosAudio = 8
            denoiseAudio = 0.6
            semillaAudio = 424_242
            semillaAudioFija = true
            if escenario == "audio-transform" {
                // Muestra de captura: el chip de entrada se pinta con nombre y tamaño
                // sintéticos; no se lee el archivo ni se envía nada al backend.
                let wav = ArgumentosCaptura.valor("audioFixture") ?? ""
                let ruta = wav.isEmpty
                    ? "/private/tmp/estudio-audio-texto-home/ambiente-lluvia.wav" : wav
                let nombre = wav.isEmpty ? "ambiente-lluvia.wav" : (wav as NSString).lastPathComponent
                let bytes: Int
                if wav.isEmpty {
                    bytes = 1_048_576
                } else {
                    do {
                        let atributos = try FileManager.default.attributesOfItem(atPath: wav)
                        bytes = (atributos[.size] as? NSNumber)?.intValue ?? 0
                    } catch {
                        bytes = 0
                    }
                }
                entradaAudioAudio = EntradaImagenEstudio(
                    id: "audio-fixture", ruta: ruta, nombre: nombre,
                    bytes: bytes, mime: "audio/wav", desdeGaleria: false)
            }
            if escenario == "audio-sin-motor" {
                prepararCapturaAudioSinMotor()
            } else if escenario == "audio-sin-modelo" {
                prepararCapturaAudioSinModelo()
            } else if escenario == "audio-error" {
                carga = .error("El inventario de audio no se pudo actualizar.")
            } else if escenario == "audio-cargando" {
                carga = .cargando
            } else if escenario == "audio-error-generacion" {
                carga = .listo
                trabajo = TrabajoEstudio(
                    jobId: "audio-error-generacion", estado: .fallido, paso: "fallido",
                    hechos: 1, total: 1, vistaPrevia: nil, salidas: [], semilla: 424_242,
                    metricas: nil, error: "El motor no pudo completar la generación del audio.",
                    cancelable: false, modalidad: .audio)
            }
        case "texto", "texto-vacio", "texto-apagado", "texto-encendiendo", "texto-cargando", "texto-error", "texto-sin-motor",
             "texto-error-generacion":
            modalidad = .texto
            detenerObservador()
            trabajo = nil
            errorEnvio = nil
            errorGestionEfimera = nil
        case "sfx", "sfx-vacio", "sfx-error", "sfx-cargando", "sfx-sin-motor", "sfx-error-generacion":
            modalidad = .sfx
            detenerObservador()
            trabajo = nil
            errorEnvio = nil
            errorGestionEfimera = nil
            if let modelo = modelosSFX.first { elegirModeloSFX(modelo.id) }
            prompt = escenario == "sfx-vacio" ? "" : "Lluvia breve sobre una ventana, con dos gotas resonando al final"
            duracionSFX = 6
            pasosSFX = 8
            semillaSFX = 424_242
            semillaSFXFija = true
            if escenario == "sfx-sin-motor" {
                prepararCapturaSFXSinMotor()
            } else if escenario == "sfx-error" {
                carga = .error("El inventario SFX no se pudo actualizar.")
            } else if escenario == "sfx-cargando" {
                carga = .cargando
            } else if escenario == "sfx-error-generacion" {
                carga = .listo
                trabajo = TrabajoEstudio(
                    jobId: "sfx-error-generacion", estado: .fallido, paso: "fallido",
                    hechos: 1, total: 1, vistaPrevia: nil, salidas: [], semilla: 424_242,
                    metricas: nil, error: "El motor no pudo completar la generación del efecto.",
                    cancelable: false, modalidad: .sfx)
            }
        default:
            // Capturas de Voz y 3D: el estado propio siembra el escenario.
            if escenario.hasPrefix("voz") { modalidad = .voz }
            if escenario.hasPrefix("3d") { modalidad = .tresD }
            break
        }
    }

    private func prepararCapturaAudioSinMotor() {
        mutarInventarioAudio { raiz in
            var copia = raiz
            var motores = raiz["motores"] as? [String: Any] ?? [:]
            var comfyui = motores["comfyui"] as? [String: Any] ?? [:]
            comfyui["instalado"] = false
            motores["comfyui"] = comfyui
            copia["motores"] = motores
            return copia
        }
    }

    private func prepararCapturaAudioSinModelo() {
        mutarInventarioAudio { raiz in
            var copia = raiz
            copia["recursos"] = []
            copia["plantillas"] = []
            return copia
        }
    }

    private func mutarInventarioAudio(_ mutacion: ([String: Any]) -> [String: Any]) {
        do {
            guard let recursos else { throw ErrorCapturaAudio.inventarioAusente }
            let codificados = try JSONEncoder().encode(recursos)
            guard let raiz = try JSONSerialization.jsonObject(with: codificados) as? [String: Any] else {
                throw ErrorCapturaAudio.formatoInvalido
            }
            let datos = try JSONSerialization.data(withJSONObject: mutacion(raiz))
            self.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        } catch {
            carga = .error("No se pudo preparar la captura del inventario de audio.")
        }
    }

    private enum ErrorCapturaAudio: Error {
        case inventarioAusente
        case formatoInvalido
    }

    private func prepararCapturaSFXSinMotor() {
        do {
            guard let recursos else { throw ErrorCapturaSFX.inventarioAusente }
            let codificados = try JSONEncoder().encode(recursos)
            guard var raiz = try JSONSerialization.jsonObject(with: codificados) as? [String: Any] else {
                throw ErrorCapturaSFX.formatoInvalido
            }
            var motores = raiz["motores"] as? [String: Any] ?? [:]
            var comfyui = motores["comfyui"] as? [String: Any] ?? [:]
            comfyui["instalado"] = false
            motores["comfyui"] = comfyui
            raiz["motores"] = motores
            let datos = try JSONSerialization.data(withJSONObject: raiz)
            self.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        } catch {
            carga = .error("No se pudo preparar la captura del estado sin ComfyUI.")
        }
    }

    private enum ErrorCapturaSFX: Error {
        case inventarioAusente
        case formatoInvalido
    }

    /// Estados de captura del vídeo: solo siembra memoria, nunca lanza un
    /// trabajo ni escribe en la biblioteca. Las métricas salen del contrato real
    /// de `generar` y el mp4, si se pasa, es una muestra de captura.
    private func aplicarCapturaVideo(_ escenario: String) {
        let metricas = SemillaCapturaVideo.metricas
        let poster = galeria.first?.imagen.path ?? ""
        let mp4 = ArgumentosCaptura.valor("videoFixture") ?? ""
        switch escenario {
        case "video-resultado":
            trabajo = TrabajoEstudio(
                jobId: "h3-video-fixture", estado: .completado, paso: "completado",
                hechos: 20, total: 20, vistaPrevia: poster,
                salidas: mp4.isEmpty ? [] : [mp4], semilla: 424_242, metricas: metricas,
                error: nil, cancelable: false, modalidad: .video)
        case "video-cargando":
            trabajo = TrabajoEstudio(
                jobId: "h3-video-fixture", estado: .ejecutando, paso: TextosZona02a.t("zona02a.almacenestudiocapturasswift.013"),
                hechos: 14, total: 20, vistaPrevia: poster, salidas: [], semilla: 424_242,
                metricas: nil, error: nil, cancelable: true, modalidad: .video)
        case "video-aplazado":
            motivoAplazadoVideo = TextosZona02a.t("zona02a.almacenestudiocapturasswift.014")
        case "video-error":
            errorEnvio = TextosZona02a.t("zona02a.almacenestudiocapturasswift.015")
        default:
            break
        }
    }

    /// Estados del modo primer y último fotograma. El inventario es
    /// sintético y los fotogramas los crea y borra quien lanza la captura.
    private func prepararCapturaFLF2V(_ escenario: String) {
        // `sembrandoCapturaComponentes` evita consultar `componentes` contra el
        // inventario real.
        sembrandoCapturaComponentes = true
        defer { sembrandoCapturaComponentes = false }
        if let inventario = SemillaCapturaVideo.inventarioFLF2V() {
            recursos = inventario
            carga = .listo
            inventarioCapturaSembrado = true
        }
        modalidad = .video
        elegirModoVideo(.flf2vid)
        prompt = "Un faro sobre un acantilado al atardecer; el haz gira y el oleaje rompe al pie"
        semilla = 424_242
        semillaFija = true
        let fecha = "08/12/26 11:00"
        let origen = OrigenContinuacionVideo(jobId: SemillaCapturaVolumen.idVideoCaptura, fecha: fecha, segundo: 4.98)
        func poner(_ nombre: String, _ rol: RolFotogramaVideo, origen: OrigenContinuacionVideo? = nil) {
            guard var fotograma = SemillaCapturaVideo.fotograma(nombre) else { return }
            fotograma.origen = origen
            asignarFotogramaVideo(fotograma, rol: rol)
        }
        switch escenario {
        case "video-flf2v-lleno":
            poner("inicial", .inicial)
            poner("final", .final)
        case "video-flf2v-validacion":
            poner("pequeno", .inicial)
            poner("grande", .final)
        case "video-flf2v-continuado":
            poner("inicial", .inicial, origen: origen)
            avisoReceta = [
                TextosZona02a.t("estudio.receta.cargada", fecha),
                TextosZona02a.t("estudio.video.continuado-desde", fecha),
            ].joined(separator: " ")
        case "video-flf2v-sin-modelo":
            // Inventario real sin modelos de fotograma: el que se continuó queda a la vista.
            recursos = SemillaCapturaVideo.inventarioFLF2V(conModelos: false)
            modoVideo = .img2vid
            modeloVideoId = ""
            poner("inicial", .inicial, origen: origen)
        case "video-flf2v-cargando", "video-flf2v-error":
            // Un trabajo en marcha o fallido parte de sus dos fotogramas ya puestos.
            poner("inicial", .inicial)
            poner("final", .final)
            aplicarCapturaVideo(escenario == "video-flf2v-cargando" ? "video-cargando" : "video-error")
        default:
            break
        }
    }

    /// Resultado de música para capturas: WAV sintético inyectado por
    /// argumento, nunca una salida de una generación de esta sesión.
    private func aplicarCapturaMusica() {
        guard let metricas = SemillaCapturaMusica.metricas else { return }
        let wav = ArgumentosCaptura.valor("audioFixture") ?? ""
        trabajo = TrabajoEstudio(
            jobId: "music3-fixture", estado: .completado, paso: "completado",
            hechos: 30, total: 30, vistaPrevia: nil,
            salidas: wav.isEmpty ? [] : [wav], semilla: 424_242, metricas: metricas,
            error: nil, cancelable: false, modalidad: .musica)
        musicaFixtureRuta = wav
    }


}
#endif
