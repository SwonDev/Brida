//
//  Generaciones.swift — galería de generaciones
//
//  Listado (`generaciones listar --json-stdin`), borrado (`generaciones borrar`)
//  y restauración (`generaciones restaurar`) con preparación y confirmación
//  firmada. El contrato real del backend es el de los verbos públicos; toda
//  entrada aditiva y tolerante no intenta reconstruir datos que el backend no
//  publica. Los prompts solo llegan con `textos: true` y un `job_id` (la ficha
//  de una generación); nunca se inventan.
//

import Foundation

/// Entrada del listado de `generaciones`. Todos los filtros opcionales salen
/// solo si se usan: el backend admite `ambito, benchmark, cursor, desde, hasta,
/// incluir_sin_salida, job_id, limite, lora, modelo, modo, motor, orden, textos,
/// tipo, version_contrato` y rechaza cualquier otro campo.
public struct EntradaListarGeneraciones: Encodable, Sendable, Equatable {
    public var versionContrato: Int = 1
    public var ambito: String
    public var jobId: String?
    public var tipo: String?
    public var modo: String?
    public var modelo: String?
    public var lora: String?
    public var motor: String?
    public var desde: String?
    public var hasta: String?
    public var orden: String?
    public var limite: Int?
    public var cursor: String?
    public var benchmark: Bool?
    public var incluirSinSalida: Bool?
    public var textos: Bool?

    public init(ambito: String,
                jobId: String? = nil, tipo: String? = nil, modo: String? = nil,
                modelo: String? = nil, lora: String? = nil, motor: String? = nil,
                desde: String? = nil, hasta: String? = nil, orden: String? = nil,
                limite: Int? = nil, cursor: String? = nil, benchmark: Bool? = nil,
                incluirSinSalida: Bool? = nil, textos: Bool? = nil) {
        self.ambito = ambito
        self.jobId = jobId
        self.tipo = tipo
        self.modo = modo
        self.modelo = modelo
        self.lora = lora
        self.motor = motor
        self.desde = desde
        self.hasta = hasta
        self.orden = orden
        self.limite = limite
        self.cursor = cursor
        self.benchmark = benchmark
        self.incluirSinSalida = incluirSinSalida
        self.textos = textos
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case ambito
        case jobId = "job_id"
        case tipo
        case modo
        case modelo
        case lora
        case motor
        case desde
        case hasta
        case orden
        case limite
        case cursor
        case benchmark
        case incluirSinSalida = "incluir_sin_salida"
        case textos
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Entrada del borrado de `generaciones`. Sin `confirmacion` se prepara (solo
/// lectura); con `confirmacion.confirmado` y huella + firma se ejecuta.
public struct EntradaBorrarGeneraciones: Encodable, Sendable, Equatable {
    public var versionContrato: Int = 1
    public var jobIds: [String]
    public var confirmacion: DatosConfirmacionHuella?

    public init(jobIds: [String], huella: String? = nil, firma: DatosFirmaBrida? = nil) {
        self.jobIds = jobIds
        self.confirmacion = huella.map { DatosConfirmacionHuella(huella: $0, confirmado: true, firma: firma) }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobIds = "job_ids"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Entrada de restauración de `generaciones`. Sin `confirmacion` se prepara;
/// con la huella y la firma se ejecuta el mismo verbo.
public struct EntradaRestaurarGeneraciones: Encodable, Sendable, Equatable {
    public var versionContrato: Int = 1
    public var operacionId: String
    public var confirmacion: DatosConfirmacionHuella?

    public init(operacionId: String, huella: String? = nil, firma: DatosFirmaBrida? = nil) {
        self.operacionId = operacionId
        self.confirmacion = huella.map { DatosConfirmacionHuella(huella: $0, confirmado: true, firma: firma) }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case operacionId = "operacion_id"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - Elemento de la galería

public struct SalidaGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case ruta, mime, bytes, sha256, existe
    }

    public let ruta: String?
    public let mime: String?
    public let bytes: Int?
    public let sha256: String?
    public let existe: Bool?

    public init(ruta: String? = nil, mime: String? = nil, bytes: Int? = nil,
                sha256: String? = nil, existe: Bool? = nil) {
        self.ruta = ruta
        self.mime = mime
        self.bytes = bytes
        self.sha256 = sha256
        self.existe = existe
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ruta = try c.decodeIfPresent(String.self, forKey: .ruta)
        self.mime = try c.decodeIfPresent(String.self, forKey: .mime)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.existe = try c.decodeIfPresent(Bool.self, forKey: .existe)
    }
}

public struct MiniaturaGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case ruta, mime, bytes
    }

    public let ruta: String?
    public let mime: String?
    public let bytes: Int?

    public init(ruta: String? = nil, mime: String? = nil, bytes: Int? = nil) {
        self.ruta = ruta
        self.mime = mime
        self.bytes = bytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ruta = try c.decodeIfPresent(String.self, forKey: .ruta)
        self.mime = try c.decodeIfPresent(String.self, forKey: .mime)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
    }
}

public struct ModeloGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case id, sha256, familia, base, revision, bytes
    }

    public let id: String?
    public let sha256: String?
    public let familia: String?
    public let base: String?
    public let revision: String?
    public let bytes: Int?

    public init(id: String? = nil, sha256: String? = nil, familia: String? = nil,
                base: String? = nil, revision: String? = nil, bytes: Int? = nil) {
        self.id = id
        self.sha256 = sha256
        self.familia = familia
        self.base = base
        self.revision = revision
        self.bytes = bytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id)
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.familia = try c.decodeIfPresent(String.self, forKey: .familia)
        self.base = try c.decodeIfPresent(String.self, forKey: .base)
        self.revision = try c.decodeIfPresent(String.self, forKey: .revision)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
    }
}

