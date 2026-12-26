//
//  Generar.swift — DTOs aditivos y tolerantes del Estudio (propuesta de
//  `generar`)
//
//  El backend se está implementando por etapas: todo lo que aún no publica es
//  opcional y los enums admiten un caso `desconocido` para no invalidar una
//  respuesta futura. Ninguna vista decide aquí; solo se modela el contrato.
//

import Foundation

public enum TipoGeneracion: String, Codable, Sendable, Equatable, CaseIterable {
    case imagen, video, voz, musica, audio, sfx
    /// Clave exacta que publican las plantillas de voz del backend (`audio_voz`);
    /// `voz` sigue siendo la clave de la galería y de la interfaz del Estudio.
    case audioVoz = "audio_voz"
    case tresD = "3d"
    case desconocido

    public init(from decoder: Decoder) throws {
        let valor = try decoder.singleValueContainer().decode(String.self)
        self = TipoGeneracion(rawValue: valor) ?? .desconocido
    }
}

public enum ModoGeneracion: String, Codable, Sendable, Equatable {
    // Imagen.
    case txt2img, img2img, inpaint, upscale
    // Vídeo: ambas denominaciones publicadas en las dos fuentes.
    case txt2vid, img2vid, flf2vid, txt2video, img2video, fl2va, ref2va
    // Voz y música.
    case tts, stt, sttStream = "stt_stream", realtime, clone, convert
    case txt2music, cover, acompanamiento, txt2sfx
    // Audio general del Estudio: texto a audio y transformación de un audio de entrada.
    case txt2audio, audio2audio
    case generar, continuar, instrumental
    case imageToGaussianSplat = "image_to_gaussian_splat"
    case desconocido

    public init(from decoder: Decoder) throws {
        let valor = try decoder.singleValueContainer().decode(String.self)
        self = ModoGeneracion(rawValue: valor) ?? .desconocido
    }
}

public struct PlantillaGenerar: Codable, Sendable, Equatable {
    public let id: String
    public let version: Int?

    public init(id: String, version: Int? = nil) {
        self.id = id
        self.version = version
    }

    /// Referencia de `generar-recursos` («sdxl-txt2img@v1»). `nil` si no
    /// tiene esa forma exacta: no se adivina una versión.
    public init?(referencia: String) {
        let partes = referencia.split(separator: "@", omittingEmptySubsequences: false)
        guard partes.count == 2, !partes[0].isEmpty, partes[1].hasPrefix("v"),
              let version = Int(partes[1].dropFirst()), version >= 0 else { return nil }
        self.init(id: String(partes[0]), version: version)
    }
}

/// Identidad del modelo: ComfyUI exige `{id, sha256}` y MFLUX `{id, revision}`.
public struct ModeloGenerar: Codable, Sendable, Equatable {
    public let id: String
    public let sha256: String?
    public let revision: String?

    public init(id: String, sha256: String? = nil, revision: String? = nil) {
        self.id = id
        self.sha256 = sha256
        self.revision = revision
    }
}

/// Parámetros tipados. Se aceptan las claves de `generar` (español) y sus alias
/// en inglés al decodificar; al enviar se usan las del contrato.
public struct ParametrosGeneracion: Codable, Sendable, Equatable {
    public let ancho: Int?
    public let alto: Int?
    public let pasos: Int?
    /// Wan 2.2 A14B: pasos del experto de ruido alto (`pasos_alto`); el resto los hace el bajo.
    public let pasosAlto: Int?
    public let cfg: Double?
    /// Guía destilada de Flux (`guia` en las plantillas flux y mflux-flux).
    public let guia: Double?
    public let seed: Int?
    public let lote: Int?
    public let segundos: Double?
    public let fps: Int?
    public let fotogramas: Int?
    public let denoise: Double?
    public let sampler: String?
    public let scheduler: String?
    public let cuantizacion: String?
    /// Upscale simple (`factor`, `metodo`) y con modelo (`escala_final`).
    public let factor: Double?
    public let metodo: String?
    public let escalaFinal: Double?
    /// Duración pedida de música, en segundos.
    public let duracion: Double?
    /// ACE Music: canción entera sin letra («sí») o con letra («no»).
    public let instrumental: String?
    /// ACE-Step 1.5: tempo, compás, idioma y tonalidad.
    public let bpm: Int?
    public let compas: String?
    public let idioma: String?
    public let tonalidad: String?
    /// Voz (Kokoro y clonación): voz, velocidad, temperatura y ajuste de longitud.
    public let voz: String?
    public let velocidad: Double?
    public let temperatura: Double?
    public let ajusteLongitud: Double?
    /// Acompañamiento: qué instrumentos toca y cuánto pesan el estilo, la pista y ese papel.
    public let papel: String?
    public let cfgEstilo: Double?
    public let cfgAudio: Double?
    public let cfgPapel: Double?
    /// Ideogram 4.6: un modelo de lenguaje amplía el texto antes de generar.
    public let redactar: Bool?
    /// TRELLIS.2: la resolución de la malla. Solo se lee de las recetas; el 3D envía sus parámetros por su cuenta.
    public let pipeline: String?

    public enum CodingKeys: String, CodingKey {
        case ancho, alto, pasos, cfg, guia, seed, lote, segundos, fps, denoise, sampler, scheduler, cuantizacion
        case fotogramas, frames, width, height, steps, factor, metodo, duracion
        case pasosAlto = "pasos_alto"
        case bpm, compas, idioma, tonalidad, instrumental
        case escalaFinal = "escala_final"
        case voz, velocidad, temperatura
        case ajusteLongitud = "ajuste_longitud"
        case papel, redactar, pipeline
        case cfgEstilo = "cfg_estilo"
        case cfgAudio = "cfg_audio"
        case cfgPapel = "cfg_papel"
    }

    public init(ancho: Int? = nil, alto: Int? = nil, pasos: Int? = nil, cfg: Double? = nil,
                guia: Double? = nil, seed: Int? = nil, lote: Int? = nil, segundos: Double? = nil, fps: Int? = nil,
                fotogramas: Int? = nil, denoise: Double? = nil, sampler: String? = nil,
                scheduler: String? = nil, cuantizacion: String? = nil, factor: Double? = nil,
                metodo: String? = nil, escalaFinal: Double? = nil, duracion: Double? = nil,
                instrumental: String? = nil,
                bpm: Int? = nil, compas: String? = nil, idioma: String? = nil,
                tonalidad: String? = nil, voz: String? = nil, velocidad: Double? = nil,
                temperatura: Double? = nil, ajusteLongitud: Double? = nil,
                pasosAlto: Int? = nil, papel: String? = nil, cfgEstilo: Double? = nil,
                cfgAudio: Double? = nil, cfgPapel: Double? = nil, redactar: Bool? = nil) {
        self.ancho = ancho; self.alto = alto; self.pasos = pasos; self.cfg = cfg; self.guia = guia
        self.pasosAlto = pasosAlto
        self.seed = seed; self.lote = lote; self.segundos = segundos; self.fps = fps
        self.fotogramas = fotogramas; self.denoise = denoise; self.sampler = sampler
        self.scheduler = scheduler; self.cuantizacion = cuantizacion
        self.factor = factor; self.metodo = metodo; self.escalaFinal = escalaFinal
        self.duracion = duracion; self.instrumental = instrumental
        self.bpm = bpm; self.compas = compas; self.idioma = idioma; self.tonalidad = tonalidad
        self.voz = voz; self.velocidad = velocidad; self.temperatura = temperatura
        self.ajusteLongitud = ajusteLongitud
        self.papel = papel; self.cfgEstilo = cfgEstilo; self.cfgAudio = cfgAudio; self.cfgPapel = cfgPapel
        self.redactar = redactar
        pipeline = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func entero(_ es: CodingKeys, _ en: CodingKeys) -> Int? {
            (try? c.decodeIfPresent(Int.self, forKey: es)) ?? (try? c.decodeIfPresent(Int.self, forKey: en))
        }
        func decimal(_ clave: CodingKeys) -> Double? {
            guard let entero = try? c.decodeIfPresent(Int.self, forKey: clave) else {
                return try? c.decodeIfPresent(Double.self, forKey: clave)
            }
            return Double(entero)
        }
        ancho = entero(.ancho, .width)
        alto = entero(.alto, .height)
        pasos = entero(.pasos, .steps)
        pasosAlto = try? c.decodeIfPresent(Int.self, forKey: .pasosAlto)
        cfg = decimal(.cfg)
        guia = decimal(.guia)
        seed = try? c.decodeIfPresent(Int.self, forKey: .seed)
        lote = try? c.decodeIfPresent(Int.self, forKey: .lote)
        segundos = decimal(.segundos)
        fps = try? c.decodeIfPresent(Int.self, forKey: .fps)
        fotogramas = entero(.fotogramas, .frames)
        denoise = decimal(.denoise)
        sampler = try? c.decodeIfPresent(String.self, forKey: .sampler)
        scheduler = try? c.decodeIfPresent(String.self, forKey: .scheduler)
        cuantizacion = try? c.decodeIfPresent(String.self, forKey: .cuantizacion)
        factor = decimal(.factor)
        metodo = try? c.decodeIfPresent(String.self, forKey: .metodo)
        escalaFinal = decimal(.escalaFinal)
        duracion = decimal(.duracion)
        instrumental = try c.decodeIfPresent(String.self, forKey: .instrumental)
        bpm = try? c.decodeIfPresent(Int.self, forKey: .bpm)
        compas = try? c.decodeIfPresent(String.self, forKey: .compas)
        idioma = try? c.decodeIfPresent(String.self, forKey: .idioma)
        tonalidad = try? c.decodeIfPresent(String.self, forKey: .tonalidad)
        voz = try? c.decodeIfPresent(String.self, forKey: .voz)
        velocidad = decimal(.velocidad)
        temperatura = decimal(.temperatura)
        ajusteLongitud = decimal(.ajusteLongitud)
        papel = try c.decodeIfPresent(String.self, forKey: .papel)
        cfgEstilo = decimal(.cfgEstilo)
        cfgAudio = decimal(.cfgAudio)
        cfgPapel = decimal(.cfgPapel)
        redactar = try c.decodeIfPresent(Bool.self, forKey: .redactar)
        pipeline = try? c.decodeIfPresent(String.self, forKey: .pipeline)
    }

