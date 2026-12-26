//
//  AlmacenEstudio+Galeria.swift — «Usar en Estudio» desde la Galería
//
//  Copia solo valores que la plantilla elegida admite. No inicia una generación
//  ni descarga recursos; las LoRA que falten se señalan para poder resolverlas.
//

import Foundation
import GestorModelosCore

extension AlmacenEstudio {
    private static let tiposReutilizables: Set<String> = ["imagen", "video", "musica", "sfx", "audio", "audio_voz", "3d"]

    /// La Galería ofrece las cinco modalidades que puede reconstruir el Estudio.
    static func reutilizable(_ elemento: ElementoGaleria) -> Bool {
        if elemento.tipo == "3d" { return true }
        guard tiposReutilizables.contains(elemento.tipo), let receta = elemento.receta else { return false }
        // Una captura, un ensamblado o un suavizado no salen de una plantilla del Estudio.
        guard ["imagen", "video"].contains(elemento.tipo), let modo = elemento.modo else { return true }
        return receta.modo != .desconocido || ModoGeneracion(rawValue: modo) != nil
    }

    /// Copia una receta de Galería. La letra y los textos de Voz llegan desde el detalle
    /// `generaciones` con `textos: true`; no están incluidos en la receta pública del listado.
    /// `modoFijado` (vídeo) conserva el modo y los fotogramas ya elegidos al continuar un vídeo.
    func aplicar(elemento: ElementoGaleria, prompt: String?, negativo: String?, letra: String? = nil,
                 textos: TextosGeneracion? = nil, modoFijado: ModoGeneracion? = nil,
                 voz: AlmacenEstudioVoz = .compartido) {
        if modoFijado == nil, let receta = elemento.receta, receta.esDeFlujo {
            recetaDeFlujo = RecetaDeFlujo(receta: receta, fecha: elemento.fechaTexto,
                                          prompt: prompt ?? elemento.textos?.prompt,
                                          negativo: negativo ?? elemento.textos?.negativo,
                                          letra: letra ?? elemento.textos?.letra)
            return
        }
        // El borrador guardado se lee antes: si lo leyera el Estudio al aparecer, pisaría la receta.
        cargarColaEstudio()
        if elemento.tipo == "3d" {
            aplicar3D(elemento: elemento)
            return
        }
        guard let receta = elemento.receta else { return }
        // La pestaña Voz tiene su propio formulario.
        guard elemento.tipo != "audio_voz" else {
            conVuelta(voz: voz) {
                aplicarVoz(elemento: elemento, receta: receta, prompt: prompt, textos: textos ?? elemento.textos, en: voz)
            }
            return
        }
        conVuelta {
            aplicar(elemento: elemento, receta: receta, prompt: prompt, negativo: negativo, letra: letra, modoFijado: modoFijado)
        }
    }

    private func aplicar(elemento: ElementoGaleria, receta: RecetaGenerar, prompt: String?, negativo: String?,
                         letra: String?, modoFijado: ModoGeneracion?) {
        switch elemento.tipo {
        case "imagen":
            aplicarImagen(receta: receta, modo: elemento.modo.flatMap(ModoGeneracion.init(rawValue:)),
                          fecha: elemento.fechaTexto, prompt: prompt, negativo: negativo)
        case "video":
            aplicarVideo(elemento: elemento, receta: receta, prompt: prompt, negativo: negativo,
                         modoFijado: modoFijado)
        case "musica":
            aplicarMusica(elemento: elemento, receta: receta, prompt: prompt,
                          letra: letra ?? elemento.textos?.letra)
        case "audio":
            aplicarAudio(elemento: elemento, receta: receta, prompt: prompt)
        case "sfx":
            aplicarSFX(elemento: elemento, receta: receta, prompt: prompt)
        default:
            break
        }
    }