public struct LoRaGeneracion: Decodable, Sendable, Equatable {
    public let id: String?
    public let nombre: String?
    public let sha256: String?
    public let pesoModelo: Double?
    public let pesoClip: Double?

    public init(id: String? = nil, nombre: String? = nil, sha256: String? = nil,
                pesoModelo: Double? = nil, pesoClip: Double? = nil) {
        self.id = id
        self.nombre = nombre
        self.sha256 = sha256
        self.pesoModelo = pesoModelo
        self.pesoClip = pesoClip
    }

    enum CodingKeys: String, CodingKey {
        case id, nombre, sha256
        case pesoModelo = "peso_modelo"
        case pesoClip = "peso_clip"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id)
        self.nombre = try c.decodeIfPresent(String.self, forKey: .nombre)
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.pesoModelo = try c.decodeIfPresent(Double.self, forKey: .pesoModelo)
        self.pesoClip = try c.decodeIfPresent(Double.self, forKey: .pesoClip)
    }
}

public struct ComponenteProcedencia: Decodable, Sendable, Equatable {
    public let fuente: String?
    public let repo: String?
    public let revision: String?
    public let archivo: String?
    public let modeloId: Int?
    public let versionId: Int?

    public init(fuente: String? = nil, repo: String? = nil, revision: String? = nil,
                archivo: String? = nil, modeloId: Int? = nil, versionId: Int? = nil) {
        self.fuente = fuente
        self.repo = repo
        self.revision = revision
        self.archivo = archivo
        self.modeloId = modeloId
        self.versionId = versionId
    }

    enum CodingKeys: String, CodingKey {
        case fuente, repo, revision, archivo
        case modeloId = "modelo_id"
        case versionId = "version_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fuente = try c.decodeIfPresent(String.self, forKey: .fuente)
        self.repo = try c.decodeIfPresent(String.self, forKey: .repo)
        self.revision = try c.decodeIfPresent(String.self, forKey: .revision)
        self.archivo = try c.decodeIfPresent(String.self, forKey: .archivo)
        self.modeloId = try c.decodeIfPresent(Int.self, forKey: .modeloId)
        self.versionId = try c.decodeIfPresent(Int.self, forKey: .versionId)
    }
}

public struct ProcedenciaGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case modelo, loras
    }

    public let modelo: ComponenteProcedencia?
    public let loras: [ComponenteProcedencia]

    public init(modelo: ComponenteProcedencia? = nil, loras: [ComponenteProcedencia] = []) {
        self.modelo = modelo
        self.loras = loras
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modelo = try c.decodeIfPresent(ComponenteProcedencia.self, forKey: .modelo)
        self.loras = try c.decodeIfPresent([ComponenteProcedencia].self, forKey: .loras) ?? []
    }
}

