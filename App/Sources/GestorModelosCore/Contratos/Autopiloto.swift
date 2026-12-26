//
//  Autopiloto.swift — DTOs del Autopiloto y herramientas tipadas de
//  `asistir`
//
//  Solo identificadores de los registros `planificar`, `motores` y
//  `motores-descubrir`. No hay shell libre, rutas arbitrarias ni una
//  herramienta `ejecutar` ofrecida al modelo: el plan se aplica únicamente con
//  el botón de la persona y la huella del backend.
//

import Foundation

/// Objetivo cerrado: un id de catálogo o uno nuevo con proveedor explícito.
public struct ObjetivoAutopiloto: Codable, Sendable, Equatable {
    public let tipo: String
    public let id: String

    public init(tipo: String, id: String) {
        self.tipo = tipo
        self.id = id
    }

    private enum CodingKeys: String, CodingKey { case tipo, id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = c.tolerante(String.self, .tipo) ?? ""
        id = c.tolerante(String.self, .id) ?? ""
    }

    ///Tipos publicados por el contrato; nunca se deduce un proveedor del texto.
    public var tipoValido: Bool { ["modelo", "motor", "runtime_dedicado"].contains(tipo) }

    /// Un objetivo nuevo lleva prefijo de proveedor; uno instalado, id de catálogo.
    public var esNuevo: Bool { id.hasPrefix("hf:") || id.hasPrefix("civitai:") }
}

public struct CausaAutopiloto: Codable, Sendable, Equatable {
    public let codigo: String
    public let resumen: String

    private enum CodingKeys: String, CodingKey { case codigo, resumen }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = c.tolerante(String.self, .codigo) ?? ""
        resumen = c.tolerante(String.self, .resumen) ?? ""
    }
}

public struct EvidenciaAutopiloto: Codable, Sendable, Equatable {
    public let fuente: String
    public let esperado: String?
    public let observado: String?
    public let fecha: String?

    private enum CodingKeys: String, CodingKey { case fuente, esperado, observado, fecha }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fuente = c.tolerante(String.self, .fuente) ?? ""
        esperado = c.tolerante(String.self, .esperado)
        observado = c.tolerante(String.self, .observado)
        fecha = c.tolerante(String.self, .fecha)
    }
}

public struct RespuestaEstadoAutopiloto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String?
    public let volumenMontado: Bool?
    public let planes: [String]
    public let trabajos: [String]
    public let intentosFallidos: [String]
    public let migracionesPendientes: [MigracionAutopiloto]
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case capturado, planes, trabajos, error
        case versionContrato = "version_contrato"
        case volumenMontado = "volumen_montado"
        case intentosFallidos = "intentos_fallidos"
        case migracionesPendientes = "migraciones_pendientes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        capturado = c.tolerante(String.self, .capturado)
        volumenMontado = c.tolerante(Bool.self, .volumenMontado)
        planes = c.tolerante([String].self, .planes) ?? []
        trabajos = c.tolerante([String].self, .trabajos) ?? []
        intentosFallidos = c.tolerante([String].self, .intentosFallidos) ?? []
        migracionesPendientes = c.tolerante([MigracionAutopiloto].self, .migracionesPendientes) ?? []
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}

public struct MigracionAutopiloto: Codable, Sendable, Equatable {
    public let tarea: String
    public let motor: String
    public let destino: String

    private enum CodingKeys: String, CodingKey { case tarea, motor, destino, a }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tarea = c.tolerante(String.self, .tarea) ?? ""
        motor = c.tolerante(String.self, .motor) ?? ""
        destino = c.tolerante(String.self, .a) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tarea, forKey: .tarea)
        try c.encode(motor, forKey: .motor)
        try c.encode(destino, forKey: .a)
    }
}

public struct RespuestaDiagnosticoAutopiloto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let capturado: String?
    public let objetivo: ObjetivoAutopiloto?
    public let causa: CausaAutopiloto?
    public let evidencias: [EvidenciaAutopiloto]
    public let afectados: [String]
    public let reparable: Bool
    public let requiereRed: Bool
    public let error: ErrorContrato
    public let operacionId: String?

    private enum CodingKeys: String, CodingKey {
        case estado, capturado, objetivo, causa, evidencias, afectados, reparable, error
        case operacionId = "operacion_id"
        case versionContrato = "version_contrato"
        case requiereRed = "requiere_red"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = c.tolerante(String.self, .estado) ?? "desconocido"
        capturado = c.tolerante(String.self, .capturado)
        objetivo = c.tolerante(ObjetivoAutopiloto.self, .objetivo)
        causa = c.tolerante(CausaAutopiloto.self, .causa)
        evidencias = c.tolerante([EvidenciaAutopiloto].self, .evidencias) ?? []
        afectados = c.tolerante([String].self, .afectados) ?? []
        reparable = c.tolerante(Bool.self, .reparable) ?? false
        requiereRed = c.tolerante(Bool.self, .requiereRed) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
        operacionId = c.tolerante(String.self, .operacionId)
    }
}

