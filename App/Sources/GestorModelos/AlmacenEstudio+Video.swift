//
//  AlmacenEstudio+Video.swift — derivados, edición, entradas y generación de la modalidad Vídeo.
//
//  Troceo estructural de AlmacenEstudio.swift: mismas propiedades, mismas funciones y misma
//  documentación; solo cambia el fichero. Las propiedades almacenadas y el init siguen en
//  AlmacenEstudio.swift.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

extension AlmacenEstudio {

    // MARK: Derivados de Vídeo


    var modelosVideo: [RecursoGenerar] {
        recursos.map { PlanEstudio.modelosVideo($0, modo: modoVideo) } ?? []
    }

    var modeloVideo: RecursoGenerar? { modelosVideo.first { $0.id == modeloVideoId } }

    var plantillaVideo: PlantillaRecursoGenerar? {
        guard let modeloVideo, let recursos else { return nil }
        return PlanEstudio.plantilla(para: modeloVideo, en: recursos, modo: modoVideo)
    }

    var modosVideoDisponibles: [ModoGeneracion] {
        let permitidos: [ModoGeneracion] = [.txt2vid, .img2vid, .flf2vid]
        guard let recursos else { return permitidos }
        return permitidos.filter { PlanEstudio.modoUtilizable(.video, modo: $0, en: recursos) }
    }

    var lorasVideoDisponibles: [RecursoGenerar] {
        guard let recursos, let plantillaVideo else { return [] }
        return PlanEstudio.lorasVideo(para: plantillaVideo, modeloId: modeloVideo?.id, en: recursos)
            .filter { recurso in !lorasVideo.contains { $0.id == recurso.id } }
    }

    /// El motor declara `aplica_lora` y la plantilla de vídeo admite LoRA. Es la misma
    /// comprobación que en Imagen, pero con la plantilla y el motor de Vídeo.
    var admiteLoRAVideo: Bool {
        guard let plantillaVideo else { return false }
        return plantillaVideo.admiteLoras && aplicaLoRAVideo
    }

    var aplicaLoRAVideo: Bool {
        recursos?.motores[modeloVideo?.motor ?? plantillaVideo?.motor ?? ""]?.aplicaLora ?? false
    }

    /// Un único candidato se elige solo; con varios se muestra el selector.
    func candidatos(_ rol: String) -> [RecursoGenerar] {
        guard let plantillaVideo, let recursos else { return [] }
        return PlanEstudio.candidatosComponente(rol, plantilla: plantillaVideo, en: recursos, modelo: modeloVideo)
    }

    func componenteElegido(_ rol: String) -> RecursoGenerar? {
        let opciones = candidatos(rol)
        guard let id = componentesElegidos[rol] else { return opciones.first }
        return opciones.first { $0.id == id }
    }

    var componentesGenerar: ComponentesGenerar? {
        guard let plantillaVideo, let recursos else { return nil }
        return PlanEstudio.componentesVideo(plantilla: plantillaVideo, en: recursos,
                                            elegidos: componentesElegidos, modelo: modeloVideo)
    }

    var avisoPoliticaComponentesVideo: [String: String] {
        guard let modeloVideo else { return [:] }
        let roles = Array((plantillaVideo?.componentes ?? [:]).keys).sorted()
        return Dictionary(uniqueKeysWithValues: roles.compactMap { rol in
            guard let aviso = PlanEstudio.avisoPoliticaComponenteVideo(
                rol, modelo: modeloVideo, candidatos: candidatos(rol)) else { return nil }
            return (rol, aviso)
        })
    }

    private var primerComponenteVideoFaltante: String? {
        Array((plantillaVideo?.componentes ?? [:]).keys).sorted().first { candidatos($0).isEmpty }
    }

    var reglaFotogramas: ReglaParametroGenerar? { plantillaVideo?.parametros["fotogramas"] }

    var duracionVideo: Double {
        PlanEstudio.segundos(fotogramas: parametrosVideo.fotogramas, fps: PlanEstudio.fps(plantillaVideo))
    }

    /// Memoria de la receta de vídeo vigente, con todos los componentes de la
    /// plantilla (incluido `modelo_bajo`) y las LoRAs activas.
    var memoriaEstimadaVideo: String? {
        PlanEstudio.estimacionMemoriaReceta(requisitos: modeloVideo?.requisitos(para: plantillaVideo, en: recursos),
                                            modelo: modeloVideo,
                                            componentes: componentesMemoriaVideo,
                                            loras: lorasVideo.filter(\.activo).map(\.bytes),
                                            ancho: parametrosVideo.ancho, alto: parametrosVideo.alto,
                                            fotogramas: parametrosVideo.fotogramas, esVideo: true)
    }