public struct PapeleraGeneracion: Decodable, Sendable, Equatable {
    public let operacionId: String?
    public let borrada: String?
    public let rutaOriginal: String?
    public let restaurable: Bool?
    public let motivo: String?

    public init(operacionId: String? = nil, borrada: String? = nil,
                rutaOriginal: String? = nil, restaurable: Bool? = nil, motivo: String? = nil) {
        self.operacionId = operacionId
        self.borrada = borrada
        self.rutaOriginal = rutaOriginal
        self.restaurable = restaurable
        self.motivo = motivo
    }

    enum CodingKeys: String, CodingKey {
        case operacionId = "operacion_id"
        case borrada
        case rutaOriginal = "ruta_original"
        case restaurable
        case motivo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.operacionId = try c.decodeIfPresent(String.self, forKey: .operacionId)
        self.borrada = try c.decodeIfPresent(String.self, forKey: .borrada)
        self.rutaOriginal = try c.decodeIfPresent(String.self, forKey: .rutaOriginal)
        self.restaurable = try c.decodeIfPresent(Bool.self, forKey: .restaurable)
        self.motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
    }
}

public struct TextosGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case prompt, negativo, letra, instrucciones
        case textoReferencia = "texto_referencia"
    }

    public let prompt: String?
    public let negativo: String?
    /// La letra solo llega en la ficha de Música (`textos: true`).
    public let letra: String?
    /// Cómo debe hablar la voz y qué dice el audio de referencia: solo en la ficha de Voz.
    public let instrucciones: String?
    public let textoReferencia: String?

    public init(prompt: String? = nil, negativo: String? = nil, letra: String? = nil,
                instrucciones: String? = nil, textoReferencia: String? = nil) {
        self.prompt = prompt
        self.negativo = negativo
        self.letra = letra
        self.instrucciones = instrucciones
        self.textoReferencia = textoReferencia
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        self.negativo = try c.decodeIfPresent(String.self, forKey: .negativo)
        self.letra = try c.decodeIfPresent(String.self, forKey: .letra)
        self.instrucciones = try c.decodeIfPresent(String.self, forKey: .instrucciones)
        self.textoReferencia = try c.decodeIfPresent(String.self, forKey: .textoReferencia)
    }
}

public struct ElementoGaleria: Decodable, Sendable, Equatable {
    public let jobId: String
    public let tipo: String
    public let modo: String?
    public let motorId: String?
    public let motorVersion: String?
    public let estado: String?
    public let aplazado: Bool?
    public let fecha: String?
    public let creada: String?
    public let terminada: String?
    public let carpeta: String?
    public let bytes: Int?
    public let salidas: [SalidaGeneracion]
    public let miniatura: MiniaturaGeneracion?
    public let modelo: ModeloGeneracion?
    public let loras: [LoRaGeneracion]
    public let procedencia: ProcedenciaGeneracion?
    public let receta: RecetaGenerar?
    public let metricas: MetricasGenerar?
    public let duracionS: Double?
    public let papelera: PapeleraGeneracion?
    public let benchmark: Bool?
    public let textos: TextosGeneracion?
    public let textosDisponibles: [String]?

    enum CodingKeys: String, CodingKey {
        case jobId = "job_id"
        case tipo, modo
        case motorId = "motor_id"
        case motorVersion = "motor_version"
        case estado, aplazado, fecha, creada, terminada, carpeta, bytes, salidas, miniatura, modelo, loras, procedencia, receta, metricas
        case duracionS = "duracion_s"
        case papelera
        case benchmark
        case textos
        case textosDisponibles = "textos_disponibles"
    }

