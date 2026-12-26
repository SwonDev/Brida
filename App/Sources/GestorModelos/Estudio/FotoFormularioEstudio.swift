//
//  FotoFormularioEstudio.swift — cómo estaba el Estudio antes de cargarle otra generación, para poder volver
//
//  Recuperar una versión, usar una receta o seguir editando cambian de golpe el texto, el modo, el modelo, las entradas
//  y los ajustes. Lo que se estaba preparando se guarda antes, y el aviso que lo cuenta ofrece deshacerlo.
//

import Foundation
import GestorModelosCore

/// Todo lo que una receta puede cambiar. No incluye trabajos ni la galería: volver atrás no genera ni borra nada.
struct FotoFormularioEstudio: Equatable {
    let modalidad: ModalidadEstudio
    let prompt: String
    let negativo: String
    let letra: String
    let modoImagen: ModoGeneracion
    let modeloId: String
    let parametros: ParametrosFormulario
    let loras: [LoRAEnPila]
    let ajusteAceleradoraImagen: AjusteAceleradora?
    let usandoPerfilBrida: Bool
    let semillaFija: Bool
    let semilla: Int
    let entradaImagen: EntradaImagenEstudio?
    let mascara: MascaraEstudio
    let modoVideo: ModoGeneracion
    let modeloVideoId: String
    let parametrosVideo: ParametrosFormulario
    let lorasVideo: [LoRAEnPila]
    let ajusteAceleradoraVideo: AjusteAceleradora?
    let componentesElegidos: [String: String]
    let entradaVideo: EntradaImagenEstudio?
    let entradaVideoFinal: EntradaImagenEstudio?
    let modoMusica: ModoGeneracion
    let modeloMusicaId: String
    let duracionMusica: Double
    let pasosMusica: Int
    let bpmMusica: Int
    let compasMusica: String
    let idiomaMusica: String
    let instrumentalMusica: String
    let tonalidadMusica: String
    let acompanamiento: AjustesAcompanamiento
    let semillaMusica: Int
    let semillaMusicaFija: Bool
    let entradaAudioMusica: EntradaImagenEstudio?
    let modoAudio: ModoGeneracion
    let modeloAudioId: String
    let duracionAudio: Double
    let pasosAudio: Int
    let denoiseAudio: Double
    let semillaAudio: Int
    let semillaAudioFija: Bool
    let entradaAudioAudio: EntradaImagenEstudio?
    let modoSFX: ModoGeneracion
    let modeloSFXId: String
    let duracionSFX: Double
    let pasosSFX: Int
    let semillaSFX: Int
    let semillaSFXFija: Bool
    let estilos: [ModalidadEstudio: UUID]
    /// El texto es un solo campo y cada modalidad guarda el suyo en la cola: van los de las que no están a la vista.
    let borradores: [ContenidoBorrador]
    /// Solo si el cambio llega también a la pestaña Voz.
    let voz: FotoFormularioVoz?

    init(_ estudio: AlmacenEstudio, voz: AlmacenEstudioVoz? = nil) {
        modalidad = estudio.modalidad
        prompt = estudio.prompt
        negativo = estudio.negativo
        letra = estudio.letra
        modoImagen = estudio.modoImagen
        modeloId = estudio.modeloId
        parametros = estudio.parametros
        loras = estudio.loras
        ajusteAceleradoraImagen = estudio.ajusteAceleradoraImagen
        usandoPerfilBrida = estudio.usandoPerfilBrida
        semillaFija = estudio.semillaFija
        semilla = estudio.semilla
        entradaImagen = estudio.entradaImagen
        mascara = estudio.mascara
        modoVideo = estudio.modoVideo
        modeloVideoId = estudio.modeloVideoId
        parametrosVideo = estudio.parametrosVideo
        lorasVideo = estudio.lorasVideo
        ajusteAceleradoraVideo = estudio.ajusteAceleradoraVideo
        componentesElegidos = estudio.componentesElegidos
        entradaVideo = estudio.entradaVideo
        entradaVideoFinal = estudio.entradaVideoFinal
        modoMusica = estudio.modoMusica
        modeloMusicaId = estudio.modeloMusicaId
        duracionMusica = estudio.duracionMusica
        pasosMusica = estudio.pasosMusica
        bpmMusica = estudio.bpmMusica
        compasMusica = estudio.compasMusica
        idiomaMusica = estudio.idiomaMusica
        instrumentalMusica = estudio.instrumentalMusica
        tonalidadMusica = estudio.tonalidadMusica
        acompanamiento = estudio.acompanamiento
        semillaMusica = estudio.semillaMusica
        semillaMusicaFija = estudio.semillaMusicaFija
        entradaAudioMusica = estudio.entradaAudioMusica
        modoAudio = estudio.modoAudio
        modeloAudioId = estudio.modeloAudioId
        duracionAudio = estudio.duracionAudio
        pasosAudio = estudio.pasosAudio
        denoiseAudio = estudio.denoiseAudio
        semillaAudio = estudio.semillaAudio
        semillaAudioFija = estudio.semillaAudioFija
        entradaAudioAudio = estudio.entradaAudioAudio
        modoSFX = estudio.modoSFX
        modeloSFXId = estudio.modeloSFXId
        duracionSFX = estudio.duracionSFX
        pasosSFX = estudio.pasosSFX
        semillaSFX = estudio.semillaSFX
        semillaSFXFija = estudio.semillaSFXFija
        estilos = estudio.estilos.estiloActivoPorModalidad
        borradores = ModalidadCola.allCases.filter { $0 != ModalidadCola(estudio.modalidad) }.map(estudio.colaEstudio.borrador)
        self.voz = voz.map(FotoFormularioVoz.init)
    }

