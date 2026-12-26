//
//  RecuperacionEstudio.swift — instantánea de la sesión del Estudio.
//
//  El Estudio no escribe el borrador en disco al abrir la sección ni por
//  autosave tradicional; esto añade una copia exacta del borrador y del trabajo
//  en curso para que sobreviva a una terminación forzada. Es lógica pura: sin
//  E/S, sin preferencias, sin procesos. El almacenamiento y el registro
//  viven en `AlmacenRecuperacionEstudio` (GestorModelos).
//

import Foundation

/// Parámetros del formulario de Imagen y Vídeo tal como se guardan.
public struct ParametrosRecuperacion: Codable, Equatable, Sendable {
    public var ancho: Int
    public var alto: Int
    public var pasos: Int
    public var pasosAlto: Int
    public var cfg: Double?
    public var guia: Double?
    public var sampler: String?
    public var scheduler: String?
    public var denoise: Double
    public var factor: Double
    public var metodo: String
    public var escalaFinal: Double
    public var fotogramas: Int
    public var redactar: Bool?

    public init(ancho: Int, alto: Int, pasos: Int, pasosAlto: Int = 10,
                cfg: Double? = nil, guia: Double? = nil,
                sampler: String? = nil, scheduler: String? = nil,
                denoise: Double = 0.65, factor: Double = 2,
                metodo: String = "lanczos", escalaFinal: Double = 1,
                fotogramas: Int = 124, redactar: Bool? = nil) {
        self.ancho = ancho
        self.alto = alto
        self.pasos = pasos
        self.pasosAlto = pasosAlto
        self.cfg = cfg
        self.guia = guia
        self.sampler = sampler
        self.scheduler = scheduler
        self.denoise = denoise
        self.factor = factor
        self.metodo = metodo
        self.escalaFinal = escalaFinal
        self.fotogramas = fotogramas
        self.redactar = redactar
    }
}

/// LoRA de la pila restaurada: identidad y pesos, sin afirmación de verificación.
public struct LoRARecuperacion: Codable, Equatable, Sendable {
    public var id: String
    public var nombre: String
    public var peso: Double
    public var pesoClip: Double

    public init(id: String, nombre: String, peso: Double, pesoClip: Double) {
        self.id = id
        self.nombre = nombre
        self.peso = peso
        self.pesoClip = pesoClip
    }
}

/// Trabajo tal como se guarda: el estado vivo se relee al reabrir.
public struct TrabajoRecuperacion: Codable, Equatable, Sendable {
    public var jobId: String
    /// La del trabajo, que puede no ser la pestaña que se veía. Las copias anteriores no la llevan.
    public var modalidad: String?
    public var estado: String
    public var paso: String?
    public var hechos: Int?
    public var total: Int?
    public var cancelable: Bool

    public init(jobId: String, modalidad: String? = nil, estado: String, paso: String? = nil,
                hechos: Int? = nil, total: Int? = nil, cancelable: Bool = false) {
        self.jobId = jobId
        self.modalidad = modalidad
        self.estado = estado
        self.paso = paso
        self.hechos = hechos
        self.total = total
        self.cancelable = cancelable
    }

    /// Estados que el Estudio considera terminados (misma lista que `TrabajoEstudio`).
    public var terminado: Bool { ["completado", "fallido", "cancelado", "error"].contains(estado) }
}

/// Vídeo de la Galería del que salió un fotograma. Viaja dentro de la
/// entrada (formulario, recuperación y cola), así que se mueve, se quita o se
/// sustituye con ella. No guarda rutas: el vídeo se abre por su `jobId`.
public struct OrigenContinuacionVideo: Codable, Equatable, Sendable {
    public var jobId: String
    /// Faltan cuando el origen se recupera de una receta, que solo guarda el identificador.
    public var fecha: String?
    public var segundo: Double?

    public init(jobId: String, fecha: String? = nil, segundo: Double? = nil) {
        self.jobId = jobId
        self.fecha = fecha
        self.segundo = segundo
    }
}

/// Imagen de entrada (o audio de música) tal como se guarda. Solo la ruta: el
/// archivo se vuelve a validar al restaurar; si no existe, se descarta.
public struct EntradaRecuperacion: Codable, Equatable, Sendable {
    public var ruta: String
    public var nombre: String
    public var bytes: Int
    public var mime: String
    public var origen: OrigenContinuacionVideo?

    public init(ruta: String, nombre: String, bytes: Int, mime: String,
                origen: OrigenContinuacionVideo? = nil) {
        self.ruta = ruta
        self.nombre = nombre
        self.bytes = bytes
        self.mime = mime
        self.origen = origen
    }
}

