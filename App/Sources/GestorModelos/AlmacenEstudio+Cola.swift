//
//  AlmacenEstudio+Cola.swift — snapshots y despacho serial `generar` y
//  `trabajo`.
//

import AppKit
import Foundation
import GestorModelosCore

@MainActor
extension AlmacenEstudio {
    private enum ErrorEjecucionCola: Error {
        case modalidadNoAdmitida
        case formularioIncompleto
        case archivoNoDisponible
        case identidadCambiada

        /// Qué ha pasado, para quien pidió la creación.
        var causa: String {
            switch self {
            case .modalidadNoAdmitida, .formularioIncompleto: TextosZona02c.t("estudio.fallo.falta-algo")
            case .archivoNoDisponible: TextosZona02c.t("estudio.fallo.sin-archivo")
            case .identidadCambiada: TextosZona02c.t("estudio.fallo.modelo-cambiado")
            }
        }
    }

    private struct RecetaResueltaCola {
        let modelo: RecursoGenerar?
        let plantilla: PlantillaRecursoGenerar
        let contenido: ContenidoBorrador
        let entrada: EntradaGenerar
    }

    // MARK: Apertura y edición de cola

    /// Carga una sola vez. La persistencia ya deja suspendida cualquier cola recuperada.
    func cargarColaEstudio() {
        guard !colaEstudioCargada else { return }
        let resultado = repositorioColaEstudio.cargar()
        colaEstudio = resultado.cola
        avisoCargaColaEstudio = resultado.aviso
        colaEstudioCargada = true
        if resultado.aviso == nil, let modo = ModalidadCola(modalidad) {
            aplicarBorradorCola(colaEstudio.borrador(modo))
        }
    }

    /// Vuelve a leer el archivo de forma indivisible en el actor principal. No inicia la cola.
    /// Si el archivo sigue dañado, el repositorio conserva su copia y devuelve el aviso de nuevo.
    @discardableResult
    func recargarColaEstudio() -> Bool {
        guard idElementoActivoCola == nil, !enviando else {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.001")
            return false
        }
        cancelarGuardadosCola()
        colaEstudioCargada = false
        avisoCargaColaEstudio = nil
        errorColaEstudio = nil
        cargarColaEstudio()
        return avisoCargaColaEstudio == nil
    }

    /// «Generar» congela el formulario y lo guarda antes de permitir el primer
    /// `generar`.
    func encolarGeneracionEstudio(lote: Int = 1) async {
        if !colaEstudioCargada { cargarColaEstudio() }
        guard let modo = ModalidadCola(modalidad) else {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.002")
            return
        }
        let motivo: String?
        switch modo {
        case .imagen: motivo = motivoBloqueo
        case .video: motivo = motivoBloqueoVideo
        case .musica: motivo = motivoBloqueoMusica
        case .sfx: motivo = motivoBloqueoSFX
        }
        guard motivo == nil else {
            errorEnvio = motivo
            return
        }
        fallos[modalidad] = nil
        do {
            // El formulario se congela al pulsar; la máscara, que puede tardar, se añade después.
            let mascara = mascaraPorGuardar()
            var borrador = try contenidoFormulario()
            var congelado = try contenidoParaEnviar(borrador)
            if let mascara {
                let entrada = try await entradaMascara(mascara)
                borrador.nucleo.entradas.append(entrada)
                congelado.nucleo.entradas.append(entrada)
            }
            try colaEstudio.actualizarBorrador(borrador)
            var nueva = colaEstudio
            try nueva.encolar(congelado, lote: lote)
            try repositorioColaEstudio.guardar(nueva)
            colaEstudio = nueva
            errorColaEstudio = nil
            errorEnvio = nil
            await despacharSiguienteElementoCola()
        } catch let error as ErrorColaEstudio {
            errorEnvio = error.localizedDescription
        } catch let error as ErrorEjecucionCola {
            errorEnvio = error.causa
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.003")
            errorEnvio = errorColaEstudio
        }
    }

    /// «Hacer esta ahora»: pone ese pendiente el primero y lo despacha aunque la cola esté en pausa.
    /// La pausa no se toca: si estaba en marcha, sigue en marcha; si estaba en pausa, sigue en pausa.
    func hacerElementoColaEstudioAhora(_ id: UUID) async {
        if !colaEstudioCargada { cargarColaEstudio() }
        guard avisoCargaColaEstudio == nil, errorColaEstudio == nil,
              let elemento = colaEstudio.elemento(id), elemento.estado == .pendiente else { return }
        do {
            var nueva = colaEstudio
            try nueva.moverAlFrente(id)
            try repositorioColaEstudio.guardar(nueva)
            colaEstudio = nueva
            elementoUrgenteCola = id
            errorColaEstudio = nil
            await despacharSiguienteElementoCola()
        } catch let error as ErrorColaEstudio {
            errorColaEstudio = error.localizedDescription
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.003")
        }
    }

    func reordenarElementoColaEstudio(_ id: UUID, aIndicePendiente indice: Int) throws {
        var nueva = colaEstudio
        try nueva.reordenar(id, aIndicePendiente: indice)
        try repositorioColaEstudio.guardar(nueva)
        colaEstudio = nueva
        errorColaEstudio = nil
    }

    func retirarTerminadosDeColaEstudio() throws {
        var nueva = colaEstudio
        nueva.retirarTerminados()
        try repositorioColaEstudio.guardar(nueva)
        colaEstudio = nueva
        errorColaEstudio = nil
    }

    /// Una revisión completada vuelve a la cola como elemento pendiente; la revalidación
    /// `componentes` vuelve a ejecutarse antes de `generar` y nunca se confirma una descarga desde
    /// este método.
    func reintentarElementoRevisadoColaEstudio(_ id: UUID) async throws {
        guard colaEstudio.elemento(id)?.estado == .requiereRevision else {
            throw ErrorColaEstudio.transicionInvalida
        }
        try colaEstudio.marcar(id, estado: .pendiente, motivo: nil)
        try repositorioColaEstudio.guardar(colaEstudio)
        errorColaEstudio = nil
        await despacharSiguienteElementoCola()
    }

    /// Persiste un intento explícito nuevo y deja que el despachador serial decida si puede iniciarlo.
    /// Si ya hay una copia del mismo intento esperando o en marcha, devuelve esa y no encola otra.
    @discardableResult
    func reencolarElementoColaEstudio(_ id: UUID) async throws -> UUID {
        guard let original = colaEstudio.elemento(id) else {
            throw ErrorColaEstudio.elementoNoEncontrado
        }
        guard original.estado == .aplazado || original.estado == .fallido else {
            throw ErrorColaEstudio.elementoNoReencolable
        }
        if let copia = colaEstudio.elementos.first(where: {
            !$0.estado.esTerminal && $0.grupo == original.grupo
                && $0.indiceEnGrupo == original.indiceEnGrupo && $0.contenido == original.contenido
        }) {
            return copia.id
        }
        var nueva = colaEstudio
        let nuevo = try nueva.reencolar(id)
        try repositorioColaEstudio.guardar(nueva)
        colaEstudio = nueva
        errorColaEstudio = nil
        await despacharSiguienteElementoCola()
        return nuevo.id
    }

