//
//  ColaEstudio.swift — modelo tipado de borradores por modalidad y de la cola del Estudio
//
//  Lógica pura y serializable (sin UI, sin backend, sin disco): tres borradores independientes
//  (Imagen, Vídeo y Música), la cola de generaciones y sus reglas (encolar con lote 1–8,
//  reordenar solo pendientes, cancelar, transiciones de estado). La persistencia vive en
//  `RepositorioColaEstudio`. Los tipos de contrato se reutilizan, no se duplican.
//
//  Privacidad: los textos (prompts, letras) y los marcadores de seguridad son datos del usuario.
//  Ningún error ni descripción de este archivo los incluye.
//

import CryptoKit
import Foundation
import GestorModelosCore

// MARK: - Modalidades

/// Modalidades con borrador y cola propios (voz y 3D quedan fuera).
nonisolated enum ModalidadCola: String, Codable, CaseIterable, Sendable, Identifiable {
    case imagen, video, musica, sfx

    var id: String { rawValue }

    init?(_ modalidad: ModalidadEstudio) {
        switch modalidad {
        case .imagen: self = .imagen
        case .video: self = .video
        case .musica: self = .musica
        case .sfx: self = .sfx
        case .voz, .audio, .texto, .tresD: return nil
        }
    }

    var modalidadEstudio: ModalidadEstudio {
        switch self {
        case .imagen: .imagen
        case .video: .video
        case .musica: .musica
        case .sfx: .sfx
        }
    }

    var tipo: TipoGeneracion {
        switch self {
        case .imagen: .imagen
        case .video: .video
        case .musica: .musica
        case .sfx: .sfx
        }
    }

    var modoPorDefecto: ModoGeneracion {
        switch self {
        case .imagen: .txt2img
        case .video: .txt2vid
        case .musica: .txt2music
        case .sfx: .txt2sfx
        }
    }
}

// MARK: - Referencias a archivos de entrada

/// Referencia persistible a un archivo de entrada. Nunca una ruta absoluta: o un identificador
/// relativo a la raíz de resultados de Brida o un marcador de seguridad opaco (bookmark).
nonisolated enum ReferenciaArchivoEstudio: Codable, Equatable, Sendable {
    case resultado(String)
    case marcador(Data)

    static let longitudMaximaRuta = 512
    static let bytesMaximosMarcador = 16 * 1024

    /// Ruta relativa válida: sin `/` inicial, sin `~`, sin `\`, sin caracteres de control (incluido NUL)
    /// y sin componentes vacíos, `.` o `..`.
    static func esRutaRelativaValida(_ ruta: String) -> Bool {
        guard !ruta.isEmpty, ruta.utf8.count <= longitudMaximaRuta else { return false }
        guard !ruta.hasPrefix("/"), !ruta.hasPrefix("~"), !ruta.contains("\\") else { return false }
        guard !ruta.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        let partes = ruta.split(separator: "/", omittingEmptySubsequences: false)
        return !partes.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// Mismas reglas al escribir y al leer: lo que se guarda tiene que poder volver a abrirse.
    var esValida: Bool {
        switch self {
        case .resultado(let ruta): Self.esRutaRelativaValida(ruta)
        case .marcador(let datos): !datos.isEmpty && datos.count <= Self.bytesMaximosMarcador
        }
    }

    private enum Claves: String, CodingKey { case tipo, valor }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        switch try c.decode(String.self, forKey: .tipo) {
        case "resultado":
            let ruta = try c.decode(String.self, forKey: .valor)
            guard Self.esRutaRelativaValida(ruta) else {
                throw DecodingError.dataCorruptedError(forKey: .valor, in: c, debugDescription: "referencia de archivo inválida")
            }
            self = .resultado(ruta)
        case "marcador":
            let datos = try c.decode(Data.self, forKey: .valor)
            // En lectura tolerante el tamaño lo juzga `validarLimites`, que aísla solo esa entrada.
            let tolerante = decoder.userInfo[ColaEstudio.claveRegistroAislados] != nil
            guard !datos.isEmpty, tolerante || datos.count <= Self.bytesMaximosMarcador else {
                throw DecodingError.dataCorruptedError(forKey: .valor, in: c, debugDescription: "marcador de archivo inválido")
            }
            self = .marcador(datos)
        default:
            throw DecodingError.dataCorruptedError(forKey: .tipo, in: c, debugDescription: "tipo de referencia desconocido")
        }
    }

    func encode(to encoder: Encoder) throws {
        guard esValida else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "referencia de archivo inválida"))
        }
        var c = encoder.container(keyedBy: Claves.self)
        switch self {
        case .resultado(let ruta):
            try c.encode("resultado", forKey: .tipo)
            try c.encode(ruta, forKey: .valor)
        case .marcador(let datos):
            try c.encode("marcador", forKey: .tipo)
            try c.encode(datos, forKey: .valor)
        }
    }
}

nonisolated enum MotivoRevisionArchivo: String, Sendable, Equatable {
    case noExiste, enlaceSimbolico, fueraDeAcceso, huellaDistinta
    case referenciaInvalida, marcadorObsoleto, sinResolutor, noEsArchivoRegular
}

nonisolated enum ResolucionArchivoEstudio: Equatable, Sendable {
    case disponible(URL)
    /// El elemento pasa a «requiere revisión» y la UI ofrece «Revisar archivo».
    case revisar(MotivoRevisionArchivo)
}

