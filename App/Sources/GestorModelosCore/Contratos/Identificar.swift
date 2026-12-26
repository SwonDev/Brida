//
//  Identificar.swift — DTOs de «identificar y importar un archivo local»
//
//  Contrato del backend (~/.local/lib/gestor_modelos/identificar.py):
//  `identificar --json-stdin` registra el trabajo (aceptado/error), `trabajo
//  estado <job>` publica `{version_contrato, job_id, tipo, estado, paso,
//  progreso, resultado:{sha256, sha256_por_archivo, bytes, clase, descripcion,
//  referencia, coincidencia, plan}}` y `identificar importar --json-stdin`
//  registra la importación (aceptado/error/obsoleto).
//
//  Todo lo que el backend aún no publica es opcional; los enums admiten un
//  caso `desconocido`. Nada aquí decide qué se ejecuta: la capa pura decide.
//
import Foundation

/// Estados del trabajo de identificación o de importación. El backend usa
/// `identificando`/`ejecutando` de distintos sitios; se admiten ambos.
public enum EstadoIdentificacion: String, Codable, Sendable, Equatable {
    case aceptado, identificando, ejecutando, completado, fallido, cancelado, error, obsoleto
    case desconocido

    public init(from decoder: Decoder) throws {
        let valor = try decoder.singleValueContainer().decode(String.self)
        self = EstadoIdentificacion(rawValue: valor) ?? .desconocido
    }
}

/// Estados terminales del trabajo: la app no vuelve a sondearlos.
public extension EstadoIdentificacion {
    var terminal: Bool {
        switch self {
        case .completado, .fallido, .cancelado, .error, .obsoleto, .desconocido: return true
        case .aceptado, .identificando, .ejecutando: return false
        }
    }
}

/// Descripción pública del archivo identificado (cacheada en el resultado).
public struct DescripcionIdentificacion: Codable, Sendable, Equatable {
    public let formato: String
    public let arquitectura: String?
    public let familia: String?
    public let cuantizacion: String?
    public let nombre: String?
    public let tamano: String?
    public let contexto: Int?
    public let pistasRepo: [String]

    enum CodingKeys: String, CodingKey {
        case formato, arquitectura, familia, cuantizacion, nombre, tamano, contexto
        case pistasRepo = "pistas_repo"
    }

    public init(formato: String, arquitectura: String? = nil, familia: String? = nil,
                cuantizacion: String? = nil, nombre: String? = nil, tamano: String? = nil,
                contexto: Int? = nil, pistasRepo: [String] = []) {
        self.formato = formato
        self.arquitectura = arquitectura
        self.familia = familia
        self.cuantizacion = cuantizacion
        self.nombre = nombre
        self.tamano = tamano
        self.contexto = contexto
        self.pistasRepo = pistasRepo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formato = try c.decode(String.self, forKey: .formato)
        arquitectura = try? c.decodeIfPresent(String.self, forKey: .arquitectura)
        familia = try? c.decodeIfPresent(String.self, forKey: .familia)
        cuantizacion = try? c.decodeIfPresent(String.self, forKey: .cuantizacion)
        nombre = try? c.decodeIfPresent(String.self, forKey: .nombre)
        tamano = try? c.decodeIfPresent(String.self, forKey: .tamano)
        contexto = try? c.decodeIfPresent(Int.self, forKey: .contexto)
        pistasRepo = (try? c.decodeIfPresent([String].self, forKey: .pistasRepo)) ?? []
    }
}

/// Referencia pública de un modelo identificado: Hugging Face o Civitai.
public struct ReferenciaIdentificacion: Codable, Sendable, Equatable {
    public let proveedor: String
    public let repo: String?
    public let revision: String?
    public let archivo: String?
    public let gated: Bool?
    public let modeloId: String?
    public let versionId: String?
    public let archivoId: String?
    public let nombre: String?
    public let tipo: String?
    public let base: String?