    /// Al enviar solo se usan las claves, nunca los alias en inglés aceptados
    /// al decodificar.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(ancho, forKey: .ancho)
        try c.encodeIfPresent(alto, forKey: .alto)
        try c.encodeIfPresent(pasos, forKey: .pasos)
        try c.encodeIfPresent(pasosAlto, forKey: .pasosAlto)
        try c.encodeIfPresent(cfg, forKey: .cfg)
        try c.encodeIfPresent(guia, forKey: .guia)
        try c.encodeIfPresent(seed, forKey: .seed)
        try c.encodeIfPresent(lote, forKey: .lote)
        try c.encodeIfPresent(segundos, forKey: .segundos)
        try c.encodeIfPresent(fps, forKey: .fps)
        try c.encodeIfPresent(fotogramas, forKey: .fotogramas)
        try c.encodeIfPresent(denoise, forKey: .denoise)
        try c.encodeIfPresent(sampler, forKey: .sampler)
        try c.encodeIfPresent(scheduler, forKey: .scheduler)
        try c.encodeIfPresent(cuantizacion, forKey: .cuantizacion)
        try c.encodeIfPresent(factor, forKey: .factor)
        try c.encodeIfPresent(metodo, forKey: .metodo)
        try c.encodeIfPresent(escalaFinal, forKey: .escalaFinal)
        try c.encodeIfPresent(duracion, forKey: .duracion)
        try c.encodeIfPresent(instrumental, forKey: .instrumental)
        try c.encodeIfPresent(bpm, forKey: .bpm)
        try c.encodeIfPresent(compas, forKey: .compas)
        try c.encodeIfPresent(idioma, forKey: .idioma)
        try c.encodeIfPresent(tonalidad, forKey: .tonalidad)
        try c.encodeIfPresent(temperatura, forKey: .temperatura)
        try c.encodeIfPresent(papel, forKey: .papel)
        try c.encodeIfPresent(cfgEstilo, forKey: .cfgEstilo)
        try c.encodeIfPresent(cfgAudio, forKey: .cfgAudio)
        try c.encodeIfPresent(cfgPapel, forKey: .cfgPapel)
        try c.encodeIfPresent(redactar, forKey: .redactar)
    }

    /// Solo lo que la plantilla declara: el backend rechaza la petición entera si lleva un parámetro de más.
    public func limitados(a reglas: [String: ReglaParametroGenerar]) throws -> ParametrosGeneracion {
        let todos = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
        let declarados = todos.filter { reglas[$0.key] != nil }
        return try JSONDecoder().decode(ParametrosGeneracion.self, from: JSONSerialization.data(withJSONObject: declarados))
    }
}

/// Lo que se elige al acompañar una pista. Los valores de partida son los que recomienda Magenta RealTime.
public struct AjustesAcompanamiento: Codable, Equatable, Sendable {
    public var papel = "bass"
    public var temperatura = 1.0
    public var cfgEstilo = 1.4
    public var cfgAudio = 0.6
    public var cfgPapel = 3.6

    public init() {}

    public init(reglas: [String: ReglaParametroGenerar]) {
        papel = reglas["papel"]?.defecto?.texto ?? reglas["papel"]?.valores.first ?? papel
        temperatura = reglas["temperatura"]?.defecto?.numero ?? temperatura
        cfgEstilo = reglas["cfg_estilo"]?.defecto?.numero ?? cfgEstilo
        cfgAudio = reglas["cfg_audio"]?.defecto?.numero ?? cfgAudio
        cfgPapel = reglas["cfg_papel"]?.defecto?.numero ?? cfgPapel
    }

    public init(_ p: ParametrosGeneracion) {
        papel = p.papel ?? papel
        temperatura = p.temperatura ?? temperatura
        cfgEstilo = p.cfgEstilo ?? cfgEstilo
        cfgAudio = p.cfgAudio ?? cfgAudio
        cfgPapel = p.cfgPapel ?? cfgPapel
    }

    public var parametros: ParametrosGeneracion {
        ParametrosGeneracion(temperatura: temperatura, papel: papel, cfgEstilo: cfgEstilo,
                             cfgAudio: cfgAudio, cfgPapel: cfgPapel)
    }
}

/// Velocidad del acompañamiento medida en este Mac: segundos de audio por segundo de generación.
public struct MedidaTiempoRealMagenta: Codable, Sendable, Equatable {
    public let factor: Double
    public let tiempoReal: Bool

    public enum CodingKeys: String, CodingKey {
        case factor
        case tiempoReal = "tiempo_real"
    }
}

public struct LoRAGenerar: Codable, Sendable, Equatable {
    public let id: String
    public let sha256: String?
    public let baseModel: String?
    /// Wan 2.2 A14B: a qué experto se aplica (`alto` o `bajo`); en las demás plantillas, nil.
    public let modelo: String?
    public let pesoModelo: Double?
    public let pesoClip: Double?

    public enum CodingKeys: String, CodingKey {
        case id, sha256, modelo
        case baseModel = "base_model"
        case pesoModelo = "peso_modelo"
        case pesoClip = "peso_clip"
    }

    public init(id: String, sha256: String? = nil, baseModel: String? = nil,
                pesoModelo: Double? = nil, pesoClip: Double? = nil, modelo: String? = nil) {
        self.id = id; self.sha256 = sha256; self.baseModel = baseModel
        self.pesoModelo = pesoModelo; self.pesoClip = pesoClip; self.modelo = modelo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        baseModel = try? c.decodeIfPresent(String.self, forKey: .baseModel)
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo)
        pesoModelo = try? c.decodeIfPresent(Double.self, forKey: .pesoModelo)
        pesoClip = try? c.decodeIfPresent(Double.self, forKey: .pesoClip)
    }

    /// `base_model` solo clasifica la LoRA localmente para validar compatibilidad;
    /// `trabajo` rechaza esa clave y acepta únicamente identidad, hash, pesos y,
    /// en un flujo de dos modelos, a cuál se aplica.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(sha256, forKey: .sha256)
        try c.encodeIfPresent(modelo, forKey: .modelo)
        try c.encodeIfPresent(pesoModelo, forKey: .pesoModelo)
        try c.encodeIfPresent(pesoClip, forKey: .pesoClip)
    }
}

/// Entrada de `generar`: rol declarado por la plantilla y ruta bajo
/// `<biblioteca>/generaciones`. El backend valida la firma, el sha256 y el
/// realpath; la app solo nombra el rol y la ruta que ya ha comprobado.
public struct EntradaImagenGenerar: Codable, Sendable, Equatable {
    public let rol: String
    public let ruta: String
    public let origenJobId: String?

    public init(rol: String, ruta: String, origenJobId: String? = nil) {
        self.rol = rol
        self.ruta = ruta
        self.origenJobId = origenJobId
    }