/// Una entrada de generación: rol (inicio, final, referencia…) más referencia al archivo.
/// Una lista de estas entradas sustituye a «una sola imagen»: el vídeo admite varias por rol.
nonisolated struct EntradaArchivoEstudio: Codable, Equatable, Sendable {
    let rol: String
    let referencia: ReferenciaArchivoEstudio
    /// SHA-256 hexadecimal en minúsculas del archivo en el momento de elegirlo (opcional).
    let huella: String?
    /// Vídeo del que salió el fotograma, si vino de «Continuar vídeo».
    var origen: OrigenContinuacionVideo? = nil

    static func esRolValido(_ rol: String) -> Bool {
        guard (1...64).contains(rol.utf8.count) else { return false }
        return rol.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A) || $0 == "_" || $0 == "." || $0 == "-"
        }
    }

    static func esHuellaValida(_ huella: String) -> Bool {
        huella.utf8.count == 64 && huella.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    init?(rol: String, referencia: ReferenciaArchivoEstudio, huella: String? = nil) {
        guard referencia.esValida else { return nil }
        self.init(rolYHuellaValidos: rol, referencia: referencia, huella: huella)
    }

    /// Valida rol y huella; la referencia la juzga quien llama (la lectura tolerante deja pasar un marcador
    /// grande para aislar solo esa entrada).
    private init?(rolYHuellaValidos rol: String, referencia: ReferenciaArchivoEstudio, huella: String?) {
        guard Self.esRolValido(rol) else { return nil }
        if let huella, !Self.esHuellaValida(huella) { return nil }
        self.rol = rol
        self.referencia = referencia
        self.huella = huella
    }

    /// Convierte una entrada de contrato (con ruta absoluta) en referencia relativa a la raíz de
    /// resultados. `nil` si la ruta cae fuera de la raíz o el rol no es válido: la ruta absoluta
    /// jamás se conserva.
    init?(entrada: EntradaImagenGenerar, raizResultados: URL, huella: String? = nil) {
        let raiz = raizResultados.standardizedFileURL.path
        let ruta = URL(fileURLWithPath: entrada.ruta).standardizedFileURL.path
        let prefijo = raiz.hasSuffix("/") ? raiz : raiz + "/"
        guard ruta.hasPrefix(prefijo) else { return nil }
        let relativa = String(ruta.dropFirst(prefijo.count))
        guard ReferenciaArchivoEstudio.esRutaRelativaValida(relativa) else { return nil }
        self.init(rol: entrada.rol, referencia: .resultado(relativa), huella: huella)
    }

    init(from decoder: Decoder) throws {
        enum Claves: String, CodingKey { case rol, referencia, huella, origen }
        let c = try decoder.container(keyedBy: Claves.self)
        let rol = try c.decode(String.self, forKey: .rol)
        let referencia = try c.decode(ReferenciaArchivoEstudio.self, forKey: .referencia)
        let huella = try c.decodeIfPresent(String.self, forKey: .huella)
        guard let valida = EntradaArchivoEstudio(rolYHuellaValidos: rol, referencia: referencia, huella: huella) else {
            throw DecodingError.dataCorruptedError(forKey: .rol, in: c, debugDescription: "entrada de archivo inválida")
        }
        self = valida
        origen = try c.decodeIfPresent(OrigenContinuacionVideo.self, forKey: .origen)
    }

    /// Resuelve la referencia justo antes de enviar: existencia, ni enlaces simbólicos, dentro de
    /// la raíz concedida y huella si la hay. Si algo falla devuelve el motivo y no una URL.
    /// `resolutorMarcador` convierte un bookmark en URL (el que lo llama gestiona el acceso de seguridad).
    func resolver(
        raizResultados: URL,
        resolutorMarcador: (@Sendable (Data) -> URL?)? = nil
    ) -> ResolucionArchivoEstudio {
        let url: URL
        switch referencia {
        case .resultado(let ruta):
            guard Self.esRutaRelativaDeReferencia(ruta) else { return .revisar(.referenciaInvalida) }
            let raiz = raizResultados.resolvingSymlinksInPath().standardizedFileURL
            var actual = raiz
            for parte in ruta.split(separator: "/") {
                actual = actual.appendingPathComponent(String(parte))
                switch Self.tipoDeElemento(actual) {
                case nil: return .revisar(.noExiste)
                case .typeSymbolicLink: return .revisar(.enlaceSimbolico)
                default: break
                }
            }
            guard actual.path.hasPrefix(raiz.path + "/") else { return .revisar(.fueraDeAcceso) }
            url = actual
        case .marcador(let datos):
            guard let resolutorMarcador else { return .revisar(.sinResolutor) }
            guard let resuelta = resolutorMarcador(datos) else { return .revisar(.marcadorObsoleto) }
            url = resuelta.standardizedFileURL
            switch Self.tipoDeElemento(url) {
            case nil: return .revisar(.noExiste)
            case .typeSymbolicLink: return .revisar(.enlaceSimbolico)
            default: break
            }
        }
        guard Self.tipoDeElemento(url) == .typeRegular else { return .revisar(.noEsArchivoRegular) }
        if let esperada = huella {
            guard Self.sha256(de: url) == esperada else { return .revisar(.huellaDistinta) }
        }
        return .disponible(url)
    }

    private static func esRutaRelativaDeReferencia(_ ruta: String) -> Bool {
        ReferenciaArchivoEstudio.esRutaRelativaValida(ruta)
    }

    /// Tipo del elemento sin seguir enlaces simbólicos (lstat); `nil` si no existe.
    private static func tipoDeElemento(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// SHA-256 hexadecimal en minúsculas, leído por trozos para no cargar el archivo entero.
    static func sha256(de url: URL) -> String? {
        guard let manejador = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? manejador.close() }
        var resumen = SHA256()
        do {
            // `read(upToCount:)` devuelve nil o vacío al llegar al final del archivo.
            while let trozo = try manejador.read(upToCount: 1 << 20), !trozo.isEmpty {
                resumen.update(data: trozo)
            }
        } catch {
            return nil
        }
        return resumen.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Borradores por modalidad

extension ParametrosGeneracion {
    /// Copia con otra semilla y otro lote; el resto de parámetros se conserva tal cual. Enumera los campos a
    /// mano (como `ParametrosPersistidos`): si `generar` añade un parámetro, hay que añadirlo aquí; la prueba de
    /// ida y vuelta con todos los campos con valor lo detecta.
    nonisolated func reemplazando(seed: Int?, lote: Int?) -> ParametrosGeneracion {
        ParametrosGeneracion(
            ancho: ancho, alto: alto, pasos: pasos, cfg: cfg, guia: guia, seed: seed, lote: lote,
            segundos: segundos, fps: fps, fotogramas: fotogramas, denoise: denoise, sampler: sampler,
            scheduler: scheduler, cuantizacion: cuantizacion, factor: factor, metodo: metodo,
            escalaFinal: escalaFinal, duracion: duracion, instrumental: instrumental, bpm: bpm, compas: compas, idioma: idioma,
            tonalidad: tonalidad, voz: voz, velocidad: velocidad, temperatura: temperatura,
            ajusteLongitud: ajusteLongitud, pasosAlto: pasosAlto, papel: papel, cfgEstilo: cfgEstilo,
            cfgAudio: cfgAudio, cfgPapel: cfgPapel, redactar: redactar)
    }
}

/// Espejo de persistencia de `ParametrosGeneracion`. El `encode` del contrato `generar` está pensado para
/// enviar al backend y descarta `voz`, `velocidad`, `temperatura` y `ajusteLongitud`; guardar un borrador o un
/// elemento congelado no puede perder parámetros. Es formato de almacenamiento, no contrato.
nonisolated struct ParametrosPersistidos: Codable, Equatable, Sendable {
    var ancho: Int?, alto: Int?, pasos: Int?, pasosAlto: Int?, cfg: Double?, guia: Double?
    var seed: Int?, lote: Int?, segundos: Double?, fps: Int?, fotogramas: Int?, denoise: Double?
    var sampler: String?, scheduler: String?, cuantizacion: String?, factor: Double?, metodo: String?
    var escalaFinal: Double?, duracion: Double?, bpm: Int?, compas: String?, idioma: String?
    var tonalidad: String?, voz: String?, velocidad: Double?, temperatura: Double?, ajusteLongitud: Double?
    var instrumental: String?, papel: String?, cfgEstilo: Double?, cfgAudio: Double?, cfgPapel: Double?
    var redactar: Bool?

    init(_ p: ParametrosGeneracion) {
        ancho = p.ancho; alto = p.alto; pasos = p.pasos; pasosAlto = p.pasosAlto; cfg = p.cfg; guia = p.guia
        seed = p.seed; lote = p.lote; segundos = p.segundos; fps = p.fps; fotogramas = p.fotogramas
        denoise = p.denoise; sampler = p.sampler; scheduler = p.scheduler; cuantizacion = p.cuantizacion
        factor = p.factor; metodo = p.metodo; escalaFinal = p.escalaFinal; duracion = p.duracion; bpm = p.bpm
        compas = p.compas; idioma = p.idioma; tonalidad = p.tonalidad; voz = p.voz; velocidad = p.velocidad
        temperatura = p.temperatura; ajusteLongitud = p.ajusteLongitud; instrumental = p.instrumental
        papel = p.papel; cfgEstilo = p.cfgEstilo; cfgAudio = p.cfgAudio; cfgPapel = p.cfgPapel
        redactar = p.redactar
    }

    var parametros: ParametrosGeneracion {
        ParametrosGeneracion(
            ancho: ancho, alto: alto, pasos: pasos, cfg: cfg, guia: guia, seed: seed, lote: lote,
            segundos: segundos, fps: fps, fotogramas: fotogramas, denoise: denoise, sampler: sampler,
            scheduler: scheduler, cuantizacion: cuantizacion, factor: factor, metodo: metodo,
            escalaFinal: escalaFinal, duracion: duracion, instrumental: instrumental, bpm: bpm, compas: compas, idioma: idioma,
            tonalidad: tonalidad, voz: voz, velocidad: velocidad, temperatura: temperatura,
            ajusteLongitud: ajusteLongitud, pasosAlto: pasosAlto, papel: papel, cfgEstilo: cfgEstilo,
            cfgAudio: cfgAudio, cfgPapel: cfgPapel, redactar: redactar)
    }
}

/// Espejo de persistencia de `LoRAGenerar`: su `encode` de contrato omite `base_model`, que la app usa para
/// validar compatibilidad al reabrir.
nonisolated struct LoRAPersistida: Codable, Equatable, Sendable {
    var id: String
    var sha256: String?
    var baseModel: String?
    var modelo: String?
    var pesoModelo: Double?
    var pesoClip: Double?

    init(_ l: LoRAGenerar) {
        id = l.id; sha256 = l.sha256; baseModel = l.baseModel; modelo = l.modelo
        pesoModelo = l.pesoModelo; pesoClip = l.pesoClip
    }

    var lora: LoRAGenerar {
        LoRAGenerar(id: id, sha256: sha256, baseModel: baseModel, pesoModelo: pesoModelo, pesoClip: pesoClip, modelo: modelo)
    }
}

/// Parte común a las tres modalidades.
nonisolated struct NucleoBorrador: Codable, Equatable, Sendable {
    var modo: ModoGeneracion
    var modelo: ModeloGenerar?
    var plantilla: PlantillaGenerar?
    var parametros: ParametrosGeneracion
    /// Con semilla fija, cada repetición de un lote usa `semilla base + índice`. Sin ella, la semilla
    /// se sortea al despachar cada elemento.
    var semillaFija: Bool
    var loras: [LoRAGenerar]
    var componentes: ComponentesGenerar?
    /// Lista de roles y referencias: el vídeo admite varias entradas, también del mismo rol.
    var entradas: [EntradaArchivoEstudio]
    var efimero: Bool
    var recetaOrigen: String?

    init(
        modo: ModoGeneracion, modelo: ModeloGenerar? = nil, plantilla: PlantillaGenerar? = nil,
        parametros: ParametrosGeneracion = ParametrosGeneracion(), semillaFija: Bool = false,
        loras: [LoRAGenerar] = [], componentes: ComponentesGenerar? = nil,
        entradas: [EntradaArchivoEstudio] = [], efimero: Bool = false, recetaOrigen: String? = nil
    ) {
        self.modo = modo; self.modelo = modelo; self.plantilla = plantilla; self.parametros = parametros
        self.semillaFija = semillaFija; self.loras = loras; self.componentes = componentes
        self.entradas = entradas; self.efimero = efimero; self.recetaOrigen = recetaOrigen
    }

    private enum Claves: String, CodingKey {
        case modo, modelo, plantilla, parametros, semillaFija, loras, componentes, entradas, efimero, recetaOrigen
    }

    /// Tolerante: lo que falte en un documento anterior toma su valor por defecto; `modo` es obligatorio.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        modo = try c.decode(ModoGeneracion.self, forKey: .modo)
        modelo = try c.decodeIfPresent(ModeloGenerar.self, forKey: .modelo)
        plantilla = try c.decodeIfPresent(PlantillaGenerar.self, forKey: .plantilla)
        parametros = (try c.decodeIfPresent(ParametrosPersistidos.self, forKey: .parametros))?.parametros ?? ParametrosGeneracion()
        semillaFija = try c.decodeIfPresent(Bool.self, forKey: .semillaFija) ?? false
        loras = (try c.decodeIfPresent([LoRAPersistida].self, forKey: .loras) ?? []).map(\.lora)
        componentes = try c.decodeIfPresent(ComponentesGenerar.self, forKey: .componentes)
        entradas = try c.decodeIfPresent([EntradaArchivoEstudio].self, forKey: .entradas) ?? []
        efimero = try c.decodeIfPresent(Bool.self, forKey: .efimero) ?? false
        recetaOrigen = try c.decodeIfPresent(String.self, forKey: .recetaOrigen)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Claves.self)
        try c.encode(modo, forKey: .modo)
        try c.encodeIfPresent(modelo, forKey: .modelo)
        try c.encodeIfPresent(plantilla, forKey: .plantilla)
        try c.encode(ParametrosPersistidos(parametros), forKey: .parametros)
        try c.encode(semillaFija, forKey: .semillaFija)
        try c.encode(loras.map(LoRAPersistida.init), forKey: .loras)
        try c.encodeIfPresent(componentes, forKey: .componentes)
        try c.encode(entradas, forKey: .entradas)
        try c.encode(efimero, forKey: .efimero)
        try c.encodeIfPresent(recetaOrigen, forKey: .recetaOrigen)
    }
}