/// Borrador de Imagen.
public struct SnapshotImagen: Codable, Equatable, Sendable {
    public var modo: String
    public var prompt: String
    public var negativo: String
    public var modeloId: String
    public var parametros: ParametrosRecuperacion
    public var semillaFija: Bool
    public var semilla: Int
    public var loras: [LoRARecuperacion]
    public var entrada: EntradaRecuperacion?

    public init(modo: String, prompt: String, negativo: String, modeloId: String,
                parametros: ParametrosRecuperacion, semillaFija: Bool, semilla: Int,
                loras: [LoRARecuperacion], entrada: EntradaRecuperacion? = nil) {
        self.modo = modo
        self.prompt = prompt
        self.negativo = negativo
        self.modeloId = modeloId
        self.parametros = parametros
        self.semillaFija = semillaFija
        self.semilla = semilla
        self.loras = loras
        self.entrada = entrada
    }
}

/// Borrador de Vídeo.
public struct SnapshotVideo: Codable, Equatable, Sendable {
    public var modo: String
    public var prompt: String
    public var parametros: ParametrosRecuperacion
    public var modeloId: String
    public var loras: [LoRARecuperacion]
    public var entrada: EntradaRecuperacion?
    /// Último fotograma del modo `flf2vid`.
    public var entradaFinal: EntradaRecuperacion?

    public init(modo: String, prompt: String, parametros: ParametrosRecuperacion,
                modeloId: String, loras: [LoRARecuperacion] = [],
                entrada: EntradaRecuperacion? = nil,
                entradaFinal: EntradaRecuperacion? = nil) {
        self.modo = modo
        self.prompt = prompt
        self.parametros = parametros
        self.modeloId = modeloId
        self.loras = loras
        self.entrada = entrada
        self.entradaFinal = entradaFinal
    }
}

/// Borrador de Música.
public struct SnapshotMusica: Codable, Equatable, Sendable {
    public var modo: String
    public var prompt: String
    public var letra: String
    public var modeloId: String
    public var duracion: Double
    public var pasos: Int
    public var bpm: Int
    public var compas: String
    public var idioma: String
    public var tonalidad: String
    public var semillaFija: Bool
    public var semilla: Int
    public var entradaAudio: EntradaRecuperacion?
    public var acompanamiento: AjustesAcompanamiento?

    public init(modo: String, prompt: String, letra: String, modeloId: String,
                duracion: Double, pasos: Int, bpm: Int, compas: String,
                idioma: String, tonalidad: String, semillaFija: Bool, semilla: Int,
                entradaAudio: EntradaRecuperacion? = nil, acompanamiento: AjustesAcompanamiento? = nil) {
        self.modo = modo
        self.prompt = prompt
        self.letra = letra
        self.modeloId = modeloId
        self.duracion = duracion
        self.pasos = pasos
        self.bpm = bpm
        self.compas = compas
        self.idioma = idioma
        self.tonalidad = tonalidad
        self.semillaFija = semillaFija
        self.semilla = semilla
        self.entradaAudio = entradaAudio
        self.acompanamiento = acompanamiento
    }
}

/// Borrador de Audio general (texto a audio y transformación).
public struct SnapshotAudio: Codable, Equatable, Sendable {
    public var modo: String
    public var prompt: String
    public var modeloId: String
    public var duracion: Double
    public var pasos: Int
    public var denoise: Double
    public var semillaFija: Bool
    public var semilla: Int
    public var entradaAudio: EntradaRecuperacion?

    public init(modo: String, prompt: String, modeloId: String, duracion: Double,
                pasos: Int, denoise: Double, semillaFija: Bool, semilla: Int,
                entradaAudio: EntradaRecuperacion? = nil) {
        self.modo = modo
        self.prompt = prompt
        self.modeloId = modeloId
        self.duracion = duracion
        self.pasos = pasos
        self.denoise = denoise
        self.semillaFija = semillaFija
        self.semilla = semilla
        self.entradaAudio = entradaAudio
    }
}

/// Borrador de Efectos de sonido.
public struct SnapshotSFX: Codable, Equatable, Sendable {
    public var modo: String
    public var prompt: String
    public var modeloId: String
    public var duracion: Double
    public var pasos: Int
    public var semillaFija: Bool
    public var semilla: Int

    public init(modo: String, prompt: String, modeloId: String, duracion: Double,
                pasos: Int, semillaFija: Bool, semilla: Int) {
        self.modo = modo
        self.prompt = prompt
        self.modeloId = modeloId
        self.duracion = duracion
        self.pasos = pasos
        self.semillaFija = semillaFija
        self.semilla = semilla
    }
}

/// Instantánea exacta de la sesión del Estudio que Brida acaba de ver.
public struct SnapshotRecuperacionEstudio: Codable, Equatable, Sendable {
    public static let version = 1
    public static let modalidades = ["imagen", "video", "musica", "sfx", "audio"]