    enum CodingKeys: String, CodingKey {
        case proveedor, repo, revision, archivo, gated, tipo, base, nombre
        case modeloId = "modelo_id"
        case versionId = "version_id"
        case archivoId = "archivo_id"
    }

    public init(proveedor: String, repo: String? = nil, revision: String? = nil,
                archivo: String? = nil, gated: Bool? = nil, modeloId: String? = nil,
                versionId: String? = nil, archivoId: String? = nil, nombre: String? = nil,
                tipo: String? = nil, base: String? = nil) {
        self.proveedor = proveedor
        self.repo = repo
        self.revision = revision
        self.archivo = archivo
        self.gated = gated
        self.modeloId = modeloId
        self.versionId = versionId
        self.archivoId = archivoId
        self.nombre = nombre
        self.tipo = tipo
        self.base = base
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proveedor = try c.decode(String.self, forKey: .proveedor)
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        gated = try? c.decodeIfPresent(Bool.self, forKey: .gated)
        modeloId = try? c.decodeIfPresent(String.self, forKey: .modeloId)
        versionId = try? c.decodeIfPresent(String.self, forKey: .versionId)
        archivoId = try? c.decodeIfPresent(String.self, forKey: .archivoId)
        nombre = try? c.decodeIfPresent(String.self, forKey: .nombre)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        base = try? c.decodeIfPresent(String.self, forKey: .base)
    }
}

/// Planificación futura del HF match: el backend publica solo `planificar`.
public struct SiguienteIdentificacion: Codable, Sendable, Equatable {
    public let planificar: PlanificacionReferencia?

    enum CodingKeys: String, CodingKey { case planificar }

    public init(planificar: PlanificacionReferencia?) { self.planificar = planificar }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planificar = try? c.decodeIfPresent(PlanificacionReferencia.self, forKey: .planificar)
    }
}

public struct PlanificacionReferencia: Codable, Sendable, Equatable {
    public let origen: String?
    public let repo: String?
    public let revision: String?

    enum CodingKeys: String, CodingKey {
        case origen, repo, revision
    }

    public init(origen: String? = nil, repo: String? = nil, revision: String? = nil) {
        self.origen = origen; self.repo = repo; self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origen = try? c.decodeIfPresent(String.self, forKey: .origen)
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
    }
}

/// Plan de importación publicado por el resultado. La app nunca lo ejecuta
/// sin la huella de la acción elegida y la confirmación visible: cada acción
/// se firma y se envía con `huellasPorAccion[accion]`, nunca con el `huella`
/// del plan para todo el plan.
public struct PlanImportacion: Codable, Sendable, Equatable {
    public let destino: String
    public let acciones: [String]
    public let destinoExiste: Bool
    public let efectos: [String]
    public let siguiente: SiguienteIdentificacion?
    /// Huella del plan completa (solo para mostrar; no se firma ni se envía).
    public let huella: String
    /// Huella por acción, `{accion: "sha256:…"}`. Es la que se firma y se envía
    /// en el `importar`; un plan sin la clave para una acción no puede ejecutar
    /// esa acción.
    public let huellasPorAccion: [String: String]
    public let requiereConfirmacion: Bool

    enum CodingKeys: String, CodingKey {
        case destino, acciones, efectos, siguiente, huella
        case destinoExiste = "destino_existe"
        case requiereConfirmacion = "requiere_confirmacion"
        case huellasPorAccion = "huellas_por_accion"
    }

