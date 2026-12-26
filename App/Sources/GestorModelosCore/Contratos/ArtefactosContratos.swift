//
//  ArtefactosContratos.swift — contrato del verbo `artefactos`
//
//  Refleja el contrato JSON publicado por `app_api` / `artefactos_busqueda`.
//  Un `estado: "error"` se decodifica como dato válido: la interfaz distingue
//  el código `servicio` (EmbeddingGemma no disponible) del resto de fallos.
//  Ningún tipo aquí toca el almacén real ni el servicio de embeddings.
//

import Foundation

// MARK: - Entradas por stdin

public struct FotogramaConsultaArtefacto: Codable, Sendable, Equatable {
    public let ruta: String
    public let segundo: Double

    public init(ruta: String, segundo: Double) {
        self.ruta = ruta
        self.segundo = max(0, segundo)
    }
}

public struct EntradaConsultarArtefactos: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let consulta: ConsultaArtefactos
    public let limite: Int
    public let umbral: Double
    public let modalidad: [String]?
    public let desde: String?
    public let hasta: String?
    public let modelo: String?
    public let proyecto: String?
    public let modeloEmbed: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case consulta, limite, umbral, modalidad, desde, hasta, modelo, proyecto
        case modeloEmbed = "modelo_embed"
    }

    public init(consulta texto: String, archivo: String? = nil, limite: Int = 20,
                umbral: Double = 0, modalidad: [String]? = nil, desde: String? = nil,
                hasta: String? = nil, modelo: String? = nil, proyecto: String? = nil,
                modeloEmbed: String? = nil) {
        self.versionContrato = 1
        self.consulta = ConsultaArtefactos(texto: archivo == nil ? texto : nil, archivo: archivo, fotograma: nil)
        self.limite = min(50, max(1, limite))
        self.umbral = min(1, max(-1, umbral))
        self.modalidad = modalidad
        self.desde = desde
        self.hasta = hasta
        self.modelo = modelo
        self.proyecto = proyecto
        self.modeloEmbed = modeloEmbed
    }

    public init(fotograma: FotogramaConsultaArtefacto, limite: Int = 20,
                umbral: Double = 0, modalidad: [String]? = nil, desde: String? = nil,
                hasta: String? = nil, modelo: String? = nil, proyecto: String? = nil,
                modeloEmbed: String? = nil) {
        self.versionContrato = 1
        self.consulta = ConsultaArtefactos(texto: nil, archivo: nil, fotograma: fotograma)
        self.limite = min(50, max(1, limite))
        self.umbral = min(1, max(-1, umbral))
        self.modalidad = modalidad
        self.desde = desde
        self.hasta = hasta
        self.modelo = modelo
        self.proyecto = proyecto
        self.modeloEmbed = modeloEmbed
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}

public struct ConsultaArtefactos: Codable, Sendable, Equatable {
    public let texto: String?
    public let archivo: String?
    public let fotograma: FotogramaConsultaArtefacto?

    public init(texto: String?, archivo: String?, fotograma: FotogramaConsultaArtefacto? = nil) {
        self.texto = texto
        self.archivo = archivo
        self.fotograma = fotograma
    }
}

public struct EntradaIndexarArtefactos: Codable, Sendable, Equatable {
    public let versionContrato: Int
    /// Raíces explícitas. Vacío equivale a las raíces configuradas en el backend.
    public let raices: [String]?
    /// Modelo de embeddings elegido para el índice único (`embeddinggemma-2` o `mistral-multimodal-embed-1b`).
    public let modeloEmbed: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case raices = "raíces"
        case modeloEmbed = "modelo_embed"
    }

    public init(raices: [String]?, modeloEmbed: String? = nil) {
        self.versionContrato = 1
        self.raices = raices
        self.modeloEmbed = modeloEmbed
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}

public struct ModeloEmbedDisponible: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let dimension: Int
    public let cuantizacion: String
    public let licencia: String?
    public let disponible: Bool
    public let motivo: String?

    public init(id: String, nombre: String, dimension: Int, cuantizacion: String,
                licencia: String? = nil, disponible: Bool = true, motivo: String? = nil) {
        self.id = id
        self.nombre = nombre
        self.dimension = dimension
        self.cuantizacion = cuantizacion
        self.licencia = licencia
        self.disponible = disponible
        self.motivo = motivo
    }
}