    private enum CodingKeys: String, CodingKey {
        case rol, ruta
        case origenJobId = "origen_job_id"
    }
}

public struct EntradaGenerar: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tipo: TipoGeneracion
    public let modo: ModoGeneracion
    public let motorId: String
    public let plantilla: PlantillaGenerar
    public let modelo: ModeloGenerar?
    public let prompt: String?
    public let negativo: String?
    /// Texto privado de música: solo va a la receta, nunca al estado ni a errores.
    public let letra: String?
    public let parametros: ParametrosGeneracion
    public let loras: [LoRAGenerar]
    public let entradas: [EntradaImagenGenerar]
    /// Vídeo `generar`: componentes elegidos con su sha256.
    public let componentes: ComponentesGenerar?
    public let controlnet: [String]
    /// Contenido adulto por omisión en la generación local.
    public let contenidoAdultos = true
    /// Las salidas se purgan tras 24 h hasta que se guarden.
    public let efimero: Bool
    public let operacionId: String?

    /// `controlnet` no se envía: el backend rechaza cualquier campo que no
    /// conozca y la etapa 1 de `generar` aún no lo admite.
    public enum CodingKeys: String, CodingKey {
        case tipo, modo, plantilla, modelo, prompt, negativo, letra, parametros, loras, entradas, componentes
        case versionContrato = "version_contrato"
        case motorId = "motor_id"
        case contenidoAdultos = "contenido_adultos"
        case efimero
        case operacionId = "operacion_id"
    }

    public init(tipo: TipoGeneracion, modo: ModoGeneracion, motorId: String,
                plantilla: PlantillaGenerar, modelo: ModeloGenerar?, prompt: String? = nil,
                negativo: String? = nil, letra: String? = nil,
                parametros: ParametrosGeneracion = ParametrosGeneracion(),
                loras: [LoRAGenerar] = [], entradas: [EntradaImagenGenerar] = [],
                componentes: ComponentesGenerar? = nil, controlnet: [String] = [], efimero: Bool = true,
                operacionId: String? = nil) {
        self.tipo = tipo; self.modo = modo; self.motorId = motorId
        self.plantilla = plantilla; self.modelo = modelo; self.prompt = prompt; self.negativo = negativo
        self.letra = letra
        self.parametros = parametros; self.loras = loras; self.entradas = entradas
        self.componentes = componentes; self.controlnet = controlnet
        self.efimero = efimero
        self.operacionId = operacionId
    }

    /// `modelo` se envía siempre: las plantillas sin modelo exigen `null`, no
    /// una clave ausente. El resto de opcionales se omite como en la etapa 1.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(tipo, forKey: .tipo)
        try c.encode(modo, forKey: .modo)
        try c.encode(motorId, forKey: .motorId)
        try c.encode(plantilla, forKey: .plantilla)
        try c.encode(modelo, forKey: .modelo)
        try c.encodeIfPresent(prompt, forKey: .prompt)
        try c.encodeIfPresent(negativo, forKey: .negativo)
        try c.encodeIfPresent(letra, forKey: .letra)
        try c.encode(parametros, forKey: .parametros)
        try c.encode(loras, forKey: .loras)
        try c.encode(entradas, forKey: .entradas)
        try c.encodeIfPresent(componentes, forKey: .componentes)
        try c.encode(contenidoAdultos, forKey: .contenidoAdultos)
        try c.encode(efimero, forKey: .efimero)
        try c.encodeIfPresent(operacionId, forKey: .operacionId)
    }
}

/// Aceptación del trabajo. No expone rutas de destino arbitrarias.
public struct RespuestaGenerar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let estado: EstadoTrabajo
    public let cancelable: Bool?
    public let posicion: Int?
    public let progreso: ProgresoTrabajo?
    public let red: RedDeclarada?
    public let error: ErrorContrato
    public let efimero: Bool?
    public let guardada: String?
    public let efimeraHuella: String?
    public let operacionId: String?

    public enum CodingKeys: String, CodingKey {
        case estado, cancelable, posicion, progreso, red, error, efimero, guardada
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case efimeraHuella = "efimera_huella"
        case operacionId = "operacion_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        estado = (try? c.decode(EstadoTrabajo.self, forKey: .estado)) ?? .error
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        posicion = try? c.decodeIfPresent(Int.self, forKey: .posicion)
        progreso = try? c.decodeIfPresent(ProgresoTrabajo.self, forKey: .progreso)
        red = try? c.decodeIfPresent(RedDeclarada.self, forKey: .red)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        efimero = try? c.decodeIfPresent(Bool.self, forKey: .efimero)
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
        operacionId = try? c.decodeIfPresent(String.self, forKey: .operacionId)
    }
}

public struct VistaPreviaGenerar: Codable, Sendable, Equatable {
    public let ruta: String?
    public let mime: String?
    public let bytes: Int?
    public let paso: String?

    public enum CodingKeys: String, CodingKey { case ruta, mime, bytes, paso }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruta = try? c.decodeIfPresent(String.self, forKey: .ruta)
        mime = try? c.decodeIfPresent(String.self, forKey: .mime)
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        // El backend real publica el paso como número; el provisional, como texto.
        paso = (try? c.decodeIfPresent(String.self, forKey: .paso))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .paso)).flatMap { $0.map(String.init) }
    }
}

public struct SalidaGenerar: Codable, Sendable, Equatable {
    public let ruta: String?
    public let mime: String?
    public let bytes: Int?
    public let sha256: String?

    public enum CodingKeys: String, CodingKey { case ruta, mime, bytes, sha256 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruta = try? c.decodeIfPresent(String.self, forKey: .ruta)
        mime = try? c.decodeIfPresent(String.self, forKey: .mime)
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
    }
}

public struct AplazadoGenerar: Codable, Sendable, Equatable {
    public let motivo: String?
}

/// `error.contenido`: código fijo de `generar` para menores o `poi`+NSFW.
public struct ErrorContenido: Codable, Sendable, Equatable {
    public let codigo: String?
    public let mensaje: String?

    public enum CodingKeys: String, CodingKey { case codigo, mensaje }

    public init(codigo: String? = nil, mensaje: String? = nil) {
        self.codigo = codigo; self.mensaje = mensaje
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = try? c.decodeIfPresent(String.self, forKey: .codigo)
        mensaje = try? c.decodeIfPresent(String.self, forKey: .mensaje)
    }

    public var esContenido: Bool { codigo?.lowercased() == "contenido" }
}

/// Quién ocupa la memoria mientras una generación espera en la cola.
public struct OcupanteEspera: Codable, Sendable, Equatable {
    /// Con qué se le nombra al servicio para apagarlo.
    public let id: String?
    public let nombre: String?
    public let ocupaGib: Double?
    public let crecimientoGib: Double?

    public init(id: String? = nil, nombre: String?, ocupaGib: Double?, crecimientoGib: Double?) {
        self.id = id
        self.nombre = nombre
        self.ocupaGib = ocupaGib
        self.crecimientoGib = crecimientoGib
    }

    public enum CodingKeys: String, CodingKey {
        case id, nombre
        case ocupaGib = "ocupa_gib"
        case crecimientoGib = "crecimiento_gib"
    }
}

/// Cola de memoria de una generación: desde cuándo, qué necesita, qué queda libre y quién lo ocupa.
public struct EsperaGenerar: Codable, Sendable, Equatable {
    public let desde: Double?
    /// A qué se espera: `memoria` o `motor`.
    public let causa: String?
    public let motivo: String?
    public let necesitaGib: Double?
    public let libreGib: Double?
    public let ocupantes: [OcupanteEspera]
    /// Con qué se le nombra al servicio cada modelo que hay que apagar para que quepa; vacío si ni así.
    public let apagar: [String]?

    public init(desde: Double?, causa: String? = nil, motivo: String?, necesitaGib: Double?,
                libreGib: Double?, ocupantes: [OcupanteEspera], apagar: [String]? = nil) {
        self.desde = desde
        self.causa = causa
        self.motivo = motivo
        self.necesitaGib = necesitaGib
        self.libreGib = libreGib
        self.ocupantes = ocupantes
        self.apagar = apagar
    }

    public enum CodingKeys: String, CodingKey {
        case desde, causa, motivo, ocupantes, apagar
        case necesitaGib = "necesita_gib"
        case libreGib = "libre_gib"
    }

    /// Los modelos que se apagan para que la creación siga. Los elige el servicio, que sabe cuáles mantiene encendidos la persona.
    public var apagables: [OcupanteEspera] {
        ocupantes.filter { ocupante in ocupante.id.map { apagar?.contains($0) == true } ?? false }
    }