    /// Gestiona el resultado efímero de una sola fila. El trabajo que se ve en el lienzo solo cambia si es ese mismo.
    func gestionarEfimeraElementoColaEstudio(
        _ id: UUID, accion: AccionGeneracionEfimera, confirmacion humana: ConfirmacionHumana
    ) async throws {
        guard gestionEfimeraId == nil else { throw ErrorColaEstudio.gestionEfimeraEnCurso }
        do {
            guard let elemento = colaEstudio.elemento(id) else { throw ErrorColaEstudio.elementoNoEncontrado }
            guard let resultado = resultadosColaEstudio[id] else {
                throw ErrorColaEstudio.resultadoEfimeroNoDisponible
            }
            guard elemento.jobId == resultado.jobId else {
                throw ErrorColaEstudio.identidadResultadoEfimeroInvalida
            }
            guard !resultado.guardada, !resultado.descartada else {
                throw ErrorColaEstudio.resultadoEfimeroYaGestionado
            }
            guard resultado.efimero, resultado.estado == .completado,
                  !resultado.salidas.isEmpty, let huella = resultado.efimeraHuella, !huella.isEmpty else {
                throw ErrorColaEstudio.resultadoEfimeroNoDisponible
            }
            guard humana.autoriza(accion: accion.verboFirmable, huella: huella) else {
                throw ErrorColaEstudio.confirmacionEfimeraInvalida
            }
            gestionEfimeraId = resultado.jobId
            defer { gestionEfimeraId = nil }

            let estado = try await ejecutarGestionEfimera(accion, de: resultado, confirmacion: humana)
            guard estado.jobId == nil || estado.jobId == resultado.jobId else {
                throw ErrorColaEstudio.identidadResultadoEfimeroInvalida
            }
            var actualizado = resultado
            actualizado.efimero = estado.efimero || resultado.efimero
            actualizado.guardada = estado.guardada != nil
            actualizado.descartada = estado.descartada != nil
            actualizado.efimeraHuella = estado.efimeraHuella ?? resultado.efimeraHuella
            if estado.descartada != nil {
                actualizado.vistaPrevia = nil
                actualizado.salidas = []
            }
            resultadosColaEstudio[id] = actualizado
            if trabajo?.jobId == actualizado.jobId { trabajo = actualizado }
            reflejarGestion(accion, de: actualizado.jobId)
            if trabajo?.jobId == actualizado.jobId { errorGestionEfimera = nil }
        } catch {
            // Quien lo pide enseña el fallo; el pie, solo si es de lo que tiene delante.
            if let trabajo, trabajo.jobId == resultadosColaEstudio[id]?.jobId { errorGestionEfimera = ErrorLegible.causa(error) }
            throw error
        }
    }

    /// Deja de iniciar elementos pendientes. El trabajo que ya tiene jobId continúa.
    func suspenderColaEstudio() {
        colaEstudio.suspender()
        guardarColaAhora()
    }

    /// Al reanudar, consulta todo jobId persistido. Una petición interrumpida antes de guardar su id
    /// requiere revisión y jamás se reenvía automáticamente.
    func reanudarColaEstudio() async {
        if !colaEstudioCargada { cargarColaEstudio() }
        guard avisoCargaColaEstudio == nil else { return }
        colaEstudio.reanudar()
        guard guardarColaAhora() else {
            colaEstudio.suspender()
            return
        }
        guard colaEstudio.activos.first != nil else {
            idElementoActivoCola = nil
            await despacharSiguienteElementoCola()
            return
        }
        await conciliarActivoColaEstudio()
    }

    /// Al volver a abrir Brida, mira cómo va lo que quedó en marcha. No pide nada nuevo: lo que esperaba sigue esperando.
    func retomarColaEstudio() async {
        guard colaEstudioCargada, avisoCargaColaEstudio == nil, !modoSeguroActivo, idElementoActivoCola == nil, !enviando else { return }
        await conciliarActivoColaEstudio()
        if colaEstudio.colaSuspendida, colaEstudio.pendientes.isEmpty, colaEstudio.activos.count <= 1 {
            colaEstudio.reanudar()
            _ = guardarColaAhora()
        }
    }

    private func conciliarActivoColaEstudio() async {
        guard let activo = colaEstudio.activos.first else { return }
        idElementoActivoCola = activo.id
        guard let jobId = activo.jobId, !jobId.isEmpty else {
            if activo.estado == .enviando {
                try? colaEstudio.marcar(
                    activo.id, estado: .requiereRevision,
                    motivo: TextosZona02a.t("zona02a.almacenestudiocolaswift.004")
                )
                idElementoActivoCola = nil
                _ = guardarColaAhora()
            }
            await despacharSiguienteElementoCola()
            return
        }
        do {
            let estado = try await cliente.estadoGenerar(jobId: jobId)
            prepararTrabajoRecuperado(estado, elemento: activo)
            aplicar(estado)
            if trabajo?.terminado == true {
                await finalizarTrabajoColaSiCorresponde(jobId: jobId)
            } else {
                observar(jobId)
            }
        } catch {
            try? colaEstudio.marcar(
                activo.id, estado: .requiereRevision,
                motivo: TextosZona02a.t("zona02a.almacenestudiocolaswift.005")
            )
            idElementoActivoCola = nil
            _ = guardarColaAhora()
            await despacharSiguienteElementoCola()
        }
    }

    /// Punto común para probar y reconciliar un estado de `trabajo` ya
    /// recibido.
    func procesarEstadoTrabajoCola(_ estado: EstadoGenerar) async {
        aplicar(estado)
        if let id = idElementoActivoCola,
           let jobId = colaEstudio.elemento(id)?.jobId,
           trabajo?.jobId == jobId, trabajo?.terminado == true {
            await finalizarTrabajoColaSiCorresponde(jobId: jobId)
        }
    }