public struct EntradaRaizArtefactos: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let ruta: String

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case ruta
    }

    public init(ruta: String) {
        self.versionContrato = 1
        self.ruta = ruta
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}

// MARK: - Estructuras compartidas

public struct ConteoArtefactos: Codable, Sendable, Equatable {
    public let total: Int
    public let indexados: Int
    public let conError: Int

    public enum CodingKeys: String, CodingKey {
        case total, indexados
        case conError = "con_error"
    }

    public init(total: Int, indexados: Int, conError: Int) {
        self.total = total
        self.indexados = indexados
        self.conError = conError
    }
}

public struct ProgresoArtefactos: Codable, Sendable, Equatable {
    public let hechos: Int
    public let total: Int

    public init(hechos: Int, total: Int) {
        self.hechos = hechos
        self.total = total
    }

    public var fraccion: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(hechos) / Double(total)))
    }
}

public struct TrabajoArtefactos: Codable, Sendable, Equatable {
    public let estado: String?
    public let fase: String?
    /// Sin ningún trabajo hecho aún llega un `{}`: no hay avance que contar.
    @Tolerante public var progreso: ProgresoArtefactos? = nil

    public init(estado: String?, fase: String?, progreso: ProgresoArtefactos?) {
        self.estado = estado
        self.fase = fase
        self.progreso = progreso
    }
}

public struct ErrorArtefacto: Codable, Sendable, Equatable, Identifiable {
    public let codigo: String
    public let mensaje: String
    public let ruta: String?

    public var id: String { "\(codigo)|\(mensaje)|\(ruta ?? "")" }

    public init(codigo: String, mensaje: String, ruta: String?) {
        self.codigo = codigo
        self.mensaje = mensaje
        self.ruta = ruta
    }
}

public struct RaizArtefacto: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let origen: String
    public let indexados: Int

    public var id: String { ruta }

    public init(ruta: String, origen: String, indexados: Int) {
        self.ruta = ruta
        self.origen = origen
        self.indexados = indexados
    }
}

public struct ModeloArtefacto: Codable, Sendable, Equatable {
    public let id: String?
    public let familia: String?
    public let base: String?
    public let revision: String?
    public let nombre: String?

    public init(id: String?, familia: String?, base: String?, revision: String?, nombre: String?) {
        self.id = id
        self.familia = familia
        self.base = base
        self.revision = revision
        self.nombre = nombre
    }

    /// Nombre corto y legible; nunca se inventa si el backend no lo dio.
    public var etiqueta: String? {
        nombre ?? id ?? familia ?? base
    }
}

public struct RecetaArtefacto: Codable, Sendable, Equatable {
    public let modo: String?
    public let motorId: String?
    public let motorVersion: String?

    public enum CodingKeys: String, CodingKey {
        case modo
        case motorId = "motor_id"
        case motorVersion = "motor_version"
    }

    public init(modo: String?, motorId: String?, motorVersion: String?) {
        self.modo = modo
        self.motorId = motorId
        self.motorVersion = motorVersion
    }