nonisolated struct BorradorImagen: Codable, Equatable, Sendable {
    var nucleo: NucleoBorrador
    var prompt: String
    var negativo: String

    static func nuevo() -> BorradorImagen {
        BorradorImagen(nucleo: NucleoBorrador(modo: ModalidadCola.imagen.modoPorDefecto), prompt: "", negativo: "")
    }
}

nonisolated struct BorradorVideo: Codable, Equatable, Sendable {
    var nucleo: NucleoBorrador
    var prompt: String
    var negativo: String

    static func nuevo() -> BorradorVideo {
        BorradorVideo(nucleo: NucleoBorrador(modo: ModalidadCola.video.modoPorDefecto), prompt: "", negativo: "")
    }
}

nonisolated struct BorradorMusica: Codable, Equatable, Sendable {
    var nucleo: NucleoBorrador
    var descripcion: String
    var letra: String

    static func nuevo() -> BorradorMusica {
        BorradorMusica(nucleo: NucleoBorrador(modo: ModalidadCola.musica.modoPorDefecto), descripcion: "", letra: "")
    }
}

nonisolated struct BorradorSFX: Codable, Equatable, Sendable {
    var nucleo: NucleoBorrador
    var prompt: String

    static func nuevo() -> BorradorSFX {
        BorradorSFX(nucleo: NucleoBorrador(modo: ModalidadCola.sfx.modoPorDefecto), prompt: "")
    }
}

