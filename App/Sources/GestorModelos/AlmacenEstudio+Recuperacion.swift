//
//  AlmacenEstudio+Recuperacion.swift — recuperación tras fallo
//
//  Instantánea del borrador y del trabajo en curso del Estudio, guardada en el
//  almacén de Brida con escritura atómica, para sobrevivir a una terminación
//  forzada. Al reabrir, lo que quedó a medias vuelve solo a su sitio, sin preguntar.
//  Nada se relanza: si una creación seguía en marcha, se vuelve a mirar cómo va.
//

import Foundation
import GestorModelosCore

extension AlmacenEstudio {
    // MARK: - Instantánea en disco

    /// Guarda la instantánea del estado actual como archivo; se llama tras cada
    /// cambio de borrador. Se omite en modo captura: las muestras de captura no
    /// sobreviven a apagar la app ni pueden tocar los datos de la persona.
    func programarSnapshotRecuperacion() {
        guard !ArgumentosCaptura.esCaptura, !suprimirSnapshot else { return }
        let n = numeradorSnapshot + 1
        numeradorSnapshot = n
        tareaSnapshot?.cancel()
        tareaSnapshot = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, numeradorSnapshot == n else { return }
            self.guardarSnapshotAhora()
        }
    }

    /// Escribe la instantánea del estado actual o retira el archivo si no hay nada
    /// que conservar. Silenciosa: no interrumpe la UI. En modo seguro no toca nada:
    /// la instantánea que hay vuelve al salir de ese modo.
    func guardarSnapshotAhora() {
        guard !modoSeguroActivo else { return }
        guard let snapshot = snapshotActual() else {
            // Voz y 3D no se restauran desde este almacén. Retira una instantánea
            // anterior para que no reaparezca un borrador de otra modalidad.
            almacenRecuperacion.descartar()
            return
        }
        guard snapshot.tieneContenido else {
            almacenRecuperacion.descartar()
            return
        }
        almacenRecuperacion.guardar(snapshot)
    }

    /// Instantánea del estado actual; `nil` si la modalidad activa no se persiste
    /// (Voz y 3D tienen su propio estado; aquí no se tocan).
    func snapshotActual(ahora: Date = Date()) -> SnapshotRecuperacionEstudio? {
        let trabajoSnap: TrabajoRecuperacion? = trabajo.map {
            TrabajoRecuperacion(jobId: $0.jobId, modalidad: $0.modalidad.rawValue, estado: $0.estado.rawValue, paso: $0.paso,
                                hechos: $0.hechos, total: $0.total, cancelable: $0.cancelable)
        }
        switch modalidad {
        case .imagen:
            return SnapshotRecuperacionEstudio(
                modalidad: "imagen",
                imagen: SnapshotImagen(
                    modo: modoImagen.rawValue, prompt: prompt, negativo: negativo,
                    modeloId: modeloId,
                    parametros: ParametrosRecuperacion(
                        ancho: parametros.ancho, alto: parametros.alto, pasos: parametros.pasos,
                        pasosAlto: parametros.pasosAlto, cfg: parametros.cfg, guia: parametros.guia,
                        sampler: parametros.sampler, scheduler: parametros.scheduler,
                        denoise: parametros.denoise, factor: parametros.factor,
                        metodo: parametros.metodo, escalaFinal: parametros.escalaFinal,
                        fotogramas: parametros.fotogramas, redactar: parametros.redactar),
                    semillaFija: semillaFija, semilla: semilla,
                    loras: loras.map { LoRARecuperacion(id: $0.id, nombre: $0.nombre, peso: $0.peso, pesoClip: $0.pesoClip) },
                    entrada: entradaImagen.map { EntradaRecuperacion(ruta: $0.ruta, nombre: $0.nombre, bytes: $0.bytes, mime: $0.mime) }),
                trabajo: trabajoSnap, registradoEn: ahora)
        case .video:
            return SnapshotRecuperacionEstudio(
                modalidad: "video",
                video: SnapshotVideo(
                    modo: modoVideo.rawValue, prompt: prompt,
                    parametros: ParametrosRecuperacion(
                        ancho: parametrosVideo.ancho, alto: parametrosVideo.alto, pasos: parametrosVideo.pasos,
                        pasosAlto: parametrosVideo.pasosAlto, cfg: parametrosVideo.cfg, guia: parametrosVideo.guia,
                        sampler: parametrosVideo.sampler, scheduler: parametrosVideo.scheduler,
                        denoise: parametrosVideo.denoise, factor: parametrosVideo.factor,
                        metodo: parametrosVideo.metodo, escalaFinal: parametrosVideo.escalaFinal,
                        fotogramas: parametrosVideo.fotogramas),
                    modeloId: modeloVideoId,
                    loras: lorasVideo.map { LoRARecuperacion(id: $0.id, nombre: $0.nombre, peso: $0.peso, pesoClip: $0.pesoClip) },
                    entrada: entradaVideo.map(Self.entradaRecuperable),
                    entradaFinal: entradaVideoFinal.map(Self.entradaRecuperable)),
                trabajo: trabajoSnap, registradoEn: ahora)
        case .musica:
            return SnapshotRecuperacionEstudio(
                modalidad: "musica",
                musica: SnapshotMusica(
                    modo: modoMusica.rawValue, prompt: prompt, letra: letra,
                    modeloId: modeloMusicaId, duracion: duracionMusica, pasos: pasosMusica,
                    bpm: bpmMusica, compas: compasMusica, idioma: idiomaMusica,
                    tonalidad: tonalidadMusica, semillaFija: semillaMusicaFija, semilla: semillaMusica,
                    entradaAudio: entradaAudioMusica.map { EntradaRecuperacion(ruta: $0.ruta, nombre: $0.nombre, bytes: $0.bytes, mime: $0.mime) },
                    acompanamiento: acompanamiento),
                trabajo: trabajoSnap, registradoEn: ahora)
        case .audio:
            return SnapshotRecuperacionEstudio(
                modalidad: "audio",
                audio: SnapshotAudio(
                    modo: modoAudio.rawValue, prompt: prompt, modeloId: modeloAudioId,
                    duracion: duracionAudio, pasos: pasosAudio, denoise: denoiseAudio,
                    semillaFija: semillaAudioFija, semilla: semillaAudio,
                    entradaAudio: entradaAudioAudio.map { EntradaRecuperacion(ruta: $0.ruta, nombre: $0.nombre, bytes: $0.bytes, mime: $0.mime) }),
                trabajo: trabajoSnap, registradoEn: ahora)
        case .sfx:
            return SnapshotRecuperacionEstudio(
                modalidad: "sfx",
                sfx: SnapshotSFX(
                    modo: modoSFX.rawValue, prompt: prompt, modeloId: modeloSFXId,
                    duracion: duracionSFX, pasos: pasosSFX,
                    semillaFija: semillaSFXFija, semilla: semillaSFX),
                trabajo: trabajoSnap, registradoEn: ahora)
        default:
            return nil
        }
    }

    // MARK: - Restauración

    /// Devuelve a su sitio lo que quedó a medias. `pedida` es la pestaña que alguien ha pedido abrir: esa manda, y lo
    /// recuperado espera en la suya. Lo que ya se haya escrito no se toca. En modo seguro no lee nada.
    func prepararRecuperacion(pedida: ModalidadEstudio? = nil) {
        guard !recuperacionIniciada, !ArgumentosCaptura.esCaptura, !modoSeguroActivo else { return }
        recuperacionIniciada = true
        guard let snapshot = almacenRecuperacion.cargar() else { return }
        guard snapshot.tieneContenido, let suya = ModalidadEstudio(rawValue: snapshot.modalidad) else {
            almacenRecuperacion.descartar()
            return
        }
        almacenRecuperacion.registrar(
            tipo: LineaRegistroRecuperacion.recuperado,
            modalidad: snapshot.modalidad,
            jobId: snapshot.trabajo?.jobId,
            detalle: snapshot.resumirParaRegistro())
        // Lo que se ve lo ha escrito alguien ahora: ni la cola ni la instantánea lo tenían.
        let escritoAhora = !prompt.isEmpty && ModalidadCola(modalidad).map { !prompt.hasPrefix(colaEstudio.borrador($0).resumen) || colaEstudio.borrador($0).resumen.isEmpty } ?? true
        guard !escritoAhora else {
            conservarEnHistorial(snapshot, suya)
            return
        }
        recuperarBorrador(de: snapshot)
        if let pedida, pedida != suya { modalidad = pedida }
    }

    /// El cuadro ya tiene otro texto: el de antes queda en el Historial, de donde se recupera con un clic.
    private func conservarEnHistorial(_ snapshot: SnapshotRecuperacionEstudio, _ suya: ModalidadEstudio) {
        let texto = snapshot.imagen?.prompt ?? snapshot.video?.prompt ?? snapshot.musica?.prompt ?? snapshot.sfx?.prompt ?? snapshot.audio?.prompt ?? ""
        guard !texto.isEmpty, texto != prompt else { return }
        estilos.registrarHistorial(EntradaHistorialEstudio(modalidad: suya, prompt: texto, negativo: snapshot.imagen?.negativo ?? ""))
    }

    /// Restauración del borrador y el trabajo; nunca inicia trabajos.
    private func recuperarBorrador(de snapshot: SnapshotRecuperacionEstudio) {
        suprimirSnapshot = true
        defer { suprimirSnapshot = false }
        modalidad = ModalidadEstudio(rawValue: snapshot.modalidad) ?? .imagen
        switch snapshot.modalidad {
        case "imagen":
            guard let imagen = snapshot.imagen else { return }
            modoImagen = ModoGeneracion(rawValue: imagen.modo) ?? modoImagen
            prompt = imagen.prompt
            negativo = imagen.negativo
            modeloId = imagen.modeloId
            parametros = ParametrosFormulario(
                ancho: imagen.parametros.ancho, alto: imagen.parametros.alto, pasos: imagen.parametros.pasos,
                pasosAlto: imagen.parametros.pasosAlto, cfg: imagen.parametros.cfg, guia: imagen.parametros.guia,
                sampler: imagen.parametros.sampler, scheduler: imagen.parametros.scheduler,
                denoise: imagen.parametros.denoise, factor: imagen.parametros.factor,
                metodo: imagen.parametros.metodo, escalaFinal: imagen.parametros.escalaFinal,
                fotogramas: imagen.parametros.fotogramas, redactar: imagen.parametros.redactar ?? true)
            semillaFija = imagen.semillaFija
            semilla = imagen.semilla
            loras = imagen.loras.map { LoRAEnPila(id: $0.id, nombre: $0.nombre, familia: nil, base: nil, sha256: nil, plantillas: [], bytes: nil, compatibleCon: [], motivoCompatibilidad: nil, verificado: nil, peso: $0.peso, pesoClip: $0.pesoClip) }
            entradaImagen = Self.entradaValidada(imagen.entrada)
        case "video":
            guard let video = snapshot.video else { return }
            modoVideo = ModoGeneracion(rawValue: video.modo) ?? .txt2vid
            prompt = video.prompt
            modeloVideoId = video.modeloId
            parametrosVideo = ParametrosFormulario(
                ancho: video.parametros.ancho, alto: video.parametros.alto, pasos: video.parametros.pasos,
                pasosAlto: video.parametros.pasosAlto, cfg: video.parametros.cfg, guia: video.parametros.guia,
                sampler: video.parametros.sampler, scheduler: video.parametros.scheduler,
                denoise: video.parametros.denoise, factor: video.parametros.factor,
                metodo: video.parametros.metodo, escalaFinal: video.parametros.escalaFinal,
                fotogramas: video.parametros.fotogramas)
            lorasVideo = video.loras.map { LoRAEnPila(id: $0.id, nombre: $0.nombre, familia: nil, base: nil, sha256: nil, plantillas: [], bytes: nil, compatibleCon: [], motivoCompatibilidad: nil, verificado: nil, peso: $0.peso, pesoClip: $0.pesoClip) }
            entradaVideo = Self.entradaValidada(video.entrada)
            entradaVideoFinal = Self.entradaValidada(video.entradaFinal)
        case "musica":
            guard let musica = snapshot.musica else { return }
            modoMusica = ModoGeneracion(rawValue: musica.modo) ?? .txt2music
            prompt = musica.prompt
            letra = musica.letra
            modeloMusicaId = musica.modeloId
            duracionMusica = musica.duracion
            pasosMusica = musica.pasos
            bpmMusica = musica.bpm
            compasMusica = musica.compas
            idiomaMusica = musica.idioma
            tonalidadMusica = musica.tonalidad
            acompanamiento = musica.acompanamiento ?? AjustesAcompanamiento()
            semillaMusicaFija = musica.semillaFija
            semillaMusica = musica.semilla
            entradaAudioMusica = Self.entradaValidada(musica.entradaAudio)
        case "audio":
            guard let audio = snapshot.audio else { return }
            modoAudio = ModoGeneracion(rawValue: audio.modo) ?? .txt2audio
            prompt = audio.prompt
            modeloAudioId = audio.modeloId
            duracionAudio = audio.duracion
            pasosAudio = audio.pasos
            denoiseAudio = audio.denoise
            semillaAudioFija = audio.semillaFija
            semillaAudio = audio.semilla
            entradaAudioAudio = Self.entradaValidada(audio.entradaAudio)
        case "sfx":
            guard let sfx = snapshot.sfx else { return }
            modoSFX = ModoGeneracion(rawValue: sfx.modo) ?? .txt2sfx
            prompt = sfx.prompt
            modeloSFXId = sfx.modeloId
            duracionSFX = sfx.duracion
            pasosSFX = sfx.pasos
            semillaSFXFija = sfx.semillaFija
            semillaSFX = sfx.semilla
        default:
            return
        }
        // Lo que ya había acabado está en la Galería o en la cola: volver a ponerlo aquí sería un resultado sin archivo.
        if let t = snapshot.trabajo, !t.terminado {
            trabajo = TrabajoEstudio(
                jobId: t.jobId, estado: EstadoTrabajo(rawValue: t.estado) ?? .ejecutando,
                paso: t.paso, hechos: t.hechos, total: t.total,
                vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                error: nil, cancelable: t.cancelable,
                modalidad: t.modalidad.flatMap(ModalidadEstudio.init(rawValue:)) ?? modalidad)
        }
    }

    private static func entradaRecuperable(_ entrada: EntradaImagenEstudio) -> EntradaRecuperacion {
        EntradaRecuperacion(ruta: entrada.ruta, nombre: entrada.nombre, bytes: entrada.bytes,
                            mime: entrada.mime, origen: entrada.origen)
    }

    /// `nil` si la ruta no existe: un archivo borrado o reubicado no se resucita.
    private static func entradaValidada(_ entrada: EntradaRecuperacion?) -> EntradaImagenEstudio? {
        guard let entrada, FileManager.default.fileExists(atPath: entrada.ruta) else { return nil }
        let asunto = entrada.nombre.isEmpty ? URL(fileURLWithPath: entrada.ruta).lastPathComponent : entrada.nombre
        return EntradaImagenEstudio(id: "recuperada-\(asunto)", ruta: entrada.ruta,
                                    nombre: entrada.nombre, bytes: entrada.bytes,
                                    mime: entrada.mime, desdeGaleria: false, origen: entrada.origen)
    }
}