    /// Frase para la app: qué necesita la generación, qué queda libre y quién ocupa la memoria y cuánto.
    public func resumen(locale: Locale = IdiomaApp.localeActiva) -> String {
        var partes: [String] = []
        if let necesitaGib { partes.append(TextosZona02e.t("core.b20-generar.hacen-falta", FormatoNumeros.gib(necesitaGib, locale: locale))) }
        if let libreGib { partes.append(TextosZona02e.t("core.b20-generar.quedan", FormatoNumeros.gib(libreGib, locale: locale))) }
        var texto = partes.joined(separator: ", ")
        if let primero = ocupantes.first, let nombre = primero.nombre, let ocupa = primero.ocupaGib {
            texto += String(format: TextosBrida.texto("b20.ocupante.ocupa",
                                                      respaldo: ". «%@» occupies %@"),
                            locale: locale, arguments: [nombre, FormatoNumeros.gib(ocupa, locale: locale)])
            if let crece = primero.crecimientoGib, crece > 0 {
                texto += String(format: TextosBrida.texto("b20.ocupante.crece",
                                                         respaldo: " and can grow %@"),
                                locale: locale, arguments: [FormatoNumeros.gib(crece, locale: locale)])
            }
        }
        return texto
    }
}

/// Estado de `trabajo estado <job_id>` para un trabajo de tipo «generar».
public struct EstadoGenerar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String?
    public let estado: EstadoTrabajo
    public let progreso: ProgresoTrabajo?
    public let vistaPrevia: VistaPreviaGenerar?
    public let salidas: [SalidaGenerar]
    public let aplazado: AplazadoGenerar?
    public let cancelable: Bool?
    public let error: ErrorContenido?
    /// Fase en texto cuando no hay porcentaje («en cola», «cargando modelo»…).
    public let paso: String?
    /// Receta congelada sin prompt ni negativo (el backend no los publica aquí).
    public let receta: RecetaGenerar?
    public let carpeta: String?
    public let metricas: MetricasGenerar?
    public let efimero: Bool
    public let guardada: String?
    public let descartada: String?
    public let efimeraHuella: String?
    /// Cola de memoria mientras la generación espera (`paso` «esperando…»); nil fuera de la cola.
    public let espera: EsperaGenerar?

    public enum CodingKeys: String, CodingKey {
        case tipo, estado, progreso, salidas, aplazado, cancelable, error, paso, receta, carpeta, metricas, espera
        case efimero, guardada, descartada
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case vistaPrevia = "vista_previa"
        case efimeraHuella = "efimera_huella"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        estado = (try? c.decode(EstadoTrabajo.self, forKey: .estado)) ?? .error
        progreso = try? c.decodeIfPresent(ProgresoTrabajo.self, forKey: .progreso)
        vistaPrevia = try? c.decodeIfPresent(VistaPreviaGenerar.self, forKey: .vistaPrevia)
        salidas = (try? c.decodeIfPresent([SalidaGenerar].self, forKey: .salidas)) ?? []
        aplazado = try? c.decodeIfPresent(AplazadoGenerar.self, forKey: .aplazado)
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        error = try? c.decodeIfPresent(ErrorContenido.self, forKey: .error)
        paso = try? c.decodeIfPresent(String.self, forKey: .paso)
        receta = try? c.decodeIfPresent(RecetaGenerar.self, forKey: .receta)
        carpeta = try? c.decodeIfPresent(String.self, forKey: .carpeta)
        metricas = try? c.decodeIfPresent(MetricasGenerar.self, forKey: .metricas)
        efimero = (try? c.decodeIfPresent(Bool.self, forKey: .efimero)) ?? false
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        descartada = try? c.decodeIfPresent(String.self, forKey: .descartada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
        espera = try? c.decodeIfPresent(EsperaGenerar.self, forKey: .espera)
    }
}

// MARK: - Receta guardada (`receta.json`) y métricas `benchmark-multimedia`

/// Métricas `benchmark-multimedia` de imagen y de vídeo. Lo que no se pudo
/// medir llega `null`; la app nunca lo estima ni lo rellena con cero.
public struct MetricasGenerar: Codable, Sendable, Equatable {
    public let duracionS: Double?
    public let cargaS: Double?
    public let generacionS: Double?
    public let segundosPorPaso: Double?
    public let segundosPorImagen: Double?
    public let resolucion: String?
    public let motor: String?
    public let motorVersion: String?
    public let tipo: String?
    public let arranqueS: Double?
    public let pasos: Int?
    public let fotogramas: Int?
    public let fps: Double?
    public let duracionClipS: Double?
    public let segundosPorSegundoVideo: Double?
    /// Duración real del audio y calidad de la generación musical.
    public let duracionAudioS: Double?
    public let factorTiempoReal: Double?
    public let muestreoHz: Int?
    public let memoriaPicoGib: Double?
    public let bytes: Int?
    /// Voz: lo que se leyó. 3D: el detalle pedido.
    public let caracteres: Int?
    public let gaussianos: Int?
    /// El Mac que lo creó: su tiempo no vale para otro.
    public let chip: String?
    public let nucleosGPU: Int?

    public enum CodingKeys: String, CodingKey {
        case resolucion, motor, tipo, pasos, fotogramas, bytes, caracteres, gaussianos, chip
        case nucleosGPU = "nucleos_gpu"
        case duracionS = "duracion_s"
        case cargaS = "carga_s"
        case generacionS = "generacion_s"
        case segundosPorPaso = "segundos_por_paso"
        case segundosPorImagen = "segundos_por_imagen"
        case motorVersion = "motor_version"
        case arranqueS = "arranque_s"
        case fps = "fps"
        case duracionClipS = "duracion_clip_s"
        case segundosPorSegundoVideo = "segundos_por_segundo_de_video"
        case duracionAudioS = "duracion_audio_s"
        case factorTiempoReal = "factor_tiempo_real"
        case muestreoHz = "muestreo_hz"
        case memoriaPicoGib = "memoria_pico_gib"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decimal(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        duracionS = decimal(.duracionS)
        cargaS = decimal(.cargaS)
        generacionS = decimal(.generacionS)
        segundosPorPaso = decimal(.segundosPorPaso)
        segundosPorImagen = decimal(.segundosPorImagen)
        resolucion = try? c.decodeIfPresent(String.self, forKey: .resolucion)
        motor = try? c.decodeIfPresent(String.self, forKey: .motor)
        motorVersion = try? c.decodeIfPresent(String.self, forKey: .motorVersion)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        arranqueS = decimal(.arranqueS)
        pasos = try? c.decodeIfPresent(Int.self, forKey: .pasos)
        fotogramas = try? c.decodeIfPresent(Int.self, forKey: .fotogramas)
        fps = decimal(.fps)
        duracionClipS = decimal(.duracionClipS)
        segundosPorSegundoVideo = decimal(.segundosPorSegundoVideo)
        duracionAudioS = decimal(.duracionAudioS)
        factorTiempoReal = decimal(.factorTiempoReal)
        muestreoHz = try? c.decodeIfPresent(Int.self, forKey: .muestreoHz)
        memoriaPicoGib = decimal(.memoriaPicoGib)
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        caracteres = try? c.decodeIfPresent(Int.self, forKey: .caracteres)
        gaussianos = try? c.decodeIfPresent(Int.self, forKey: .gaussianos)
        chip = try? c.decodeIfPresent(String.self, forKey: .chip)
        nucleosGPU = try? c.decodeIfPresent(Int.self, forKey: .nucleosGPU)
    }

    public var esVideo: Bool { tipo == "video" || fotogramas != nil }
    public var esMusica: Bool { tipo == "musica" || duracionAudioS != nil }
}

/// Modelo tal como lo congela la receta (familia y base declaradas por el backend).
public struct ModeloRecetaGenerar: Codable, Sendable, Equatable {
    public let id: String
    public let sha256: String?
    public let revision: String?
    public let familia: String?
    public let base: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        base = try? c.decodeIfPresent(String.self, forKey: .base)
    }

    public enum CodingKeys: String, CodingKey { case id, sha256, revision, familia, base }
}

/// Entrada tal como la guardó el backend en la receta: qué archivo entró, con qué huella y,
/// si salió de otra generación, de cuál.
public struct EntradaRecetaGenerar: Codable, Sendable, Equatable {
    /// Falta en lo que se hace sobre un vídeo de la Galería (capturas y ensamblados).
    public let rol: String?
    public let ruta: String
    public let mime: String?
    public let bytes: Int?
    public let sha256: String?
    public let origenJobId: String?