/// Borrador congelado de una modalidad. Cada elemento de la cola guarda el suyo.
nonisolated enum ContenidoBorrador: Codable, Equatable, Sendable {
    case imagen(BorradorImagen)
    case video(BorradorVideo)
    case musica(BorradorMusica)
    case sfx(BorradorSFX)

    var modalidad: ModalidadCola {
        switch self {
        case .imagen: .imagen
        case .video: .video
        case .musica: .musica
        case .sfx: .sfx
        }
    }

    var nucleo: NucleoBorrador {
        get {
            switch self {
            case .imagen(let b): b.nucleo
            case .video(let b): b.nucleo
            case .musica(let b): b.nucleo
            case .sfx(let b): b.nucleo
            }
        }
        set {
            switch self {
            case .imagen(var b): b.nucleo = newValue; self = .imagen(b)
            case .video(var b): b.nucleo = newValue; self = .video(b)
            case .musica(var b): b.nucleo = newValue; self = .musica(b)
            case .sfx(var b): b.nucleo = newValue; self = .sfx(b)
            }
        }
    }

    /// Texto principal (prompt o descripción) recortado, para listas. Es dato privado: no va a logs.
    var resumen: String {
        let texto: String
        switch self {
        case .imagen(let b): texto = b.prompt
        case .video(let b): texto = b.prompt
        case .musica(let b): texto = b.descripcion
        case .sfx(let b): texto = b.prompt
        }
        return String(texto.prefix(120))
    }

    /// Bytes UTF-8 del mayor campo de texto libre.
    fileprivate var bytesTextoMaximo: Int {
        switch self {
        case .imagen(let b): max(b.prompt.utf8.count, b.negativo.utf8.count)
        case .video(let b): max(b.prompt.utf8.count, b.negativo.utf8.count)
        case .musica(let b): max(b.descripcion.utf8.count, b.letra.utf8.count)
        case .sfx(let b): b.prompt.utf8.count
        }
    }

    /// Los límites que se exigen al leer, aplicados también al escribir: texto, número de entradas y
    /// referencias de archivo. No modifica nada.
    func validarLimites() throws {
        guard bytesTextoMaximo <= ColaEstudio.maximoBytesTexto else { throw ErrorColaEstudio.textoDemasiadoLargo }
        let entradas = nucleo.entradas
        guard entradas.count <= ColaEstudio.maximoEntradasPorBorrador else { throw ErrorColaEstudio.demasiadasEntradas }
        guard entradas.allSatisfy({ $0.referencia.esValida }) else { throw ErrorColaEstudio.entradaInvalida }
    }

    private enum Claves: String, CodingKey { case modalidad, borrador }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        switch try c.decode(ModalidadCola.self, forKey: .modalidad) {
        case .imagen: self = .imagen(try c.decode(BorradorImagen.self, forKey: .borrador))
        case .video: self = .video(try c.decode(BorradorVideo.self, forKey: .borrador))
        case .musica: self = .musica(try c.decode(BorradorMusica.self, forKey: .borrador))
        case .sfx: self = .sfx(try c.decode(BorradorSFX.self, forKey: .borrador))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Claves.self)
        try c.encode(modalidad, forKey: .modalidad)
        switch self {
        case .imagen(let b): try c.encode(b, forKey: .borrador)
        case .video(let b): try c.encode(b, forKey: .borrador)
        case .musica(let b): try c.encode(b, forKey: .borrador)
        case .sfx(let b): try c.encode(b, forKey: .borrador)
        }
    }
}

