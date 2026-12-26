//
//  AlmacenEstudio+Estilos.swift — aplicación de estilos por modalidad, negativos
//  preestablecidos, relaciones de aspecto, semilla e historial
//

import Foundation
import GestorModelosCore

extension AlmacenEstudio {
    /// Prompt final que se envía al backend al generar en `modalidad`:
    /// combina el prompt redactado con el estilo activo (si existe) y lo sanea.
    func promptEfectivo(para modalidad: ModalidadEstudio, base: String? = nil) -> String {
        // Si hay un texto preparado para enviar y el prompt no cambió, viaja ese.
        let redactado = base ?? textoPromptPreparado(para: modalidad) ?? prompt
        if let estilo = estilos.estiloActivo(para: modalidad) {
            return estilo.aplicarAlPrompt(redactado)
        }
        return PlanEstudio.sanear(redactado)
    }

    /// Relación de aspecto actual inferida de `(ancho, alto)` en Imagen o Vídeo.
    func relacionAspectoActual(para modalidad: ModalidadEstudio) -> RelacionAspectoEstudio? {
        switch modalidad {
        case .imagen:
            return RelacionAspectoEstudio.detectar(ancho: parametros.ancho, alto: parametros.alto)
        case .video:
            return RelacionAspectoEstudio.detectar(ancho: parametrosVideo.ancho, alto: parametrosVideo.alto)
        case .voz, .musica, .sfx, .audio, .texto, .tresD:
            return nil
        }
    }

    /// Aplica una relación de aspecto preestablecida recalculando `ancho × alto`
    /// dentro de los límites y múltiplos de la plantilla activa.
    func aplicarRelacionAspecto(_ aspecto: RelacionAspectoEstudio, en modalidad: ModalidadEstudio) {
        switch modalidad {
        case .imagen:
            let dims = aspecto.dimensiones(para: plantilla, esVideo: false)
            parametros.ancho = dims.ancho
            parametros.alto = dims.alto
        case .video:
            let dims = aspecto.dimensiones(para: plantillaVideo, esVideo: true)
            parametrosVideo.ancho = dims.ancho
            parametrosVideo.alto = dims.alto
        case .voz, .musica, .sfx, .audio, .texto, .tresD:
            break
        }
    }

    /// Alterna un bloque preestablecido de prompt negativo en Imagen o Vídeo.
    /// Si la plantilla activa no admite negativo, no inyecta nada y avisa.
    func alternarNegativoPreestablecido(_ preestablecido: NegativoPreestablecidoEstudio,
                                        en modalidad: ModalidadEstudio) {
        let admite: Bool
        switch modalidad {
        case .imagen: admite = plantilla?.admiteNegativo ?? false
        case .video: admite = plantillaVideo?.admiteNegativo ?? false
        case .voz, .musica, .sfx, .audio, .texto, .tresD: admite = false
        }
        guard admite else {
            avisoReceta = TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.001", String(describing: (preestablecido.titulo)))
            return
        }
        negativo = preestablecido.alternar(en: negativo)
    }

    /// Selecciona o quita el estilo activo para `modalidad` y aplica de inmediato
    /// su relación de aspecto, su prompt negativo (si la plantilla lo admite) y
    /// su política de semilla.
    func aplicarEstilo(_ id: UUID?, para modalidad: ModalidadEstudio) {
        conVuelta(encadenado: true) { ponerEstilo(id, para: modalidad) }
    }

    private func ponerEstilo(_ id: UUID?, para modalidad: ModalidadEstudio) {
        estilos.seleccionarEstilo(id: id, para: modalidad)
        guard let id, let estilo = estilos.estilo(id: id), estilo.modalidad == modalidad else {
            return
        }
        var notas: [String] = []
        if let aspecto = estilo.relacionAspecto, modalidad == .imagen || modalidad == .video {
            let plantillaActiva = modalidad == .imagen ? plantilla : plantillaVideo
            let admiteTamano = plantillaActiva == nil
                || (plantillaActiva?.parametros["ancho"] != nil && plantillaActiva?.parametros["alto"] != nil)
            if admiteTamano {
                aplicarRelacionAspecto(aspecto, en: modalidad)
                notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.014", String(describing: (aspecto.etiqueta))))
            } else {
                notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.002", String(describing: (aspecto.etiqueta))))
            }
        }
        if !estilo.negativo.isEmpty, modalidad == .imagen || modalidad == .video {
            let admite = modalidad == .imagen
                ? (plantilla?.admiteNegativo ?? false)
                : (plantillaVideo?.admiteNegativo ?? false)
            if admite {
                negativo = NegativoPreestablecidoEstudio.combinar(negativo, con: estilo.negativo)
                notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.015"))
            } else {
                notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.003"))
            }
        }
        switch estilo.modoSemilla {
        case .conservar:
            break
        case .aleatoria:
            bloquearSemilla(false, en: modalidad)
            notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.010"))
        case .fija:
            if let s = estilo.semilla {
                fijarSemilla(s, en: modalidad)
                notas.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.011", String(describing: (s))))
            }
        }
        if !notas.isEmpty {
            avisoReceta = TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.004", String(describing: (estilo.nombre)), String(describing: (notas.joined(separator: ", "))))
        }
    }