    private enum CodingKeys: String, CodingKey {
        case rol, ruta, mime, bytes, sha256
        case origenJobId = "origen_job_id"
    }

    /// La generación de origen cuando la ruta no la nombra: el fotograma extraído de un vídeo
    /// vive en `entradas/` y solo la declaración dice de qué vídeo salió.
    public var origenDeclarado: String? {
        guard let origenJobId, !ruta.split(separator: "/").contains(Substring(origenJobId)) else { return nil }
        return origenJobId
    }
}

/// Receta de un trabajo: la de `trabajo estado` (sin textos) y la de
/// `receta.json` en la biblioteca (con prompt, negativo, salidas y métricas).
public struct RecetaGenerar: Codable, Sendable, Equatable {
    public let tipo: TipoGeneracion
    public let modo: ModoGeneracion
    public let motorId: String?
    public let plantilla: PlantillaGenerar?
    public let modelo: ModeloRecetaGenerar?
    /// La receta persistida conserva las LoRAs elegidas para reconstruir el resultado.
    public let loras: [LoRAGenerar]?
    public let prompt: String?
    public let negativo: String?
    public let parametros: ParametrosGeneracion
    /// Archivos de partida; encadenan las vueltas de una edición.
    public let entradas: [EntradaRecetaGenerar]
    public let salidas: [SalidaGenerar]
    public let metricas: MetricasGenerar?
    public let duracionS: Double?
    public let terminada: String?
    /// La receta guardada en la galería lleva `efimero` y `contenido_adultos`
    /// en la raíz — los lee la ficha y el badge.
    public let efimero: Bool?
    public let contenidoAdultos: Bool?

    public enum CodingKeys: String, CodingKey {
        case tipo, modo, plantilla, modelo, loras, prompt, negativo, parametros, entradas, salidas, metricas, terminada
        case motorId = "motor_id"
        case duracionS = "duracion_s"
        case efimero
        case contenidoAdultos = "contenido_adultos"
    }

    /// Salió de un flujo de ComfyUI importado: su plantilla no es de ninguna pestaña del Estudio.
    public var esDeFlujo: Bool { plantilla?.id.hasPrefix("flujo-") == true }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = (try? c.decode(TipoGeneracion.self, forKey: .tipo)) ?? .desconocido
        modo = (try? c.decode(ModoGeneracion.self, forKey: .modo)) ?? .desconocido
        motorId = try? c.decodeIfPresent(String.self, forKey: .motorId)
        plantilla = try? c.decodeIfPresent(PlantillaGenerar.self, forKey: .plantilla)
        modelo = try? c.decodeIfPresent(ModeloRecetaGenerar.self, forKey: .modelo)
        loras = try? c.decodeIfPresent([LoRAGenerar].self, forKey: .loras)
        prompt = c.tolerante(String.self, .prompt)
        negativo = c.tolerante(String.self, .negativo)
        parametros = c.tolerante(ParametrosGeneracion.self, .parametros) ?? ParametrosGeneracion()
        entradas = c.tolerante([EntradaRecetaGenerar].self, .entradas) ?? []
        salidas = (try? c.decodeIfPresent([SalidaGenerar].self, forKey: .salidas)) ?? []
        metricas = try? c.decodeIfPresent(MetricasGenerar.self, forKey: .metricas)
        if let entero = try? c.decodeIfPresent(Int.self, forKey: .duracionS) {
            duracionS = Double(entero)
        } else {
            duracionS = try? c.decodeIfPresent(Double.self, forKey: .duracionS)
        }
        terminada = try? c.decodeIfPresent(String.self, forKey: .terminada)
        efimero = try? c.decodeIfPresent(Bool.self, forKey: .efimero)
        contenidoAdultos = try? c.decodeIfPresent(Bool.self, forKey: .contenidoAdultos)
    }
}

// MARK: - `generar-recursos --json`

/// Valor por defecto de una regla: número, texto o sí/no según la plantilla.
public enum ValorReglaGenerar: Codable, Sendable, Equatable {
    case numero(Double)
    case texto(String)
    case booleano(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let entero = try? c.decode(Int.self) { self = .numero(Double(entero)); return }
        if let real = try? c.decode(Double.self) { self = .numero(real); return }
        if let valor = try? c.decode(Bool.self) { self = .booleano(valor); return }
        self = .texto(try c.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .numero(let v): try c.encode(v)
        case .texto(let v): try c.encode(v)
        case .booleano(let v): try c.encode(v)
        }
    }

    public var numero: Double? { if case .numero(let v) = self { return v }; return nil }
    public var texto: String? { if case .texto(let v) = self { return v }; return nil }
    public var booleano: Bool? { if case .booleano(let v) = self { return v }; return nil }
}

/// Regla de un parámetro de plantilla. `deEntrada` lo mide el backend en el archivo de entrada: no se envía.
public struct ReglaParametroGenerar: Codable, Sendable, Equatable {
    public enum Tipo: String, Codable, Sendable, Equatable {
        case entero, real, lista, semilla, booleano, desconocido
        case deEntrada = "de_entrada"
        public init(from decoder: Decoder) throws {
            self = Tipo(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .desconocido
        }
    }

    public let tipo: Tipo
    public let min: Double?
    public let max: Double?
    public let multiplo: Int?
    public let defecto: ValorReglaGenerar?
    public let valores: [String]
    /// Rejilla de fotogramas: `[base, paso]` → 5 + 17k.
    public let rejilla: [Int]?

    public enum CodingKeys: String, CodingKey { case tipo, min, max, multiplo, defecto, valores, rejilla }

    public init(tipo: Tipo, min: Double? = nil, max: Double? = nil, multiplo: Int? = nil,
                defecto: ValorReglaGenerar? = nil, valores: [String] = [], rejilla: [Int]? = nil) {
        self.tipo = tipo; self.min = min; self.max = max; self.multiplo = multiplo
        self.defecto = defecto; self.valores = valores; self.rejilla = rejilla
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func decimal(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        tipo = (try? c.decode(Tipo.self, forKey: .tipo)) ?? .desconocido
        min = decimal(.min)
        max = decimal(.max)
        multiplo = try? c.decodeIfPresent(Int.self, forKey: .multiplo)
        defecto = try? c.decodeIfPresent(ValorReglaGenerar.self, forKey: .defecto)
        valores = (try? c.decodeIfPresent([String].self, forKey: .valores)) ?? []
        rejilla = try? c.decodeIfPresent([Int].self, forKey: .rejilla)
    }
}

/// Componente que exige una plantilla de vídeo.
public struct ComponentePlantilla: Codable, Sendable, Equatable {
    public let carpeta: String
    public let familia: String?
    public let contiene: String?

    public enum CodingKeys: String, CodingKey { case carpeta, familia, contiene }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        carpeta = (try? c.decodeIfPresent(String.self, forKey: .carpeta)) ?? ""
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        contiene = try? c.decodeIfPresent(String.self, forKey: .contiene)
    }
}

/// Relación inversa de un recurso instalado con un componente de plantilla.
public struct ComponenteDeRecurso: Codable, Sendable, Equatable {
    public let plantilla: String
    public let componente: String

    public enum CodingKeys: String, CodingKey { case plantilla, componente }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plantilla = (try? c.decodeIfPresent(String.self, forKey: .plantilla)) ?? ""
        componente = (try? c.decodeIfPresent(String.self, forKey: .componente)) ?? ""
    }
}

/// Elección de componentes de una petición de vídeo. Cada `{id, sha256}` se
/// verifica en el backend; la app solo nombra lo que ha leído del inventario.
public struct ComponenteGenerar: Codable, Sendable, Equatable {
    public let id: String
    public let sha256: String?

    public init(id: String, sha256: String?) {
        self.id = id; self.sha256 = sha256
    }
}

public struct ComponentesGenerar: Codable, Sendable, Equatable {
    public let codificador: ComponenteGenerar?
    /// VAE de imagen/vídeo de una sola entrada (Wan 2.2 5B); el de vídeo
    /// MiniMax H3 es `vae_video` y el de audio MiniMax H3, `vae_audio`.
    public let vae: ComponenteGenerar?
    public let vaeVideo: ComponenteGenerar?
    public let vaeAudio: ComponenteGenerar?
    /// Wan 2.2 A14B: modelo de ruido bajo que acompaña al de ruido alto.
    public let modeloBajo: ComponenteGenerar?
    /// YuE2 cover: SheetSage2 extrae la melodía de la canción de entrada.
    public let codificadorAudio: ComponenteGenerar?