    /// Deja el formulario como estaba al generar: modo, modelo, entradas, LoRA, texto y ajustes.
    func aplicarImagen(receta: RecetaGenerar, modo declarado: ModoGeneracion?, fecha: String,
                       prompt: String? = nil, negativo: String? = nil) {
        modalidad = .imagen
        var noAplicados: [String] = []
        if let modo = receta.modo == .desconocido ? declarado : receta.modo, modosDisponibles.contains(modo) {
            if modoImagen != modo { elegirModo(modo) }
        } else {
            noAplicados.append(TextosZona02a.t("zona02a.almacenestudiogaleriaswift.001"))
        }
        if let id = receta.modelo?.id,
           let modelo = modelos.first(where: { $0.id == id && Self.coincide($0.sha256, receta.modelo?.sha256) }) {
            if modeloId != modelo.id { elegirModelo(modelo.id) }
        } else if receta.modelo != nil {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modelo"))
        }

        noAplicados.append(contentsOf: restaurarEntradasImagen(receta))
        let lorasNoAplicadas = restaurarLoRAs(receta.loras ?? [], video: false)
        noAplicados.append(contentsOf: lorasNoAplicadas)
        self.prompt = PlanEstudio.sanear(prompt ?? receta.prompt ?? "")
        self.negativo = (plantilla?.admiteNegativo ?? false) ? PlanEstudio.sanear(negativo ?? receta.negativo ?? "") : ""
        let reglas = plantilla?.parametros ?? [:]
        let p = receta.parametros
        if let v = p.ancho, reglas["ancho"] != nil { parametros.ancho = PlanEstudio.ajustarEntero(v, reglas["ancho"]) }
        if let v = p.alto, reglas["alto"] != nil { parametros.alto = PlanEstudio.ajustarEntero(v, reglas["alto"]) }
        if let v = p.pasos, reglas["pasos"] != nil { parametros.pasos = PlanEstudio.ajustarEntero(v, reglas["pasos"]) }
        if let v = p.pasosAlto, reglas["pasos_alto"] != nil { parametros.pasosAlto = PlanEstudio.ajustarEntero(v, reglas["pasos_alto"]) }
        if let v = p.cfg, reglas["cfg"] != nil { parametros.cfg = PlanEstudio.ajustarReal(v, reglas["cfg"]) }
        if let v = p.guia, reglas["guia"] != nil { parametros.guia = PlanEstudio.ajustarReal(v, reglas["guia"]) }
        if let v = p.redactar, reglas["redactar"] != nil { parametros.redactar = v }
        if let v = p.denoise, reglas["denoise"] != nil { parametros.denoise = PlanEstudio.ajustarReal(v, reglas["denoise"]) }
        if let v = p.sampler, reglas["sampler"]?.valores.contains(v) == true { parametros.sampler = v }
        if let v = p.scheduler, reglas["scheduler"]?.valores.contains(v) == true { parametros.scheduler = v }
        if let s = p.seed { semilla = s; semillaFija = true }
        avisoReceta = Self.avisoReceta(fecha: fecha, noAplicados: noAplicados)
    }

