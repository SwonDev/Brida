//
//  Retencion.swift — frontera de retención, Prometheus y búsqueda de
//  `busqueda_semantica` y `uso`
//
//  Esquema canónico: el que publica el backend para uso, retención, Prometheus
//  y `busqueda_semantica`. Solo los DTO mínimos que cruzan la frontera.
//

import Foundation

public struct RetencionPorDefecto: Codable, Sendable, Equatable {
    public let graciaS: Int, graciaSinEnvoltorioS: Int, reposoServicioMin: Int
    public enum CodingKeys: String, CodingKey {
        case graciaS = "gracia_s", graciaSinEnvoltorioS = "gracia_sin_envoltorio_s"
        case reposoServicioMin = "reposo_servicio_min"
    }
}

public struct RetencionModelo: Codable, Sendable, Equatable {
    public let ttlS: Int?, mantener: Bool?, precarga: String?
    /// `usuario` si el modelo tiene algún cambio guardado; `defecto` si nada. Aditivo
    /// en el contrato `uso`: las versiones anteriores no lo traen.
    public var origen: String? = nil
    public enum CodingKeys: String, CodingKey { case ttlS = "ttl_s", mantener, precarga, origen }

    public init(ttlS: Int?, mantener: Bool?, precarga: String?, origen: String? = nil) {
        self.ttlS = ttlS
        self.mantener = mantener
        self.precarga = precarga
        self.origen = origen
    }
}

public struct RespuestaRetencion: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato, error: ErrorContrato
    public let porDefecto: RetencionPorDefecto, modelos: [String: RetencionModelo]
    public enum CodingKeys: String, CodingKey {
        case error, modelos
        case versionContrato = "version_contrato", porDefecto = "por_defecto"
    }
}

public struct RespuestaCambioRetencion: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato, error: ErrorContrato
    public let modelo: String?, retencion: RetencionModelo?
    public enum CodingKeys: String, CodingKey { case error, modelo, retencion; case versionContrato = "version_contrato" }
}

/// Solo `archivo`: la app nunca emite `prometheus http on|off` ni abre `/metrics`.
public struct RespuestaPrometheus: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato, error: ErrorContrato
    public let archivo: Bool, http: Bool, ruta: String?, endpoint: String?
    public enum CodingKeys: String, CodingKey {
        case error, archivo, http, ruta, endpoint
        case versionContrato = "version_contrato"
    }
}

public struct ResultadoSemantico: Codable, Sendable, Equatable {
    public let id: String, ambito: String, titulo: String
    public let puntuacion: Double, procedencia: String?, fragmento: String?
    /// Datos estructurados del documento. Ausente en salidas anteriores.
    public var facetas: FacetasDocumento?
    /// Ámbitos donde aparece el modelo, fusionados. Ausente en salidas anteriores.
    public var ambitos: [String]?
}

/// Rango de tamaño en GiB, como lo envía el backend.
public struct RangoGib: Codable, Sendable, Equatable {
    public let min: Double?, max: Double?
    public init(min: Double? = nil, max: Double? = nil) { self.min = min; self.max = max }
}

/// Facetas de entrada: las mismas claves que acepta `filtros` del backend. Solo se
/// decodifican las claves conocidas; una faceta nueva en el backend no rompe la app.
public struct FiltrosFacetas: Codable, Sendable, Equatable {
    public var fabricante: String?, formato: String?, cuantizacion: String?, moe: Bool?
    public var modalidad: String?, motor: String?, licencia: String?, cabe: Bool?
    public var tamanoGib: RangoGib?
    public init(fabricante: String? = nil, formato: String? = nil, cuantizacion: String? = nil,
                moe: Bool? = nil, modalidad: String? = nil, motor: String? = nil,
                licencia: String? = nil, cabe: Bool? = nil, tamanoGib: RangoGib? = nil) {
        self.fabricante = fabricante; self.formato = formato; self.cuantizacion = cuantizacion
        self.moe = moe; self.modalidad = modalidad; self.motor = motor
        self.licencia = licencia; self.cabe = cabe; self.tamanoGib = tamanoGib
    }
    public enum CodingKeys: String, CodingKey {
        case fabricante, formato, cuantizacion, moe, modalidad, motor, licencia, cabe
        case tamanoGib = "tamano_gib"
    }