    public enum CodingKeys: String, CodingKey {
        case codificador, vae
        case vaeVideo = "vae_video"
        case vaeAudio = "vae_audio"
        case modeloBajo = "modelo_bajo"
        case codificadorAudio = "codificador_audio"
    }

    public init(codificador: ComponenteGenerar? = nil, vae: ComponenteGenerar? = nil,
                vaeVideo: ComponenteGenerar? = nil, vaeAudio: ComponenteGenerar? = nil,
                modeloBajo: ComponenteGenerar? = nil, codificadorAudio: ComponenteGenerar? = nil) {
        self.codificador = codificador; self.vae = vae; self.vaeVideo = vaeVideo
        self.vaeAudio = vaeAudio; self.modeloBajo = modeloBajo
        self.codificadorAudio = codificadorAudio
    }
}

/// Destino de una LoRA en una plantilla de dos modelos (Wan 2.2 A14B): a qué experto va y qué familias admite.
/// El backend publica solo las familias; el nombre del destino (`alto`, `bajo`) es la clave.
public struct LoraModeloPlantilla: Codable, Sendable, Equatable {
    public let familias: [String]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        familias = (try? c.decodeIfPresent([String].self, forKey: .familias)) ?? []
    }

    public enum CodingKeys: String, CodingKey { case familias }
}

/// Recomendación u obligación de LoRA publicada por una plantilla.
public struct LoRAPlantillaGenerar: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let archivo: String?
    public let base: String?
    public let sha256: String?
    public let origen: String?
    public let repo: String?
    public let revision: String?
    public let archivoB2: String?
    public let pesoRecomendado: Double?
    public let pesoClipRecomendado: Double?
    public let pasosSugeridos: Int?
    public let cfgSugerido: Double?
    public let motivo: String?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, archivo, base, sha256, origen, repo, revision, motivo
        case archivoB2 = "archivo_b2"
        case pesoRecomendado = "peso_recomendado"
        case pesoClipRecomendado = "peso_clip_recomendado"
        case pasosSugeridos = "pasos_sugeridos"
        case cfgSugerido = "cfg_sugerido"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        nombre = (try? c.decode(String.self, forKey: .nombre)) ?? id
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        base = try? c.decodeIfPresent(String.self, forKey: .base)
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        origen = try? c.decodeIfPresent(String.self, forKey: .origen)
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        archivoB2 = try? c.decodeIfPresent(String.self, forKey: .archivoB2)
        if let valor = try? c.decodeIfPresent(Double.self, forKey: .pesoRecomendado) {
            pesoRecomendado = valor
        } else if let valor = try? c.decodeIfPresent(Int.self, forKey: .pesoRecomendado) {
            pesoRecomendado = Double(valor)
        } else {
            pesoRecomendado = nil
        }
        if let valor = try? c.decodeIfPresent(Double.self, forKey: .pesoClipRecomendado) {
            pesoClipRecomendado = valor
        } else if let valor = try? c.decodeIfPresent(Int.self, forKey: .pesoClipRecomendado) {
            pesoClipRecomendado = Double(valor)
        } else {
            pesoClipRecomendado = nil
        }
        pasosSugeridos = try? c.decodeIfPresent(Int.self, forKey: .pasosSugeridos)
        if let valor = try? c.decodeIfPresent(Double.self, forKey: .cfgSugerido) {
            cfgSugerido = valor
        } else if let valor = try? c.decodeIfPresent(Int.self, forKey: .cfgSugerido) {
            cfgSugerido = Double(valor)
        } else {
            cfgSugerido = nil
        }
        motivo = try? c.decodeIfPresent(String.self, forKey: .motivo)
    }
}

/// Procedencia resuelta desde `.civitai.json` o `.hf.json` por el backend.
public struct ProcedenciaRecursoGenerar: Codable, Sendable, Equatable {
    public let fuente: String?
    public let repo: String?
    public let revision: String?
    public let archivo: String?
    public let modeloId: String?
    public let versionId: String?
    public let licencia: String?

    public enum CodingKeys: String, CodingKey {
        case fuente, repo, revision, archivo, licencia
        case modeloId = "modelo_id"
        case versionId = "version_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fuente = try? c.decodeIfPresent(String.self, forKey: .fuente)
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        licencia = try? c.decodeIfPresent(String.self, forKey: .licencia)
        func texto(_ clave: CodingKeys) -> String? {
            if let valor = try? c.decodeIfPresent(String.self, forKey: clave) { return valor }
            if let valor = try? c.decodeIfPresent(Int.self, forKey: clave) { return String(valor) }
            return nil
        }
        modeloId = texto(.modeloId)
        versionId = texto(.versionId)
    }
}

/// Modelo recomendado por una plantilla; el backend conserva las restricciones de origen y licencia.
public struct ModeloRecomendadoPlantilla: Codable, Sendable, Equatable {
    public let repositorio: String
    public let archivo: String
    public let licencia: String
    public let licenciaURL: String
    public let terminosPrevios: Bool
    public let registroComercial: Bool?
    public let limiteIngresosAnualesUSD: Int?

    public enum CodingKeys: String, CodingKey {
        case repositorio, archivo, licencia
        case licenciaURL = "licencia_url"
        case terminosPrevios = "terminos_previos"
        case registroComercial = "registro_comercial"
        case limiteIngresosAnualesUSD = "limite_ingresos_anuales_usd"
    }
}

/// Cómo se llama el modelo de una plantilla y, si Brida lo ofrece antes de tenerlo, de dónde sale y su licencia.
public struct ModeloOficialPlantilla: Codable, Sendable, Equatable {
    public struct Licencia: Codable, Sendable, Equatable {
        public let nombre: String
        public let url: String?
        public let usoComercial: UsoComercialLote

        public enum CodingKeys: String, CodingKey {
            case nombre, url
            case usoComercial = "uso_comercial"
        }
    }

    public let nombre: String
    /// El archivo (o el repositorio, si se guarda entero) que lleva ese nombre.
    public let archivo: String?
    public let repo: String?
    public let licencia: Licencia?

    public var seOfrece: Bool { repo != nil && licencia != nil }
}