    private func aplicarVideo(elemento: ElementoGaleria, receta: RecetaGenerar,
                              prompt: String?, negativo: String?, modoFijado: ModoGeneracion?) {
        modalidad = .video
        var noAplicados: [String] = []
        if modoFijado == nil {
            let modo = receta.modo == .desconocido ? elemento.modo.flatMap(ModoGeneracion.init(rawValue:)) : receta.modo
            if let modo, modosVideoDisponibles.contains(modo) {
                if modoVideo != modo { elegirModoVideo(modo) }
            } else {
                noAplicados.append(TextosZona02a.t("zona02a.almacenestudiogaleriaswift.002"))
            }
        }
        if let id = receta.modelo?.id,
           let modelo = modelosVideo.first(where: { $0.id == id && Self.coincide($0.sha256, receta.modelo?.sha256) }) {
            if modeloVideoId != modelo.id { elegirModeloVideo(modelo.id) }
        } else if let pedido = receta.modelo {
            let instalado = recursos?.recursos.contains { $0.id == pedido.id } == true
            noAplicados.append(TextosZona02a.t(modoFijado != nil && instalado
                ? "estudio.galeria.no-aplicado.modelo-sin-fotograma" : "estudio.galeria.no-aplicado.modelo"))
        }

        if modoFijado == nil { noAplicados.append(contentsOf: restaurarFotogramas(receta)) }
        let lorasNoAplicadas = restaurarLoRAs(receta.loras ?? [], video: true)
        noAplicados.append(contentsOf: lorasNoAplicadas)
        self.prompt = PlanEstudio.sanear(prompt ?? receta.prompt ?? "")
        self.negativo = (plantillaVideo?.admiteNegativo ?? false)
            ? PlanEstudio.sanear(negativo ?? receta.negativo ?? "") : ""
        let reglas = plantillaVideo?.parametros ?? [:]
        let p = receta.parametros
        if let v = p.ancho, reglas["ancho"] != nil { parametrosVideo.ancho = PlanEstudio.ajustarEntero(v, reglas["ancho"]) }
        if let v = p.alto, reglas["alto"] != nil { parametrosVideo.alto = PlanEstudio.ajustarEntero(v, reglas["alto"]) }
        if let v = p.pasos, reglas["pasos"] != nil { parametrosVideo.pasos = PlanEstudio.ajustarEntero(v, reglas["pasos"]) }
        if let v = p.pasosAlto, reglas["pasos_alto"] != nil { parametrosVideo.pasosAlto = PlanEstudio.ajustarEntero(v, reglas["pasos_alto"]) }
        if let v = p.cfg, reglas["cfg"] != nil { parametrosVideo.cfg = PlanEstudio.ajustarReal(v, reglas["cfg"]) }
        if let v = p.guia, reglas["guia"] != nil { parametrosVideo.guia = PlanEstudio.ajustarReal(v, reglas["guia"]) }
        if let v = p.denoise, reglas["denoise"] != nil { parametrosVideo.denoise = PlanEstudio.ajustarReal(v, reglas["denoise"]) }
        if let v = p.fotogramas, reglas["fotogramas"] != nil {
            parametrosVideo.fotogramas = PlanEstudio.ajustarEntero(v, reglas["fotogramas"])
        }
        if let v = p.sampler, reglas["sampler"]?.valores.contains(v) == true { parametrosVideo.sampler = v }
        if let v = p.scheduler, reglas["scheduler"]?.valores.contains(v) == true { parametrosVideo.scheduler = v }
        if let s = p.seed { semilla = s; semillaFija = true }
        avisoReceta = Self.avisoReceta(fecha: elemento.fechaTexto, noAplicados: noAplicados)
    }

    private func aplicarMusica(elemento: ElementoGaleria, receta: RecetaGenerar,
                               prompt: String?, letra: String?) {
        modalidad = .musica
        var noAplicados: [String] = []
        let modoElemento = elemento.modo.flatMap(ModoGeneracion.init(rawValue:))
        let modo = modoElemento == nil || modoElemento == .desconocido ? receta.modo : modoElemento!
        if [.txt2music, .cover, .instrumental, .acompanamiento].contains(modo), modosMusicaDisponibles.contains(modo) {
            if modoMusica != modo { elegirModoMusica(modo) }
        } else {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modo-musica"))
        }
        if let id = receta.modelo?.id, modelosMusica.contains(where: { $0.id == id }) {
            if modeloMusicaId != id { elegirModeloMusica(id) }
        } else if receta.modelo != nil {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modelo-musica"))
        }
        entradaAudioMusica = recuperar("audio", de: receta, pedidas: plantillaMusica?.entradasRequeridas,
                                       audio: true, faltan: &noAplicados)
        self.prompt = PlanEstudio.sanear(prompt ?? receta.prompt ?? "")
        self.letra = PlanEstudio.sanear(letra ?? "")
        let p = receta.parametros
        if let v = p.duracion, v > 0 { duracionMusica = v }
        if let v = p.pasos, v > 0 { pasosMusica = v }
        if let v = p.bpm, v > 0 { bpmMusica = v }
        if let v = p.compas, !v.isEmpty { compasMusica = v }
        if let v = p.idioma, !v.isEmpty { idiomaMusica = v }
        if let v = p.tonalidad, !v.isEmpty { tonalidadMusica = v }
        if modoMusica == .acompanamiento { acompanamiento = AjustesAcompanamiento(p) }
        if let s = p.seed { semillaMusica = s; semillaMusicaFija = true }
        avisoReceta = Self.avisoReceta(fecha: elemento.fechaTexto, noAplicados: noAplicados)
    }

