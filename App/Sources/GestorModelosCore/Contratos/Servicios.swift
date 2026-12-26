//
//  Servicios.swift — decisión, embeddings y servicios
//
//  Todo aditivo y tolerante: un backend anterior sin estas claves sigue
//  decodificando. Lo que no llega se muestra como «sin dato», nunca se inventa.
//

import Foundation

/// Evidencia publicada por HF en la ficha (`evidencia_hf`).
public struct EvidenciaHF: Codable, Sendable, Equatable {
    public let pipelineTag: String?
    public let libraryName: String?
    public let tags: [String]
    public let architectures: [String]
    public let formatos: [String]
    public let sinVerificar: [String]

    enum CodingKeys: String, CodingKey {
        case pipelineTag = "pipeline_tag"
        case libraryName = "library_name"
        case tags, architectures, formatos
        case sinVerificar = "sin_verificar"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pipelineTag = c.tolerante(String.self, .pipelineTag)
        libraryName = c.tolerante(String.self, .libraryName)
        tags = c.listaTolerante(String.self, .tags) ?? []
        architectures = c.listaTolerante(String.self, .architectures) ?? []
        formatos = c.listaTolerante(String.self, .formatos) ?? []
        sinVerificar = c.listaTolerante(String.self, .sinVerificar) ?? []
    }

    /// Líneas listas para la ficha; cada campo ausente se omite.
    public var lineas: [String] {
        var salida: [String] = []
        if let pipelineTag { salida.append(TextosZona02e.t("core.b21-servicios.tarea-publicada", pipelineTag)) }
        if let libraryName { salida.append(TextosZona02e.t("core.b21-servicios.libreria", libraryName)) }
        if !architectures.isEmpty { salida.append(TextosZona02e.t("core.b21-servicios.arquitecturas", architectures.joined(separator: ", "))) }
        if !formatos.isEmpty { salida.append(TextosZona02e.t("core.b21-servicios.formatos", formatos.joined(separator: ", "))) }
        if !tags.isEmpty { salida.append(TextosZona02e.t("core.b21-servicios.etiquetas", tags.prefix(6).joined(separator: ", "))) }
        if !sinVerificar.isEmpty {
            salida.append(TextosZona02e.t("core.b21-servicios.sin-verificar", sinVerificar.joined(separator: ", ")))
        }
        return salida
    }
}

/// Modelo de servicio declarado por `estado-app` (`modelos_servicio`).
public struct ModeloServicio: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let modalidad: String?
    /// Todas las modalidades que el backend declara para el modelo: un chat con
    /// visión es `texto` y `multimodal`; la principal sigue siendo `modalidad`.
    public let modalidades: [String]
    public let subtipo: String?
    public let motor: String?
    public let motores: [String]
    public let repo: String?
    public let pesos: String?
    public let revision: String?
    public let dimension: Int?
    /// Si están todos sus archivos. Nil si no se ha podido mirar, o si lo contesta un servicio que no lo dice (`leido`).
    public let instalado: Bool?
    /// Si el servicio ha contestado a `instalado`, aunque sea que no lo sabe.
    public let leido: Bool
    /// Lo que decía su lectura. Si está en marcha ahora lo dice `ModelosEnMarcha`.
    public let activoAlLeer: Bool?
    /// Lo que ocupa ahora con lo que ha arrancado. Nil si está parado o no se deja medir.
    public let memoriaGib: Double?
    public let servicio: String?
    public let fuente: String?

    enum CodingKeys: String, CodingKey { case id, nombre, modalidad, modalidades, subtipo, motor, motores, repo, pesos, revision, dimension, instalado, activoAlLeer = "activo", memoriaGib = "memoria_gib", servicio, fuente }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.tolerante(String.self, .id) ?? ""
        nombre = c.tolerante(String.self, .nombre) ?? id
        modalidad = c.tolerante(String.self, .modalidad)
        modalidades = c.listaTolerante(String.self, .modalidades) ?? []
        subtipo = c.tolerante(String.self, .subtipo)
        motor = c.tolerante(String.self, .motor)
        motores = c.listaTolerante(String.self, .motores) ?? []
        repo = c.tolerante(String.self, .repo)
        pesos = c.tolerante(String.self, .pesos)
        revision = c.tolerante(String.self, .revision)
        dimension = c.tolerante(Int.self, .dimension)
        instalado = c.tolerante(Bool.self, .instalado)
        leido = c.contains(.instalado)
        activoAlLeer = c.tolerante(Bool.self, .activoAlLeer)
        memoriaGib = c.tolerante(Double.self, .memoriaGib)
        servicio = c.tolerante(String.self, .servicio)
        fuente = c.tolerante(String.self, .fuente)
    }

    /// «activo», «bajo demanda» o «no instalado», sin inferir nada.
    public func estadoTexto(enMarcha: Bool) -> String {
        if enMarcha { return TextosZona02e.t("core.b21-servicios.activo") }
        if instalado == true { return TextosZona02e.t("core.b21-servicios.bajo-demanda") }
        return TextosZona02e.t("core.b21-servicios.no-instalado")
    }
}