    public var version: Int
    public var modalidad: String
    public var imagen: SnapshotImagen?
    public var video: SnapshotVideo?
    public var musica: SnapshotMusica?
    public var audio: SnapshotAudio?
    public var sfx: SnapshotSFX?
    public var trabajo: TrabajoRecuperacion?
    public var registradoEn: Date

    public init(version: Int = Self.version, modalidad: String,
                imagen: SnapshotImagen? = nil, video: SnapshotVideo? = nil,
                musica: SnapshotMusica? = nil, sfx: SnapshotSFX? = nil, audio: SnapshotAudio? = nil,
                trabajo: TrabajoRecuperacion? = nil,
                registradoEn: Date = Date()) {
        self.version = version
        self.modalidad = modalidad
        self.imagen = imagen
        self.video = video
        self.musica = musica
        self.audio = audio
        self.sfx = sfx
        self.trabajo = trabajo
        self.registradoEn = registradoEn
    }

    /// `true` si la instantánea describe algo que merece ofrecer «Reanudar»:
    /// un borrador con contenido o un trabajo activo.
    public var tieneContenido: Bool {
        if trabajo != nil { return true }
        switch modalidad {
        case "imagen":
            guard let imagen else { return false }
            return !imagen.prompt.isEmpty
                || !imagen.negativo.isEmpty
                || !imagen.loras.isEmpty
                || imagen.entrada != nil
        case "video":
            guard let video else { return false }
            return !video.prompt.isEmpty
                || !video.loras.isEmpty
                || video.entrada != nil
        case "musica":
            guard let musica else { return false }
            return !musica.letra.isEmpty
                || !musica.prompt.isEmpty
                || musica.entradaAudio != nil
        case "audio":
            guard let audio else { return false }
            return !audio.prompt.isEmpty || audio.entradaAudio != nil
        case "sfx":
            guard let sfx else { return false }
            return !sfx.prompt.isEmpty
        default:
            return false
        }
    }

    /// Fallos de validación; lista vacía si es aceptable.
    public func problemas() -> [String] {
        var fallos: [String] = []
        if version != Self.version { fallos.append(TextosZona02e.t("core.recuperacion-estudio.version-no-soportada", version)) }
        guard Self.modalidades.contains(modalidad) else {
            fallos.append(TextosZona02e.t("core.recuperacion-estudio.modalidad-desconocida", modalidad))
            return fallos
        }
        if let nino = trabajo {
            if !TrabajoRecuperacion.validoId(nino.jobId) { fallos.append(TextosZona02e.t("core.recuperacion-estudio.trabajo-con-id-invalido")) }
            if !TrabajoRecuperacion.estadosConocidos.contains(nino.estado) { fallos.append(TextosZona02e.t("core.recuperacion-estudio.trabajo-con-estado-desconocido", nino.estado)) }
        }
        return fallos
    }

    public var esValido: Bool { problemas().isEmpty }

    /// Texto corto para la banda: qué se recuperó.
    public func resumir() -> String {
        let nombre = ModalidadRecuperacion.nombre(modalidad)
        guard let trabajo else { return TextosZona02e.t("core.recuperacion.borrador", nombre) }
        let clave = trabajo.terminado
            ? "core.recuperacion.borrador.generacion-terminada"
            : "core.recuperacion.borrador.generacion-en-curso"
        return TextosZona02e.t(clave, nombre)
    }

    /// Detalle para el registro, donde la columna de modalidad ya muestra el nombre.
    public func resumirParaRegistro() -> String {
        guard let trabajo else { return TextosZona02e.t("core.recuperacion.registro.borrador") }
        let clave = trabajo.terminado
            ? "core.recuperacion.registro.generacion-terminada"
            : "core.recuperacion.registro.generacion-en-curso"
        return TextosZona02e.t(clave)
    }
}

extension TrabajoRecuperacion {
    /// Identificador de trabajo: alfanumérico y «-_».
    static func validoId(_ texto: String) -> Bool {
        !texto.isEmpty && texto.count <= 64
            && !texto.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) && $0.value != 0x2D && $0.value != 0x5F }
    }

    static let estadosConocidos: [String] = ["aceptado", "ejecutando", "completado", "fallido", "cancelando", "cancelado", "error"]
}

// MARK: - Registro de recuperación (apéndice, JSONL)

/// Línea del registro de recuperación, append-only.
public struct LineaRegistroRecuperacion: Codable, Equatable, Sendable {
    public var tipo: String
    public var modalidad: String
    public var jobId: String?
    public var detalle: String?
    public var fecha: Date

    public init(tipo: String, modalidad: String, jobId: String? = nil,
                detalle: String? = nil, fecha: Date = Date()) {
        self.tipo = tipo
        self.modalidad = modalidad
        self.jobId = jobId
        self.detalle = detalle
        self.fecha = fecha
    }

    public static let recuperado = "recuperado"
    public static let descartado = "descartado"
}