    private func aplicarAudio(elemento: ElementoGaleria, receta: RecetaGenerar, prompt: String?) {
        modalidad = .audio
        if [.txt2audio, .audio2audio].contains(receta.modo), modosAudioDisponibles.contains(receta.modo) {
            elegirModoAudio(receta.modo)
        }
        if let id = receta.modelo?.id, modelosAudio.contains(where: { $0.id == id }) {
            elegirModeloAudio(id)
        }
        var noAplicados: [String] = []
        entradaAudioAudio = recuperar("audio", de: receta, pedidas: plantillaAudio?.entradasRequeridas,
                                      audio: true, faltan: &noAplicados)
        self.prompt = PlanEstudio.sanear(prompt ?? receta.prompt ?? "")
        if let duracion = receta.parametros.duracion { duracionAudio = max(1, min(120, duracion)) }
        if let pasos = receta.parametros.pasos { pasosAudio = max(1, min(30, pasos)) }
        if let denoise = receta.parametros.denoise { denoiseAudio = max(0.05, min(1, denoise)) }
        if let semilla = receta.parametros.seed { semillaAudio = semilla; semillaAudioFija = true }
        avisoReceta = Self.avisoReceta(fecha: elemento.fechaTexto, noAplicados: noAplicados)
    }

    private func aplicarVoz(elemento: ElementoGaleria, receta: RecetaGenerar, prompt: String?,
                            textos: TextosGeneracion?, en almacenVoz: AlmacenEstudioVoz) {
        modalidad = .voz
        var noAplicados: [String] = []
        if let modo = Self.modoVozGaleria(elemento: elemento, receta: receta) {
            almacenVoz.elegir(modo: modo)
            if almacenVoz.modo != modo { noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modo-voz", modo)) }
        } else {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modo-voz-identificado"))
        }
        if let id = receta.plantilla?.id, almacenVoz.plantillas.contains(where: { $0.id == id }) {
            almacenVoz.elegir(plantilla: id)
        } else if receta.plantilla != nil {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.plantilla-voz"))
        }
        if let id = receta.modelo?.id, almacenVoz.modelos.contains(where: { $0.id == id }) {
            almacenVoz.elegir(modelo: id)
        } else if receta.modelo != nil {
            noAplicados.append(TextosZona02a.t("estudio.galeria.no-aplicado.modelo-voz"))
        }
        noAplicados.append(contentsOf: restaurarAudios(receta, en: almacenVoz))
        almacenVoz.prompt = PlanVoz.sanear(prompt ?? receta.prompt ?? "")
        let plantillaVoz = almacenVoz.plantilla
        almacenVoz.textoReferencia = plantillaVoz?.requiereTextoReferencia == true
            ? PlanVoz.sanear(textos?.textoReferencia ?? "") : ""
        almacenVoz.instrucciones = plantillaVoz?.admiteInstrucciones == true
            ? PlanVoz.sanear(textos?.instrucciones ?? "") : ""
        let p = receta.parametros
        // El idioma va antes: con las voces del Mac decide cuáles se pueden elegir.
        if let v = p.idioma { almacenVoz.poner(v, parametro: "idioma") }
        if let v = p.voz { almacenVoz.poner(v, parametro: "voz") }
        if let v = p.velocidad { almacenVoz.poner(v, parametro: "velocidad") }
        if let v = p.temperatura { almacenVoz.poner(v, parametro: "temperatura") }
        if let v = p.ajusteLongitud { almacenVoz.poner(v, parametro: "ajuste_longitud") }
        if let s = p.seed { almacenVoz.semilla = s; almacenVoz.semillaFija = true }
        avisoReceta = Self.avisoReceta(fecha: elemento.fechaTexto, noAplicados: noAplicados)
    }

    private func aplicarSFX(elemento: ElementoGaleria, receta: RecetaGenerar, prompt: String?) {
        modalidad = .sfx
        if receta.modo == .txt2sfx { modoSFX = .txt2sfx }
        if let id = receta.modelo?.id, modelosSFX.contains(where: { $0.id == id }) {
            modeloSFXId = id
        }
        self.prompt = PlanEstudio.sanear(prompt ?? receta.prompt ?? "")
        if let duracion = receta.parametros.duracion { duracionSFX = max(1, min(120, duracion)) }
        if let pasos = receta.parametros.pasos { pasosSFX = max(1, min(30, pasos)) }
        if let semilla = receta.parametros.seed { semillaSFX = semilla; semillaSFXFija = true }
        avisoReceta = Self.avisoReceta(fecha: elemento.fechaTexto, noAplicados: [])
    }

    static func modoVozGaleria(elemento: ElementoGaleria, receta: RecetaGenerar) -> String? {
        if let modo = elemento.modo?.lowercased() {
            switch modo {
            case "tts": return "tts"
            case "stt", "stt_stream": return "stt"
            case "realtime": return "realtime"
            case "clonacion", "clone": return "clonacion"
            case "conversion", "convert": return "conversion"
            default: break
            }
        }
        return switch receta.modo {
        case .tts: "tts"
        case .stt, .sttStream: "stt"
        case .realtime: "realtime"
        case .clone: "clonacion"
        case .convert: "conversion"
        default: nil
        }
    }

    private func aplicar3D(elemento: ElementoGaleria) {
        modalidad = .tresD
        avisoReceta = TextosZona02a.t("estudio.galeria.restaurando-3d")
        Task { @MainActor [weak self] in
            let almacen3D = AlmacenEstudio3D.compartido
            await almacen3D.cargar()
            let error = elemento.modo == EntradaPiezas.modo ? await almacen3D.abrirPiezas(jobId: elemento.jobId)
                : almacen3D.aplicarRecetaDeGaleria(jobId: elemento.jobId)
            if let error {
                self?.avisoReceta = TextosZona02a.t("estudio.galeria.restaurar-3d-error", String(describing: error))
            } else {
                self?.avisoReceta = TextosZona02a.t("estudio.galeria.receta-3d-cargada", elemento.fechaTexto)
            }
        }
    }

    private func restaurarLoRAs(_ recetas: [LoRAGenerar], video: Bool) -> [String] {
        if video {
            for lora in lorasVideo { quitarLoRAVideo(lora.id) }
        } else {
            for lora in loras { quitarLoRA(lora.id) }
        }
        var noAplicadas: [String] = []
        let disponibles = video ? lorasVideoDisponibles : lorasDisponibles
        for receta in recetas {
            guard let recurso = disponibles.first(where: {
                $0.id == receta.id && Self.coincide($0.sha256, receta.sha256)
            }) else {
                noAplicadas.append(TextosZona02a.t("estudio.galeria.no-aplicado.lora-revision"))
                continue
            }
            if video {
                anadirLoRAVideo(recurso)
                guard lorasVideo.contains(where: { $0.id == recurso.id }) else {
                    noAplicadas.append(TextosZona02a.t("estudio.galeria.no-aplicado.lora-incompatible"))
                    continue
                }
                pesoLoRAVideo(recurso.id, receta.pesoModelo, clip: receta.pesoClip)
            } else {
                anadirLoRA(recurso)
                guard loras.contains(where: { $0.id == recurso.id }) else {
                    noAplicadas.append(TextosZona02a.t("estudio.galeria.no-aplicado.lora-incompatible"))
                    continue
                }
                pesoLoRA(recurso.id, modelo: receta.pesoModelo, clip: receta.pesoClip)
            }
        }
        return noAplicadas
    }

    private static func coincide(_ instalada: String?, _ pedida: String?) -> Bool {
        guard let pedida, !pedida.isEmpty else { return true }
        return instalada?.caseInsensitiveCompare(pedida) == .orderedSame
    }

    static func avisoReceta(fecha: String, noAplicados: [String]) -> String {
        var aviso = TextosZona02a.t("estudio.receta.cargada", fecha)
        if !noAplicados.isEmpty {
            aviso += TextosZona02a.t("estudio.receta.no-restaurado", noAplicados.joined(separator: ", "))
        }
        return aviso
    }
}