    /// Filtro de una sola faceta a partir del valor que muestra el recuento («true»/«false» para
    /// booleanas). Nil si la clave no admite un valor de texto.
    public static func desde(clave: String, valor: String) -> FiltrosFacetas? {
        switch clave {
        case "fabricante": return FiltrosFacetas(fabricante: valor)
        case "formato": return FiltrosFacetas(formato: valor)
        case "cuantizacion": return FiltrosFacetas(cuantizacion: valor)
        case "modalidad": return FiltrosFacetas(modalidad: valor)
        case "motor": return FiltrosFacetas(motor: valor)
        case "licencia": return FiltrosFacetas(licencia: valor)
        case "moe": return valor == "true" || valor == "false" ? FiltrosFacetas(moe: valor == "true") : nil
        case "cabe": return valor == "true" ? FiltrosFacetas(cabe: true) : nil
        default: return nil
        }
    }

    /// Claves en el orden en que las muestra la interfaz.
    public static let claves = ["fabricante", "formato", "cuantizacion", "moe", "modalidad",
                                "motor", "licencia", "cabe", "tamano_gib"]

    public func activa(_ clave: String) -> Bool {
        switch clave {
        case "fabricante": return fabricante != nil
        case "formato": return formato != nil
        case "cuantizacion": return cuantizacion != nil
        case "moe": return moe != nil
        case "modalidad": return modalidad != nil
        case "motor": return motor != nil
        case "licencia": return licencia != nil
        case "cabe": return cabe != nil
        case "tamano_gib": return tamanoGib != nil
        default: return false
        }
    }

    /// Mismos filtros sin la faceta indicada.
    public func sin(_ clave: String) -> FiltrosFacetas {
        var f = self
        switch clave {
        case "fabricante": f.fabricante = nil
        case "formato": f.formato = nil
        case "cuantizacion": f.cuantizacion = nil
        case "moe": f.moe = nil
        case "modalidad": f.modalidad = nil
        case "motor": f.motor = nil
        case "licencia": f.licencia = nil
        case "cabe": f.cabe = nil
        case "tamano_gib": f.tamanoGib = nil
        default: break
        }
        return f
    }

    /// Estos filtros, completados con las facetas de `otro` que aquí faltan.
    public func completado(con otro: FiltrosFacetas) -> FiltrosFacetas {
        var f = self
        for clave in Self.claves where !f.activa(clave) && otro.activa(clave) {
            switch clave {
            case "fabricante": f.fabricante = otro.fabricante
            case "formato": f.formato = otro.formato
            case "cuantizacion": f.cuantizacion = otro.cuantizacion
            case "moe": f.moe = otro.moe
            case "modalidad": f.modalidad = otro.modalidad
            case "motor": f.motor = otro.motor
            case "licencia": f.licencia = otro.licencia
            case "cabe": f.cabe = otro.cabe
            case "tamano_gib": f.tamanoGib = otro.tamanoGib
            default: break
            }
        }
        return f
    }
}

/// Facetas estructuradas de un documento: las de `FiltrosFacetas` más la fuente de «cabe».
public struct FacetasDocumento: Codable, Sendable, Equatable {
    public var fabricante: String?, formato: String?, cuantizacion: String?, moe: Bool?
    public var modalidad: String?, motor: String?, licencia: String?, cabe: Bool?
    public var cabeFuente: String?
    /// Tamaño del documento en GiB: un número, no un rango (el rango es solo del filtro de entrada).
    public var tamanoGib: Double?
    public init(fabricante: String? = nil, formato: String? = nil, cuantizacion: String? = nil,
                moe: Bool? = nil, modalidad: String? = nil, motor: String? = nil,
                licencia: String? = nil, cabe: Bool? = nil, cabeFuente: String? = nil,
                tamanoGib: Double? = nil) {
        self.fabricante = fabricante; self.formato = formato; self.cuantizacion = cuantizacion
        self.moe = moe; self.modalidad = modalidad; self.motor = motor
        self.licencia = licencia; self.cabe = cabe; self.cabeFuente = cabeFuente
        self.tamanoGib = tamanoGib
    }
    public enum CodingKeys: String, CodingKey {
        case fabricante, formato, cuantizacion, moe, modalidad, motor, licencia, cabe
        case cabeFuente = "cabe_fuente"
        case tamanoGib = "tamano_gib"
    }
}