    /// Bloquea o pasa a aleatoria la semilla de `modalidad`.
    func bloquearSemilla(_ bloquear: Bool, en modalidad: ModalidadEstudio) {
        switch modalidad {
        case .imagen, .video:
            if bloquear, semilla == 0 {
                semilla = Int.random(in: 1..<Int(UInt32.max))
            }
            semillaFija = bloquear
        case .musica:
            if bloquear, semillaMusica == 0 {
                semillaMusica = Int.random(in: 1..<Int(UInt32.max))
            }
            semillaMusicaFija = bloquear
        case .audio:
            if bloquear, semillaAudio == 0 {
                semillaAudio = Int.random(in: 1..<Int(UInt32.max))
            }
            semillaAudioFija = bloquear
        case .sfx:
            if bloquear, semillaSFX == 0 { semillaSFX = Int.random(in: 1..<Int(UInt32.max)) }
            semillaSFXFija = bloquear
        case .voz, .texto, .tresD:
            break
        }
    }

    /// Fija un número concreto de semilla y la deja bloqueada.
    func fijarSemilla(_ valor: Int, en modalidad: ModalidadEstudio) {
        let acotada = min(Int(UInt32.max), max(0, valor))
        switch modalidad {
        case .imagen, .video:
            semilla = acotada
            semillaFija = true
        case .musica:
            semillaMusica = acotada
            semillaMusicaFija = true
        case .audio:
            semillaAudio = acotada
            semillaAudioFija = true
        case .sfx:
            semillaSFX = acotada
            semillaSFXFija = true
        case .voz, .texto, .tresD:
            break
        }
    }

    /// Genera una nueva semilla distinta de la anterior. Conserva el bloqueo si
    /// ya estaba fija, o la bloquea con el nuevo valor para que pueda repetirse.
    func aleatorizarSemilla(en modalidad: ModalidadEstudio) {
        func distinta(de actual: Int) -> Int {
            var candidata = Int.random(in: 0..<Int(UInt32.max))
            if candidata == actual {
                candidata = (actual + 1) % Int(UInt32.max)
            }
            return candidata
        }
        switch modalidad {
        case .imagen, .video:
            semilla = distinta(de: semilla)
            semillaFija = true
        case .musica:
            semillaMusica = distinta(de: semillaMusica)
            semillaMusicaFija = true
        case .audio:
            semillaAudio = distinta(de: semillaAudio)
            semillaAudioFija = true
        case .sfx:
            semillaSFX = distinta(de: semillaSFX)
            semillaSFXFija = true
        case .voz, .texto, .tresD:
            break
        }
    }