/// Opciones cerradas de `modelo-probar`: sin comandos, rutas ni URLs.
public struct OpcionesPrueba: Encodable, Sendable, Equatable {
    public let dimensions: Int?
    public let repeticiones: Int?

    public init(dimensions: Int? = nil, repeticiones: Int? = nil) {
        self.dimensions = dimensions
        self.repeticiones = repeticiones
    }
}

/// Entrada de `modelo-probar --json-stdin`.
public struct EntradaPruebaModelo: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tipo: String
    public let accion: String
    public let motorId: String
    public let pruebaId: String
    public let modelo: String?
    public let opciones: OpcionesPrueba?

    public init(tipo: String, accion: String, motorId: String, pruebaId: String,
                modelo: String? = nil, opciones: OpcionesPrueba? = nil) {
        self.tipo = tipo
        self.accion = accion
        self.motorId = motorId
        self.pruebaId = pruebaId
        self.modelo = modelo
        self.opciones = opciones
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case tipo, accion, motorId = "motor_id", pruebaId = "prueba_id", modelo, opciones
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}

/// Resultado de embeddings o decisión; los campos de la otra modalidad son `nil`.
public struct ResultadoPruebaModelo: Codable, Sendable, Equatable {
    public let tipo: String?
    public let accion: String?
    public let casos: Int?
    public let dimension: Int?
    public let vectorNormMedia: Double?
    public let similitudPositiva: Double?
    public let similitudNegativa: Double?
    public let margen: Double?
    public let acierto: Double?
    public let aciertoPorIdioma: [String: Double]?
    public let cobertura: Double?
    public let aciertoCubiertos: Double?
    public let abstencion: Double?
    public let latenciaPrimeraMs: Double?
    public let latenciaP50Ms: Double?
    public let latenciaP95Ms: Double?
    public let inferenciaP50Ms: Double?
    public let textosS: Double?
    public let tokensS: Double?
    public let batchSize: Int?
    public let tokensEntrada: Int?
    public let ece: Double?
    public let brier: Double?
    public let motivoSinCalibracion: String?
    public let repeticiones: Int?
    public let modelo: String?
    public let motor: String?
    public let pruebaId: String?