public struct OrigenPlanAutopiloto: Codable, Sendable, Equatable {
    public let proveedor: String?
    public let repo: String?
    public let revision: String?
    public let archivo: String?
    public let sha256: String?

    private enum CodingKeys: String, CodingKey { case proveedor, repo, revision, archivo, sha256 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proveedor = c.tolerante(String.self, .proveedor)
        repo = c.tolerante(String.self, .repo)
        revision = c.tolerante(String.self, .revision)
        archivo = c.tolerante(String.self, .archivo)
        sha256 = c.tolerante(String.self, .sha256)
    }

    /// Nada del plan se presenta como verificado si el backend no da hash.
    public var origenVerificado: Bool { sha256 != nil && !((sha256 ?? "").isEmpty) }
}

public struct ElementoPlanAutopiloto: Codable, Sendable, Equatable, Identifiable {
    public let tipo: String
    public let id: String
    public let version: String?
    public let origen: OrigenPlanAutopiloto?
    public let destino: String?
    public let bytesDescarga: Int64?
    public let bytesInstalados: Int64?
    public let estimado: Bool
    public let verificacion: String?
    public let reutilizado: Bool
    /// Cada archivo se publica como `[nombre, sha256, bytes]`; formas distintas
    /// se descartan en lugar de adivinar.
    public let archivos: [[String]]

    private enum CodingKeys: String, CodingKey {
        case tipo, id, version, origen, destino, estimado, verificacion, reutilizado, archivos
        case bytesDescarga = "bytes_descarga"
        case bytesInstalados = "bytes_instalados"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = c.tolerante(String.self, .tipo) ?? ""
        id = c.tolerante(String.self, .id) ?? ""
        version = c.tolerante(String.self, .version)
        origen = c.tolerante(OrigenPlanAutopiloto.self, .origen)
        destino = c.tolerante(String.self, .destino)
        bytesDescarga = c.tolerante(Int64.self, .bytesDescarga)
        bytesInstalados = c.tolerante(Int64.self, .bytesInstalados)
        estimado = c.tolerante(Bool.self, .estimado) ?? false
        verificacion = c.tolerante(String.self, .verificacion)
        reutilizado = c.tolerante(Bool.self, .reutilizado) ?? false
        archivos = c.tolerante([[String]].self, .archivos) ?? []
    }
}

public struct DependenciaPlanAutopiloto: Codable, Sendable, Equatable {
    public let de: String
    public let a: String
    public let relacion: String

    private enum CodingKeys: String, CodingKey { case de, a, relacion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        de = c.tolerante(String.self, .de) ?? ""
        a = c.tolerante(String.self, .a) ?? ""
        relacion = c.tolerante(String.self, .relacion) ?? ""
    }
}

public struct PasoPlanAutopiloto: Codable, Sendable, Equatable, Identifiable {
    public let accion: String
    public let via: String?
    public let elemento: String?
    public let orden: Int

    public var id: String { "\(orden)-\(accion)-\(elemento ?? "")" }

    private enum CodingKeys: String, CodingKey { case accion, via, elemento, orden }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accion = c.tolerante(String.self, .accion) ?? ""
        via = c.tolerante(String.self, .via)
        elemento = c.tolerante(String.self, .elemento)
        orden = c.tolerante(Int.self, .orden) ?? 0
    }
}

public struct BytesPlanAutopiloto: Codable, Sendable, Equatable {
    public let descarga: Int64?
    public let instalacion: Int64?
    public let temporalesMaximos: Int64?
    public let libres: Int64?
    public let reserva: Int64?
    public let estimados: Bool

    private enum CodingKeys: String, CodingKey {
        case descarga, instalacion, libres, reserva, estimados
        case temporalesMaximos = "temporales_maximos"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        descarga = c.tolerante(Int64.self, .descarga)
        instalacion = c.tolerante(Int64.self, .instalacion)
        temporalesMaximos = c.tolerante(Int64.self, .temporalesMaximos)
        libres = c.tolerante(Int64.self, .libres)
        reserva = c.tolerante(Int64.self, .reserva)
        estimados = c.tolerante(Bool.self, .estimados) ?? false
    }
}

public struct PrecondicionPlanAutopiloto: Codable, Sendable, Equatable {
    public let codigo: String
    public let cumple: Bool
    public let detalle: String?

    private enum CodingKeys: String, CodingKey { case codigo, cumple, detalle }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = c.tolerante(String.self, .codigo) ?? ""
        cumple = c.tolerante(Bool.self, .cumple) ?? false
        detalle = c.tolerante(String.self, .detalle)
    }
}