    /// Registra la generación enviada en el historial (límite 50 entradas).
    func registrarHistorialGeneracion(modalidad: ModalidadEstudio, semillaEnviada: Int?, jobId: String? = nil) {
        let estilo = estilos.estiloActivo(para: modalidad)
        let entrada: EntradaHistorialEstudio
        switch modalidad {
        case .imagen:
            entrada = EntradaHistorialEstudio(
                modalidad: .imagen,
                prompt: prompt,
                negativo: plantilla?.admiteNegativo == true ? negativo : "",
                estiloId: estilo?.id,
                estiloNombre: estilo?.nombre,
                relacionAspecto: relacionAspectoActual(para: .imagen),
                ancho: parametros.ancho,
                alto: parametros.alto,
                semilla: semillaFija ? semilla : semillaEnviada,
                semillaBloqueada: semillaFija,
                modeloId: modelo?.id,
                jobId: jobId
            )
        case .video:
            entrada = EntradaHistorialEstudio(
                modalidad: .video,
                prompt: prompt,
                negativo: plantillaVideo?.admiteNegativo == true ? negativo : "",
                estiloId: estilo?.id,
                estiloNombre: estilo?.nombre,
                relacionAspecto: relacionAspectoActual(para: .video),
                ancho: parametrosVideo.ancho,
                alto: parametrosVideo.alto,
                semilla: semillaFija ? semilla : semillaEnviada,
                semillaBloqueada: semillaFija,
                modeloId: modeloVideo?.id,
                jobId: jobId
            )
        case .musica:
            entrada = EntradaHistorialEstudio(
                modalidad: .musica,
                prompt: prompt,
                negativo: "",
                estiloId: estilo?.id,
                estiloNombre: estilo?.nombre,
                relacionAspecto: nil,
                ancho: nil,
                alto: nil,
                semilla: semillaMusicaFija ? semillaMusica : semillaEnviada,
                semillaBloqueada: semillaMusicaFija,
                modeloId: modeloMusica?.id,
                jobId: jobId
            )
        case .audio:
            entrada = EntradaHistorialEstudio(
                modalidad: .audio,
                prompt: prompt,
                negativo: "",
                estiloId: estilo?.id,
                estiloNombre: estilo?.nombre,
                relacionAspecto: nil,
                ancho: nil,
                alto: nil,
                semilla: semillaAudioFija ? semillaAudio : semillaEnviada,
                semillaBloqueada: semillaAudioFija,
                modeloId: modeloAudio?.id,
                jobId: jobId
            )
        case .sfx:
            entrada = EntradaHistorialEstudio(
                modalidad: .sfx,
                prompt: prompt,
                negativo: "",
                estiloId: estilo?.id,
                estiloNombre: estilo?.nombre,
                relacionAspecto: nil,
                ancho: nil,
                alto: nil,
                semilla: semillaSFXFija ? semillaSFX : semillaEnviada,
                semillaBloqueada: semillaSFXFija,
                modeloId: modeloSFX?.id,
                jobId: jobId
            )
        case .voz, .texto, .tresD:
            return
        }
        estilos.registrarHistorial(entrada)
    }

    /// Recupera prompt, estilo, negativo, relación de aspecto y semilla desde el historial.
    func recuperarDelHistorial(_ entrada: EntradaHistorialEstudio,
                               voz: AlmacenEstudioVoz? = nil,
                               tresD: AlmacenEstudio3D? = nil) {
        conVuelta(voz: entrada.modalidad == .voz ? voz : nil) { cargarDelHistorial(entrada, voz: voz, tresD: tresD) }
    }