    public var resumen: String? {
        [modo, motorId, motorVersion].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public struct ResultadoArtefacto: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let ruta: String
    public let rutaLogica: String
    public let modalidad: String
    public let jobId: String?
    public let fecha: String?
    public let duracionS: Double?
    /// Minuto real del tramo ganador en audio. El vídeo se indexa de forma uniforme y no lo publica.
    public let minuto: Int?
    public let modelo: ModeloArtefacto?
    public let receta: RecetaArtefacto?
    public let mime: String?
    public let bytes: Int?
    public let prompt: String?
    public let proyecto: String?
    public let score: Double
    public let modo: String?
    public let tipo: String?

    public enum CodingKeys: String, CodingKey {
        case id, ruta, modalidad, fecha, minuto, modelo, receta, mime, bytes,
             prompt, proyecto, score, modo, tipo
        case rutaLogica = "ruta_logica"
        case jobId = "job_id"
        case duracionS = "duracion_s"
    }

    public init(id: String, ruta: String, rutaLogica: String, modalidad: String,
                jobId: String? = nil, fecha: String? = nil, duracionS: Double? = nil,
                minuto: Int? = nil, modelo: ModeloArtefacto? = nil, receta: RecetaArtefacto? = nil,
                mime: String? = nil, bytes: Int? = nil, prompt: String? = nil,
                proyecto: String? = nil, score: Double = 0, modo: String? = nil, tipo: String? = nil) {
        self.id = id
        self.ruta = ruta
        self.rutaLogica = rutaLogica
        self.modalidad = modalidad
        self.jobId = jobId
        self.fecha = fecha
        self.duracionS = duracionS
        self.minuto = minuto
        self.modelo = modelo
        self.receta = receta
        self.mime = mime
        self.bytes = bytes
        self.prompt = prompt
        self.proyecto = proyecto
        self.score = score
        self.modo = modo
        self.tipo = tipo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ruta = try c.decode(String.self, forKey: .ruta)
        rutaLogica = try c.decode(String.self, forKey: .rutaLogica)
        modalidad = try c.decode(String.self, forKey: .modalidad)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        fecha = try c.decodeIfPresent(String.self, forKey: .fecha)
        duracionS = try c.decodeIfPresent(Double.self, forKey: .duracionS)
        minuto = try c.decodeIfPresent(Int.self, forKey: .minuto)
        modelo = try c.decodeIfPresent(ModeloArtefacto.self, forKey: .modelo)
        receta = try c.decodeIfPresent(RecetaArtefacto.self, forKey: .receta)
        mime = try c.decodeIfPresent(String.self, forKey: .mime)
        bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        proyecto = try c.decodeIfPresent(String.self, forKey: .proyecto)
        score = try c.decode(Double.self, forKey: .score)
        modo = try c.decodeIfPresent(String.self, forKey: .modo)
        tipo = try c.decodeIfPresent(String.self, forKey: .tipo)
    }
}

// MARK: - Respuestas

/// Los archivos que se quedaron fuera de la búsqueda por una misma causa, con su frase.
public struct ProblemaArtefactos: Codable, Sendable, Equatable {
    public let causa: String
    public let archivos: Int
    public let reintentable: Bool
    public let texto: String
}

public struct RespuestaEstadoArtefactos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let estadoIndice: String
    public let modeloEmbed: String?
    public let dimension: Int?
    public let cuantizacionEmbed: String?
    public let ramLibreGib: Double?
    public let aplazadoRam: String?
    public let modelosDisponibles: [ModeloEmbedDisponible]
    public let trabajando: Bool
    public let trabajo: TrabajoArtefactos?
    public let archivos: ConteoArtefactos?
    public let errores: [ErrorArtefacto]
    public let problemas: [ProblemaArtefactos]?
    public let actualizado: Double?
    /// Cuándo se miró por última vez que no hubiera nada nuevo; `actualizado` es de cuando cambió.
    public let comprobado: Double?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, trabajando, trabajo, archivos, errores, problemas, actualizado, comprobado, dimension
        case estadoIndice = "estado_indice"
        case modeloEmbed = "modelo_embed"
        case cuantizacionEmbed = "cuantizacion_embed"
        case ramLibreGib = "ram_libre_gib"
        case aplazadoRam = "aplazado_ram"
        case modelosDisponibles = "modelos_disponibles"
    }

    public init(versionContrato: Int = 1, estado: String, error: ErrorContrato = .ninguno,
                estadoIndice: String, modeloEmbed: String? = nil, dimension: Int? = nil,
                cuantizacionEmbed: String? = nil, ramLibreGib: Double? = nil,
                aplazadoRam: String? = nil, modelosDisponibles: [ModeloEmbedDisponible] = [],
                trabajando: Bool = false, trabajo: TrabajoArtefactos? = nil,
                archivos: ConteoArtefactos? = nil, errores: [ErrorArtefacto] = [],
                problemas: [ProblemaArtefactos]? = nil, actualizado: Double? = nil, comprobado: Double? = nil) {
        self.versionContrato = versionContrato
        self.estado = estado
        self.error = error
        self.estadoIndice = estadoIndice
        self.modeloEmbed = modeloEmbed
        self.dimension = dimension
        self.cuantizacionEmbed = cuantizacionEmbed
        self.ramLibreGib = ramLibreGib
        self.aplazadoRam = aplazadoRam
        self.modelosDisponibles = modelosDisponibles
        self.trabajando = trabajando
        self.trabajo = trabajo
        self.archivos = archivos
        self.errores = errores
        self.problemas = problemas
        self.actualizado = actualizado
        self.comprobado = comprobado
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato).valor
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        estadoIndice = try c.decode(String.self, forKey: .estadoIndice)
        modeloEmbed = try c.decodeIfPresent(String.self, forKey: .modeloEmbed)
        dimension = try c.decodeIfPresent(Int.self, forKey: .dimension)
        cuantizacionEmbed = try c.decodeIfPresent(String.self, forKey: .cuantizacionEmbed)
        ramLibreGib = try c.decodeIfPresent(Double.self, forKey: .ramLibreGib)
        aplazadoRam = try c.decodeIfPresent(String.self, forKey: .aplazadoRam)
        modelosDisponibles = try c.decodeIfPresent([ModeloEmbedDisponible].self, forKey: .modelosDisponibles) ?? []
        trabajando = try c.decode(Bool.self, forKey: .trabajando)
        trabajo = try c.decodeIfPresent(TrabajoArtefactos.self, forKey: .trabajo)
        archivos = try c.decodeIfPresent(ConteoArtefactos.self, forKey: .archivos)
        errores = try c.decodeIfPresent([ErrorArtefacto].self, forKey: .errores) ?? []
        problemas = try c.decodeIfPresent([ProblemaArtefactos].self, forKey: .problemas)
        actualizado = try c.decodeIfPresent(Double.self, forKey: .actualizado)
        comprobado = try c.decodeIfPresent(Double.self, forKey: .comprobado)
    }

    /// Progreso del trabajo en curso, si el backend lo publica.
    public var progreso: ProgresoArtefactos? { trabajo?.progreso }
}