public struct RespuestaBusquedaSemantica: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato, error: ErrorContrato
    public let modo: String, aviso: String?, resultados: [ResultadoSemantico]
    /// Etiquetas en español de las facetas activas. Ausente en salidas anteriores.
    public var facetas: [String]?
    /// Términos no reconocidos en la consulta natural.
    public var avisos: [String]?
    /// Dict estructurado de la consulta interpretada: se puede reenviar como `filtros`.
    public var facetasFiltros: FiltrosFacetas?
    /// Recuento por faceta y valor, sobre todo el conjunto filtrado (no solo los resultados).
    public var recuentos: [String: [String: Int]]?
    /// Texto de la consulta sin las frases que se han interpretado como facetas.
    public var textoLibre: String?
    public enum CodingKeys: String, CodingKey {
        case error, modo, aviso, resultados, facetas, avisos, recuentos
        case versionContrato = "version_contrato"
        case facetasFiltros = "facetas_filtros"
        case textoLibre = "texto_libre"
    }
}

public struct EntradaBusquedaSemantica: Encodable, Sendable {
    public let versionContrato = 1
    public let consulta: String, ambitos: [String], limite: Int
    /// Filtros explícitos, aditivos a la consulta interpretada.
    public var filtros: FiltrosFacetas?
    /// Directorio privado de Brida, solo para el ámbito de conversaciones.
    public var directorioConversaciones: String?
    public init(consulta: String, ambitos: [String], limite: Int, filtros: FiltrosFacetas? = nil,
                directorioConversaciones: String? = nil) {
        self.consulta = consulta; self.ambitos = ambitos; self.limite = limite; self.filtros = filtros
        self.directorioConversaciones = directorioConversaciones
    }
    public enum CodingKeys: String, CodingKey {
        case consulta, ambitos, limite, filtros
        case versionContrato = "version_contrato"
        case directorioConversaciones = "directorio_conversaciones"
    }
}

/// Modelo, campo y valor exactos de un cambio de retención. Valida los mismos
/// rangos que el backend antes de permitir que la orden se construya.
public struct CambioRetencion: Sendable, Equatable {
    public enum Campo: String, Sendable { case ttl, mantener, precarga }
    public let modelo: String, campo: Campo, valor: String

    public init?(modelo: String, campo: String, valor: String) {
        guard let c = Campo(rawValue: campo), Self.esId(modelo), Self.esValor(c, valor) else { return nil }
        self.modelo = modelo
        self.campo = c
        self.valor = valor
    }

    private static func esId(_ id: String) -> Bool {
        guard let p = id.unicodeScalars.first, id.count <= 64, !id.contains(".."),
              (48...57).contains(p.value) || (97...122).contains(p.value) else { return false }
        return id.unicodeScalars.allSatisfy { (45...57).contains($0.value) || (97...122).contains($0.value) }
    }

    private static func esValor(_ c: Campo, _ v: String) -> Bool {
        switch c {
        case .ttl:
            if v == "off" { return true }
            guard let n = Int(v) else { return false }
            return (30...604_800).contains(n)
        case .mantener: return v == "on" || v == "off"
        case .precarga:
            if v == "off" { return true }
            let p = v.split(separator: ":", omittingEmptySubsequences: false)
            guard p.count == 2, p[0].count == 2, p[1].count == 2,
                  let h = Int(p[0]), let m = Int(p[1]) else { return false }
            return (0...23).contains(h) && (0...59).contains(m)
        }
    }
}

/// Huella ligada al objetivo y a los valores visibles: impide reutilizar la
/// confirmación de una fila en otra. `uso` no define protocolo de huella por
/// stdin.
public struct ConfirmacionMutacion: Sendable, Equatable {
    public let objetivo: String, valores: [String], huella: String

    public init(objetivo: String, valores: [String]) {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in ([objetivo] + valores).joined(separator: "|").utf8 {
            hash = (hash ^ UInt64(byte)).multipliedReportingOverflow(by: 1_099_511_628_211).partialValue
        }
        self.objetivo = objetivo
        self.valores = valores
        self.huella = String(hash, radix: 16)
    }

    public func corresponde(objetivo: String, valores: [String]) -> Bool {
        self.objetivo == objetivo && self.valores == valores
            && huella == Self(objetivo: objetivo, valores: valores).huella
    }
}
