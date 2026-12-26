//
//  Contratos3D.swift — `generar` (IDOL imagen a Gaussian Splat)
//
//  Contrato propio para no tocar los DTO compartidos con Imagen/Vídeo/Voz.
//  `img2splat` es el modo exacto del backend, no `image_to_gaussian_splat`.
//

import Foundation

public struct Plantilla3D: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let version: Int
    public let motor: String
    public let tipo: String
    public let modo: String
    public let descripcion: String?
    public let parametros: [String: ReglaParametro3D]
    public let entradasRequeridas: [String]
    public let requiereModelo: Bool
    public let requierePrompt: Bool
    public let sha256: String?
    /// plantilla con modelo fijado por el motor (TRELLIS.2-4B): id, revisión y licencia.
    public let modeloFijo: ModeloFijo3D?
    public let modeloOficial: ModeloOficialPlantilla?
    public let medida: MedidaPlantilla?

    public var referencia: String { "\(id)@v\(version)" }

    private enum CodingKeys: String, CodingKey {
        case id, version, motor, tipo, modo, descripcion, parametros, sha256, medida
        case modeloFijo = "modelo_fijo"
        case modeloOficial = "modelo_oficial"
        case entradasRequeridas = "entradas_requeridas"
        case requiereModelo = "requiere_modelo"
        case requierePrompt = "requiere_prompt"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        version = (try? c.decode(Int.self, forKey: .version)) ?? 0
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        tipo = (try? c.decode(String.self, forKey: .tipo)) ?? ""
        modo = (try? c.decode(String.self, forKey: .modo)) ?? ""
        descripcion = try? c.decodeIfPresent(String.self, forKey: .descripcion)
        parametros = (try? c.decodeIfPresent([String: ReglaParametro3D].self, forKey: .parametros)) ?? [:]
        entradasRequeridas = (try? c.decodeIfPresent([String].self, forKey: .entradasRequeridas)) ?? []
        requiereModelo = (try? c.decodeIfPresent(Bool.self, forKey: .requiereModelo)) ?? true
        requierePrompt = (try? c.decodeIfPresent(Bool.self, forKey: .requierePrompt)) ?? true
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        modeloFijo = c.tolerante(ModeloFijo3D.self, .modeloFijo)
        modeloOficial = c.tolerante(ModeloOficialPlantilla.self, .modeloOficial)
        medida = c.tolerante(MedidaPlantilla.self, .medida)
    }
}

/// Modelo que una plantilla 3D fija por su motor, con su procedencia.
public struct ModeloFijo3D: Decodable, Sendable, Equatable {
    public let id: String
    public let revision: String?
    public let licencia: String?

    private enum CodingKeys: String, CodingKey { case id, revision, licencia }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.tolerante(String.self, .id) ?? ""
        revision = c.tolerante(String.self, .revision)
        licencia = c.tolerante(String.self, .licencia)
    }
}

public struct ReglaParametro3D: Decodable, Sendable, Equatable {
    public let tipo: String
    public let min: Double?
    public let max: Double?
    public let multiplo: Int?
    public let defecto: ValorReglaGenerar?
    public let valores: [String]

    private enum CodingKeys: String, CodingKey { case tipo, min, max, multiplo, defecto, valores }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = (try? c.decode(String.self, forKey: .tipo)) ?? ""
        func numero(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        min = numero(.min)
        max = numero(.max)
        multiplo = try? c.decodeIfPresent(Int.self, forKey: .multiplo)
        defecto = try? c.decodeIfPresent(ValorReglaGenerar.self, forKey: .defecto)
        valores = (try? c.decodeIfPresent([String].self, forKey: .valores)) ?? []
    }
}

public struct Motor3D: Decodable, Sendable, Equatable {
    public let instalado: Bool
    public let version: String?
    private enum CodingKeys: String, CodingKey { case instalado, version }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instalado = (try? c.decodeIfPresent(Bool.self, forKey: .instalado)) ?? false
        version = try? c.decodeIfPresent(String.self, forKey: .version)
    }
}

public struct Limites3D: Decodable, Sendable, Equatable {
    public let entradaBytesMax: Int64
    private enum CodingKeys: String, CodingKey { case entradaBytesMax = "entrada_bytes_max" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entradaBytesMax = (try? c.decodeIfPresent(Int64.self, forKey: .entradaBytesMax)) ?? 32 * 1024 * 1024
    }
}