    public init(destino: String, acciones: [String] = [], destinoExiste: Bool = false,
                efectos: [String] = [], siguiente: SiguienteIdentificacion? = nil,
                huella: String = "", huellasPorAccion: [String: String] = [:],
                requiereConfirmacion: Bool = false) {
        self.destino = destino
        self.acciones = acciones
        self.destinoExiste = destinoExiste
        self.efectos = efectos
        self.siguiente = siguiente
        self.huella = huella
        self.huellasPorAccion = huellasPorAccion
        self.requiereConfirmacion = requiereConfirmacion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destino = try c.decode(String.self, forKey: .destino)
        acciones = (try? c.decodeIfPresent([String].self, forKey: .acciones)) ?? []
        destinoExiste = (try? c.decodeIfPresent(Bool.self, forKey: .destinoExiste)) ?? false
        efectos = (try? c.decodeIfPresent([String].self, forKey: .efectos)) ?? []
        siguiente = try? c.decodeIfPresent(SiguienteIdentificacion.self, forKey: .siguiente)
        huella = (try? c.decodeIfPresent(String.self, forKey: .huella)) ?? ""
        huellasPorAccion = (try? c.decodeIfPresent([String: String].self, forKey: .huellasPorAccion)) ?? [:]
        requiereConfirmacion = (try? c.decodeIfPresent(Bool.self, forKey: .requiereConfirmacion)) ?? false
    }
}

/// Resultado público de una identificación completada.
public struct ResultadoIdentificacion: Codable, Sendable, Equatable {
    public let sha256: String
    public let sha256PorArchivo: [String: String]?
    public let bytes: Int?
    public let clase: String
    public let descripcion: DescripcionIdentificacion
    public let referencia: ReferenciaIdentificacion?
    public let coincidencia: String
    public let plan: PlanImportacion

    enum CodingKeys: String, CodingKey {
        case sha256, bytes, clase, descripcion, referencia, coincidencia, plan
        case sha256PorArchivo = "sha256_por_archivo"
    }

    public init(sha256: String, sha256PorArchivo: [String: String]? = nil, bytes: Int? = nil,
                clase: String, descripcion: DescripcionIdentificacion,
                referencia: ReferenciaIdentificacion? = nil, coincidencia: String,
                plan: PlanImportacion) {
        self.sha256 = sha256
        self.sha256PorArchivo = sha256PorArchivo
        self.bytes = bytes
        self.clase = clase
        self.descripcion = descripcion
        self.referencia = referencia
        self.coincidencia = coincidencia
        self.plan = plan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sha256 = try c.decode(String.self, forKey: .sha256)
        sha256PorArchivo = try? c.decodeIfPresent([String: String].self, forKey: .sha256PorArchivo)
        bytes = try? c.decodeIfPresent(Int.self, forKey: .bytes)
        clase = (try? c.decodeIfPresent(String.self, forKey: .clase)) ?? "archivo"
        descripcion = try c.decode(DescripcionIdentificacion.self, forKey: .descripcion)
        referencia = try? c.decodeIfPresent(ReferenciaIdentificacion.self, forKey: .referencia)
        coincidencia = (try? c.decodeIfPresent(String.self, forKey: .coincidencia)) ?? "ninguna"
        plan = try c.decode(PlanImportacion.self, forKey: .plan)
    }
}

/// Resultado público de una importación completada (shape distinto del de la identificación).
public struct ResultadoImportar: Codable, Sendable, Equatable {
    public let destino: String
    public let accion: String

    enum CodingKeys: String, CodingKey { case destino, accion }

    public init(destino: String, accion: String) {
        self.destino = destino
        self.accion = accion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destino = try c.decode(String.self, forKey: .destino)
        accion = try c.decode(String.self, forKey: .accion)
    }
}