/// Plantilla versionada que el backend sabe ejecutar.
public struct PlantillaRecursoGenerar: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let version: Int
    public let motor: String
    public let tipo: TipoGeneracion
    public let modo: ModoGeneracion
    public let familias: [String]
    public let descripcion: String?
    public let descripcionEn: String?
    public let descripcionZh: String?
    public let modeloRecomendado: ModeloRecomendadoPlantilla?
    public let modeloOficial: ModeloOficialPlantilla?
    /// Lo que tardó un modelo concreto con esta plantilla.
    public let medida: MedidaPlantilla?
    public let admiteNegativo: Bool
    public let parametros: [String: ReglaParametroGenerar]
    /// Lo que la plantilla exige y admite, tal como lo publica el backend.
    public let entradasRequeridas: [String]
    public let requiereModelo: Bool
    public let requierePrompt: Bool
    public let admiteLoras: Bool
    public let lorasObligatorias: [LoRAPlantillaGenerar]
    public let lorasRecomendadas: [LoRAPlantillaGenerar]
    public let carpetaModelo: String?
    /// Vídeo: componentes exigidos y clase de LoRA (`LoraLoaderModelOnly`).
    public let componentes: [String: ComponentePlantilla]?
    public let loraClase: String?
    /// Reglas entre parámetros (`[["pasos_alto", "<", "pasos"]]`) y destinos de LoRA por experto.
    public let restricciones: [[String]]
    public let loraModelos: [String: LoraModeloPlantilla]?
    /// Fotogramas por segundo reales del vídeo (MiniMax H3 24, Wan A14B 16); nil fuera de
    /// vídeo.
    public let fps: Double?
    /// Textos que la plantilla exige o admite.
    public let requiereLetra: Bool
    public let requiereTextoReferencia: Bool
    public let admiteInstrucciones: Bool
    public let requiereConsentimiento: Bool
    public let consentimientos: [String]

    public var referencia: String { "\(id)@v\(version)" }

    public enum CodingKeys: String, CodingKey {
        case id, version, motor, tipo, modo, familias, descripcion, parametros, componentes
        case descripcionEn = "descripcion_en"
        case descripcionZh = "descripcion_zh"
        case modeloRecomendado = "modelo_recomendado"
        case modeloOficial = "modelo_oficial"
        case medida
        case admiteNegativo = "admite_negativo"
        case entradasRequeridas = "entradas_requeridas"
        case requiereModelo = "requiere_modelo"
        case requierePrompt = "requiere_prompt"
        case admiteLoras = "admite_loras"
        case lorasObligatorias = "loras_obligatorias"
        case lorasRecomendadas = "loras_recomendadas"
        case carpetaModelo = "carpeta_modelo"
        case loraClase = "lora_clase"
        case restricciones
        case loraModelos = "lora_modelos"
        case fps
        case requiereLetra = "requiere_letra"
        case requiereTextoReferencia = "requiere_texto_referencia"
        case admiteInstrucciones = "admite_instrucciones"
        case requiereConsentimiento = "requiere_consentimiento"
        case consentimientos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        version = (try? c.decode(Int.self, forKey: .version)) ?? 0
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        tipo = (try? c.decode(TipoGeneracion.self, forKey: .tipo)) ?? .desconocido
        modo = (try? c.decode(ModoGeneracion.self, forKey: .modo)) ?? .desconocido
        familias = (try? c.decodeIfPresent([String].self, forKey: .familias)) ?? []
        descripcion = try? c.decodeIfPresent(String.self, forKey: .descripcion)
        descripcionEn = try c.decodeIfPresent(String.self, forKey: .descripcionEn)
        descripcionZh = try c.decodeIfPresent(String.self, forKey: .descripcionZh)
        modeloRecomendado = try c.decodeIfPresent(ModeloRecomendadoPlantilla.self, forKey: .modeloRecomendado)
        modeloOficial = try c.decodeIfPresent(ModeloOficialPlantilla.self, forKey: .modeloOficial)
        medida = c.tolerante(MedidaPlantilla.self, .medida)
        admiteNegativo = (try? c.decodeIfPresent(Bool.self, forKey: .admiteNegativo)) ?? false
        parametros = (try? c.decodeIfPresent([String: ReglaParametroGenerar].self, forKey: .parametros)) ?? [:]
        entradasRequeridas = (try? c.decodeIfPresent([String].self, forKey: .entradasRequeridas)) ?? []
        // Toda plantilla conocida exigía modelo y prompt. No se cambia el
        // significado de las respuestas antiguas por ausencia de la clave.
        requiereModelo = (try? c.decodeIfPresent(Bool.self, forKey: .requiereModelo)) ?? true
        requierePrompt = (try? c.decodeIfPresent(Bool.self, forKey: .requierePrompt)) ?? true
        admiteLoras = (try? c.decodeIfPresent(Bool.self, forKey: .admiteLoras)) ?? false
        lorasObligatorias = (try? c.decodeIfPresent([LoRAPlantillaGenerar].self, forKey: .lorasObligatorias)) ?? []
        lorasRecomendadas = (try? c.decodeIfPresent([LoRAPlantillaGenerar].self, forKey: .lorasRecomendadas)) ?? []
        carpetaModelo = try? c.decodeIfPresent(String.self, forKey: .carpetaModelo)
        componentes = try? c.decodeIfPresent([String: ComponentePlantilla].self, forKey: .componentes)
        loraClase = try? c.decodeIfPresent(String.self, forKey: .loraClase)
        restricciones = (try? c.decodeIfPresent([[String]].self, forKey: .restricciones)) ?? []
        loraModelos = try? c.decodeIfPresent([String: LoraModeloPlantilla].self, forKey: .loraModelos)
        if let valor = try? c.decodeIfPresent(Double.self, forKey: .fps) {
            fps = valor
        } else if let valor = try? c.decodeIfPresent(Int.self, forKey: .fps) {
            fps = Double(valor)
        } else {
            fps = nil
        }
        requiereLetra = (try? c.decodeIfPresent(Bool.self, forKey: .requiereLetra)) ?? false
        requiereTextoReferencia = (try? c.decodeIfPresent(Bool.self, forKey: .requiereTextoReferencia)) ?? false
        admiteInstrucciones = (try? c.decodeIfPresent(Bool.self, forKey: .admiteInstrucciones)) ?? false
        requiereConsentimiento = (try? c.decodeIfPresent(Bool.self, forKey: .requiereConsentimiento)) ?? false
        consentimientos = (try? c.decodeIfPresent([String].self, forKey: .consentimientos)) ?? []
    }
}

/// Recurso local (checkpoint, LoRA o repo de MFLUX) visto por el backend.
public struct RecursoGenerar: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let carpeta: String
    public let motor: String
    public let nombre: String
    public let archivo: String?
    public let bytes: Int?
    /// Bytes que ocupa el peso al cargarlo en MPS (ComfyUI dobla los fp8); lo
    /// publica el backend para que la memoria de la receta no repita esa regla.
    public let bytesMps: Int?
    public let sha256: String?
    public let revision: String?
    /// Campos opcionales para fichas cuando el backend los publica.
    public let cuantizacion: String?
    public let licencia: String?
    /// URL de la licencia publicada por el registro del modelo.
    public let licenciaURL: String?
    public let base: String?
    public let familia: String?
    public let origen: String?
    public let palabras: [String]
    /// Valores iniciales declarados por sidecar/ficha; nil significa sin dato.
    public let pesoRecomendado: Double?
    public let pesoClipRecomendado: Double?
    public let aceleradora: Bool?
    public let pasosSugeridos: Int?
    public let cfgSugerido: Double?
    /// Referencias «id@vN» de las plantillas que sirven para este recurso.
    public let plantillas: [String]
    /// Vídeo: papeles de componente que este recurso puede cubrir.
    public let componenteDe: [ComponenteDeRecurso]
    /// `false` si la ficha del recurso no se pudo verificar: el backend rechaza
    /// usarlo hasta que se vuelva a dar de alta.
    public let verificado: Bool?
    public let requisitos: RequisitosMemoriaGenerar?
    /// Requisitos de memoria de cada plantilla del recurso, por id de plantilla (sin `@vN`).
    /// Cada plantilla tiene los suyos: la de vídeo no vale para la de imagen.
    public let requisitosPorPlantilla: [String: RequisitosMemoriaGenerar]
    public let compatibleCon: [CompatibilidadRecursoGenerar]
    public let procedencia: ProcedenciaRecursoGenerar?
    /// Marcas de exclusión declaradas por la fuente para este artefacto.
    /// Ausentes no se interpretan como apto ni como adulto.
    public let marcas: MarcasContenido?

    public var esLoRA: Bool { carpeta == "loras" }

    /// Requisitos de memoria que valen para la plantilla indicada. Con entrada propia,
    /// esa. Sin ella, los generales solo si son de la misma plantilla o de otra del
    /// mismo tipo (vídeo con vídeo, imagen con imagen): la memoria de vídeo nunca se
    /// aplica a imagen. Si no encaja, nil («sin dato»).
    public func requisitos(para plantilla: PlantillaRecursoGenerar?,
                           en catalogo: RespuestaRecursosGenerar?) -> RequisitosMemoriaGenerar? {
        guard let plantilla else { return nil }
        if let propios = requisitosPorPlantilla[plantilla.id] { return propios }
        guard let general = requisitos else { return nil }
        // El backend siempre publica la plantilla; sin ella se conserva el comportamiento anterior.
        guard let idGeneral = general.plantilla else { return general }
        if idGeneral == plantilla.id { return general }
        let tipoGeneral = catalogo?.plantillas.first { $0.id == idGeneral }?.tipo
        return tipoGeneral == plantilla.tipo ? general : nil
    }

    public enum CodingKeys: String, CodingKey {
        case id, carpeta, motor, nombre, archivo, bytes, sha256, revision, cuantizacion, licencia, base, familia, origen, palabras, plantillas
        case licenciaURL = "licencia_url"
        case bytesMps = "bytes_mps"
        case pesoRecomendado = "peso_recomendado", pesoClipRecomendado = "peso_clip_recomendado"
        case aceleradora, pasosSugeridos = "pasos_sugeridos", cfgSugerido = "cfg_sugerido"
        case componenteDe = "componente_de", verificado, requisitos, marcas, procedencia
        case compatibleCon = "compatible_con"
        case requisitosPorPlantilla = "requisitos_por_plantilla"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        carpeta = (try? c.decode(String.self, forKey: .carpeta)) ?? ""
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        let nombreLeido = (try? c.decodeIfPresent(String.self, forKey: .nombre)) ?? nil
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        nombre = nombreLeido ?? archivo ?? id
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        bytesMps = (try? c.decodeIfPresent(Int.self, forKey: .bytesMps)) ?? bytes
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        cuantizacion = try? c.decodeIfPresent(String.self, forKey: .cuantizacion)
        licencia = try? c.decodeIfPresent(String.self, forKey: .licencia)
        licenciaURL = try c.decodeIfPresent(String.self, forKey: .licenciaURL)
        base = try? c.decodeIfPresent(String.self, forKey: .base)
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        origen = try? c.decodeIfPresent(String.self, forKey: .origen)
        palabras = (try? c.decodeIfPresent([String].self, forKey: .palabras)) ?? []
        pesoRecomendado = Self.decimal(c, forKey: .pesoRecomendado)
        pesoClipRecomendado = Self.decimal(c, forKey: .pesoClipRecomendado)
        aceleradora = try? c.decodeIfPresent(Bool.self, forKey: .aceleradora)
        pasosSugeridos = try? c.decodeIfPresent(Int.self, forKey: .pasosSugeridos)
        cfgSugerido = Self.decimal(c, forKey: .cfgSugerido)
        plantillas = (try? c.decodeIfPresent([String].self, forKey: .plantillas)) ?? []
        componenteDe = (try? c.decodeIfPresent([ComponenteDeRecurso].self, forKey: .componenteDe)) ?? []
        verificado = try? c.decodeIfPresent(Bool.self, forKey: .verificado)
        requisitos = try? c.decodeIfPresent(RequisitosMemoriaGenerar.self, forKey: .requisitos)
        requisitosPorPlantilla = (try? c.decodeIfPresent([String: RequisitosMemoriaGenerar].self,
                                                          forKey: .requisitosPorPlantilla)) ?? [:]
        compatibleCon = (try? c.decodeIfPresent([CompatibilidadRecursoGenerar].self, forKey: .compatibleCon)) ?? []
        procedencia = try? c.decodeIfPresent(ProcedenciaRecursoGenerar.self, forKey: .procedencia)
        marcas = try? c.decodeIfPresent(MarcasContenido.self, forKey: .marcas)
    }

    private static func decimal(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Double? {
        if let value = try? c.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        return nil
    }
}