    enum CodingKeys: String, CodingKey {
        case tipo, accion, casos, dimension, margen, acierto, cobertura, abstencion, modelo, motor
        case vectorNormMedia = "vector_norm_media"
        case similitudPositiva = "similitud_positiva"
        case similitudNegativa = "similitud_negativa"
        case aciertoPorIdioma = "acierto_por_idioma"
        case aciertoCubiertos = "acierto_cubiertos"
        case latenciaPrimeraMs = "latencia_primera_ms"
        case latenciaP50Ms = "latencia_p50_ms"
        case latenciaP95Ms = "latencia_p95_ms"
        case inferenciaP50Ms = "inferencia_p50_ms"
        case textosS = "textos_s"
        case tokensS = "tokens_s"
        case batchSize = "batch_size"
        case tokensEntrada = "tokens_entrada"
        case motivoSinCalibracion = "motivo_sin_calibracion"
        case repeticiones
        case pruebaId = "prueba_id"
        case ece, brier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = c.tolerante(String.self, .tipo)
        accion = c.tolerante(String.self, .accion)
        casos = c.tolerante(Int.self, .casos)
        dimension = c.tolerante(Int.self, .dimension)
        vectorNormMedia = c.tolerante(Double.self, .vectorNormMedia)
        similitudPositiva = c.tolerante(Double.self, .similitudPositiva)
        similitudNegativa = c.tolerante(Double.self, .similitudNegativa)
        margen = c.tolerante(Double.self, .margen)
        acierto = c.tolerante(Double.self, .acierto)
        aciertoPorIdioma = c.tolerante([String: Double].self, .aciertoPorIdioma)
        cobertura = c.tolerante(Double.self, .cobertura)
        aciertoCubiertos = c.tolerante(Double.self, .aciertoCubiertos)
        abstencion = c.tolerante(Double.self, .abstencion)
        latenciaPrimeraMs = c.tolerante(Double.self, .latenciaPrimeraMs)
        latenciaP50Ms = c.tolerante(Double.self, .latenciaP50Ms)
        latenciaP95Ms = c.tolerante(Double.self, .latenciaP95Ms)
        inferenciaP50Ms = c.tolerante(Double.self, .inferenciaP50Ms)
        textosS = c.tolerante(Double.self, .textosS)
        tokensS = c.tolerante(Double.self, .tokensS)
        batchSize = c.tolerante(Int.self, .batchSize)
        tokensEntrada = c.tolerante(Int.self, .tokensEntrada)
        ece = c.tolerante(Double.self, .ece)
        brier = c.tolerante(Double.self, .brier)
        motivoSinCalibracion = c.tolerante(String.self, .motivoSinCalibracion)
        repeticiones = c.tolerante(Int.self, .repeticiones)
        modelo = c.tolerante(String.self, .modelo)
        motor = c.tolerante(String.self, .motor)
        pruebaId = c.tolerante(String.self, .pruebaId)
    }
}

/// Sobre de `modelo-probar` / `trabajo estado` con el resultado ya publicado.
public struct RespuestaPruebaModelo: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String?
    public let estado: String
    public let error: ErrorContrato
    public let resultado: ResultadoPruebaModelo?
    public let progreso: ProgresoTrabajo?
    public let cancelable: Bool?

    enum CodingKeys: String, CodingKey {
        case tipo, estado, error, resultado, progreso, cancelable
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        jobId = c.tolerante(String.self, .jobId)
        tipo = c.tolerante(String.self, .tipo)
        estado = c.tolerante(String.self, .estado) ?? "desconocido"
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        resultado = c.tolerante(ResultadoPruebaModelo.self, .resultado)
        progreso = c.tolerante(ProgresoTrabajo.self, .progreso)
        cancelable = c.tolerante(Bool.self, .cancelable)
    }
}

extension RespuestaPruebaModelo {
    /// `nil` cuando el backend aún no publicó un resultado: estado de carga.
    public var resultadoDisponible: ResultadoPruebaModelo? { resultado }
}

extension ItemCatalogo {
    /// Subtipo y evidencia `modelos-servicios`; `nil` en Civitai y en
    /// respuestas anteriores.
    public var subtipoB21: String? { subtipoHF }
    public var evidenciaB21: EvidenciaHF? { evidenciaHF }
}