public struct BloqueoPlanAutopiloto: Codable, Sendable, Equatable {
    public let codigo: String
    public let elemento: String?
    public let detalle: String?
    /// Página de la licencia por aceptar, cuando el bloqueo es `requiere_aceptacion_licencia`.
    public let url: String?

    private enum CodingKeys: String, CodingKey { case codigo, elemento, detalle, url }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = c.tolerante(String.self, .codigo) ?? ""
        elemento = c.tolerante(String.self, .elemento)
        detalle = c.tolerante(String.self, .detalle)
        url = c.tolerante(String.self, .url)
    }
}

/// Plan efímero: solo se guarda en memoria mientras la ventana está abierta.
public struct PlanAutopiloto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let planId: String?
    public let huella: String?
    public let capturado: String?
    public let objetivo: ObjetivoAutopiloto?
    public let accion: String?
    public let elementos: [ElementoPlanAutopiloto]
    public let dependencias: [DependenciaPlanAutopiloto]
    public let pasos: [PasoPlanAutopiloto]
    public let bytes: BytesPlanAutopiloto?
    public let efectos: [String]
    public let precondiciones: [PrecondicionPlanAutopiloto]
    public let bloqueos: [BloqueoPlanAutopiloto]
    public let reversible: Bool
    public let requiereConfirmacion: Bool
    public let error: ErrorContrato
    public let operacionId: String?

    private enum CodingKeys: String, CodingKey {
        case estado, huella, capturado, objetivo, accion, elementos, dependencias, pasos
        case bytes, efectos, precondiciones, bloqueos, reversible, error
        case operacionId = "operacion_id"
        case versionContrato = "version_contrato"
        case planId = "plan_id"
        case requiereConfirmacion = "requiere_confirmacion"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = c.tolerante(String.self, .estado) ?? "error"
        planId = c.tolerante(String.self, .planId)
        huella = c.tolerante(String.self, .huella)
        capturado = c.tolerante(String.self, .capturado)
        objetivo = c.tolerante(ObjetivoAutopiloto.self, .objetivo)
        accion = c.tolerante(String.self, .accion)
        elementos = c.tolerante([ElementoPlanAutopiloto].self, .elementos) ?? []
        dependencias = c.tolerante([DependenciaPlanAutopiloto].self, .dependencias) ?? []
        pasos = c.tolerante([PasoPlanAutopiloto].self, .pasos) ?? []
        bytes = c.tolerante(BytesPlanAutopiloto.self, .bytes)
        efectos = c.tolerante([String].self, .efectos) ?? []
        precondiciones = c.tolerante([PrecondicionPlanAutopiloto].self, .precondiciones) ?? []
        bloqueos = c.tolerante([BloqueoPlanAutopiloto].self, .bloqueos) ?? []
        reversible = c.tolerante(Bool.self, .reversible) ?? false
        requiereConfirmacion = c.tolerante(Bool.self, .requiereConfirmacion) ?? false
        error = try c.decode(ErrorContrato.self, forKey: .error)
        operacionId = c.tolerante(String.self, .operacionId)
    }

    /// Solo un plan `listo` con huella puede llegar al botón de aplicación.
    public var esAplicable: Bool { estado == "listo" && !(huella ?? "").isEmpty && !(planId ?? "").isEmpty }
}

public struct RespuestaLogsAutopiloto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let objetivo: ObjetivoAutopiloto?
    public let registros: [String]
    public let error: ErrorContrato

    private enum CodingKeys: String, CodingKey {
        case objetivo, registros, error
        case versionContrato = "version_contrato"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        objetivo = c.tolerante(ObjetivoAutopiloto.self, .objetivo)
        registros = c.tolerante([String].self, .registros) ?? []
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}

public struct RespuestaEjecucionAutopiloto: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let estado: String
    public let tipo: String?
    public let cancelable: Bool
    public let planId: String?
    public let huella: String?
    public let error: ErrorContrato
    public let operacionId: String?

    private enum CodingKeys: String, CodingKey {
        case estado, tipo, cancelable, huella, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case planId = "plan_id"
        case operacionId = "operacion_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = c.tolerante(String.self, .jobId)
        estado = c.tolerante(String.self, .estado) ?? ""
        tipo = c.tolerante(String.self, .tipo)
        cancelable = c.tolerante(Bool.self, .cancelable) ?? false
        planId = c.tolerante(String.self, .planId)
        huella = c.tolerante(String.self, .huella)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        operacionId = c.tolerante(String.self, .operacionId)
    }
}


// MARK: - Entradas cerradas

/// Las entradas se codifican con claves exactas; el backend rechaza campos
/// desconocidos y rutas libres. Ninguna lleva una orden de shell.
private func datosB25<T: Encodable>(_ entrada: T) throws -> Data {
    let codificador = JSONEncoder()
    codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try codificador.encode(entrada)
}