    public init(jobId: String, tipo: String, modo: String? = nil, motorId: String? = nil,
                motorVersion: String? = nil, estado: String? = nil, aplazado: Bool? = nil,
                fecha: String? = nil, creada: String? = nil, terminada: String? = nil,
                carpeta: String? = nil, bytes: Int? = nil, salidas: [SalidaGeneracion] = [],
                miniatura: MiniaturaGeneracion? = nil, modelo: ModeloGeneracion? = nil,
                loras: [LoRaGeneracion] = [], procedencia: ProcedenciaGeneracion? = nil,
                receta: RecetaGenerar? = nil, metricas: MetricasGenerar? = nil,
                duracionS: Double? = nil, papelera: PapeleraGeneracion? = nil, benchmark: Bool? = nil,
                textos: TextosGeneracion? = nil, textosDisponibles: [String]? = nil) {
        self.jobId = jobId
        self.tipo = tipo
        self.modo = modo
        self.motorId = motorId
        self.motorVersion = motorVersion
        self.estado = estado
        self.aplazado = aplazado
        self.fecha = fecha
        self.creada = creada
        self.terminada = terminada
        self.carpeta = carpeta
        self.bytes = bytes
        self.salidas = salidas
        self.miniatura = miniatura
        self.modelo = modelo
        self.loras = loras
        self.procedencia = procedencia
        self.receta = receta
        self.metricas = metricas
        self.duracionS = duracionS
        self.papelera = papelera
        self.benchmark = benchmark
        self.textos = textos
        self.textosDisponibles = textosDisponibles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.jobId = try c.decode(String.self, forKey: .jobId)
        self.tipo = try c.decode(String.self, forKey: .tipo)
        self.modo = try c.decodeIfPresent(String.self, forKey: .modo)
        self.motorId = try c.decodeIfPresent(String.self, forKey: .motorId)
        self.motorVersion = try c.decodeIfPresent(String.self, forKey: .motorVersion)
        self.estado = try c.decodeIfPresent(String.self, forKey: .estado)
        self.aplazado = try c.decodeIfPresent(Bool.self, forKey: .aplazado)
        self.fecha = try c.decodeIfPresent(String.self, forKey: .fecha)
        self.creada = try c.decodeIfPresent(String.self, forKey: .creada)
        self.terminada = try c.decodeIfPresent(String.self, forKey: .terminada)
        self.carpeta = try c.decodeIfPresent(String.self, forKey: .carpeta)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        self.salidas = try c.decodeIfPresent([SalidaGeneracion].self, forKey: .salidas) ?? []
        self.miniatura = try c.decodeIfPresent(MiniaturaGeneracion.self, forKey: .miniatura)
        self.modelo = try c.decodeIfPresent(ModeloGeneracion.self, forKey: .modelo)
        self.loras = try c.decodeIfPresent([LoRaGeneracion].self, forKey: .loras) ?? []
        self.procedencia = try c.decodeIfPresent(ProcedenciaGeneracion.self, forKey: .procedencia)
        self.receta = try c.decodeIfPresent(RecetaGenerar.self, forKey: .receta)
        self.metricas = try c.decodeIfPresent(MetricasGenerar.self, forKey: .metricas)
        if let entero = try? c.decodeIfPresent(Int.self, forKey: .duracionS) {
            self.duracionS = Double(entero)
        } else {
            self.duracionS = try c.decodeIfPresent(Double.self, forKey: .duracionS)
        }
        self.papelera = try c.decodeIfPresent(PapeleraGeneracion.self, forKey: .papelera)
        self.benchmark = try c.decodeIfPresent(Bool.self, forKey: .benchmark)
        self.textos = try c.decodeIfPresent(TextosGeneracion.self, forKey: .textos)
        self.textosDisponibles = try c.decodeIfPresent([String].self, forKey: .textosDisponibles)
    }
}

// MARK: - Facetas de la galería

public struct FacetasTipo: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case id, familia, n
    }

    public let id: String
    public let familia: String?
    public let n: Int

    public init(id: String, familia: String? = nil, n: Int) {
        self.id = id
        self.familia = familia
        self.n = n
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.familia = try c.decodeIfPresent(String.self, forKey: .familia)
        self.n = try c.decode(Int.self, forKey: .n)
    }
}

public struct FacetasLoRa: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case id, nombre, n
    }

    public let id: String
    public let nombre: String?
    public let n: Int

    public init(id: String, nombre: String? = nil, n: Int) {
        self.id = id
        self.nombre = nombre
        self.n = n
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.nombre = try c.decodeIfPresent(String.self, forKey: .nombre)
        self.n = try c.decode(Int.self, forKey: .n)
    }
}

public struct FacetasFechas: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case desde, hasta
    }

    public let desde: String?
    public let hasta: String?

    public init(desde: String? = nil, hasta: String? = nil) {
        self.desde = desde
        self.hasta = hasta
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.desde = try c.decodeIfPresent(String.self, forKey: .desde)
        self.hasta = try c.decodeIfPresent(String.self, forKey: .hasta)
    }
}