public struct RespuestaRecursos3D: Decodable, Sendable, Equatable {
    public let plantillas: [Plantilla3D]
    public let motores: [String: Motor3D]
    public let limites: Limites3D?
    /// Artefactos locales que publica el mismo inventario. La ficha de IDOL
    /// toma de aquí pesos y licencia; ausentes quedan «sin dato».
    public let recursos: [RecursoGenerar]

    private enum CodingKeys: String, CodingKey { case plantillas, motores, limites, recursos }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plantillas = (try? c.decodeIfPresent([Plantilla3D].self, forKey: .plantillas)) ?? []
        motores = (try? c.decodeIfPresent([String: Motor3D].self, forKey: .motores)) ?? [:]
        limites = try? c.decodeIfPresent(Limites3D.self, forKey: .limites)
        recursos = (try? c.decodeIfPresent([RecursoGenerar].self, forKey: .recursos)) ?? []
    }
}

/// Solo claves que `generar.py` acepta para `tipo: "3d"`. Sin prompt: el 3D no
/// es texto a malla ni a splat y el backend rechazaría un prompt no vacío.
/// El `modo` lo da la plantilla (`img2splat` o `img2mesh`).
public struct Entrada3DGenerar: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tipo = "3d"
    public let modo: String
    public let motorId: String
    public let plantilla: EntradaPlantilla3D
    public let modelo: ModeloGenerar?
    public let parametros: [String: ValorReglaGenerar]
    public let entradas: [EntradaArchivo3D]
    public let contenidoAdultos = true
    /// Salida temporal y purgable hasta que se guarde.
    public let efimero: Bool

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case tipo, modo, plantilla, modelo, parametros, entradas
        case motorId = "motor_id"
        case contenidoAdultos = "contenido_adultos"
        case efimero
    }

    public init(motorId: String, plantilla: EntradaPlantilla3D, modo: String = "img2splat",
                parametros: [String: ValorReglaGenerar], entradas: [EntradaArchivo3D], efimero: Bool = true) {
        self.motorId = motorId
        self.plantilla = plantilla
        self.modo = modo
        self.modelo = nil
        self.parametros = parametros
        self.entradas = entradas
        self.efimero = efimero
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(tipo, forKey: .tipo)
        try c.encode(modo, forKey: .modo)
        try c.encode(motorId, forKey: .motorId)
        try c.encode(plantilla, forKey: .plantilla)
        try c.encode(modelo, forKey: .modelo)
        try c.encode(parametros, forKey: .parametros)
        try c.encode(entradas, forKey: .entradas)
        try c.encode(contenidoAdultos, forKey: .contenidoAdultos)
        try c.encode(efimero, forKey: .efimero)
    }
}

public struct EntradaPlantilla3D: Codable, Sendable, Equatable {
    public let id: String
    public let version: Int
    public init(id: String, version: Int) { self.id = id; self.version = version }
}

public struct EntradaArchivo3D: Codable, Sendable, Equatable {
    public let rol: String
    public let ruta: String
    public init(rol: String, ruta: String) { self.rol = rol; self.ruta = ruta }
}

public struct Metricas3D: Decodable, Sendable, Equatable {
    public let cargaS: Double?
    public let generacionS: Double?
    public let gaussianos: Int?
    public let pasos: Int?
    public let dispositivo: String?
    public let memoriaPicoGib: Double?
    public let duracionS: Double?
    /// la malla GLB que produce TRELLIS.2-4B (vertices, triángulos y backend de horneado).
    public let vertices: Int?
    public let triangulos: Int?
    public let backend: String?
    /// Un objeto construido por piezas: cuántas son y cuántas están cerradas.
    public let piezas: Int?
    public let cerradas: Int?