public struct EntradaDiagnosticarAutopiloto: Encodable, Sendable {
    public let versionContrato = 1
    public let objetivo: ObjetivoAutopiloto
    public let operacionId: String?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato", objetivo
        case operacionId = "operacion_id"
    }
    public init(objetivo: ObjetivoAutopiloto, operacionId: String? = nil) {
        self.objetivo = objetivo; self.operacionId = operacionId
    }
    public func datosJSON() throws -> Data { try datosB25(self) }
}

public struct EntradaPlanAutopiloto: Encodable, Sendable {
    public let versionContrato = 1
    public let objetivo: ObjetivoAutopiloto
    public let accion = "preparar"
    public let operacionId: String?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato", objetivo, accion
        case operacionId = "operacion_id"
    }
    public init(objetivo: ObjetivoAutopiloto, operacionId: String? = nil) {
        self.objetivo = objetivo; self.operacionId = operacionId
    }
    public func datosJSON() throws -> Data { try datosB25(self) }
}

public struct EntradaRepararAutopiloto: Encodable, Sendable {
    public let versionContrato = 1
    public let objetivo: ObjetivoAutopiloto
    public let causaId: String
    public let operacionId: String?

    public init(objetivo: ObjetivoAutopiloto, causaId: String, operacionId: String? = nil) {
        self.objetivo = objetivo
        self.causaId = causaId
        self.operacionId = operacionId
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case objetivo
        case causaId = "causa_id"
        case operacionId = "operacion_id"
    }
    public func datosJSON() throws -> Data { try datosB25(self) }
}

public struct EntradaLogsAutopiloto: Encodable, Sendable {
    public let versionContrato = 1
    public let objetivo: ObjetivoAutopiloto
    public let jobId: String?
    public let maxRegistros: Int

    public init(objetivo: ObjetivoAutopiloto, jobId: String? = nil, maxRegistros: Int = 200) {
        self.objetivo = objetivo
        self.jobId = jobId
        self.maxRegistros = min(200, max(1, maxRegistros))
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case objetivo
        case jobId = "job_id"
        case maxRegistros = "max_registros"
    }
    public func datosJSON() throws -> Data { try datosB25(self) }
}

public struct EntradaEjecutarAutopiloto: Encodable, Sendable {
    public let versionContrato = 1
    public let planId: String
    public let huella: String
    public let confirmacion: ConfirmacionHuellaAutopiloto
    public let operacionId: String?

    public init(planId: String, huella: String, firma: DatosFirmaBrida, operacionId: String? = nil) {
        self.planId = planId
        self.huella = huella
        self.confirmacion = ConfirmacionHuellaAutopiloto(huella: huella, firma: firma)
        self.operacionId = operacionId
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato", planId = "plan_id"
        case huella, confirmacion
        case operacionId = "operacion_id"
    }
    public func datosJSON() throws -> Data { try datosB25(self) }
}

public struct ConfirmacionHuellaAutopiloto: Encodable, Sendable {
    public let confirmado = true
    public let huella: String
    public let firma: DatosFirmaBrida?

    public init(huella: String, firma: DatosFirmaBrida? = nil) {
        self.huella = huella
        self.firma = firma
    }
}

/// Lista cerrada de herramientas que el modelo local puede pedir. `ejecutar`
/// no pertenece a esta lista: ninguna respuesta del modelo aplica un plan.
public enum HerramientaAutopiloto: String, Codable, Sendable, CaseIterable, Equatable {
    // `reparar` queda fuera: `asistir` solo envía objetivo y la causa debe
    // venir de un diagnóstico fresco revisado por la persona, no del texto del
    // modelo.
    case estado, diagnosticar, plan
    case leerLogs = "leer_logs_acotados"

    public var titulo: String {
        switch self {
        case .estado: return TextosZona02e.t("core.b25-autopiloto.estado")
        case .diagnosticar: return "Diagnosticar"
        case .plan: return TextosZona02e.t("core.b25-autopiloto.preparar-plan")
        case .leerLogs: return TextosZona02e.t("core.b25-autopiloto.leer-registros")
        }
    }
}

public struct SolicitudHerramientaAutopiloto: Codable, Sendable, Equatable {
    public let herramienta: HerramientaAutopiloto
    public let argumentos: ArgumentosHerramientaAutopiloto

    public init(herramienta: HerramientaAutopiloto, argumentos: ArgumentosHerramientaAutopiloto) {
        self.herramienta = herramienta
        self.argumentos = argumentos
    }
}

public struct ArgumentosHerramientaAutopiloto: Codable, Sendable, Equatable {
    public let objetivo: ObjetivoAutopiloto

    public init(objetivo: ObjetivoAutopiloto) { self.objetivo = objetivo }
}