    func cancelarElementoColaEstudio(_ id: UUID) async {
        do {
            let accion = try colaEstudio.cancelar(id)
            switch accion {
            case .cancelado:
                if idElementoActivoCola == id { idElementoActivoCola = nil }
                if elementoUrgenteCola == id { elementoUrgenteCola = nil }
                resultadosColaEstudio[id] = nil
                guard guardarColaAhora() else { return }
                await despacharSiguienteElementoCola()
            case .solicitarAlMotor(let jobId):
                idElementoActivoCola = id
                guard guardarColaAhora() else { return }
                guard let jobId, !jobId.isEmpty else { return }
                trabajo?.estado = .cancelando
                let estado = try await cliente.cancelarGenerar(jobId: jobId)
                aplicar(estado)
                if trabajo?.terminado == true {
                    await finalizarTrabajoColaSiCorresponde(jobId: jobId)
                }
            }
        } catch let error as ErrorColaEstudio {
            errorColaEstudio = error.localizedDescription
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.006")
        }
    }

    /// Prueba las escrituras diferidas y permite al ciclo de vida de la app vaciar el debounce.
    func persistirColaEstudioAhora() async throws {
        cancelarGuardadosCola()
        await guardarBorradorVisibleCola()
        try repositorioColaEstudio.guardar(colaEstudio)
        errorColaEstudio = nil
    }

    private func cancelarGuardadosCola() {
        tareaGuardadoCola?.cancel()
        tareaGuardadoCola = nil
        tareaGuardadoEstadoCola?.cancel()
        tareaGuardadoEstadoCola = nil
    }