    private enum CodingKeys: String, CodingKey {
        case gaussianos, pasos, dispositivo, vertices, triangulos, backend, piezas, cerradas
        case cargaS = "carga_s"
        case generacionS = "generacion_s"
        case memoriaPicoGib = "memoria_pico_gib"
        case duracionS = "duracion_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func numero(_ clave: CodingKeys) -> Double? {
            if let entero = try? c.decodeIfPresent(Int.self, forKey: clave) { return Double(entero) }
            return try? c.decodeIfPresent(Double.self, forKey: clave)
        }
        cargaS = numero(.cargaS)
        generacionS = numero(.generacionS)
        gaussianos = c.tolerante(Int.self, .gaussianos)
        pasos = c.tolerante(Int.self, .pasos)
        dispositivo = c.tolerante(String.self, .dispositivo)
        memoriaPicoGib = numero(.memoriaPicoGib)
        duracionS = numero(.duracionS)
        vertices = c.tolerante(Int.self, .vertices)
        triangulos = c.tolerante(Int.self, .triangulos)
        backend = c.tolerante(String.self, .backend)
        piezas = c.tolerante(Int.self, .piezas)
        cerradas = c.tolerante(Int.self, .cerradas)
    }

    /// Solo para sembrar estados de captura con cifras del contrato.
    public init(cargaS: Double?, generacionS: Double?, gaussianos: Int?, pasos: Int?,
                dispositivo: String?, memoriaPicoGib: Double?, duracionS: Double?,
                vertices: Int? = nil, triangulos: Int? = nil, backend: String? = nil) {
        self.cargaS = cargaS; self.generacionS = generacionS; self.gaussianos = gaussianos
        self.pasos = pasos; self.dispositivo = dispositivo
        self.memoriaPicoGib = memoriaPicoGib; self.duracionS = duracionS
        self.vertices = vertices; self.triangulos = triangulos; self.backend = backend
        piezas = nil; cerradas = nil
    }
}

public struct RespuestaGenerar3D: Decodable, Sendable, Equatable {
    public let jobId: String?
    public let estado: String
    public let cancelable: Bool?
    public let error: ErrorContrato
    public let efimero: Bool?
    public let guardada: String?
    public let efimeraHuella: String?
    private enum CodingKeys: String, CodingKey {
        case estado, cancelable, error, efimero, guardada
        case jobId = "job_id"
        case efimeraHuella = "efimera_huella"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
        efimero = try? c.decodeIfPresent(Bool.self, forKey: .efimero)
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
    }
}

public struct Estado3D: Decodable, Sendable, Equatable {
    public let jobId: String?
    public let estado: String
    public let paso: String?
    public let salidas: [String]
    public let aplazadoMotivo: String?
    public let errorCodigo: String?
    public let errorMensaje: String?
    public let cancelable: Bool?
    public let metricas: Metricas3D?
    public let efimero: Bool
    public let guardada: String?
    public let descartada: String?
    public let efimeraHuella: String?
    /// Qué falta y quién lo ocupa, si espera a que haya memoria.
    public let espera: EsperaGenerar?
    /// Solo si es un objeto que se construye por piezas.
    public let construccion: ConstruccionPiezas?

    private enum CodingKeys: String, CodingKey {
        case estado, paso, salidas, cancelable, efimero, guardada, descartada, espera, construccion
        case jobId = "job_id"
        case efimeraHuella = "efimera_huella"
        case aplazado = "aplazado"
        case error = "error"
        case metricas
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        paso = try? c.decodeIfPresent(String.self, forKey: .paso)
        salidas = (try? c.decodeIfPresent([Salida3D].self, forKey: .salidas))?.compactMap(\.ruta) ?? []
        aplazadoMotivo = try? c.decodeIfPresent(Aplazado3D.self, forKey: .aplazado)?.motivo
        let err = try? c.decodeIfPresent(Error3D.self, forKey: .error)
        errorCodigo = err?.codigo
        errorMensaje = err?.mensaje
        cancelable = try? c.decodeIfPresent(Bool.self, forKey: .cancelable)
        metricas = try? c.decodeIfPresent(Metricas3D.self, forKey: .metricas)
        efimero = (try? c.decodeIfPresent(Bool.self, forKey: .efimero)) ?? false
        guardada = try? c.decodeIfPresent(String.self, forKey: .guardada)
        descartada = try? c.decodeIfPresent(String.self, forKey: .descartada)
        efimeraHuella = try? c.decodeIfPresent(String.self, forKey: .efimeraHuella)
        espera = try c.decodeIfPresent(EsperaGenerar.self, forKey: .espera)
        construccion = c.tolerante(ConstruccionPiezas.self, .construccion)
    }

    public var terminado: Bool { ["completado", "fallido", "cancelado", "error"].contains(estado) }
}

private struct Salida3D: Decodable { let ruta: String? }
private struct Aplazado3D: Decodable { let motivo: String? }
private struct Error3D: Decodable { let codigo: String?; let mensaje: String? }
