//
//  AlmacenEstudio+Ejecucion.swift — lecturas del almacén, aceleradoras, Generar desde Atajos y ciclo de vida del trabajo (cancelar, efímeras, observar).
//
//  Troceo estructural de AlmacenEstudio.swift: mismas propiedades, mismas funciones y misma documentación; solo cambia el fichero. Las propiedades
//  almacenadas y el init siguen en AlmacenEstudio.swift.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

extension AlmacenEstudio {

    // MARK: Lecturas

    /// Vuelve a leer el inventario para refrescar el `cabe_ahora` del backend
    /// con la memoria del momento, sin tocar el borrador ni el estado de
    /// `componentes`. Se llama al entrar en la pestaña y al terminar una
    /// generación.
    func refrescarCabeAhora() async {
        guard !sembrandoCapturaComponentes else { return }
        #if !BRIDA_SIN_CAPTURAS
        guard !inventarioCapturaSembrado, !Self.capturaFLF2VActiva() else { return }
        #endif
        #if DEBUG && !BRIDA_SIN_CAPTURAS
        // Ranura de pruebas con inventario sembrado: no se sustituye por el inventario real.
        guard !SemillaCapturaBorradores.sembrado else { return }
        #endif
        guard let r = try? await cliente.recursosGenerar() else { return }
        #if DEBUG && !BRIDA_SIN_CAPTURAS
        guard !SemillaCapturaBorradores.sembrado else { return }
        #endif
        recursos = r
        if carga != .listo { carga = .listo }
    }

    /// Solo lectura del inventario; se pide una vez o con «Actualizar».
    func cargar(forzar: Bool = false) async {
        #if !BRIDA_SIN_CAPTURAS
        if inventarioCapturaSembrado || Self.capturaFLF2VActiva() { leerGaleria(); cargarVideos(); return }
        #endif
        #if DEBUG && !BRIDA_SIN_CAPTURAS
        if SemillaCapturaBorradores.sembrado { leerGaleria(); cargarVideos(); return }
        #endif
        if !forzar, carga == .listo { return }
        if !forzar, carga == .cargando { return await lectura.esperar() }
        carga = .cargando
        await lectura.lanzar { [self] in await leerInventario() }
    }

    private func leerInventario() async {
        do {
            let r = try await cliente.recursosGenerar()
            #if DEBUG && !BRIDA_SIN_CAPTURAS
            // Ranura de pruebas con inventario sembrado: una lectura en vuelo no lo pisa.
            if SemillaCapturaBorradores.sembrado { leerGaleria(); cargarVideos(); return }
            #endif
            recursos = r
            if modelos.isEmpty, !sinModeloNiMotorDeImagen { await leerRecomendado() } else { recomendado = nil }
            carga = .listo
            if modelo == nil, plantillaPorInstalar == nil,
               let primero = r.inicial(de: PlanEstudio.modelos(r), tipo: .imagen, modo: .txt2img)?.id ?? ofrecidoDeEntrada {
                elegirModelo(primero)
            } else if !sembrandoCapturaComponentes {
                resolverComponentesSeleccionados()
            }
            if modeloVideoId.isEmpty, let primeroVideo = r.inicial(de: modelosVideo, tipo: .video, modo: modoVideo) {
                elegirModeloVideo(primeroVideo.id)
            } else if !sembrandoCapturaComponentes {
                resolverComponentesVideoSeleccionados()
            }
        } catch {
            carga = ErrorLegible.esCancelacion(error) ? .sinLeer : .error(Self.texto(error))
        }
        await leerGaleriaAparte()
        await leerMedidas()
    }

    /// Lo mismo que `leerGaleria()`, fuera del hilo principal: al entrar en el Estudio nada depende de tenerlo ya.
    private func leerGaleriaAparte() async {
#if !BRIDA_SIN_CAPTURAS
        if SemillaCapturaVolumen.incluye("generaciones") { return leerGaleria() }
#endif
        let raiz = raizGaleria
        (galeria, videos) = await Task.detached(priority: .userInitiated) {
            (GaleriaGeneraciones.leer(raiz: raiz), GaleriaGeneracionesVideo.leer(raiz: raiz))
        }.value
        galeriaLeida = true
    }