    var componentesMemoriaVideo: [RecursoGenerar?] {
        guard let plantillaVideo, let recursos else { return [] }
        return PlanEstudio.componentesMemoria(plantillaVideo, en: recursos, modelo: modeloVideo,
                                              elegidos: componentesElegidos)
    }

    /// Memoria de la receta de imagen vigente con la misma fórmula y con los
    /// componentes reales de su plantilla (no solo el modelo y las LoRAs).
    var memoriaEstimadaImagen: String? {
        let componentes: [RecursoGenerar?]
        if let plantilla, let recursos {
            componentes = PlanEstudio.componentesMemoria(plantilla, en: recursos, modelo: modelo,
                                                         elegidos: componentesElegidos)
        } else {
            componentes = []
        }
        return PlanEstudio.estimacionMemoriaReceta(requisitos: modelo?.requisitos(para: plantilla, en: recursos),
                                                   modelo: modelo,
                                                   componentes: componentes,
                                                   loras: loras.filter(\.activo).map(\.bytes),
                                                   ancho: parametros.ancho, alto: parametros.alto,
                                                   esVideo: false)
    }

    /// Veredicto del backend para el plan del modelo, calculado con la guardia
    /// real de memoria al leer el inventario. La cifra de la receta se recalcula
    /// aparte; este sí/no dice si el plan cabe en la máquina en esa lectura.
    var cabeAhoraImagen: Bool? { modelo?.requisitos(para: plantilla, en: recursos)?.cabeAhora }
    var motivoCabeImagen: String? { modelo?.requisitos(para: plantilla, en: recursos)?.motivoCabe }
    var cabeAhoraVideo: Bool? { modeloVideo?.requisitos(para: plantillaVideo, en: recursos)?.cabeAhora }
    var motivoCabeVideo: String? { modeloVideo?.requisitos(para: plantillaVideo, en: recursos)?.motivoCabe }

    var motivoVisibleAlGenerarVideo: String? {
        let detalle = motivoBloqueoVideoDetalle
        guard enviando else { return detalle.motivo }
        return detalle.esAvanceComponentes ? detalle.motivo : nil
    }

    /// El veredicto «no cabe» se responde con una acción concreta,
    @discardableResult
    func ajustarParaQueQuepaVideo() -> String? {
        let reglas = plantillaVideo?.parametros ?? [:]
        var nuevos = parametrosVideo
        var ligera = false
        if let ancho = PlanEstudio.masLigero(nuevos.ancho, reglas["ancho"]) { nuevos.ancho = ancho; ligera = true }
        if let alto = PlanEstudio.masLigero(nuevos.alto, reglas["alto"]) { nuevos.alto = alto; ligera = true }
        if let pasos = PlanEstudio.masLigero(nuevos.pasos, reglas["pasos"]) { nuevos.pasos = pasos; ligera = true }
        // Wan 2.2 exige pasos_alto < pasos: al bajar los pasos, se acompañan.
        if reglas["pasos_alto"] != nil {
            let minimo = Swift.max(1, Int((reglas["pasos_alto"]?.min ?? 1).rounded(.up)))
            let acompanado = Swift.max(minimo, Swift.min(nuevos.pasosAlto, nuevos.pasos - 1))
            if acompanado != nuevos.pasosAlto { nuevos.pasosAlto = acompanado; ligera = true }
        }
        guard ligera else {
            avisoAjusteMemoria = TextosZona02a.t("zona02a.almacenestudiovideoswift.001")
            return avisoAjusteMemoria
        }
        parametrosVideo = nuevos
        avisoAjusteMemoria = TextosZona02a.t("zona02a.almacenestudiovideoswift.002", String(describing: (nuevos.ancho)), String(describing: (nuevos.alto)), String(describing: (nuevos.pasos)))
        return avisoAjusteMemoria
    }

    /// Ficha del plan con modelo base, LoRA, cuantización, motor y límite de
    /// memoria. Cada campo sale del inventario o dice «sin dato».
    var fichaPlanVideo: PlanEstudio.FichaPlanVideo {
        PlanEstudio.fichaPlanVideo(modelo: modeloVideo,
                                   loras: lorasVideo.filter(\.activo).map(\.nombre),
                                   limiteMemoria: memoriaEstimadaVideo)
    }