public struct FacetasGeneraciones: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case tipos, motores, modelos, loras, fechas
    }

    public let tipos: [String: Int]
    public let motores: [String: Int]
    public let modelos: [FacetasTipo]
    public let loras: [FacetasLoRa]
    public let fechas: FacetasFechas

    public init(tipos: [String: Int] = [:], motores: [String: Int] = [:],
                modelos: [FacetasTipo] = [], loras: [FacetasLoRa] = [],
                fechas: FacetasFechas = FacetasFechas()) {
        self.tipos = tipos
        self.motores = motores
        self.modelos = modelos
        self.loras = loras
        self.fechas = fechas
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tipos = try c.decodeIfPresent([String: Int].self, forKey: .tipos) ?? [:]
        self.motores = try c.decodeIfPresent([String: Int].self, forKey: .motores) ?? [:]
        self.modelos = try c.decodeIfPresent([FacetasTipo].self, forKey: .modelos) ?? []
        self.loras = try c.decodeIfPresent([FacetasLoRa].self, forKey: .loras) ?? []
        self.fechas = try c.decodeIfPresent(FacetasFechas.self, forKey: .fechas) ?? FacetasFechas()
    }
}

// MARK: - Respuesta del listado

public struct ErrorContratoGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case codigo, mensaje
    }

    public let codigo: String
    public let mensaje: String

    public init(codigo: String, mensaje: String) {
        self.codigo = codigo
        self.mensaje = mensaje
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.codigo = try c.decode(String.self, forKey: .codigo)
        self.mensaje = try c.decode(String.self, forKey: .mensaje)
    }
}

public struct RedGeneracion: Decodable, Sendable, Equatable {
    enum CodingKeys: String, CodingKey {
        case usa
    }

    public let usa: Bool

    public init(usa: Bool) { self.usa = usa }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.usa = try c.decode(Bool.self, forKey: .usa)
    }
}

public struct RespuestaListarGeneraciones: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let ambito: String
    public let elementos: [ElementoGaleria]
    public let facetas: FacetasGeneraciones?
    public let total: Int
    public let siguienteCursor: String?
    public let papeleraDisponible: Bool?
    public let red: RedGeneracion?
    public let leeLlavero: Bool?
    public let error: ErrorContratoGeneracion?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case ambito, elementos, facetas, total, red
        case siguienteCursor = "siguiente_cursor"
        case papeleraDisponible = "papelera_disponible"
        case leeLlavero = "lee_llavero"
        case error
    }

    public init(versionContrato: Int, ambito: String, elementos: [ElementoGaleria],
                facetas: FacetasGeneraciones? = nil, total: Int = 0,
                siguienteCursor: String? = nil, papeleraDisponible: Bool? = nil,
                red: RedGeneracion? = nil, leeLlavero: Bool? = nil,
                error: ErrorContratoGeneracion? = nil) {
        self.versionContrato = versionContrato
        self.ambito = ambito
        self.elementos = elementos
        self.facetas = facetas
        self.total = total
        self.siguienteCursor = siguienteCursor
        self.papeleraDisponible = papeleraDisponible
        self.red = red
        self.leeLlavero = leeLlavero
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.versionContrato = try c.decode(Int.self, forKey: .versionContrato)
        self.ambito = try c.decode(String.self, forKey: .ambito)
        self.elementos = try c.decodeIfPresent([ElementoGaleria].self, forKey: .elementos) ?? []
        self.facetas = try c.decodeIfPresent(FacetasGeneraciones.self, forKey: .facetas)
        self.total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        self.siguienteCursor = try c.decodeIfPresent(String.self, forKey: .siguienteCursor)
        self.papeleraDisponible = try c.decodeIfPresent(Bool.self, forKey: .papeleraDisponible)
        self.red = try c.decodeIfPresent(RedGeneracion.self, forKey: .red)
        self.leeLlavero = try c.decodeIfPresent(Bool.self, forKey: .leeLlavero)
        self.error = try c.decodeIfPresent(ErrorContratoGeneracion.self, forKey: .error)
    }
}

// MARK: - Respuesta del borrado/restauración

public struct ElementoBorradoGeneracion: Decodable, Sendable, Equatable {
    public let id: String?
    public let jobId: String?
    public let tipo: String?
    public let fecha: String?
    public let bytes: Int?
    public let motivo: String?