    private func cargarDelHistorial(_ entrada: EntradaHistorialEstudio, voz: AlmacenEstudioVoz?, tresD: AlmacenEstudio3D?) {
        modalidad = entrada.modalidad
        var detalles: [String] = []
        var avisos: [String] = []

        switch entrada.modalidad {
        case .imagen:
            prompt = entrada.prompt
            if let estiloId = entrada.estiloId {
                if estilos.estilo(id: estiloId) != nil {
                    estilos.seleccionarEstilo(id: estiloId, para: .imagen)
                    detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.020"))
                } else {
                    estilos.seleccionarEstilo(id: nil, para: .imagen)
                    avisos.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.005", String(describing: (entrada.estiloNombre ?? TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.018")))))
                }
            } else {
                estilos.seleccionarEstilo(id: nil, para: .imagen)
            }
            if !entrada.negativo.isEmpty {
                if plantilla?.admiteNegativo ?? true {
                    negativo = entrada.negativo
                    detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.016"))
                } else {
                    negativo = ""
                    avisos.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.006"))
                }
            } else {
                negativo = ""
            }
            if let aspecto = entrada.relacionAspecto {
                aplicarRelacionAspecto(aspecto, en: .imagen)
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.012", String(describing: (aspecto.etiqueta))))
            } else if let a = entrada.ancho, let h = entrada.alto {
                let reglas = plantilla?.parametros ?? [:]
                parametros.ancho = PlanEstudio.ajustarEntero(a, reglas["ancho"])
                parametros.alto = PlanEstudio.ajustarEntero(h, reglas["alto"])
                detalles.append("\(parametros.ancho)×\(parametros.alto)")
            }
            if entrada.semillaBloqueada, let s = entrada.semilla {
                semilla = s
                semillaFija = true
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.011", String(describing: (s))))
            } else {
                if let s = entrada.semilla { semilla = s }
                semillaFija = false
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.010"))
            }

        case .video:
            prompt = entrada.prompt
            if let estiloId = entrada.estiloId {
                if estilos.estilo(id: estiloId) != nil {
                    estilos.seleccionarEstilo(id: estiloId, para: .video)
                    detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.021"))
                } else {
                    estilos.seleccionarEstilo(id: nil, para: .video)
                    avisos.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.013", String(describing: (entrada.estiloNombre ?? TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.019")))))
                }
            } else {
                estilos.seleccionarEstilo(id: nil, para: .video)
            }
            if !entrada.negativo.isEmpty {
                if plantillaVideo?.admiteNegativo ?? true {
                    negativo = entrada.negativo
                    detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.017"))
                } else {
                    negativo = ""
                    avisos.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.007"))
                }
            } else {
                negativo = ""
            }
            if let aspecto = entrada.relacionAspecto {
                aplicarRelacionAspecto(aspecto, en: .video)
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.012", String(describing: (aspecto.etiqueta))))
            } else if let a = entrada.ancho, let h = entrada.alto {
                let reglas = plantillaVideo?.parametros ?? [:]
                parametrosVideo.ancho = PlanEstudio.ajustarEntero(a, reglas["ancho"])
                parametrosVideo.alto = PlanEstudio.ajustarEntero(h, reglas["alto"])
                detalles.append("\(parametrosVideo.ancho)×\(parametrosVideo.alto)")
            }
            if entrada.semillaBloqueada, let s = entrada.semilla {
                semilla = s
                semillaFija = true
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.011", String(describing: (s))))
            } else {
                if let s = entrada.semilla { semilla = s }
                semillaFija = false
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.010"))
            }

        case .musica:
            prompt = entrada.prompt
            if let estiloId = entrada.estiloId, estilos.estilo(id: estiloId) != nil {
                estilos.seleccionarEstilo(id: estiloId, para: .musica)
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.022"))
            } else {
                estilos.seleccionarEstilo(id: nil, para: .musica)
            }
            if entrada.semillaBloqueada, let s = entrada.semilla {
                semillaMusica = s
                semillaMusicaFija = true
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.011", String(describing: (s))))
            } else {
                if let s = entrada.semilla { semillaMusica = s }
                semillaMusicaFija = false
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.010"))
            }

        case .sfx:
            prompt = entrada.prompt
            modeloSFXId = entrada.modeloId ?? ""
            if let estiloId = entrada.estiloId, estilos.estilo(id: estiloId) != nil {
                estilos.seleccionarEstilo(id: estiloId, para: .sfx)
                detalles.append(TextosZona02a.t("estudio.receta.estilo"))
            } else {
                estilos.seleccionarEstilo(id: nil, para: .sfx)
            }
            if entrada.semillaBloqueada, let s = entrada.semilla {
                semillaSFX = s
                semillaSFXFija = true
                detalles.append(TextosZona02e.t("app.almacen-estudio-estilos.semilla", s))
            } else {
                if let s = entrada.semilla { semillaSFX = s }
                semillaSFXFija = false
                detalles.append(TextosZona02e.t("app.almacen-estudio-estilos.semilla-aleatoria"))
            }

        case .audio:
            prompt = entrada.prompt
            if let estiloId = entrada.estiloId, estilos.estilo(id: estiloId) != nil {
                estilos.seleccionarEstilo(id: estiloId, para: .audio)
                detalles.append(TextosZona02a.t("estudio.receta.estilo"))
            } else {
                estilos.seleccionarEstilo(id: nil, para: .audio)
            }
            if entrada.semillaBloqueada, let s = entrada.semilla {
                semillaAudio = s
                semillaAudioFija = true
                detalles.append(TextosZona02e.t("app.almacen-estudio-estilos.semilla", s))
            } else {
                if let s = entrada.semilla { semillaAudio = s }
                semillaAudioFija = false
                detalles.append(TextosZona02e.t("app.almacen-estudio-estilos.semilla-aleatoria"))
            }

        case .voz:
            if let voz {
                voz.recuperarDelHistorial(entrada, estilos: estilos)
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.008"))
            }

        case .texto:
            break

        case .tresD:
            if let tresD {
                tresD.recuperarDelHistorial(entrada, estilos: estilos)
                detalles.append(TextosZona02a.t("zona02a.estudioalmacenestudioestilosswif.009"))
            }
        }

        var mensaje = TextosZona02a.t("estudio.recuperado.historial")
        if !detalles.isEmpty { mensaje += TextosZona02a.t("estudio.recuperado.detalles", detalles.joined(separator: ", ")) }
        if !avisos.isEmpty { mensaje += TextosZona02a.t("estudio.recuperado.aviso", avisos.joined(separator: "; ")) }
        avisoReceta = mensaje + "."
    }
}