// MARK: - Elementos, grupos y estados

nonisolated enum EstadoElementoCola: String, Codable, Sendable, CaseIterable {
    case pendiente
    case enviando
    case esperandoMotor = "esperando_motor"
    case enCurso = "en_curso"
    case cancelando
    case cancelado
    case completado
    /// El backend lo aplazó (memoria, motor…): no es un éxito ni cuenta como completado.
    case aplazado
    case fallido
    /// Falta o cambió un archivo de entrada: espera la acción del usuario («Revisar archivo»).
    case requiereRevision = "requiere_revision"

    var esTerminal: Bool {
        switch self {
        case .cancelado, .completado, .aplazado, .fallido: true
        default: false
        }
    }

    /// Con trabajo en el backend (o a punto de tenerlo).
    var esActivo: Bool {
        switch self {
        case .enviando, .esperandoMotor, .enCurso, .cancelando: true
        default: false
        }
    }

    func puedePasar(a destino: EstadoElementoCola) -> Bool {
        switch self {
        case .pendiente: [.enviando, .cancelado, .requiereRevision].contains(destino)
        case .enviando: [.esperandoMotor, .enCurso, .cancelando, .aplazado, .fallido, .requiereRevision].contains(destino)
        case .esperandoMotor: [.enCurso, .cancelando, .aplazado, .fallido, .cancelado].contains(destino)
        case .enCurso: [.completado, .cancelando, .aplazado, .fallido].contains(destino)
        case .cancelando: [.cancelado, .completado, .fallido].contains(destino)
        case .requiereRevision: [.pendiente, .cancelado].contains(destino)
        case .cancelado, .completado, .aplazado, .fallido: false
        }
    }
}

nonisolated struct GrupoColaEstudio: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let modalidad: ModalidadCola
    /// Tamaño del lote pedido (1–8): número de elementos hijo creados.
    let lote: Int
    let creadoEn: Date
}

nonisolated struct ElementoColaEstudio: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let grupo: UUID
    let indiceEnGrupo: Int
    /// Borrador congelado al pulsar «Generar»: editar el borrador después no lo cambia.
    let contenido: ContenidoBorrador
    var estado: EstadoElementoCola
    var jobId: String?
    /// Código o frase corta sin datos del usuario (se recorta a 200 caracteres).
    var motivo: String?
    let creadoEn: Date
    var actualizadoEn: Date

    var modalidad: ModalidadCola { contenido.modalidad }
}

nonisolated enum ErrorColaEstudio: Error, Equatable, Sendable, LocalizedError {
    case loteFueraDeRango(Int)
    case colaLlena
    case semillaFijaSinValor
    case semillaFueraDeRango
    case identificadorDuplicado
    case elementoNoEncontrado
    case soloPendientesSeReordenan
    case indiceFueraDeRango
    case yaCancelando
    case noCancelable
    case transicionInvalida
    case textoDemasiadoLargo
    case demasiadasEntradas
    case entradaInvalida
    case documentoIncoherente
    case elementoNoReencolable
    case resultadoEfimeroNoDisponible
    case resultadoEfimeroYaGestionado
    case gestionEfimeraEnCurso
    case identidadResultadoEfimeroInvalida
    case confirmacionEfimeraInvalida

    var errorDescription: String? {
        switch self {
        case .loteFueraDeRango(let n): TextosZona02a.t("zona02a.estudiocolaestudioswift.001", String(describing: (n)))
        case .colaLlena: TextosZona02a.t("zona02a.estudiocolaestudioswift.002")
        case .semillaFijaSinValor: TextosZona02a.t("zona02a.estudiocolaestudioswift.003")
        case .semillaFueraDeRango: TextosZona02a.t("zona02a.estudiocolaestudioswift.004")
        case .identificadorDuplicado: TextosZona02a.t("zona02a.estudiocolaestudioswift.005")
        case .elementoNoEncontrado: TextosZona02a.t("zona02a.estudiocolaestudioswift.006")
        case .soloPendientesSeReordenan: TextosZona02a.t("zona02a.estudiocolaestudioswift.007")
        case .indiceFueraDeRango: TextosZona02a.t("zona02a.estudiocolaestudioswift.008")
        case .yaCancelando: TextosZona02a.t("zona02a.estudiocolaestudioswift.009")
        case .noCancelable: TextosZona02a.t("zona02a.estudiocolaestudioswift.010")
        case .transicionInvalida: TextosZona02a.t("zona02a.estudiocolaestudioswift.011")
        case .textoDemasiadoLargo: TextosZona02a.t("zona02a.estudiocolaestudioswift.012")
        case .demasiadasEntradas: TextosZona02a.t("zona02a.estudiocolaestudioswift.013")
        case .entradaInvalida: TextosZona02a.t("zona02a.estudiocolaestudioswift.014", FormatoNumeros.bytes(ReferenciaArchivoEstudio.bytesMaximosMarcador))
        case .documentoIncoherente: TextosZona02a.t("zona02a.estudiocolaestudioswift.015")
        case .elementoNoReencolable: TextosZona02a.t("zona02a.estudiocolaestudioswift.016")
        case .resultadoEfimeroNoDisponible: TextosZona02a.t("zona02a.estudiocolaestudioswift.017")
        case .resultadoEfimeroYaGestionado: TextosZona02a.t("zona02a.estudiocolaestudioswift.018")
        case .gestionEfimeraEnCurso: TextosZona02a.t("zona02a.estudiocolaestudioswift.019")
        case .identidadResultadoEfimeroInvalida: TextosZona02a.t("zona02a.estudiocolaestudioswift.020")
        case .confirmacionEfimeraInvalida: TextosZona02a.t("zona02a.estudiocolaestudioswift.021")
        }
    }
}