    public init(id: String? = nil, jobId: String? = nil, tipo: String? = nil,
                fecha: String? = nil, bytes: Int? = nil, motivo: String? = nil) {
        self.id = id
        self.jobId = jobId
        self.tipo = tipo
        self.fecha = fecha
        self.bytes = bytes
        self.motivo = motivo
    }

    enum CodingKeys: String, CodingKey {
        case id, tipo, fecha, bytes, motivo
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id)
        self.jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        self.tipo = try c.decodeIfPresent(String.self, forKey: .tipo)
        self.fecha = try c.decodeIfPresent(String.self, forKey: .fecha)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        self.motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
    }
}

public struct RespuestaBorradoGeneraciones: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String?
    public let operacionId: String?
    public let elementos: [ElementoBorradoGeneracion]
    public let bloqueados: [ElementoBorradoGeneracion]?
    public let noRestaurables: [ElementoBorradoGeneracion]?
    public let bytes: Int?
    public let efectos: [String]?
    public let confirmacion: DatosConfirmacionHuella?
    public let borrados: [String]?
    public let restaurados: [String]?
    public let fallos: [ElementoBorradoGeneracion]?
    public let restaurable: Bool?
    public let red: RedGeneracion?
    public let leeLlavero: Bool?
    public let error: ErrorContratoGeneracion?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, elementos, bloqueados, noRestaurables = "no_restaurables", bytes, efectos, confirmacion, borrados, restaurados, fallos, restaurable, red, leeLlavero = "lee_llavero", error
        case operacionId = "operacion_id"
    }

    public init(versionContrato: Int, estado: String? = nil, operacionId: String? = nil,
                elementos: [ElementoBorradoGeneracion] = [], bloqueados: [ElementoBorradoGeneracion]? = nil,
                noRestaurables: [ElementoBorradoGeneracion]? = nil, bytes: Int? = nil,
                efectos: [String]? = nil, confirmacion: DatosConfirmacionHuella? = nil,
                borrados: [String]? = nil, restaurados: [String]? = nil,
                fallos: [ElementoBorradoGeneracion]? = nil, restaurable: Bool? = nil,
                red: RedGeneracion? = nil, leeLlavero: Bool? = nil,
                error: ErrorContratoGeneracion? = nil) {
        self.versionContrato = versionContrato
        self.estado = estado
        self.operacionId = operacionId
        self.elementos = elementos
        self.bloqueados = bloqueados
        self.noRestaurables = noRestaurables
        self.bytes = bytes
        self.efectos = efectos
        self.confirmacion = confirmacion
        self.borrados = borrados
        self.restaurados = restaurados
        self.fallos = fallos
        self.restaurable = restaurable
        self.red = red
        self.leeLlavero = leeLlavero
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.versionContrato = try c.decode(Int.self, forKey: .versionContrato)
        self.estado = try c.decodeIfPresent(String.self, forKey: .estado)
        self.operacionId = try c.decodeIfPresent(String.self, forKey: .operacionId)
        self.elementos = try c.decodeIfPresent([ElementoBorradoGeneracion].self, forKey: .elementos) ?? []
        self.bloqueados = try c.decodeIfPresent([ElementoBorradoGeneracion].self, forKey: .bloqueados)
        self.noRestaurables = try c.decodeIfPresent([ElementoBorradoGeneracion].self, forKey: .noRestaurables)
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        self.efectos = try c.decodeIfPresent([String].self, forKey: .efectos)
        self.confirmacion = try c.decodeIfPresent(DatosConfirmacionHuella.self, forKey: .confirmacion)
        self.borrados = try c.decodeIfPresent([String].self, forKey: .borrados)
        self.restaurados = try c.decodeIfPresent([String].self, forKey: .restaurados)
        self.fallos = try c.decodeIfPresent([ElementoBorradoGeneracion].self, forKey: .fallos)
        self.restaurable = try c.decodeIfPresent(Bool.self, forKey: .restaurable)
        self.red = try c.decodeIfPresent(RedGeneracion.self, forKey: .red)
        self.leeLlavero = try c.decodeIfPresent(Bool.self, forKey: .leeLlavero)
        self.error = try c.decodeIfPresent(ErrorContratoGeneracion.self, forKey: .error)
    }
}