// MARK: - Integración en Voz y 3D

extension AlmacenEstudioVoz {
    func aplicarEstilo(_ id: UUID?, estilos: AlmacenEstilosEstudio) {
        estilos.seleccionarEstilo(id: id, para: .voz)
        guard let id, let estilo = estilos.estilo(id: id), estilo.modalidad == .voz else { return }
        if plantilla?.admiteInstrucciones == true, !estilo.modificadorPrompt.isEmpty {
            instrucciones = String(estilo.modificadorPrompt.prefix(PlanVoz.maxInstrucciones))
        }
        switch estilo.modoSemilla {
        case .conservar: break
        case .aleatoria: semillaFija = false
        case .fija:
            if let s = estilo.semilla { semilla = s; semillaFija = true }
        }
    }

    func registrarHistorial(estilos: AlmacenEstilosEstudio) {
        let estilo = estilos.estiloActivo(para: .voz)
        let entrada = EntradaHistorialEstudio(
            modalidad: .voz,
            prompt: prompt,
            negativo: "",
            estiloId: estilo?.id,
            estiloNombre: estilo?.nombre,
            semilla: semillaFija ? semilla : nil,
            semillaBloqueada: semillaFija,
            modeloId: modelo?.id
        )
        estilos.registrarHistorial(entrada)
    }

    func recuperarDelHistorial(_ entrada: EntradaHistorialEstudio, estilos: AlmacenEstilosEstudio) {
        prompt = entrada.prompt
        if let estiloId = entrada.estiloId, let estilo = estilos.estilo(id: estiloId) {
            estilos.seleccionarEstilo(id: estiloId, para: .voz)
            if plantilla?.admiteInstrucciones == true, !estilo.modificadorPrompt.isEmpty {
                instrucciones = String(estilo.modificadorPrompt.prefix(PlanVoz.maxInstrucciones))
            }
        } else {
            estilos.seleccionarEstilo(id: nil, para: .voz)
        }
        if entrada.semillaBloqueada, let s = entrada.semilla {
            semilla = s
            semillaFija = true
        } else {
            if let s = entrada.semilla { semilla = s }
            semillaFija = false
        }
    }
}

extension AlmacenEstudio3D {
    func aplicarEstilo(_ id: UUID?, estilos: AlmacenEstilosEstudio) {
        estilos.seleccionarEstilo(id: id, para: .tresD)
        guard let id, let estilo = estilos.estilo(id: id), estilo.modalidad == .tresD else { return }
        if !estilo.modificadorPrompt.isEmpty,
           let identificador = Plan3D.identificadorPreajuste(estilo.modificadorPrompt) {
            usar(preajuste: identificador)
        }
        switch estilo.modoSemilla {
        case .conservar: break
        case .aleatoria: semillaFija = false
        case .fija:
            if let s = estilo.semilla { semilla = s; semillaFija = true }
        }
    }

    func registrarHistorial(estilos: AlmacenEstilosEstudio) {
        let estilo = estilos.estiloActivo(para: .tresD)
        let entrada = EntradaHistorialEstudio(
            modalidad: .tresD,
            prompt: preajuste,
            negativo: "",
            estiloId: estilo?.id,
            estiloNombre: estilo?.nombre,
            semilla: semillaFija ? semilla : nil,
            semillaBloqueada: semillaFija,
            modeloId: plantilla?.id
        )
        estilos.registrarHistorial(entrada)
    }

    func recuperarDelHistorial(_ entrada: EntradaHistorialEstudio, estilos: AlmacenEstilosEstudio) {
        if let estiloId = entrada.estiloId, estilos.estilo(id: estiloId) != nil {
            aplicarEstilo(estiloId, estilos: estilos)
        } else {
            estilos.seleccionarEstilo(id: nil, para: .tresD)
        }
        if let identificador = Plan3D.identificadorPreajuste(entrada.prompt) {
            usar(preajuste: identificador)
        }
        if entrada.semillaBloqueada, let s = entrada.semilla {
            semilla = s
            semillaFija = true
        } else {
            if let s = entrada.semilla { semilla = s }
            semillaFija = false
        }
    }
}