    func leerGaleria(argumentos: [String] = CommandLine.arguments) {
#if !BRIDA_SIN_CAPTURAS
        if !SemillaCapturaVolumen.aplicarGeneraciones(self, argumentos: argumentos) {
            galeria = GaleriaGeneraciones.leer(raiz: raizGaleria)
            galeriaLeida = true
        }
#else
        _ = argumentos
        galeria = GaleriaGeneraciones.leer(raiz: raizGaleria)
        galeriaLeida = true
#endif
        cargarVideos()
    }

    /// Captura los valores de la persona antes de que una aceleradora los ajuste.
    /// Las recomendaciones se aplican únicamente en esta ruta de alta o activación.
    func aplicarAjusteAceleradora(_ lora: LoRAEnPila, video: Bool) {
        guard lora.esAceleradora else { return }
        let ajusteActual = video ? ajusteAceleradoraVideo : ajusteAceleradoraImagen
        let ajuste = ajusteActual ?? AjusteAceleradora(
                pasosOriginales: video ? parametrosVideo.pasos : parametros.pasos,
                pasosAltoOriginales: video ? parametrosVideo.pasosAlto : parametros.pasosAlto,
                cfgOriginal: video ? parametrosVideo.cfg : parametros.cfg,
                guiaOriginal: video ? parametrosVideo.guia : parametros.guia
            )
        let reglas = (video ? plantillaVideo : plantilla)?.parametros ?? [:]
        if let sugeridos = lora.pasosSugeridos, let regla = reglas["pasos"] {
            let pasos = PlanEstudio.ajustarEntero(sugeridos, regla)
            if video {
                parametrosVideo.pasos = pasos
                ajustarPasosAltoAlCambiarPasos()
            } else {
                parametros.pasos = pasos
            }
        }
        if let cfg = lora.cfgSugerido {
            if let regla = reglas["cfg"] {
                let valor = PlanEstudio.ajustarReal(cfg, regla)
                if video { parametrosVideo.cfg = valor } else { parametros.cfg = valor }
            } else if let regla = reglas["guia"] {
                let valor = PlanEstudio.ajustarReal(cfg, regla)
                if video { parametrosVideo.guia = valor } else { parametros.guia = valor }
            }
        }
        if video { ajusteAceleradoraVideo = ajuste } else { ajusteAceleradoraImagen = ajuste }
    }

    /// La última aceleradora devuelve los valores base actualizados por las
    /// ediciones manuales realizadas mientras la pila aceleraba.
    func restaurarAjusteAceleradoraSiHaceFalta(video: Bool) {
        let pila = video ? lorasVideo : loras
        guard !pila.contains(where: { $0.activo && $0.esAceleradora }) else { return }
        guard let ajuste = video ? ajusteAceleradoraVideo : ajusteAceleradoraImagen else { return }
        let reglas = (video ? plantillaVideo : plantilla)?.parametros ?? [:]
        if video {
            if let regla = reglas["pasos"] {
                parametrosVideo.pasos = PlanEstudio.ajustarEntero(ajuste.pasosOriginales, regla)
            } else { parametrosVideo.pasos = ajuste.pasosOriginales }
            if let regla = reglas["pasos_alto"] {
                parametrosVideo.pasosAlto = PlanEstudio.ajustarEntero(ajuste.pasosAltoOriginales, regla)
            } else { parametrosVideo.pasosAlto = ajuste.pasosAltoOriginales }
            if tieneRestriccionPasosAltoMenorQuePasos {
                parametrosVideo.pasosAlto = min(parametrosVideo.pasosAlto, max(1, parametrosVideo.pasos - 1))
            }
            parametrosVideo.cfg = ajuste.cfgOriginal
            parametrosVideo.guia = ajuste.guiaOriginal
            ajusteAceleradoraVideo = nil
        } else {
            parametros.pasos = reglas["pasos"].map { PlanEstudio.ajustarEntero(ajuste.pasosOriginales, $0) }
                ?? ajuste.pasosOriginales
            parametros.cfg = ajuste.cfgOriginal
            parametros.guia = ajuste.guiaOriginal
            ajusteAceleradoraImagen = nil
        }
    }