/// Estado publicado por `trabajo estado <job>` o por la respuesta de importar.
/// Solo las claves comunes son obligatorias; todo lo demás es tolerante.
public struct EstadoIdentificar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String?
    public let estado: EstadoIdentificacion
    public let paso: String?
    public let progreso: ProgresoTrabajo?
    public let resultado: ResultadoIdentificacion?
    public let resultadoImportar: ResultadoImportar?
    public let cancelable: Bool?
    public let error: ErrorContrato

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case tipo, estado, paso, progreso, resultado, cancelable, error
    }

    public init(versionContrato: VersionContrato, jobId: String? = nil, tipo: String? = nil,
                estado: EstadoIdentificacion, paso: String? = nil,
                progreso: ProgresoTrabajo? = nil, resultado: ResultadoIdentificacion? = nil,
                resultadoImportar: ResultadoImportar? = nil,
                cancelable: Bool? = nil, error: ErrorContrato) {
        self.versionContrato = versionContrato
        self.jobId = jobId
        self.tipo = tipo
        self.estado = estado
        self.paso = paso
        self.progreso = progreso
        self.resultado = resultado
        self.resultadoImportar = resultadoImportar
        self.cancelable = cancelable
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        estado = try c.decode(EstadoIdentificacion.self, forKey: .estado)
        paso = try? c.decodeIfPresent(String.self, forKey: .paso)
        progreso = try? c.decodeIfPresent(ProgresoTrabajo.self, forKey: .progreso)
        resultado = try? c.decodeIfPresent(ResultadoIdentificacion.self, forKey: .resultado)
        resultadoImportar = try? c.decodeIfPresent(ResultadoImportar.self, forKey: .resultado)
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}
/// Respuesta de `identificar --json-stdin` (aceptado o error).
public struct RespuestaIdentificarIniciar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String?
    public let estado: EstadoIdentificacion
    public let cancelable: Bool?
    public let error: ErrorContrato

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case tipo, estado, cancelable, error
    }

    /// Respuesta de entrada aceptada: el trabajo quedó registrado.
    public var aceptado: Bool { estado == .aceptado }

    public init(versionContrato: VersionContrato, jobId: String? = nil, tipo: String? = nil,
                estado: EstadoIdentificacion, cancelable: Bool? = nil, error: ErrorContrato) {
        self.versionContrato = versionContrato
        self.jobId = jobId
        self.tipo = tipo
        self.estado = estado
        self.cancelable = cancelable
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        estado = try c.decode(EstadoIdentificacion.self, forKey: .estado)
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}

/// Cuerpo de stdin de `identificar --json-stdin`.
public struct EntradaIdentificar: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let ruta: String
    public let sha256: String?

    public init(ruta: String, sha256: String? = nil) {
        self.ruta = ruta
        self.sha256 = sha256
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case ruta, sha256
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}

public struct ConfirmacionHuella: Encodable, Sendable, Equatable {
    public let confirmado: Bool
    public let huella: String
    public let firma: DatosFirmaBrida?

    enum CodingKeys: String, CodingKey { case confirmado, huella, firma }

    public init(confirmado: Bool, huella: String, firma: DatosFirmaBrida? = nil) {
        self.confirmado = confirmado
        self.huella = huella
        self.firma = firma
    }
}

/// Cuerpo de stdin de `identificar importar --json-stdin`.
public struct EntradaImportar: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let jobId: String
    public let accion: String
    public let confirmacion: ConfirmacionHuella

    public init(jobId: String, accion: String, huella: String, confirmado: Bool = true,
                firma: DatosFirmaBrida? = nil) {
        self.jobId = jobId
        self.accion = accion
        self.confirmacion = ConfirmacionHuella(confirmado: confirmado, huella: huella, firma: firma)
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case accion, confirmacion
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}

/// Respuesta de `identificar importar --json-stdin`.
public struct RespuestaImportar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String?
    public let estado: EstadoIdentificacion
    public let cancelable: Bool?
    public let error: ErrorContrato

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case tipo, estado, cancelable, error
    }

    /// Aceptado: el trabajo de importación quedó registrado.
    public var aceptado: Bool { estado == .aceptado }

    public init(versionContrato: VersionContrato, jobId: String? = nil, tipo: String? = nil,
                estado: EstadoIdentificacion, cancelable: Bool? = nil, error: ErrorContrato) {
        self.versionContrato = versionContrato
        self.jobId = jobId
        self.tipo = tipo
        self.estado = estado
        self.cancelable = cancelable
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        estado = try c.decode(EstadoIdentificacion.self, forKey: .estado)
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}