    func reponer(en estudio: AlmacenEstudio, voz: AlmacenEstudioVoz? = nil) {
        let otraImagen = estudio.modeloId != modeloId || estudio.modoImagen != modoImagen
        let otroVideo = estudio.modeloVideoId != modeloVideoId || estudio.modoVideo != modoVideo
        // La modalidad va primero: al cambiarla se carga su borrador, y lo de después lo sustituye.
        estudio.modalidad = modalidad
        estudio.prompt = prompt
        estudio.negativo = negativo
        estudio.letra = letra
        estudio.modoImagen = modoImagen
        estudio.modeloId = modeloId
        estudio.parametros = parametros
        estudio.loras = loras
        estudio.ajusteAceleradoraImagen = ajusteAceleradoraImagen
        estudio.usandoPerfilBrida = usandoPerfilBrida
        estudio.semillaFija = semillaFija
        estudio.semilla = semilla
        estudio.entradaImagen = entradaImagen
        estudio.mascara = mascara
        estudio.modoVideo = modoVideo
        estudio.modeloVideoId = modeloVideoId
        estudio.parametrosVideo = parametrosVideo
        estudio.lorasVideo = lorasVideo
        estudio.ajusteAceleradoraVideo = ajusteAceleradoraVideo
        estudio.componentesElegidos = componentesElegidos
        estudio.entradaVideo = entradaVideo
        estudio.entradaVideoFinal = entradaVideoFinal
        estudio.modoMusica = modoMusica
        estudio.modeloMusicaId = modeloMusicaId
        estudio.duracionMusica = duracionMusica
        estudio.pasosMusica = pasosMusica
        estudio.bpmMusica = bpmMusica
        estudio.compasMusica = compasMusica
        estudio.idiomaMusica = idiomaMusica
        estudio.instrumentalMusica = instrumentalMusica
        estudio.tonalidadMusica = tonalidadMusica
        estudio.acompanamiento = acompanamiento
        estudio.semillaMusica = semillaMusica
        estudio.semillaMusicaFija = semillaMusicaFija
        estudio.entradaAudioMusica = entradaAudioMusica
        estudio.modoAudio = modoAudio
        estudio.modeloAudioId = modeloAudioId
        estudio.duracionAudio = duracionAudio
        estudio.pasosAudio = pasosAudio
        estudio.denoiseAudio = denoiseAudio
        estudio.semillaAudio = semillaAudio
        estudio.semillaAudioFija = semillaAudioFija
        estudio.entradaAudioAudio = entradaAudioAudio
        estudio.modoSFX = modoSFX
        estudio.modeloSFXId = modeloSFXId
        estudio.duracionSFX = duracionSFX
        estudio.pasosSFX = pasosSFX
        estudio.semillaSFX = semillaSFX
        estudio.semillaSFXFija = semillaSFXFija
        for (modalidad, id) in estudio.estilos.estiloActivoPorModalidad where estilos[modalidad] != id {
            estudio.estilos.seleccionarEstilo(id: estilos[modalidad], para: modalidad)
        }
        for (modalidad, id) in estilos where estudio.estilos.estiloActivoPorModalidad[modalidad] != id {
            estudio.estilos.seleccionarEstilo(id: id, para: modalidad)
        }
        // Al salir de una modalidad se guarda lo que tenía a la vista, que era la receta: su borrador va después.
        estudio.reponerBorradores(borradores)
        // Las piezas que se comprobaron eran las del otro modelo.
        if otraImagen { estudio.volverAComprobarComponentes(.imagen) }
        if otroVideo { estudio.volverAComprobarComponentes(.video) }
        if let voz { self.voz?.reponer(en: voz) }
    }
}