    // MARK: Generar desde Atajos

    /// Respaldo del borrador de Imagen para una generación pedida fuera de la
    /// interfaz. Se restaura en cuanto el trabajo queda enviado.
    nonisolated struct RespaldoFormularioAtajosEstudio {
        let modoImagen: ModoGeneracion
        let entradaImagen: EntradaImagenEstudio?
        let prompt: String
        let negativo: String
        let parametros: ParametrosFormulario
        let semillaFija: Bool
        let semilla: Int
        let loras: [LoRAEnPila]
        let modeloId: String
    }

    /// Aplica un plan de Atajos al formulario y devuelve el respaldo. El plan
    /// nunca hereda el modo ni la imagen de entrada del borrador visible.
    func prepararAtajos(_ plan: PlanGeneracionAtajosBrida) -> RespaldoFormularioAtajosEstudio {
        let respaldo = RespaldoFormularioAtajosEstudio(
            modoImagen: modoImagen, entradaImagen: entradaImagen, prompt: prompt,
            negativo: negativo, parametros: parametros, semillaFija: semillaFija,
            semilla: semilla, loras: loras, modeloId: modeloId)
        modoImagen = plan.modo
        entradaImagen = plan.entradaImagen
        prompt = plan.prompt
        negativo = ""
        semillaFija = false
        semilla = 0
        loras = []
        if let id = plan.modeloId { modeloId = id }
        if let plantilla { parametros = PlanEstudio.inicial(plantilla, perfil: nil) }
        return respaldo
    }

    /// Devuelve el borrador de la persona tal como estaba antes del atajo.
    func restaurarAtajos(_ respaldo: RespaldoFormularioAtajosEstudio) {
        modoImagen = respaldo.modoImagen
        entradaImagen = respaldo.entradaImagen
        prompt = respaldo.prompt
        negativo = respaldo.negativo
        parametros = respaldo.parametros
        semillaFija = respaldo.semillaFija
        semilla = respaldo.semilla
        loras = respaldo.loras
        modeloId = respaldo.modeloId
        if !sembrandoCapturaComponentes { resolverComponentesSeleccionados() }
    }

    /// Genera texto→imagen con el plan explícito de Atajos. No hereda el modo
    /// ni la imagen de entrada del Estudio y deja el borrador de la persona
    /// como estaba al terminar el envío.
    func generar(paraAtajos plan: PlanGeneracionAtajosBrida) async -> DesenlaceGeneracionAtajos {
        guard let recursos else {
            return .fallo(TextosZona02a.t("zona02a.almacenestudioejecucionswift.001"))
        }
        let respaldo = prepararAtajos(plan)
        defer { restaurarAtajos(respaldo) }
        if modelo == nil,
           let primero = recursos.inicial(de: PlanEstudio.modelos(recursos), tipo: .imagen, modo: .txt2img) {
            elegirModelo(primero.id)
        }
        if let motivo = motivoBloqueo { return .bloqueada(motivo) }
        let anterior = trabajo?.jobId
        await generar()
        if let error = errorEnvio { return .fallo(error) }
        if let motivo = motivoBloqueo { return .bloqueada(motivo) }
        guard let job = trabajo?.jobId, job != anterior else {
            return .fallo(TextosZona02a.t("zona02a.almacenestudioejecucionswift.002"))
        }
        return .iniciada(jobId: job, modelo: modelo?.nombre ?? TextosZona02a.t("zona02a.almacenestudioejecucionswift.003"))
    }