    var videoGaleriaSeleccionado: EntradaVideoGaleria? {
        guard let videoSeleccionado else { return nil }
        return videos.first { $0.id == videoSeleccionado }
    }

    /// El backend rechaza dos fotogramas de tamaño distinto; se avisa antes de enviar.
    var motivoDimensionesVideo: String? {
        guard modoVideo == .flf2vid else { return nil }
        return FLF2VValidacion.motivo(inicial: entradaVideo, final: entradaVideoFinal)
    }

    /// Causa concreta que impide generar vídeo: falta de modelo, prompt,
    /// primer o último fotograma, o componentes. Nunca se adivina un motivo. La marca
    /// `esAvanceComponentes` viaja con el motivo: la vista decide con ese dato
    /// y nunca compara prefijos de texto traducido.
    var motivoBloqueoVideoDetalle: (motivo: String?, esAvanceComponentes: Bool) { motivoBloqueoVideoDetalle(conTexto: false) }

    func motivoBloqueoVideoDetalle(conTexto: Bool) -> (motivo: String?, esAvanceComponentes: Bool) {
        // Sin ningún modelo instalado que parta de un fotograma no hay nada que elegir.
        if fotogramaEsperandoModelo { return (TextosZona02a.t("estudio.video.motivo.falta-modelo-fotograma"), false) }
        guard let plantillaVideo else { return (TextosZona02a.t("zona02a.almacenestudiovideoswift.008"), false) }
        if plantillaVideo.requiereModelo, modeloVideo == nil { return (TextosZona02a.t("zona02a.almacenestudiovideoswift.013"), false) }
        if !conTexto, plantillaVideo.requierePrompt, promptEfectivo(para: .video).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (TextosZona02a.t("zona02a.almacenestudiovideoswift.014"), false)
        }
        if plantillaVideo.entradasRequeridas.contains("imagen"), entradaVideo == nil {
            return (TextosZona02a.t("zona02a.almacenestudiovideoswift.009"), false)
        }
        if plantillaVideo.entradasRequeridas.contains("imagen_final"), entradaVideoFinal == nil {
            return (TextosZona02a.t("estudio.video.motivo.falta-ultimo-fotograma"), false)
        }
        if let motivo = motivoDimensionesVideo { return (motivo, false) }
        if componentesGenerar == nil {
            let estadoComponentes = estadoComponentesVideo.respuesta?.estado
            if estadoComponentes == .preparado || estadoComponentes == .aceptado {
                if let progreso = motivoDescargandoComponentes(estadoComponentesVideo.trabajos) { return (progreso, true) }
                if estadoComponentes == .preparado {
                    return (TextosZona02a.t("zona02a.almacenestudiovideoswift.004"), false)
                }
                return (TextosZona02a.t("zona02a.almacenestudiovideoswift.005"), false)
            }
            if estadoComponentes == .completo {
                return (TextosZona02a.t("zona02a.almacenestudiovideoswift.010"), false)
            }
            if let rol = primerComponenteVideoFaltante {
                return (PlanEstudio.motivoComponenteVideoFaltante(rol, modelo: modeloVideo), false)
            }
            return (TextosZona02a.t("zona02a.almacenestudiovideoswift.011"), false)
        }
        if let motivo = PlanEstudio.motivoRestricciones(plantillaVideo, parametros: parametrosVideo) {
            return (motivo, false)
        }
        if let falta = PlanEstudio.lorasObligatoriasFaltantes(plantilla: plantillaVideo, pila: lorasVideo).first {
            return (motivoLoRAObligatoria(falta), false)
        }
        if !colaEstudioCargada, let trabajo, !trabajo.terminado { return (trabajo.mensajeEnCurso, false) }
        if enviando { return (TextosZona02a.t("estudio.imagen.motivo.enviando"), false) }
        return (nil, false)
    }

    var motivoBloqueoVideo: String? { motivoBloqueoVideoDetalle.motivo }

    // MARK: Edición de Vídeo

    func elegirModoVideo(_ modo: ModoGeneracion) {
        guard modosVideoDisponibles.contains(modo) else { return }
        modoVideo = modo
        ajusteAceleradoraVideo = nil
        if modeloVideo == nil {
            modeloVideoId = recursos?.inicial(de: modelosVideo, tipo: .video, modo: modo)?.id ?? ""
        }
        if let plantilla = plantillaVideo ?? plantillaGenericaVideo {
            parametrosVideo = PlanEstudio.inicial(plantilla, perfil: nil)
        }
        parametrosVideo.fotogramas = PlanEstudio.fotogramas(segundos: 5, regla: reglaFotogramas,
                                                            fps: PlanEstudio.fps(plantillaVideo))
        lorasVideo = []
        componentesElegidos = [:]
        anadirRecomendadas(plantilla: plantillaVideo, modelo: modeloVideo, video: true)
        if !sembrandoCapturaComponentes { resolverComponentesVideoSeleccionados() }
    }

    func elegirModeloVideo(_ id: String) {
        modeloVideoId = id
        ajusteAceleradoraVideo = nil
        guard let plantillaVideo else { return }
        parametrosVideo = PlanEstudio.inicial(plantillaVideo, perfil: nil)
        parametrosVideo.fotogramas = PlanEstudio.fotogramas(segundos: 5, regla: reglaFotogramas,
                                                            fps: PlanEstudio.fps(plantillaVideo))
        lorasVideo = []
        componentesElegidos = [:]
        anadirRecomendadas(plantilla: plantillaVideo, modelo: modeloVideo, video: true)
        if !sembrandoCapturaComponentes { resolverComponentesVideoSeleccionados() }
    }

    private var plantillaGenericaVideo: PlantillaRecursoGenerar? {
        recursos?.plantillas.first { $0.tipo == .video && $0.modo == modoVideo }
    }

    func anadirLoRAVideo(_ recurso: RecursoGenerar, recomendacion: LoRAPlantillaGenerar? = nil) {
        guard lorasVideoDisponibles.contains(where: { $0.id == recurso.id }),
              !lorasVideo.contains(where: { $0.id == recurso.id }), recurso.verificado != false else { return }
        let nueva = LoRAEnPila(id: recurso.id, nombre: recurso.nombre, familia: recurso.familia,
                                     base: recurso.base, sha256: recurso.sha256,
                                     plantillas: recurso.plantillas, bytes: recurso.bytes,
                                     compatibleCon: recurso.compatibleCon.map(\.modelo),
                                     motivoCompatibilidad: recurso.compatibleCon.first { $0.modelo == modeloVideo?.id }?.motivo,
                                     palabras: recurso.palabras, activo: true, verificado: recurso.verificado,
                                     pesoRecomendado: recomendacion?.pesoRecomendado ?? recurso.pesoRecomendado,
                                     pesoClipRecomendado: recomendacion?.pesoClipRecomendado ?? recurso.pesoClipRecomendado,
                                     aceleradora: recurso.aceleradora ?? (recomendacion?.pasosSugeridos != nil || recomendacion?.cfgSugerido != nil),
                                     pasosSugeridos: recomendacion?.pasosSugeridos ?? recurso.pasosSugeridos,
                                     cfgSugerido: recomendacion?.cfgSugerido ?? recurso.cfgSugerido,
                                     peso: recomendacion?.pesoRecomendado ?? recurso.pesoRecomendado ?? 1,
                                     pesoClip: recomendacion?.pesoClipRecomendado ?? recurso.pesoClipRecomendado ?? 1)
        lorasVideo.append(nueva)
        if nueva.activo { aplicarAjusteAceleradora(nueva, video: true) }
    }

    func quitarLoRAVideo(_ id: String) {
        let eraAceleradoraActiva = lorasVideo.first { $0.id == id }?.activo == true
            && lorasVideo.first { $0.id == id }?.esAceleradora == true
        lorasVideo.removeAll { $0.id == id }
        if eraAceleradoraActiva { restaurarAjusteAceleradoraSiHaceFalta(video: true) }
    }

    func pesoLoRAVideo(_ id: String, _ peso: Double? = nil, clip: Double? = nil) {
        guard let i = lorasVideo.firstIndex(where: { $0.id == id }) else { return }
        func limitar(_ valor: Double?) -> Double? {
            valor.map { min(2, max(-2, ($0 * 100).rounded() / 100)) }
        }
        if let modelo = limitar(peso) { lorasVideo[i].peso = modelo }
        if let clip = limitar(clip) { lorasVideo[i].pesoClip = clip }
    }

    /// Regla `pasos_alto < pasos`: al bajar los pasos, el experto alto nunca queda por encima.
    func ajustarPasosAltoAlCambiarPasos() {
        guard tieneRestriccionPasosAltoMenorQuePasos else { return }
        parametrosVideo.pasosAlto = min(parametrosVideo.pasosAlto, max(1, parametrosVideo.pasos - 1))
    }

    var tieneRestriccionPasosAltoMenorQuePasos: Bool {
        plantillaVideo?.restricciones.contains {
            $0.count == 3 && $0[0] == "pasos_alto" && $0[1] == "<" && $0[2] == "pasos"
        } == true
    }

    /// Cambia los pasos totales y conserva la restricción del flujo de dos modelos.
    func cambiarPasosVideo(_ valor: Double) {
        guard let regla = plantillaVideo?.parametros["pasos"] else { return }
        parametrosVideo.pasos = PlanEstudio.ajustarEntero(Int(valor.rounded()), regla)
        ajustarPasosAltoAlCambiarPasos()
        if var ajuste = ajusteAceleradoraVideo {
            ajuste.pasosOriginales = parametrosVideo.pasos
            ajuste.pasosAltoOriginales = parametrosVideo.pasosAlto
            ajusteAceleradoraVideo = ajuste
        }
    }

    func cambiarCFGVideo(_ valor: Double) {
        guard let regla = plantillaVideo?.parametros["cfg"] else { return }
        let ajustado = PlanEstudio.ajustarReal(valor, regla)
        parametrosVideo.cfg = ajustado
        if var ajuste = ajusteAceleradoraVideo { ajuste.cfgOriginal = ajustado; ajusteAceleradoraVideo = ajuste }
    }

    func cambiarGuiaVideo(_ valor: Double) {
        guard let regla = plantillaVideo?.parametros["guia"] else { return }
        let ajustado = PlanEstudio.ajustarReal(valor, regla)
        parametrosVideo.guia = ajustado
        if var ajuste = ajusteAceleradoraVideo { ajuste.guiaOriginal = ajustado; ajusteAceleradoraVideo = ajuste }
    }

    /// Cambia los pasos del experto alto; si alcanza al total, sube el total dentro de su máximo.
    func cambiarPasosAltoVideo(_ valor: Double) {
        guard let regla = plantillaVideo?.parametros["pasos_alto"] else { return }
        parametrosVideo.pasosAlto = PlanEstudio.ajustarEntero(Int(valor.rounded()), regla)
        if tieneRestriccionPasosAltoMenorQuePasos,
           parametrosVideo.pasosAlto >= parametrosVideo.pasos,
           let reglaPasos = plantillaVideo?.parametros["pasos"] {
            parametrosVideo.pasos = PlanEstudio.ajustarEntero(parametrosVideo.pasosAlto + 1, reglaPasos)
        }
        if var ajuste = ajusteAceleradoraVideo {
            ajuste.pasosAltoOriginales = parametrosVideo.pasosAlto
            ajuste.pasosOriginales = parametrosVideo.pasos
            ajusteAceleradoraVideo = ajuste
        }
    }

    /// Segundos elegidos por la persona → fotogramas de la rejilla, con los fps de la plantilla.
    func ajustarDuracionVideo(_ segundos: Double) {
        parametrosVideo.fotogramas = PlanEstudio.fotogramas(
            segundos: segundos, regla: reglaFotogramas, fps: PlanEstudio.fps(plantillaVideo))
    }

    func usarImagenDeGaleriaVideo(_ entrada: EntradaGaleria, rol: RolFotogramaVideo = .inicial) {
        let url = entrada.imagen
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        asignarFotogramaVideo(EntradaImagenEstudio(
            id: entrada.id, ruta: url.path, nombre: url.lastPathComponent,
            bytes: bytes, mime: Self.mimeDeExtension(url), desdeGaleria: true), rol: rol)
    }

    func pedirArchivoVideo(_ url: URL, rol: RolFotogramaVideo = .inicial) {
        archivoPorConfirmar = url
        rolArchivoPorConfirmar = rol
        errorEntrada = nil
    }

    func confirmarArchivoVideo() {
        guard let url = archivoPorConfirmar else { return }
        do {
            let copiada = try copiarEntrada(url)
            if modalidad == .video { asignarFotogramaVideo(copiada, rol: rolArchivoPorConfirmar) } else { entradaImagen = copiada }
            errorEntrada = nil
        } catch {
            errorEntrada = ErrorLegible.causa(error)
        }
        archivoPorConfirmar = nil
    }

    func fotogramaVideo(_ rol: RolFotogramaVideo) -> EntradaImagenEstudio? {
        rol == .inicial ? entradaVideo : entradaVideoFinal
    }

    /// Lo que se envía al generar; solo los roles que declara la plantilla.
    func entradasFotogramas(de plantilla: PlantillaRecursoGenerar) -> [EntradaImagenGenerar] {
        RolFotogramaVideo.allCases.compactMap { rol in
            guard plantilla.entradasRequeridas.contains(rol.rawValue), let entrada = fotogramaVideo(rol) else { return nil }
            return EntradaImagenGenerar(rol: rol.rawValue, ruta: entrada.ruta,
                                        origenJobId: entrada.origen?.jobId)
        }
    }

    /// El modo pide fotogramas, ya hay uno puesto y ningún modelo
    /// instalado lo admite. El Estudio lo sigue mostrando y ofrece instalar uno.
    var fotogramaEsperandoModelo: Bool {
        modoVideo != .txt2vid && modelosVideo.isEmpty && (entradaVideo != nil || entradaVideoFinal != nil)
    }

    /// Asigna el fotograma a su ranura sin tocar la otra.
    func asignarFotogramaVideo(_ entrada: EntradaImagenEstudio, rol: RolFotogramaVideo) {
        switch rol {
        case .inicial: entradaVideo = entrada
        case .final: entradaVideoFinal = entrada
        }
        errorEntrada = nil
    }

    func quitarFotogramaVideo(_ rol: RolFotogramaVideo) {
        switch rol {
        case .inicial: entradaVideo = nil
        case .final: entradaVideoFinal = nil
        }
        errorEntrada = nil
    }

    /// Intercambia las dos ranuras; si una está vacía, la ocupada cambia de sitio.
    func intercambiarFotogramasVideo() {
        guard entradaVideo != nil || entradaVideoFinal != nil else { return }
        let inicial = entradaVideo
        entradaVideo = entradaVideoFinal
        entradaVideoFinal = inicial
        errorEntrada = nil
    }

    func generarVideo() async {
        if colaEstudioCargada {
            guard await prepararPromptParaGenerar(para: .video) else { return }
            await encolarGeneracionEstudio(lote: 1)
            return
        }
        // Pulsar «Generar» es el consentimiento de la descarga de lo que falta;
        // Brida la lanza, refresca el inventario y genera solo.
        if accionAutomaticaComponentesVideo {
            enviando = true
            errorEnvio = nil
            avisoAjusteMemoria = nil
            defer { enviando = false }
            await prepararGeneracionAutomatica(.video)
        }
        guard motivoBloqueoVideo == nil, let plantillaVideo, let componentesGenerar else { return }
        enviando = true
        errorEnvio = nil
        defer { enviando = false }
        guard await prepararPromptParaGenerar(para: .video) else { return }
        do {
            let entradas = entradasFotogramas(de: plantillaVideo)
            let promptFinal = promptEfectivo(para: .video)
            let semillaEnviada = semillaFija ? semilla : nil
            let entrada = PlanEstudio.entrada(
                modelo: modeloVideo, plantilla: plantillaVideo, prompt: promptFinal,
                negativo: plantillaVideo.admiteNegativo ? negativo : "",
                parametros: parametrosVideo, semilla: semillaEnviada,
                loras: lorasVideo, modo: modoVideo, entradas: entradas,
                aplicaLoRA: lorasVideo.contains(where: \.activo), componentes: componentesGenerar,
                efimero: !guardarSiempreAutomaticamente
            )
            let r = try await cliente.generar(entrada)
            guard let jobId = r.jobId else { errorEnvio = TextosZona02a.t("zona02a.almacenestudiovideoswift.007"); return }
            registrarHistorialGeneracion(modalidad: .video, semillaEnviada: semillaEnviada, jobId: jobId)
            alRegistrarUso?(modeloVideo.flatMap { IdentidadModeloRecomendados.repo(de: $0) }, ModalidadBrida.video.rawValue)
            var nuevo = TrabajoEstudio(jobId: jobId, estado: r.estado, paso: TextosZona02a.t("zona02a.almacenestudiovideoswift.012"),
                                     hechos: r.progreso?.hechos, total: r.progreso?.total,
                                     vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil,
                                     error: nil, cancelable: r.cancelable ?? true)
            nuevo.efimero = entrada.efimero
            nuevo.modalidad = .video
            trabajo = nuevo
            observar(jobId)
        } catch {
            errorEnvio = Self.texto(error)
        }
    }

    func cargarVideos() {
        videos = GaleriaGeneracionesVideo.leer(raiz: raizGaleria)
    }

    /// Envía una canción. La letra viaja solo en la receta (texto privado).

}