/// Estimación y requisitos de ejecución publicados por `generar-recursos`.
public struct RequisitosMemoriaGenerar: Codable, Sendable, Equatable {
    public let memoriaEstimadaBytes: Int64?
    public let memoriaBaseBytes: Int64?
    public let memoriaPesosBytes: Int64?
    public let memoriaPorMpxBytes: Int64?
    /// Coeficiente de la familia de memoria (`necesidad = base + factor × pesos
    /// en MPS + trabajo × megapíxeles + LoRA`). La app lo aplica a la receta
    /// vigente; nunca inventa un factor propio.
    public let factorPesos: Double?
    public let familiaMemoria: String?
    public let plantilla: String?
    public let conComponentes: [String]
    public let nota: String?
    public let cabeAhora: Bool?
    public let motivoCabe: String?

    private enum CodingKeys: String, CodingKey {
        case plantilla, nota
        case memoriaEstimadaBytes = "memoria_estimada_bytes"
        case memoriaBaseBytes = "memoria_base_bytes"
        case memoriaPesosBytes = "memoria_pesos_bytes"
        case memoriaPorMpxBytes = "memoria_por_mpx_bytes"
        case factorPesos = "factor_pesos"
        case familiaMemoria = "familia_memoria"
        case conComponentes = "con_componentes"
        case cabeAhora = "cabe_ahora"
        case motivoCabe = "motivo_cabe"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memoriaEstimadaBytes = try? c.decodeIfPresent(Int64.self, forKey: .memoriaEstimadaBytes)
        memoriaBaseBytes = try? c.decodeIfPresent(Int64.self, forKey: .memoriaBaseBytes)
        memoriaPesosBytes = try? c.decodeIfPresent(Int64.self, forKey: .memoriaPesosBytes)
        memoriaPorMpxBytes = try? c.decodeIfPresent(Int64.self, forKey: .memoriaPorMpxBytes)
        factorPesos = try? c.decodeIfPresent(Double.self, forKey: .factorPesos)
        familiaMemoria = try? c.decodeIfPresent(String.self, forKey: .familiaMemoria)
        plantilla = try? c.decodeIfPresent(String.self, forKey: .plantilla)
        conComponentes = (try? c.decodeIfPresent([String].self, forKey: .conComponentes)) ?? []
        nota = try? c.decodeIfPresent(String.self, forKey: .nota)
        cabeAhora = try? c.decodeIfPresent(Bool.self, forKey: .cabeAhora)
        motivoCabe = try? c.decodeIfPresent(String.self, forKey: .motivoCabe)
    }
}

/// Relación explícita `compatible_con` publicada por el backend para una LoRA.
public struct CompatibilidadRecursoGenerar: Codable, Sendable, Equatable {
    public let modelo: String
    public let familia: String?
    public let motivo: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelo = (try? c.decode(String.self, forKey: .modelo)) ?? ""
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        motivo = try? c.decodeIfPresent(String.self, forKey: .motivo)
    }
}

public struct MotorRecursoGenerar: Codable, Sendable, Equatable {
    public let instalado: Bool
    public let version: String?
    /// `motores.*.aplica_lora` de `generar-recursos`.
    public let aplicaLora: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instalado = (try? c.decodeIfPresent(Bool.self, forKey: .instalado)) ?? false
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        aplicaLora = (try? c.decodeIfPresent(Bool.self, forKey: .aplicaLora)) ?? false
    }

    public enum CodingKeys: String, CodingKey { case instalado, version, aplicaLora = "aplica_lora" }
}

/// Topes declarados por `generar-recursos`. Si el backend todavía no los
/// publica se usan los valores de la etapa 1, nunca otros.
public struct LimitesGenerar: Codable, Sendable, Equatable {
    /// Campo histórico, opcional y no limitante. El backend nuevo ya no publica un tope de pila.
    public let lorasMax: Int?
    public let entradaBytesMax: Int64
    public let entradasRaiz: String?

    public enum CodingKeys: String, CodingKey {
        case lorasMax = "loras_max", entradaBytesMax = "entrada_bytes_max", entradasRaiz = "entradas_raiz"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lorasMax = try? c.decodeIfPresent(Int.self, forKey: .lorasMax)
        let bytes = try? c.decodeIfPresent(Int64.self, forKey: .entradaBytesMax)
        entradaBytesMax = bytes ?? 32 * 1024 * 1024
        entradasRaiz = try? c.decodeIfPresent(String.self, forKey: .entradasRaiz)
    }
}

/// Modelo y plantilla que el backend usa en un modo si la persona no elige otros. El Asistente
/// genera con los mismos. Sin `modelo` cuando la plantilla no lo pide.
public struct PredeterminadoGenerar: Codable, Sendable, Equatable {
    public let modelo: String?
    public let plantilla: String
}

/// Respuesta de `generar-recursos --json`: inventario de solo lectura.
public struct RespuestaRecursosGenerar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let recursos: [RecursoGenerar]
    public let plantillas: [PlantillaRecursoGenerar]
    public let motores: [String: MotorRecursoGenerar]
    public let limites: LimitesGenerar?
    /// Por «tipo.modo».
    public let predeterminados: [String: PredeterminadoGenerar]
    public let tiempoRealMagenta: MedidaTiempoRealMagenta?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case recursos, plantillas, motores, error, limites, predeterminados
        case tiempoRealMagenta = "tiempo_real_magenta"
        case versionContrato = "version_contrato"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        recursos = (try? c.decodeIfPresent([RecursoGenerar].self, forKey: .recursos)) ?? []
        plantillas = (try? c.decodeIfPresent([PlantillaRecursoGenerar].self, forKey: .plantillas)) ?? []
        motores = (try? c.decodeIfPresent([String: MotorRecursoGenerar].self, forKey: .motores)) ?? [:]
        limites = try? c.decodeIfPresent(LimitesGenerar.self, forKey: .limites)
        predeterminados = c.tolerante([String: PredeterminadoGenerar].self, .predeterminados) ?? [:]
        tiempoRealMagenta = try c.decodeIfPresent(MedidaTiempoRealMagenta.self, forKey: .tiempoRealMagenta)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }

    /// Plantilla por referencia exacta «id@vN».
    public func plantilla(_ referencia: String) -> PlantillaRecursoGenerar? {
        plantillas.first { $0.referencia == referencia }
    }

    /// El modelo con el que se empieza en un modo: el del backend o, si no está en la lista, el primero.
    public func inicial(de modelos: [RecursoGenerar], tipo: TipoGeneracion, modo: ModoGeneracion) -> RecursoGenerar? {
        let id = predeterminados["\(tipo.rawValue).\(modo.rawValue)"]?.modelo
        return modelos.first { $0.id == id } ?? modelos.first
    }
}