nonisolated enum AccionCancelacion: Equatable, Sendable {
    /// Elemento pendiente: se canceló solo en local.
    case cancelado
    /// Elemento activo: quien despacha debe pedir `trabajo cancelar` al backend con este id.
    case solicitarAlMotor(jobId: String?)
}

// MARK: - Lectura tolerante por entrada

/// Cuenta lo que una lectura tolerante aparta: una entrada inválida no debe costar toda la cola.
nonisolated final class RegistroAisladosCola: @unchecked Sendable {
    private(set) var elementos = 0
    private(set) var borradores = 0
    var total: Int { elementos + borradores }
    func elementoAislado() { elementos += 1 }
    func borradorAislado() { borradores += 1 }
}

// MARK: - La cola

/// Documento persistente del Estudio: borradores, grupos y elementos, en el orden visible.
nonisolated struct ColaEstudio: Codable, Equatable, Sendable {
    static let versionActual = 1
    static let loteMinimo = 1
    static let loteMaximo = 8
    static let maximoElementos = 512
    /// Tope inclusivo; el sorteo del Estudio usa `0..<UInt32.max` (exclusivo), así que todo valor sorteado cabe.
    static let maximoSemilla = Int(UInt32.max)
    static let maximoBytesTexto = 100_000
    static let maximoEntradasPorBorrador = 16
    static let maximoCaracteresMotivo = 200
    /// Con un `RegistroAisladosCola` en `decoder.userInfo`, la lectura aparta solo las entradas inválidas
    /// (elementos y borradores) y las cuenta; sin él, cualquier entrada inválida invalida el documento.
    static let claveRegistroAislados = CodingUserInfoKey(rawValue: "brida.cola.registroAislados")!

    var version: Int
    var borradorImagen: BorradorImagen
    var borradorVideo: BorradorVideo
    var borradorMusica: BorradorMusica
    var borradorSFX: BorradorSFX
    var grupos: [GrupoColaEstudio]
    var elementos: [ElementoColaEstudio]
    /// Cola suspendida: nada se despacha hasta «Reanudar cola».
    var colaSuspendida: Bool

    init(
        borradorImagen: BorradorImagen = .nuevo(), borradorVideo: BorradorVideo = .nuevo(),
        borradorMusica: BorradorMusica = .nuevo(), borradorSFX: BorradorSFX = .nuevo(),
        grupos: [GrupoColaEstudio] = [],
        elementos: [ElementoColaEstudio] = [], colaSuspendida: Bool = false
    ) {
        self.version = Self.versionActual
        self.borradorImagen = borradorImagen; self.borradorVideo = borradorVideo
        self.borradorMusica = borradorMusica; self.borradorSFX = borradorSFX
        self.grupos = grupos; self.elementos = elementos
        self.colaSuspendida = colaSuspendida
    }

    static func vacia(suspendida: Bool = false) -> ColaEstudio { ColaEstudio(colaSuspendida: suspendida) }

    // MARK: Codable tolerante (versiones anteriores)

    enum CodingKeys: String, CodingKey {
        case version, borradorImagen, borradorVideo, borradorMusica, borradorSFX, grupos, elementos, colaSuspendida
    }

    /// Un documento sin versión o con versión 0 se lee con valores por defecto para lo que falte y se
    /// normaliza a la versión actual al volver a guardarlo. Una versión futura se rechaza.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let leida = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        guard leida >= 0, leida <= Self.versionActual else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "versión no soportada")
        }
        self.version = Self.versionActual
        let registro = decoder.userInfo[Self.claveRegistroAislados] as? RegistroAisladosCola
        // Lectura tolerante: solo lo que excede los límites de tamaño se aparta (entrada a entrada). Los campos
        // estructuralmente inválidos (ruta absoluta, rol, grupo inexistente…) siguen invalidando el documento.
        func borrador<B: Decodable>(_ clave: CodingKeys, _ nuevo: B, _ envolver: (B) -> ContenidoBorrador) throws -> B {
            let leido = try c.decodeIfPresent(B.self, forKey: clave) ?? nuevo
            guard let registro, (try? envolver(leido).validarLimites()) == nil else { return leido }
            registro.borradorAislado()
            return nuevo
        }
        self.borradorImagen = try borrador(.borradorImagen, .nuevo()) { .imagen($0) }
        self.borradorVideo = try borrador(.borradorVideo, .nuevo()) { .video($0) }
        self.borradorMusica = try borrador(.borradorMusica, .nuevo()) { .musica($0) }
        self.borradorSFX = try borrador(.borradorSFX, .nuevo()) { .sfx($0) }
        self.grupos = try c.decodeIfPresent([GrupoColaEstudio].self, forKey: .grupos) ?? []
        let leidos = try c.decodeIfPresent([ElementoColaEstudio].self, forKey: .elementos) ?? []
        if let registro {
            self.elementos = leidos.filter { elemento in
                guard (try? elemento.contenido.validarLimites()) == nil else { return true }
                registro.elementoAislado()
                return false
            }
        } else {
            self.elementos = leidos
        }
        self.colaSuspendida = (try c.decodeIfPresent(Bool.self, forKey: .colaSuspendida) ?? true) || (registro?.total ?? 0) > 0
        do { try validarDocumento() } catch {
            throw DecodingError.dataCorruptedError(forKey: .elementos, in: c, debugDescription: "documento de cola inválido")
        }
    }

    /// Coherencia y límites del documento completo. Es la única fuente de verdad: se aplica al decodificar y,
    /// antes de persistir, en el repositorio; así nunca se guarda lo que luego se rechazaría al leer.
    func validarDocumento() throws {
        guard version == Self.versionActual else { throw ErrorColaEstudio.documentoIncoherente }
        guard elementos.count <= Self.maximoElementos else { throw ErrorColaEstudio.colaLlena }
        guard Set(elementos.map(\.id)).count == elementos.count, Set(grupos.map(\.id)).count == grupos.count else {
            throw ErrorColaEstudio.documentoIncoherente
        }
        let idsGrupo = Set(grupos.map(\.id))
        for grupo in grupos where !(Self.loteMinimo...Self.loteMaximo).contains(grupo.lote) {
            throw ErrorColaEstudio.loteFueraDeRango(grupo.lote)
        }
        for elemento in elementos {
            guard idsGrupo.contains(elemento.grupo), elemento.indiceEnGrupo >= 0 else { throw ErrorColaEstudio.documentoIncoherente }
            try elemento.contenido.validarLimites()
        }
        for modalidad in ModalidadCola.allCases { try borrador(modalidad).validarLimites() }
    }

    // MARK: Borradores

    func borrador(_ modalidad: ModalidadCola) -> ContenidoBorrador {
        switch modalidad {
        case .imagen: .imagen(borradorImagen)
        case .video: .video(borradorVideo)
        case .musica: .musica(borradorMusica)
        case .sfx: .sfx(borradorSFX)
        }
    }

    /// Sustituye solo el borrador de la modalidad del contenido; los otros dos no se tocan. Rechaza, sin
    /// modificar nada, un borrador que superaría los límites que se exigen al reabrir.
    mutating func actualizarBorrador(_ contenido: ContenidoBorrador) throws {
        try contenido.validarLimites()
        switch contenido {
        case .imagen(let b): borradorImagen = b
        case .video(let b): borradorVideo = b
        case .musica(let b): borradorMusica = b
        case .sfx(let b): borradorSFX = b
        }
    }

    // MARK: Encolar

    /// Congela `contenido` en `lote` elementos hijo independientes (1–8) con id estable. Con semilla
    /// fija cada hijo recibe `base + índice`; si el rango se desborda se rechaza el lote entero. Todas las
    /// comprobaciones ocurren antes de modificar nada: un error no deja escrituras parciales.
    @discardableResult
    mutating func encolar(
        _ contenido: ContenidoBorrador, lote: Int, ahora: Date = Date(),
        generarId: () -> UUID = { UUID() }
    ) throws -> GrupoColaEstudio {
        guard (Self.loteMinimo...Self.loteMaximo).contains(lote) else { throw ErrorColaEstudio.loteFueraDeRango(lote) }
        try contenido.validarLimites()
        guard elementos.count + lote <= Self.maximoElementos else { throw ErrorColaEstudio.colaLlena }
        let nucleo = contenido.nucleo
        var semillas = [Int?](repeating: nil, count: lote)
        if nucleo.semillaFija {
            guard let base = nucleo.parametros.seed else { throw ErrorColaEstudio.semillaFijaSinValor }
            guard base >= 0, base <= Self.maximoSemilla - (lote - 1) else { throw ErrorColaEstudio.semillaFueraDeRango }
            semillas = (0..<lote).map { base + $0 }
        }
        let grupoId = generarId()
        var nuevos: [ElementoColaEstudio] = []
        for indice in 0..<lote {
            var hijo = contenido
            var nucleoHijo = nucleo
            nucleoHijo.parametros = nucleo.parametros.reemplazando(seed: semillas[indice], lote: 1)
            hijo.nucleo = nucleoHijo
            nuevos.append(ElementoColaEstudio(
                id: generarId(), grupo: grupoId, indiceEnGrupo: indice, contenido: hijo,
                estado: .pendiente, jobId: nil, motivo: nil, creadoEn: ahora, actualizadoEn: ahora))
        }
        let ids = Set(nuevos.map(\.id)).union(elementos.map(\.id)).union(grupos.map(\.id)).union([grupoId])
        guard ids.count == nuevos.count + elementos.count + grupos.count + 1 else { throw ErrorColaEstudio.identificadorDuplicado }
        let grupo = GrupoColaEstudio(id: grupoId, modalidad: contenido.modalidad, lote: lote, creadoEn: ahora)
        grupos.append(grupo)
        elementos.append(contentsOf: nuevos)
        return grupo
    }

    /// Crea un intento nuevo al final de la cola sin alterar el elemento terminal.
    /// Conserva su grupo, posición de lote y contenido congelado; el id del intento es nuevo.
    @discardableResult
    mutating func reencolar(
        _ id: UUID, ahora: Date = Date(), generarId: () -> UUID = { UUID() }
    ) throws -> ElementoColaEstudio {
        guard let original = elemento(id) else { throw ErrorColaEstudio.elementoNoEncontrado }
        guard original.estado == .aplazado || original.estado == .fallido else {
            throw ErrorColaEstudio.elementoNoReencolable
        }
        guard grupos.contains(where: { $0.id == original.grupo }) else {
            throw ErrorColaEstudio.documentoIncoherente
        }
        guard elementos.count < Self.maximoElementos else { throw ErrorColaEstudio.colaLlena }
        let nuevoId = generarId()
        let idsExistentes = Set(elementos.map(\.id)).union(grupos.map(\.id))
        guard !idsExistentes.contains(nuevoId) else { throw ErrorColaEstudio.identificadorDuplicado }
        let nuevo = ElementoColaEstudio(
            id: nuevoId, grupo: original.grupo, indiceEnGrupo: original.indiceEnGrupo,
            contenido: original.contenido, estado: .pendiente, jobId: nil, motivo: nil,
            creadoEn: ahora, actualizadoEn: ahora
        )
        elementos.append(nuevo)
        return nuevo
    }

    /// Encola el borrador actual de una modalidad.
    @discardableResult
    mutating func encolarBorrador(
        _ modalidad: ModalidadCola, lote: Int, ahora: Date = Date(), generarId: () -> UUID = { UUID() }
    ) throws -> GrupoColaEstudio {
        try encolar(borrador(modalidad), lote: lote, ahora: ahora, generarId: generarId)
    }

    // MARK: Consulta

    func elemento(_ id: UUID) -> ElementoColaEstudio? { elementos.first { $0.id == id } }
    var pendientes: [ElementoColaEstudio] { elementos.filter { $0.estado == .pendiente } }
    var activos: [ElementoColaEstudio] { elementos.filter { $0.estado.esActivo } }

    /// Siguiente elemento a despachar: nunca con la cola suspendida ni con otro elemento en curso.
    var siguienteADespachar: ElementoColaEstudio? {
        guard !colaSuspendida, activos.isEmpty else { return nil }
        return elementos.first { $0.estado == .pendiente }
    }

    /// Siguiente a despachar con una excepción explícita: el elemento forzado por «Hacer esta ahora»
    /// aunque la cola esté suspendida. Sigue sin despacharse nada mientras haya otro activo.
    func siguienteADespachar(forzando urgente: UUID? = nil) -> ElementoColaEstudio? {
        guard activos.isEmpty else { return nil }
        if let urgente, let elemento = elemento(urgente), elemento.estado == .pendiente { return elemento }
        return siguienteADespachar
    }

    // MARK: Reordenar

    /// Mueve un pendiente a la posición `indice` dentro de la lista de pendientes. Los elementos activos,
    /// terminados o en revisión conservan su sitio.
    mutating func reordenar(_ id: UUID, aIndicePendiente indice: Int) throws {
        guard let origenGlobal = elementos.firstIndex(where: { $0.id == id }) else { throw ErrorColaEstudio.elementoNoEncontrado }
        guard elementos[origenGlobal].estado == .pendiente else { throw ErrorColaEstudio.soloPendientesSeReordenan }
        let posiciones = elementos.indices.filter { elementos[$0].estado == .pendiente }
        guard indice >= 0, indice < posiciones.count else { throw ErrorColaEstudio.indiceFueraDeRango }
        var lista = posiciones.map { elementos[$0] }
        guard let origen = lista.firstIndex(where: { $0.id == id }) else { throw ErrorColaEstudio.elementoNoEncontrado }
        let movido = lista.remove(at: origen)
        lista.insert(movido, at: indice)
        for (k, posicion) in posiciones.enumerated() { elementos[posicion] = lista[k] }
    }

    /// Mueve un pendiente al primer puesto de los pendientes: lo que hace «Hacer esta ahora».
    mutating func moverAlFrente(_ id: UUID) throws {
        guard let posicion = elementos.firstIndex(where: { $0.id == id }) else { throw ErrorColaEstudio.elementoNoEncontrado }
        guard elementos[posicion].estado == .pendiente else { throw ErrorColaEstudio.soloPendientesSeReordenan }
        guard let primero = elementos.indices.first(where: { elementos[$0].estado == .pendiente }), posicion != primero else { return }
        let movido = elementos.remove(at: posicion)
        elementos.insert(movido, at: primero)
    }

    // MARK: Cancelar y estados

    /// Pendiente (o en revisión): cancelación local. Activo: pasa a «cancelando» hasta que el backend
    /// confirme; quien despacha debe pedir `trabajo cancelar` con el `jobId` devuelto.
    @discardableResult
    mutating func cancelar(_ id: UUID, ahora: Date = Date()) throws -> AccionCancelacion {
        guard let i = elementos.firstIndex(where: { $0.id == id }) else { throw ErrorColaEstudio.elementoNoEncontrado }
        switch elementos[i].estado {
        case .pendiente, .requiereRevision:
            elementos[i].estado = .cancelado
            elementos[i].actualizadoEn = ahora
            return .cancelado
        case .enviando, .esperandoMotor, .enCurso:
            elementos[i].estado = .cancelando
            elementos[i].actualizadoEn = ahora
            return .solicitarAlMotor(jobId: elementos[i].jobId)
        case .cancelando:
            throw ErrorColaEstudio.yaCancelando
        case .cancelado, .completado, .aplazado, .fallido:
            throw ErrorColaEstudio.noCancelable
        }
    }

    /// Cambia el estado con la tabla de transiciones. Un estado terminal no vuelve atrás: un fallo no
    /// se reintenta solo (el usuario encola de nuevo).
    mutating func marcar(
        _ id: UUID, estado: EstadoElementoCola, jobId: String? = nil, motivo: String? = nil, ahora: Date = Date()
    ) throws {
        guard let i = elementos.firstIndex(where: { $0.id == id }) else { throw ErrorColaEstudio.elementoNoEncontrado }
        guard elementos[i].estado.puedePasar(a: estado) else { throw ErrorColaEstudio.transicionInvalida }
        elementos[i].estado = estado
        if let jobId { elementos[i].jobId = jobId }
        elementos[i].motivo = motivo.map { String($0.prefix(Self.maximoCaracteresMotivo)) }
        elementos[i].actualizadoEn = ahora
    }

    /// Quita los elementos terminados (y los grupos que se quedan vacíos).
    mutating func retirarTerminados() {
        elementos.removeAll { $0.estado.esTerminal }
        let vivos = Set(elementos.map(\.grupo))
        grupos.removeAll { !vivos.contains($0.id) }
    }

    /// Quita uno que no está en marcha.
    mutating func retirar(_ id: UUID) throws {
        guard let suyo = elemento(id) else { throw ErrorColaEstudio.elementoNoEncontrado }
        guard !suyo.estado.esActivo else { throw ErrorColaEstudio.transicionInvalida }
        elementos.removeAll { $0.id == id }
        let vivos = Set(elementos.map(\.grupo))
        grupos.removeAll { !vivos.contains($0.id) }
    }

    // MARK: Reabrir

    /// Al abrir la cola desde disco nada se ejecuta solo: si algo quedó esperando, está suspendida hasta «Reanudar cola».
    /// Con todo acabado no hay nada que reanudar, y pedir otra creación tiene que hacerla. Los elementos activos conservan
    /// estado y `jobId` para que el despachador los concilie con el backend.
    mutating func alReabrir() {
        colaSuspendida = elementos.contains { !$0.estado.esTerminal }
    }

    mutating func reanudar() { colaSuspendida = false }
    mutating func suspender() { colaSuspendida = true }
}