    func programarGuardadoBorradorCola() {
        guard colaEstudioCargada, !aplicandoBorradorCola else { return }
        tareaGuardadoCola?.cancel()
        tareaGuardadoCola = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            await self.guardarBorradorVisibleCola()
            guard !Task.isCancelled else { return }
            _ = self.guardarColaAhora()
            self.tareaGuardadoCola = nil
        }
    }

    func cambiarBorradorCola(de anterior: ModalidadEstudio, a nueva: ModalidadEstudio) {
        guard colaEstudioCargada, !aplicandoBorradorCola,
              ModalidadCola(anterior) != nil else { return }
        do {
            try colaEstudio.actualizarBorrador(contenidoFormulario(para: anterior))
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.007")
        }
        _ = guardarColaAhora()
        if let mascara = mascaraPorGuardar(para: anterior) { completarBorrador(con: mascara) }
        if let modoNuevo = ModalidadCola(nueva) {
            let pintada = mascara
            aplicarBorradorCola(colaEstudio.borrador(modoNuevo))
            // La que sigue en memoria conserva su historial, y puede que aún no haya llegado al borrador.
            if modoNuevo == .imagen, !pintada.estaVacia { mascara = pintada }
        }
    }

    /// Devuelve a cada modalidad que no está a la vista el borrador que tenía.
    func reponerBorradores(_ borradores: [ContenidoBorrador]) {
        guard colaEstudioCargada else { return }
        // Una máscara a medio dibujar sería la de la receta.
        tareaMascaraCola?.cancel()
        do {
            for borrador in borradores { try colaEstudio.actualizarBorrador(borrador) }
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.007")
        }
        _ = guardarColaAhora()
    }

    /// La máscara del borrador que se deja atrás llega cuando termina de dibujarse.
    private func completarBorrador(con mascara: MascaraPorGuardar) {
        tareaMascaraCola?.cancel()
        tareaMascaraCola = Task { [weak self] in
            guard let self else { return }
            do {
                let entrada = try await self.entradaMascara(mascara)
                var borrador = self.colaEstudio.borradorImagen
                guard !borrador.nucleo.entradas.contains(where: { $0.rol == entrada.rol }) else { return }
                borrador.nucleo.entradas.append(entrada)
                try self.colaEstudio.actualizarBorrador(.imagen(borrador))
                _ = self.guardarColaAhora()
            } catch is CancellationError {
                return
            } catch {
                self.errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.007")
            }
        }
    }

    private func guardarBorradorVisibleCola() async {
        guard ModalidadCola(modalidad) != nil else { return }
        do {
            let mascara = mascaraPorGuardar()
            var contenido = try contenidoFormulario()
            if let mascara { contenido.nucleo.entradas.append(try await entradaMascara(mascara)) }
            // Si algo cambió mientras se dibujaba, lo guarda la tarea que ese cambio programó.
            try Task.checkCancellation()
            try colaEstudio.actualizarBorrador(contenido)
        } catch is CancellationError {
            return
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.019")
        }
    }

    private func guardarColaAhora() -> Bool {
        do {
            try repositorioColaEstudio.guardar(colaEstudio)
            errorColaEstudio = nil
            return true
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.008")
            return false
        }
    }

    private func aplicarBorradorCola(_ contenido: ContenidoBorrador) {
        aplicandoBorradorCola = true
        defer { aplicandoBorradorCola = false }
        let nucleo = contenido.nucleo
        switch contenido {
        case .imagen(let borrador):
            modoImagen = nucleo.modo
            modeloId = nucleo.modelo?.id ?? modeloDeEntrada
            parametros = formulario(nucleo.parametros, defecto: ParametrosFormulario(ancho: 1024, alto: 1024, pasos: 20))
            prompt = borrador.prompt
            negativo = borrador.negativo
            semillaFija = nucleo.semillaFija
            semilla = nucleo.parametros.seed ?? 0
            loras = restaurarLoRAs(nucleo.loras)
            entradaImagen = restaurarEntrada(nucleo.entradas.first { $0.rol == "imagen" }, audio: false)
            mascara = MascaraEstudio(base: restaurarEntrada(nucleo.entradas.first { $0.rol == "mascara" }, audio: false)?.ruta)
        case .video(let borrador):
            modoVideo = nucleo.modo
            modeloVideoId = nucleo.modelo?.id ?? ""
            parametrosVideo = formulario(nucleo.parametros, defecto: ParametrosFormulario(ancho: 832, alto: 480, pasos: 20))
            prompt = borrador.prompt
            negativo = borrador.negativo
            semillaFija = nucleo.semillaFija
            semilla = nucleo.parametros.seed ?? 0
            lorasVideo = restaurarLoRAs(nucleo.loras)
            entradaVideo = restaurarEntrada(nucleo.entradas.first { $0.rol == RolFotogramaVideo.inicial.rawValue }, audio: false)
            entradaVideoFinal = restaurarEntrada(nucleo.entradas.first { $0.rol == RolFotogramaVideo.final.rawValue }, audio: false)
            if case .video(let vigente) = colaEstudio.borrador(.video) {
                componentesElegidos = Dictionary(uniqueKeysWithValues: (vigente.nucleo.componentes.map(componentesEnPares) ?? []).map { ($0.0, $0.1) })
            }
        case .musica(let borrador):
            modoMusica = nucleo.modo
            modeloMusicaId = nucleo.modelo?.id ?? ""
            pasosMusica = nucleo.parametros.pasos ?? 30
            duracionMusica = nucleo.parametros.duracion ?? 30
            bpmMusica = nucleo.parametros.bpm ?? 120
            compasMusica = nucleo.parametros.compas ?? "4"
            idiomaMusica = nucleo.parametros.idioma ?? "es"
            instrumentalMusica = nucleo.parametros.instrumental ?? "no"
            acompanamiento = AjustesAcompanamiento(nucleo.parametros)
            tonalidadMusica = nucleo.parametros.tonalidad ?? TextosZona02a.t("zona02a.almacenestudiocolaswift.020")
            semillaMusicaFija = nucleo.semillaFija
            semillaMusica = nucleo.parametros.seed ?? 0
            prompt = borrador.descripcion
            letra = borrador.letra
            entradaAudioMusica = restaurarEntrada(nucleo.entradas.first { $0.rol == "audio" }, audio: true)
        case .sfx(let borrador):
            modoSFX = nucleo.modo
            modeloSFXId = nucleo.modelo?.id ?? ""
            pasosSFX = nucleo.parametros.pasos ?? 8
            duracionSFX = nucleo.parametros.duracion ?? 6
            semillaSFXFija = nucleo.semillaFija
            semillaSFX = nucleo.parametros.seed ?? 0
            prompt = borrador.prompt
        }
    }

    private func formulario(_ p: ParametrosGeneracion, defecto: ParametrosFormulario) -> ParametrosFormulario {
        ParametrosFormulario(
            ancho: p.ancho ?? defecto.ancho, alto: p.alto ?? defecto.alto,
            pasos: p.pasos ?? defecto.pasos, pasosAlto: p.pasosAlto ?? defecto.pasosAlto,
            cfg: p.cfg, guia: p.guia, sampler: p.sampler, scheduler: p.scheduler,
            denoise: p.denoise ?? defecto.denoise, factor: p.factor ?? defecto.factor,
            metodo: p.metodo ?? defecto.metodo, escalaFinal: p.escalaFinal ?? defecto.escalaFinal,
            fotogramas: p.fotogramas ?? defecto.fotogramas,
            redactar: p.redactar ?? defecto.redactar
        )
    }

    private func restaurarLoRAs(_ loras: [LoRAGenerar]) -> [LoRAEnPila] {
        loras.map { lora in
            let recurso = recursos?.recursos.first { $0.id == lora.id }
            return LoRAEnPila(
                id: lora.id, nombre: recurso?.nombre ?? lora.id,
                familia: recurso?.familia ?? lora.baseModel, base: recurso?.base,
                sha256: lora.sha256, plantillas: recurso?.plantillas ?? [], bytes: recurso?.bytes,
                compatibleCon: recurso?.compatibleCon.map(\.modelo) ?? [], palabras: recurso?.palabras ?? [],
                activo: true, pesoRecomendado: recurso?.pesoRecomendado,
                pesoClipRecomendado: recurso?.pesoClipRecomendado, aceleradora: recurso?.aceleradora,
                pasosSugeridos: recurso?.pasosSugeridos, cfgSugerido: recurso?.cfgSugerido,
                peso: lora.pesoModelo ?? 1, pesoClip: lora.pesoClip ?? 1
            )
        }
    }

    func restaurarEntrada(_ archivo: EntradaArchivoEstudio?, audio: Bool) -> EntradaImagenEstudio? {
        guard let archivo, case .disponible(let url) = archivo.resolver(raizResultados: raizGaleria) else { return nil }
        guard let manejador = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? manejador.close() }
        guard let datos = try? manejador.read(upToCount: 16),
              let mime = audio ? FirmaImagenEntrada.mimeAudio(datos) : FirmaImagenEntrada.mime(datos),
              let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (atributos[.size] as? NSNumber)?.intValue else { return nil }
        return EntradaImagenEstudio(id: UUID().uuidString, ruta: url.path, nombre: url.lastPathComponent,
                                    bytes: bytes, mime: mime, desdeGaleria: true, origen: archivo.origen)
    }

    private func componentesEnPares(_ c: ComponentesGenerar) -> [(String, String)] {
        [
            ("codificador", c.codificador?.id), ("vae", c.vae?.id),
            ("vae_video", c.vaeVideo?.id), ("vae_audio", c.vaeAudio?.id),
            ("modelo_bajo", c.modeloBajo?.id), ("codificador_audio", c.codificadorAudio?.id)
        ].compactMap { clave, valor in valor.map { (clave, $0) } }
    }

    // MARK: Snapshots

    /// El formulario tal como está, salvo la máscara: esa la da `mascaraPorGuardar`.
    private func contenidoFormulario(para modalidadFormulario: ModalidadEstudio? = nil) throws -> ContenidoBorrador {
        guard let modo = ModalidadCola(modalidadFormulario ?? modalidad) else {
            throw ErrorEjecucionCola.modalidadNoAdmitida
        }
        switch modo {
        case .imagen:
            let plantillaB20 = plantilla.map { PlantillaGenerar(id: $0.id, version: $0.version) }
            var entradas: [EntradaArchivoEstudio] = []
            if let entradaImagen {
                entradas.append(try referencia(entradaImagen, rol: "imagen"))
            }
            let nucleo = NucleoBorrador(
                modo: modoImagen, modelo: identidad(modelo), plantilla: plantillaB20,
                parametros: parametrosCompletos(parametros, seed: semillaFija ? semilla : nil),
                semillaFija: semillaFija, loras: convertirLoRAs(loras), componentes: nil,
                entradas: entradas, efimero: !guardarSiempreAutomaticamente
            )
            return .imagen(BorradorImagen(nucleo: nucleo, prompt: prompt, negativo: negativo))
        case .video:
            let plantillaB20 = plantillaVideo.map { PlantillaGenerar(id: $0.id, version: $0.version) }
            var entradas: [EntradaArchivoEstudio] = []
            if let entradaVideo { entradas.append(try referencia(entradaVideo, rol: RolFotogramaVideo.inicial.rawValue)) }
            if let entradaVideoFinal { entradas.append(try referencia(entradaVideoFinal, rol: RolFotogramaVideo.final.rawValue)) }
            let nucleo = NucleoBorrador(
                modo: modoVideo, modelo: identidad(modeloVideo), plantilla: plantillaB20,
                parametros: parametrosCompletos(parametrosVideo, seed: semillaFija ? semilla : nil),
                semillaFija: semillaFija, loras: convertirLoRAs(lorasVideo), componentes: componentesGenerar,
                entradas: entradas, efimero: !guardarSiempreAutomaticamente
            )
            return .video(BorradorVideo(nucleo: nucleo, prompt: prompt, negativo: negativo))
        case .musica:
            let plantillaB20 = plantillaMusica.map { PlantillaGenerar(id: $0.id, version: $0.version) }
            var entradas: [EntradaArchivoEstudio] = []
            if let entradaAudioMusica { entradas.append(try referencia(entradaAudioMusica, rol: "audio")) }
            let componenteAudio: ComponentesGenerar? = componentesMusica()
            let nucleo = NucleoBorrador(
                modo: modoMusica, modelo: identidad(modeloMusica), plantilla: plantillaB20,
                parametros: parametrosMusica(), semillaFija: semillaMusicaFija, loras: [], componentes: componenteAudio,
                entradas: entradas, efimero: !guardarSiempreAutomaticamente
            )
            return .musica(BorradorMusica(nucleo: nucleo, descripcion: prompt, letra: letra))
        case .sfx:
            let plantillaB20 = plantillaSFX.map { PlantillaGenerar(id: $0.id, version: $0.version) }
            let parametros = ParametrosGeneracion(
                pasos: pasosSFX, seed: semillaSFXFija ? semillaSFX : nil, lote: 1, duracion: duracionSFX)
            let nucleo = NucleoBorrador(
                modo: .txt2sfx, modelo: identidad(modeloSFX), plantilla: plantillaB20,
                parametros: parametros, semillaFija: semillaSFXFija, loras: [],
                componentes: componentesSFX(), entradas: [], efimero: !guardarSiempreAutomaticamente)
            return .sfx(BorradorSFX(nucleo: nucleo, prompt: prompt))
        }
    }

    private func contenidoParaEnviar(_ borrador: ContenidoBorrador) throws -> ContenidoBorrador {
        var nucleo = borrador.nucleo
        if case .video = borrador {
            // El borrador conserva los dos fotogramas; al enviar solo van los que declara la plantilla.
            let declarados = plantillaVideo?.entradasRequeridas ?? []
            nucleo.entradas = nucleo.entradas.filter { declarados.contains($0.rol) }
        }
        let urls = try nucleo.entradas.map { entrada -> EntradaImagenGenerar in
            guard case .disponible(let url) = entrada.resolver(raizResultados: raizGaleria) else {
                throw ErrorEjecucionCola.archivoNoDisponible
            }
            return EntradaImagenGenerar(rol: entrada.rol, ruta: url.path, origenJobId: entrada.origen?.jobId)
        }
        let solicitud: EntradaGenerar
        switch borrador {
        case .imagen(let b):
            guard let plantilla, let recursos else { throw ErrorEjecucionCola.formularioIncompleto }
            let lorasFormulario = loras
            solicitud = PlanEstudio.entrada(
                modelo: modelo, plantilla: plantilla, prompt: promptEfectivo(para: .imagen), negativo: negativo,
                parametros: parametros, semilla: semillaFija ? semilla : nil, loras: lorasFormulario,
                modo: modoImagen, entradas: urls, aplicaLoRA: recursos.motores[modelo?.motor ?? plantilla.motor]?.aplicaLora ?? false,
                efimero: !guardarSiempreAutomaticamente
            )
            let congelado = nucleoDe(solicitud, semillaFija: semillaFija, entradas: nucleo.entradas)
            return .imagen(BorradorImagen(nucleo: congelado, prompt: solicitud.prompt ?? b.prompt,
                                          negativo: solicitud.negativo ?? b.negativo))
        case .video(let b):
            guard let plantillaVideo, let recursos else { throw ErrorEjecucionCola.formularioIncompleto }
            solicitud = PlanEstudio.entrada(
                modelo: modeloVideo, plantilla: plantillaVideo, prompt: promptEfectivo(para: .video),
                negativo: plantillaVideo.admiteNegativo ? negativo : "", parametros: parametrosVideo,
                semilla: semillaFija ? semilla : nil, loras: lorasVideo, modo: modoVideo, entradas: urls,
                aplicaLoRA: recursos.motores[modeloVideo?.motor ?? plantillaVideo.motor]?.aplicaLora ?? false,
                componentes: componentesGenerar, efimero: !guardarSiempreAutomaticamente
            )
            let congelado = nucleoDe(solicitud, semillaFija: semillaFija, entradas: nucleo.entradas)
            return .video(BorradorVideo(nucleo: congelado, prompt: solicitud.prompt ?? b.prompt,
                                        negativo: solicitud.negativo ?? b.negativo))
        case .musica(let b):
            guard let plantillaMusica, modeloMusica != nil || !plantillaMusica.requiereModelo else {
                throw ErrorEjecucionCola.formularioIncompleto
            }
            solicitud = EntradaGenerar(
                tipo: .musica, modo: modoMusica, motorId: plantillaMusica.motor,
                plantilla: PlantillaGenerar(id: plantillaMusica.id, version: plantillaMusica.version),
                modelo: identidad(modeloMusica), prompt: promptEfectivo(para: .musica), letra: letraMusicaEfectiva,
                parametros: parametrosMusica(), entradas: urls, componentes: componentesMusica(),
                efimero: !guardarSiempreAutomaticamente
            )
            let congelado = nucleoDe(solicitud, semillaFija: semillaMusicaFija, entradas: nucleo.entradas)
            return .musica(BorradorMusica(nucleo: congelado, descripcion: solicitud.prompt ?? b.descripcion,
                                          letra: solicitud.letra ?? b.letra))
        case .sfx(let b):
            guard let plantillaSFX, let modeloSFX else { throw ErrorEjecucionCola.formularioIncompleto }
            let solicitud = EntradaGenerar(
                tipo: .sfx, modo: .txt2sfx, motorId: modeloSFX.motor,
                plantilla: PlantillaGenerar(id: plantillaSFX.id, version: plantillaSFX.version),
                modelo: identidad(modeloSFX), prompt: promptEfectivo(para: .sfx),
                parametros: ParametrosGeneracion(
                    pasos: pasosSFX, seed: semillaSFXFija ? semillaSFX : nil, lote: 1, duracion: duracionSFX),
                entradas: [], componentes: componentesSFX(), efimero: !guardarSiempreAutomaticamente)
            let congelado = nucleoDe(solicitud, semillaFija: semillaSFXFija, entradas: [])
            return .sfx(BorradorSFX(nucleo: congelado, prompt: solicitud.prompt ?? b.prompt))
        }
    }

    private func nucleoDe(_ entrada: EntradaGenerar, semillaFija: Bool,
                          entradas: [EntradaArchivoEstudio]) -> NucleoBorrador {
        NucleoBorrador(
            modo: entrada.modo, modelo: entrada.modelo, plantilla: entrada.plantilla,
            parametros: entrada.parametros, semillaFija: semillaFija, loras: entrada.loras,
            componentes: entrada.componentes, entradas: entradas, efimero: entrada.efimero
        )
    }

    private func identidad(_ recurso: RecursoGenerar?) -> ModeloGenerar? {
        guard let recurso else { return nil }
        if recurso.motor == "mflux" { return ModeloGenerar(id: recurso.id, revision: recurso.revision) }
        return ModeloGenerar(id: recurso.id, sha256: recurso.sha256)
    }

    private func convertirLoRAs(_ loras: [LoRAEnPila]) -> [LoRAGenerar] {
        loras.filter(\.activo).map {
            LoRAGenerar(id: $0.id, sha256: $0.sha256, baseModel: $0.familia,
                        pesoModelo: $0.peso, pesoClip: $0.pesoClip)
        }
    }

    private func parametrosCompletos(_ f: ParametrosFormulario, seed: Int?) -> ParametrosGeneracion {
        ParametrosGeneracion(
            ancho: f.ancho, alto: f.alto, pasos: f.pasos, cfg: f.cfg, guia: f.guia, seed: seed, lote: 1,
            fotogramas: f.fotogramas, denoise: f.denoise, sampler: f.sampler, scheduler: f.scheduler,
            factor: f.factor, metodo: f.metodo, escalaFinal: f.escalaFinal, pasosAlto: f.pasosAlto,
            redactar: f.redactar
        )
    }

    private func componentesMusica() -> ComponentesGenerar? {
        guard plantillaMusica?.componentes?["codificador_audio"] != nil,
              let recursos,
              let candidato = PlanEstudio.candidatosComponente(
                "codificador_audio", plantilla: plantillaMusica!, en: recursos
              ).first else { return nil }
        return ComponentesGenerar(codificadorAudio: ComponenteGenerar(id: candidato.id, sha256: candidato.sha256))
    }

    private func referencia(_ entrada: EntradaImagenEstudio, rol: String) throws -> EntradaArchivoEstudio {
        var archivo = try referencia(URL(fileURLWithPath: entrada.ruta), rol: rol)
        archivo.origen = entrada.origen
        return archivo
    }

    private func referencia(_ url: URL, rol: String) throws -> EntradaArchivoEstudio {
        // Las recetas y lo restaurado guardan la ruta real; la raíz puede llegar por un enlace.
        let raices = [raizGaleria.standardizedFileURL, raizGaleria.resolvingSymlinksInPath().standardizedFileURL]
        let archivo = url.standardizedFileURL
        guard let raiz = raices.first(where: { archivo.path.hasPrefix($0.path + "/") }) else {
            throw ErrorEjecucionCola.archivoNoDisponible
        }
        let ruta = String(archivo.path.dropFirst(raiz.path.count + 1))
        guard ReferenciaArchivoEstudio.esRutaRelativaValida(ruta) else { throw ErrorEjecucionCola.archivoNoDisponible }
        let huella = EntradaArchivoEstudio.sha256(de: archivo)
        guard let referencia = EntradaArchivoEstudio(rol: rol, referencia: .resultado(ruta), huella: huella) else {
            throw ErrorEjecucionCola.archivoNoDisponible
        }
        guard case .disponible = referencia.resolver(raizResultados: raizGaleria) else {
            throw ErrorEjecucionCola.archivoNoDisponible
        }
        return referencia
    }

    /// Sin imagen no hay dónde repintar: la máscara no se guarda.
    private func mascaraPorGuardar(para modalidadFormulario: ModalidadEstudio? = nil) -> MascaraPorGuardar? {
        guard (modalidadFormulario ?? modalidad) == .imagen,
              plantilla?.entradasRequeridas.contains("mascara") == true,
              let entradaImagen, !mascara.estaVacia else { return nil }
        return MascaraPorGuardar(mascara: mascara, imagen: entradaImagen.ruta)
    }

    func guardarMascara(_ pendiente: MascaraPorGuardar) async throws -> URL {
        try await archivoMascara.guardar(pendiente.mascara, para: pendiente.imagen,
                                         en: raizGaleria.appendingPathComponent("entradas", isDirectory: true))
    }

    private func entradaMascara(_ pendiente: MascaraPorGuardar) async throws -> EntradaArchivoEstudio {
        try referencia(await guardarMascara(pendiente), rol: "mascara")
    }

    // MARK: Despacho y revalidación

    private func despacharSiguienteElementoCola() async {
        guard colaEstudioCargada, avisoCargaColaEstudio == nil,
              !colaEstudio.colaSuspendida || elementoUrgenteCola != nil, errorColaEstudio == nil,
              idElementoActivoCola == nil, !enviando,
              let elemento = colaEstudio.siguienteADespachar(forzando: elementoUrgenteCola) else { return }
        if elementoUrgenteCola == elemento.id {
            elementoUrgenteCola = nil
        } else if let urgente = elementoUrgenteCola, colaEstudio.elemento(urgente)?.estado != .pendiente {
            elementoUrgenteCola = nil
        }
        idElementoActivoCola = elemento.id
        var contenido = elemento.contenido
        do {
            try colaEstudio.marcar(elemento.id, estado: .enviando)
            guard guardarColaAhora() else { idElementoActivoCola = nil; return }
        } catch {
            idElementoActivoCola = nil
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.009")
            return
        }
        enviando = true
        defer { enviando = false }
        do {
            let resuelta = try await resolverReceta(contenido)
            contenido = resuelta.contenido
            if resuelta.plantilla.motor == "comfyui", let modelo = resuelta.modelo {
                let b29 = try await cliente.resolverComponentes(
                    modelo: modelo.id, plantilla: PlantillaGenerar(id: resuelta.plantilla.id, version: resuelta.plantilla.version)
                )
                guard b29.estado == .completo, b29.modelo == nil || b29.modelo == modelo.id,
                      b29.exacto != false else {
                    try colaEstudio.marcar(
                        elemento.id, estado: .requiereRevision,
                        motivo: TextosZona02a.t("zona02a.almacenestudiocolaswift.010")
                    )
                    fallos[elemento.modalidad.modalidadEstudio] = FalloCreacion(
                        causa: TextosZona02a.t("zona02a.almacenestudiocolaswift.010"), elemento: elemento.id)
                    idElementoActivoCola = nil
                    _ = guardarColaAhora()
                    return
                }
            }
            guard colaEstudio.elemento(elemento.id)?.estado != .cancelando else {
                try? colaEstudio.marcar(elemento.id, estado: .cancelado,
                                        motivo: TextosZona02a.t("zona02a.almacenestudiocolaswift.011"))
                idElementoActivoCola = nil
                _ = guardarColaAhora()
                await despacharSiguienteElementoCola()
                return
            }
            let respuesta = try await cliente.generar(resuelta.entrada)
            guard let jobId = respuesta.jobId, !jobId.isEmpty else {
                try colaEstudio.marcar(elemento.id, estado: .fallido,
                                       motivo: TextosZona02a.t("zona02a.almacenestudiocolaswift.012"))
                fallos[elemento.modalidad.modalidadEstudio] = FalloCreacion(
                    causa: TextosZona02a.t("zona02a.almacenestudiocolaswift.012"), elemento: elemento.id)
                idElementoActivoCola = nil
                _ = guardarColaAhora()
                return
            }
            let sigueCancelando = colaEstudio.elemento(elemento.id)?.estado == .cancelando
            actualizarJobId(elemento.id, jobId: jobId)
            _ = guardarColaAhora()
            let modalidad = elemento.modalidad.modalidadEstudio
            registrarHistorialGeneracion(
                modalidad: modalidad, semillaEnviada: resuelta.contenido.nucleo.parametros.seed, jobId: jobId
            )
            alRegistrarUso?(resuelta.modelo.flatMap { IdentidadModeloRecomendados.repo(de: $0) }, modalidad.rawValue)
            var nuevo = TrabajoEstudio(
                jobId: jobId, estado: respuesta.estado, paso: TextosZona02a.t("zona02a.almacenestudiocolaswift.013"),
                hechos: respuesta.progreso?.hechos, total: respuesta.progreso?.total,
                vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                error: nil, cancelable: respuesta.cancelable ?? true
            )
            nuevo.efimero = resuelta.entrada.efimero
            nuevo.modalidad = modalidad
            nuevo.pista = pistaAcompanada(por: resuelta.contenido.nucleo)
            trabajo = nuevo
            resultadosColaEstudio[elemento.id] = nuevo
            if sigueCancelando {
                _ = guardarColaAhora()
                let estado = try await cliente.cancelarGenerar(jobId: jobId)
                aplicar(estado)
                if trabajo?.terminado == true { await finalizarTrabajoColaSiCorresponde(jobId: jobId) }
            } else {
                observar(jobId)
            }
        } catch let error as ErrorColaEstudio {
            errorColaEstudio = error.localizedDescription
            try? colaEstudio.marcar(elemento.id, estado: .fallido, motivo: error.localizedDescription)
            fallos[elemento.modalidad.modalidadEstudio] = FalloCreacion(causa: error.localizedDescription, elemento: elemento.id)
            idElementoActivoCola = nil
            _ = guardarColaAhora()
        } catch let error as ErrorEjecucionCola {
            try? colaEstudio.marcar(elemento.id, estado: .requiereRevision, motivo: error.causa)
            fallos[elemento.modalidad.modalidadEstudio] = FalloCreacion(causa: error.causa, elemento: elemento.id)
            idElementoActivoCola = nil
            _ = guardarColaAhora()
        } catch {
            let fallo = FalloCreacion(error, elemento: elemento.id)
            try? colaEstudio.marcar(elemento.id, estado: .fallido, motivo: fallo.causa)
            fallos[elemento.modalidad.modalidadEstudio] = fallo
            idElementoActivoCola = nil
            _ = guardarColaAhora()
        }
        if idElementoActivoCola == nil { await despacharSiguienteElementoCola() }
    }

    private func resolverReceta(_ contenido: ContenidoBorrador) async throws -> RecetaResueltaCola {
        var contenido = contenido
        var nucleo = contenido.nucleo
        guard let referencia = nucleo.plantilla else { throw ErrorEjecucionCola.formularioIncompleto }
        let actuales = try await cliente.recursosGenerar()
        recursos = actuales
        guard let plantilla = actuales.plantillas.first(where: { $0.id == referencia.id && $0.version == referencia.version }) else {
            throw ErrorEjecucionCola.identidadCambiada
        }
        guard plantilla.modo == nucleo.modo, plantilla.tipo == contenido.modalidad.tipo else {
            throw ErrorEjecucionCola.identidadCambiada
        }
        let modeloActual: RecursoGenerar?
        if let identidad = nucleo.modelo {
            guard let encontrado = actuales.recursos.first(where: { $0.id == identidad.id }),
                  encontrado.verificado != false,
                  (encontrado.motor == "mflux"
                    ? encontrado.revision == identidad.revision
                    : encontrado.sha256 == identidad.sha256),
                  encontrado.plantillas.contains(plantilla.referencia) else {
                throw ErrorEjecucionCola.identidadCambiada
            }
            modeloActual = encontrado
        } else {
            guard !plantilla.requiereModelo else { throw ErrorEjecucionCola.identidadCambiada }
            modeloActual = nil
        }
        guard actuales.motores[modeloActual?.motor ?? plantilla.motor]?.instalado != false else {
            throw ErrorEjecucionCola.identidadCambiada
        }
        if !nucleo.semillaFija, nucleo.parametros.seed == nil, plantilla.parametros["seed"] != nil {
            nucleo.parametros = nucleo.parametros.reemplazando(seed: Int.random(in: 0..<Int(UInt32.max)), lote: 1)
            contenido.nucleo = nucleo
            if let id = idElementoActivoCola,
               let indice = colaEstudio.elementos.firstIndex(where: { $0.id == id }) {
                let anterior = colaEstudio.elementos[indice]
                colaEstudio.elementos[indice] = ElementoColaEstudio(
                    id: anterior.id, grupo: anterior.grupo, indiceEnGrupo: anterior.indiceEnGrupo,
                    contenido: contenido, estado: anterior.estado, jobId: anterior.jobId,
                    motivo: anterior.motivo, creadoEn: anterior.creadoEn, actualizadoEn: Date()
                )
                guard guardarColaAhora() else { throw ErrorEjecucionCola.identidadCambiada }
            }
        }
        try validarComponentes(nucleo.componentes, en: actuales)
        let entradas = try nucleo.entradas.map { archivo -> EntradaImagenGenerar in
            guard case .disponible(let url) = archivo.resolver(raizResultados: raizGaleria) else {
                throw ErrorEjecucionCola.archivoNoDisponible
            }
            return EntradaImagenGenerar(rol: archivo.rol, ruta: url.path, origenJobId: archivo.origen?.jobId)
        }
        let solicitud: EntradaGenerar
        switch contenido {
        case .imagen(let b):
            solicitud = EntradaGenerar(
                tipo: .imagen, modo: nucleo.modo, motorId: modeloActual?.motor ?? plantilla.motor,
                plantilla: referencia, modelo: nucleo.modelo, prompt: b.prompt, negativo: b.negativo,
                parametros: try parametrosDeDespacho(nucleo, plantilla), loras: nucleo.loras,
                entradas: entradas, componentes: nucleo.componentes, efimero: nucleo.efimero,
                operacionId: idElementoActivoCola?.uuidString
            )
        case .video(let b):
            solicitud = EntradaGenerar(
                tipo: .video, modo: nucleo.modo, motorId: modeloActual?.motor ?? plantilla.motor,
                plantilla: referencia, modelo: nucleo.modelo, prompt: b.prompt, negativo: b.negativo,
                parametros: try parametrosDeDespacho(nucleo, plantilla), loras: nucleo.loras,
                entradas: entradas, componentes: nucleo.componentes, efimero: nucleo.efimero,
                operacionId: idElementoActivoCola?.uuidString
            )
        case .musica(let b):
            solicitud = EntradaGenerar(
                tipo: .musica, modo: nucleo.modo, motorId: modeloActual?.motor ?? plantilla.motor,
                plantilla: referencia, modelo: nucleo.modelo, prompt: b.descripcion, letra: b.letra,
                parametros: try parametrosDeDespacho(nucleo, plantilla), entradas: entradas,
                componentes: nucleo.componentes, efimero: nucleo.efimero,
                operacionId: idElementoActivoCola?.uuidString
            )
        case .sfx(let b):
            solicitud = EntradaGenerar(
                tipo: .sfx, modo: nucleo.modo, motorId: modeloActual?.motor ?? plantilla.motor,
                plantilla: referencia, modelo: nucleo.modelo, prompt: b.prompt,
                parametros: try parametrosDeDespacho(nucleo, plantilla), entradas: entradas,
                componentes: nucleo.componentes, efimero: nucleo.efimero,
                operacionId: idElementoActivoCola?.uuidString
            )
        }
        return RecetaResueltaCola(modelo: modeloActual, plantilla: plantilla,
                                  contenido: contenido, entrada: solicitud)
    }

    private func parametrosDeDespacho(_ nucleo: NucleoBorrador, _ plantilla: PlantillaRecursoGenerar) throws -> ParametrosGeneracion {
        try nucleo.parametros.reemplazando(seed: nucleo.parametros.seed, lote: 1).limitados(a: plantilla.parametros)
    }

    private func pistaAcompanada(por nucleo: NucleoBorrador) -> String? {
        guard nucleo.modo == .acompanamiento, let pista = nucleo.entradas.first(where: { $0.rol == "audio" }),
              case .disponible(let url) = pista.resolver(raizResultados: raizGaleria) else { return nil }
        return url.path
    }

    private func validarComponentes(_ elegidos: ComponentesGenerar?, en recursos: RespuestaRecursosGenerar) throws {
        guard let elegidos else { return }
        let componentes = [elegidos.codificador, elegidos.vae, elegidos.vaeVideo,
                           elegidos.vaeAudio, elegidos.modeloBajo, elegidos.codificadorAudio].compactMap { $0 }
        for componente in componentes {
            guard let actual = recursos.recursos.first(where: { $0.id == componente.id }),
                  actual.verificado != false, actual.sha256 == componente.sha256 else {
                throw ErrorEjecucionCola.identidadCambiada
            }
        }
    }

    private func actualizarJobId(_ id: UUID, jobId: String) {
        guard let indice = colaEstudio.elementos.firstIndex(where: { $0.id == id }) else { return }
        colaEstudio.elementos[indice].jobId = jobId
        colaEstudio.elementos[indice].actualizadoEn = Date()
    }

    private func prepararTrabajoRecuperado(_ estado: EstadoGenerar, elemento: ElementoColaEstudio) {
        var nuevo = TrabajoEstudio(
            jobId: elemento.jobId ?? estado.jobId ?? "", estado: .aceptado, paso: "en cola",
            hechos: nil, total: nil, vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
            error: nil, cancelable: true
        )
        nuevo.efimero = elemento.contenido.nucleo.efimero
        nuevo.modalidad = elemento.modalidad.modalidadEstudio
        nuevo.pista = pistaAcompanada(por: elemento.contenido.nucleo)
        trabajo = nuevo
    }

    func actualizarEstadoElementoCola(_ id: UUID, con trabajo: TrabajoEstudio) {
        guard let elemento = colaEstudio.elemento(id) else { return }
        if trabajo.terminado { return }
        let estadoDeseado: EstadoElementoCola = trabajo.estado == .cancelando
            ? .cancelando : (trabajo.espera == nil ? .enCurso : .esperandoMotor)
        guard elemento.estado != estadoDeseado else {
            if let i = colaEstudio.elementos.firstIndex(where: { $0.id == id }) {
                colaEstudio.elementos[i].motivo = trabajo.espera?.resumen()
            }
            tareaGuardadoEstadoCola?.cancel()
            tareaGuardadoEstadoCola = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                _ = self.guardarColaAhora()
                self.tareaGuardadoEstadoCola = nil
            }
            return
        }
        do {
            try colaEstudio.marcar(id, estado: estadoDeseado, jobId: trabajo.jobId,
                                   motivo: trabajo.espera?.resumen())
        } catch {
            // Una transición no declarada no altera el estado persistido ni el trabajo activo.
        }
        tareaGuardadoEstadoCola?.cancel()
        tareaGuardadoEstadoCola = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            _ = self.guardarColaAhora()
            self.tareaGuardadoEstadoCola = nil
        }
    }

    func finalizarTrabajoColaSiCorresponde(jobId: String) async {
        guard let id = idElementoActivoCola,
              let elemento = colaEstudio.elemento(id), elemento.jobId == jobId,
              let trabajo, trabajo.jobId == jobId, trabajo.terminado else { return }
        resultadosColaEstudio[id] = trabajo
        let estado: EstadoElementoCola = trabajo.aplazado != nil ? .aplazado
            : (trabajo.estado == .cancelado ? .cancelado
                : (trabajo.estado == .completado ? .completado : .fallido))
        do {
            if let vigente = colaEstudio.elemento(id),
               (vigente.estado == .esperandoMotor || vigente.estado == .enviando),
               estado == .completado {
                try colaEstudio.marcar(id, estado: .enCurso, jobId: jobId)
            }
            if colaEstudio.elemento(id)?.estado != estado {
                try colaEstudio.marcar(id, estado: estado, jobId: jobId,
                                       motivo: trabajo.aplazado ?? trabajo.error)
            }
        } catch {
            errorColaEstudio = TextosZona02a.t("zona02a.almacenestudiocolaswift.018")
            return
        }
        idElementoActivoCola = nil
        _ = guardarColaAhora()
        if estado == .fallido {
            fallos[elemento.modalidad.modalidadEstudio] = FalloCreacion(causa: trabajo.error ?? TextosZona02c.t("estudio.fallo.sin-causa"), elemento: id)
        }
        await despacharSiguienteElementoCola()
    }
}