struct FotoFormularioVoz: Equatable {
    let modo: String
    let plantillaId: String
    let modeloId: String
    let parametros: ParametrosVoz
    let semillaFija: Bool
    let semilla: Int
    let archivo: ArchivoAudioVozState?
    let archivoReferencia: ArchivoAudioVozState?
    let seleccionGaleria: String?
    let consentimiento: ConsentimientoVoz?
    let prompt: String
    let textoReferencia: String
    let instrucciones: String

    init(_ almacen: AlmacenEstudioVoz) {
        modo = almacen.modo
        plantillaId = almacen.plantillaId
        modeloId = almacen.modeloId
        parametros = almacen.parametros
        semillaFija = almacen.semillaFija
        semilla = almacen.semilla
        archivo = almacen.archivo
        archivoReferencia = almacen.archivoReferencia
        seleccionGaleria = almacen.seleccionGaleria
        consentimiento = almacen.consentimiento
        prompt = almacen.prompt
        textoReferencia = almacen.textoReferencia
        instrucciones = almacen.instrucciones
    }

    func reponer(en almacen: AlmacenEstudioVoz) {
        almacen.modo = modo
        almacen.plantillaId = plantillaId
        almacen.modeloId = modeloId
        almacen.parametros = parametros
        almacen.semillaFija = semillaFija
        almacen.semilla = semilla
        almacen.archivo = archivo
        almacen.archivoReferencia = archivoReferencia
        almacen.seleccionGaleria = seleccionGaleria
        almacen.consentimiento = consentimiento
        almacen.prompt = prompt
        almacen.textoReferencia = textoReferencia
        almacen.instrucciones = instrucciones
    }
}

/// Lo que había y lo que se puso encima.
struct VueltaFormularioEstudio {
    let antes: FotoFormularioEstudio
    let despues: FotoFormularioEstudio
    let seleccion: String?
    /// El formulario de Voz al que también llegó el cambio.
    var voz: AlmacenEstudioVoz?
    /// Lo de encima salió de deshacer: es lo que la persona quería tener, no otra receta.
    var deshecha = false
}

extension AlmacenEstudio {
    /// Hace un cambio que pisa el formulario y guarda cómo estaba.
    /// - Parameter encadenado: un retoque sobre lo recuperado (un estilo): se vuelve a lo de antes de recuperar, aunque
    ///   entre medias se haya escrito algo.
    @discardableResult
    func conVuelta<R>(voz: AlmacenEstudioVoz? = nil, encadenado: Bool = false, _ cambio: () -> R) -> R {
        let previa = vueltaFormulario
        let voz = voz ?? previa?.voz
        let antes = FotoFormularioEstudio(self, voz: voz), seleccion = seleccionGaleria
        let resultado = cambio()
        let despues = FotoFormularioEstudio(self, voz: voz)
        // Dos recuperaciones seguidas sin tocar nada: sigue a salvo lo que se estaba escribiendo, no la primera.
        let origen = previa.flatMap { !$0.deshecha && (encadenado || $0.despues == antes) ? $0 : nil }
        guard despues != (origen?.antes ?? antes) else { return resultado }
        vueltaFormulario = VueltaFormularioEstudio(antes: origen?.antes ?? antes, despues: despues,
                                                   seleccion: origen?.seleccion ?? seleccion, voz: voz)
        return resultado
    }

    /// Repone lo que había. También se puede deshacer: lo escrito después de recuperar tampoco se pierde.
    func deshacerVuelta() {
        guard let vuelta = vueltaFormulario else { return }
        let ahora = FotoFormularioEstudio(self, voz: vuelta.voz), seleccion = seleccionGaleria
        vuelta.antes.reponer(en: self, voz: vuelta.voz)
        seleccionGaleria = vuelta.seleccion
        avisoReceta = TextosZona02c.t("estudio.vuelta-deshecha")
        vueltaFormulario = VueltaFormularioEstudio(antes: ahora, despues: vuelta.antes, seleccion: seleccion,
                                                   voz: vuelta.voz, deshecha: true)
    }

    /// El aviso de la receta, solo en la modalidad a la que se cargó.
    func avisoReceta(en modalidad: ModalidadEstudio) -> String? {
        modalidadAviso == modalidad ? avisoReceta : nil
    }
}