    // MARK: Generar y observar

    func cancelar() async {
        if colaEstudioCargada, let id = idElementoActivoCola {
            await cancelarElementoColaEstudio(id)
            return
        }
        guard let jobId = trabajo?.jobId else { return }
        guard trabajo?.estado != .cancelando else { return }
        cancelacionesMismaSolicitudHaz += 1
        ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
        let previo = trabajo?.estado ?? .ejecutando
        trabajo?.estado = .cancelando
        do {
            aplicar(try await cliente.cancelarGenerar(jobId: jobId))
        } catch {
            // Sigue en marcha: que no se haya podido parar no es que haya fallado.
            if trabajo?.jobId == jobId { trabajo?.estado = previo }
            errorEnvio = ErrorLegible.causa(error)
        }
    }

    func gestionarEfimera(_ accion: AccionGeneracionEfimera,
                          confirmacion humana: ConfirmacionHumana) async {
        guard let trabajo, trabajo.efimero, !trabajo.guardada, !trabajo.descartada,
              trabajo.estado == .completado, let huella = trabajo.efimeraHuella, !huella.isEmpty,
              !trabajo.salidas.isEmpty,
              humana.autoriza(accion: accion.verboFirmable, huella: huella),
              gestionEfimeraId == nil else { return }
        gestionEfimeraId = trabajo.jobId
        errorGestionEfimera = nil
        defer { gestionEfimeraId = nil }
        do {
            let estado = try await ejecutarGestionEfimera(accion, de: trabajo, confirmacion: humana)
            aplicar(estado)
            reflejarGestion(accion, de: trabajo.jobId)
        } catch {
            errorGestionEfimera = Self.texto(error)
        }
    }

    /// Lo que enseña el lienzo de una modalidad: lo que está en marcha, sea de la que sea, o su último resultado mientras no se
    /// descarte. Lo terminado en otra no es suyo.
    func trabajo(en modalidad: ModalidadEstudio) -> TrabajoEstudio? {
        guard let trabajo, !trabajo.terminado || (trabajo.modalidad == modalidad && !trabajo.descartada) else { return nil }
        return trabajo
    }

    /// Elige una creación ya guardada. Sin guardar no está en la Galería: entonces no queda nada elegido y se ve el trabajo.
    func seleccionar(_ jobId: String?, de modalidad: ModalidadEstudio) {
        switch modalidad {
        case .imagen: seleccionGaleria = galeria.first { $0.id == jobId }?.id
        case .video: videoSeleccionado = videos.first { $0.id == jobId }?.id
        case .voz, .musica, .sfx, .audio, .texto, .tresD: break
        }
    }

    /// Lo guardado aparece en la Galería y, si es lo último que se hizo, sigue a la vista; lo descartado deja de verse.
    func reflejarGestion(_ accion: AccionGeneracionEfimera, de jobId: String) {
        if accion == .guardar {
            leerGaleria()
            if let trabajo, trabajo.jobId == jobId { seleccionar(jobId, de: trabajo.modalidad) }
        } else {
            if seleccionGaleria == jobId { seleccionGaleria = nil }
            if videoSeleccionado == jobId { videoSeleccionado = nil }
        }
    }

    /// Firma y ejecuta la acción una sola vez para ambos flujos; el llamador decide qué resultado actualizar.
    func ejecutarGestionEfimera(
        _ accion: AccionGeneracionEfimera, de resultado: TrabajoEstudio,
        confirmacion humana: ConfirmacionHumana
    ) async throws -> EstadoGenerar {
        guard resultado.efimero, !resultado.guardada, !resultado.descartada,
              resultado.estado == .completado, !resultado.salidas.isEmpty,
              let huella = resultado.efimeraHuella, !huella.isEmpty else {
            throw ErrorColaEstudio.resultadoEfimeroNoDisponible
        }
        guard humana.autoriza(accion: accion.verboFirmable, huella: huella) else {
            throw ErrorColaEstudio.confirmacionEfimeraInvalida
        }
        let firma = try await firmador.firmar(
            accion: accion.verboFirmable, huella: huella, confirmacion: humana)
        let estado = try await (accion == .guardar
            ? cliente.guardarGeneracionEfimera(jobId: resultado.jobId, huella: huella, firma: firma)
            : cliente.descartarGeneracionEfimera(jobId: resultado.jobId, huella: huella, firma: firma))
        guard estado.jobId == nil || estado.jobId == resultado.jobId else {
            throw ErrorColaEstudio.identidadResultadoEfimeroInvalida
        }
        return estado
    }