public struct RespuestaConsultarArtefactos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let modeloEmbed: String?
    public let dimension: Int?
    public let cuantizacionEmbed: String?
    public let resultados: [ResultadoArtefacto]
    public let total: Int
    public let cubierto: ConteoArtefactos?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, resultados, total, cubierto, dimension
        case modeloEmbed = "modelo_embed"
        case cuantizacionEmbed = "cuantizacion_embed"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato).valor
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        modeloEmbed = try c.decodeIfPresent(String.self, forKey: .modeloEmbed)
        dimension = try c.decodeIfPresent(Int.self, forKey: .dimension)
        cuantizacionEmbed = try c.decodeIfPresent(String.self, forKey: .cuantizacionEmbed)
        resultados = try c.decode([ResultadoArtefacto].self, forKey: .resultados)
        total = try c.decode(Int.self, forKey: .total)
        cubierto = try c.decodeIfPresent(ConteoArtefactos.self, forKey: .cubierto)
    }
}

public struct RespuestaIndexarArtefactos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let jobId: String?
    public let modeloEmbed: String?
    public let dimension: Int?
    public let cuantizacionEmbed: String?
    public let aplazadoRam: String?
    public let total: Int
    public let indexados: Int
    public let conError: Int
    public let errores: [ErrorArtefacto]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, total, indexados, errores, dimension
        case jobId = "job_id"
        case modeloEmbed = "modelo_embed"
        case cuantizacionEmbed = "cuantizacion_embed"
        case aplazadoRam = "aplazado_ram"
        case conError = "con_error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato).valor
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        modeloEmbed = try c.decodeIfPresent(String.self, forKey: .modeloEmbed)
        dimension = try c.decodeIfPresent(Int.self, forKey: .dimension)
        cuantizacionEmbed = try c.decodeIfPresent(String.self, forKey: .cuantizacionEmbed)
        aplazadoRam = try c.decodeIfPresent(String.self, forKey: .aplazadoRam)
        total = try c.decode(Int.self, forKey: .total)
        indexados = try c.decode(Int.self, forKey: .indexados)
        conError = try c.decode(Int.self, forKey: .conError)
        errores = try c.decodeIfPresent([ErrorArtefacto].self, forKey: .errores) ?? []
    }
}

public struct RespuestaRaicesArtefactos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let raices: [RaizArtefacto]

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, raices
        case raicesConTilde = "raíces"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato).valor
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        if let conTilde = try c.decodeIfPresent([RaizArtefacto].self, forKey: .raicesConTilde) {
            raices = conTilde
        } else {
            raices = try c.decode([RaizArtefacto].self, forKey: .raices)
        }
    }
}

public struct RespuestaBorrarArtefactos: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: ErrorContrato
    public let eliminado: Bool

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, eliminado
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato).valor
        estado = try c.decode(String.self, forKey: .estado)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        eliminado = try c.decode(Bool.self, forKey: .eliminado)
    }
}