/// Modelo asociado a un motor en `motores` (`modelos` / `modelos_conocidos`). Cada
/// fila declara además todas sus modalidades, la visión y la memoria prevista que
/// estima el backend; los catálogos anteriores no las traen.
public struct ModeloMotor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String?
    public let modalidad: String?
    public let modalidades: [String]?
    public let vision: Bool?
    public let memoriaGib: Double?
    public let bytes: Int?
    public let familia: String?
    public let repo: String?
    public let fuente: String?

    enum CodingKeys: String, CodingKey {
        case id, nombre, modalidad, modalidades, vision, bytes, familia, repo, fuente
        case memoriaGib = "memoria_gib"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.tolerante(String.self, .id) ?? ""
        nombre = c.tolerante(String.self, .nombre)
        modalidad = c.tolerante(String.self, .modalidad)
        modalidades = c.listaTolerante(String.self, .modalidades)
        vision = c.tolerante(Bool.self, .vision)
        memoriaGib = c.tolerante(Double.self, .memoriaGib)
        bytes = c.tolerante(Int.self, .bytes)
        familia = c.tolerante(String.self, .familia)
        repo = c.tolerante(String.self, .repo)
        fuente = c.tolerante(String.self, .fuente)
    }

    public var idModelo: String { id }

    /// Modalidades declaradas por el backend; nunca se deducen del nombre ni del motor.
    public var clavesModalidad: [String] {
        if let modalidades, !modalidades.isEmpty { return modalidades }
        if let modalidad, !modalidad.isEmpty { return [modalidad] }
        return []
    }
}

public enum TipoMotor: String, Sendable, CaseIterable, Identifiable {
    case motor
    case runtimeDedicado = "runtime_dedicado"
    case servicio
    case adaptador

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .motor: return TextosZona02e.t("core.b21-servicios.motor")
        case .runtimeDedicado: return TextosZona02e.t("core.b21-servicios.runtime-propio")
        case .servicio: return TextosZona02e.t("core.b21-servicios.servicio")
        case .adaptador: return TextosZona02e.t("core.b21-servicios.adaptador")
        }
    }
}

extension MotorCatalogo {
    /// Tipo `motores`: `nil` en catálogos anteriores; nunca se inventa uno.
    public var tipoB23: TipoMotor? { tipo.flatMap(TipoMotor.init(rawValue:)) }
    public var etiquetaTipoB23: String { tipoB23?.titulo ?? TextosZona02e.t("barra.memoria.presion.sin-dato") }
    public var aliasB23: [String] { alias ?? [] }
    public var modelosInstaladosB23: [ModeloMotor] { modelos ?? [] }
    public var modelosConocidosB23: [ModeloMotor] { modelosConocidos ?? [] }

    /// Resuelve un id antiguo (alias) al id canónico que publica hoy el backend.
    public static func resolverAlias(_ id: String, en motores: [MotorCatalogo]) -> String {
        let buscado = id.lowercased()
        if let exacto = motores.first(where: { $0.id.lowercased() == buscado }) { return exacto.id }
        if let porAlias = motores.first(where: { $0.aliasB23.map { $0.lowercased() }.contains(buscado) }) {
            return porAlias.id
        }
        return id
    }
}

public enum ModalidadServicio: String, Sendable, CaseIterable, Identifiable {
    case embeddings, decision

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .embeddings: return TextosZona02e.t("core.presentacion-artefacto.busqueda-significado")
        case .decision: return TextosZona02e.t("core.presentacion-artefacto.decision")
        }
    }

    /// Subtipos cerrados del contrato `modelos-servicios`, por modalidad.
    public var subtipos: [String] {
        switch self {
        case .embeddings: return ["embedding", "reranker"]
        case .decision: return ["clasificador", "zero_shot", "router"]
        }
    }

    public func etiqueta(_ subtipo: String?) -> String {
        guard let subtipo else { return titulo }
        switch subtipo {
        case "embedding": return TextosZona02e.t("core.b21-servicios.embedding")
        case "reranker": return TextosZona02e.t("core.b21-servicios.reranker")
        case "clasificador": return TextosZona02e.t("core.b21-servicios.clasificador")
        case "zero_shot": return TextosZona02e.t("core.b21-servicios.cero-disparos")
        case "router": return TextosZona02e.t("core.b21-servicios.enrutador")
        default: return subtipo
        }
    }
}