    /// Al volver a la sección: una consulta para reconciliar y, si sigue activo, vuelve a observar.
    /// Sin trabajo activo no se consulta nada.
    func alAparecer() {
        guard !modoSeguroActivo else { return }
        guard let trabajo, !trabajo.terminado, observador == nil else { return }
        observar(trabajo.jobId)
    }

    /// Corta el sondeo `trabajo` al salir de la sección; el trabajo sigue en el
    /// backend y `alAparecer()` lo reanuda sin sondeo en reposo.
    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    /// Hay un sondeo `trabajo` vivo.
    var observadorActivo: Bool { observador != nil }

    func observar(_ jobId: String) {
        observador?.cancel()
        observador = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled else { return }
                do {
                    let estado = try await self.cliente.estadoGenerar(jobId: jobId)
                    fallos = 0
                    self.aplicar(estado)
                    if self.trabajo?.terminado ?? true {
                        await self.finalizarTrabajoColaSiCorresponde(jobId: jobId)
                        break
                    }
                } catch {
                    fallos += 1
                    // Sin conexión con `trabajo` no se da el trabajo por fallido: se marca y se
                    // reintenta.
                    self.trabajo?.paso = TextosZona02a.t("zona02a.almacenestudioejecucionswift.004")
                    if fallos >= 8 { break }
                }
            }
            self?.observador = nil
        }
    }

    func aplicar(_ e: EstadoGenerar) {
        guard var t = trabajo, e.jobId == nil || e.jobId == t.jobId else { return }
        t.actualizar(con: e, raiz: raizGaleria)
        if let s = e.receta?.parametros.seed {
            estilos.actualizarSemillaDeTrabajo(jobId: t.jobId, modalidad: t.modalidad, semilla: s)
        }
        let acabaDeTerminar = !(trabajo?.terminado ?? true) && t.terminado
        trabajo = t
        if let id = idElementoActivoCola, colaEstudio.elemento(id)?.jobId == t.jobId {
            resultadosColaEstudio[id] = t
            actualizarEstadoElementoCola(id, con: t)
        } else if let id = resultadosColaEstudio.first(where: { $0.value.jobId == t.jobId })?.key {
            // Guardado o descartado desde el pie: la cola no puede volver a ofrecerlo.
            resultadosColaEstudio[id] = t
        }
        if acabaDeTerminar {
            // La generación libera memoria al terminar; el veredicto del
            // backend se refresca para volver a reflejar lo que cabe ahora.
            Task { await refrescarCabeAhora() }
        }
        if acabaDeTerminar, t.estado == .completado {
            leerGaleria()
            seleccionar(t.jobId, de: t.modalidad)
            // Una sola notificación por trabajo, también con la app en segundo plano.
            if AvisosSistemaBrida.disponible {
                Task { await NotificacionesBrida.compartidas.avisar(tipo: .generacionTerminada, id: t.jobId) }
            }
        }
        if acabaDeTerminar, idElementoActivoCola != nil {
            Task { await finalizarTrabajoColaSiCorresponde(jobId: t.jobId) }
        }
    }

    // MARK: Utilidades

    static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return mensaje }
        return TextosZona02a.t("zona02a.almacenestudioejecucionswift.005")
    }

    func abrirEnFinder(_ ruta: String) {
        guard let url = GaleriaGeneraciones.dentro(ruta, raiz: raizGaleria) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

}
