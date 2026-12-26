//
//  PrimeraEjecucionBrida.swift — contrato del asistente de primera ejecución
//
//  `primera-ejecucion detectar` solo lee el Mac, el disco, las raíces, los motores y los modelos
//  existentes. `guardar` escribe las raíces con confirmación y el backend falla cerrado si un
//  volumen no está montado. Ninguna orden descarga modelos ni crea credenciales.
//

import Foundation

public enum ComprobacionPrimeraEjecucion: String, CaseIterable, Codable, Sendable {
    case mac, disco, raices, motores, modelos
}

public struct MacPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let modelo: String?
    public let chip: String?
    public let ramGib: Double?
    public let macos: String?

    enum CodingKeys: String, CodingKey {
        case modelo, chip, macos
        case ramGib = "ram_gib"
    }
}

public struct RaizPrimeraEjecucion: Decodable, Sendable, Equatable, Identifiable {
    public let clave: String
    public let ruta: String
    public let existe: Bool
    public let montado: Bool
    public let volumen: String?
    public let libreGib: Double?
    public let totalGib: Double?
    public let escribible: Bool

    public var id: String { clave }

    enum CodingKeys: String, CodingKey {
        case clave, ruta, existe, montado, volumen, escribible
        case libreGib = "libre_gib"
        case totalGib = "total_gib"
    }
}

public struct RaicesPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let origen: String
    public let error: String?
    public let actuales: [RaizPrimeraEjecucion]
    public let propuesta: [RaizPrimeraEjecucion]
    public let volumenes: [String]
    /// `unico_volumen`, `actual` o `elegida`: de dónde sale la propuesta.
    public let preseleccion: String?
    public let avisoEspacioGib: Int

    enum CodingKeys: String, CodingKey {
        case origen, error, actuales, propuesta, volumenes, preseleccion
        case avisoEspacioGib = "aviso_espacio_gib"
    }
}

public struct DiscoPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let libreGib: Double?
    public let totalGib: Double?
    public let escribible: Bool

    enum CodingKeys: String, CodingKey {
        case escribible
        case libreGib = "libre_gib"
        case totalGib = "total_gib"
    }
}

public struct MotorPrimeraEjecucion: Decodable, Sendable, Equatable, Identifiable {
    public let ident: String
    public let nombre: String
    public let instalado: Bool

    public var id: String { ident }
}

public struct ModelosPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let repositorios: Int
    public let carpeta: String
}

public struct ErrorPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// Respuesta de `primera-ejecucion detectar`. Solo viene lo que se pidió en `comprobaciones`.
public struct RespuestaDetectarPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let estado: String
    public let error: ErrorPrimeraEjecucion?
    public let mac: MacPrimeraEjecucion?
    public let raices: RaicesPrimeraEjecucion?
    public let disco: DiscoPrimeraEjecucion?
    public let motores: [MotorPrimeraEjecucion]?
    public let modelos: ModelosPrimeraEjecucion?
}

/// Respuesta de `primera-ejecucion guardar`: las raíces que quedaron escritas.
public struct RespuestaGuardarPrimeraEjecucion: Decodable, Sendable, Equatable {
    public let estado: String
    public let error: ErrorPrimeraEjecucion?
    public let guardado: String?
    public let raices: [String: String]?
}

/// Un cambio de raíz frente a la configuración vigente, para mostrar el impacto antes de guardar.
public struct CambioRaizPrimeraEjecucion: Sendable, Equatable, Identifiable {
    public let clave: String
    public let anterior: String
    public let nueva: String

    public var id: String { clave }
}

/// Dónde se ofrece guardar los modelos. Si una carpeta vale lo decide `RaizModelos.rechazo`.
public enum BibliotecaPrimeraEjecucion {
    /// Las de los discos conectados, la guardada y, al final, la de este Mac. Que esté en la lista no la elige: eso lo
    /// hace siempre la persona.
    public static func candidatas(volumenes: [String], actual: RaizPrimeraEjecucion?, carpetaPersonal: URL,
                                  protegerDiscoInterno: Bool) -> [String] {
        let propia = RaizModelos.modelos(raizVolumen: "/", carpetaPersonal: carpetaPersonal)?.path
        var vistas = Set<String>()
        return (volumenes + [actual?.ruta, propia].compactMap { $0 }).filter {
            RaizModelos.rechazo(biblioteca: $0, protegido: protegerDiscoInterno) == nil && vistas.insert($0).inserted
        }
    }
}

/// Raíces que el usuario confirma. Se valida aquí lo que el backend también comprueba, para
/// avisar antes de la llamada: vacío, relativo, con «..» o en un volumen no montado.
public struct PlanRaicesPrimeraEjecucion: Sendable, Equatable {
    public static let claves = ["nvme", "hf_hub", "runtimes", "generaciones", "estado"]

    /// Nombre visible de cada raíz. Las claves internas nunca llegan a la interfaz.
    public static func nombreVisible(_ clave: String) -> String {
        switch clave {
        case "nvme": TextosZona02e.t("core.primera-ejecucion-brida.biblioteca")
        case "hf_hub": TextosZona02e.t("core.primera-ejecucion-brida.cache-modelos-2")
        case "runtimes": TextosZona02e.t("core.primera-ejecucion-brida.carpeta-motores")
        case "generaciones": TextosZona02e.t("core.primera-ejecucion-brida.carpeta-generaciones")
        case "estado": TextosZona02e.t("core.primera-ejecucion-brida.carpeta-estado")
        default: TextosZona02e.t("core.primera-ejecucion-brida.carpeta")
        }
    }

    /// Título de cada raíz para las filas de impacto.
    public static func tituloVisible(_ clave: String) -> String {
        switch clave {
        case "nvme": TextosZona02e.t("core.primera-ejecucion-brida.biblioteca-2")
        case "hf_hub": TextosZona02e.t("core.primera-ejecucion-brida.cache-modelos")
        case "runtimes": TextosZona02e.t("barra.subpanel.motores")
        case "generaciones": "Generaciones"
        case "estado": TextosZona02e.t("core.b25-autopiloto.estado")
        default: TextosZona02e.t("core.descarga-hf.carpeta")
        }
    }

    public var rutas: [String: String]

    public init(rutas: [String: String]) {
        self.rutas = rutas
    }

    /// Plan inicial a partir de la propuesta del backend.
    public init(propuesta: [RaizPrimeraEjecucion]) {
        rutas = Dictionary(uniqueKeysWithValues: propuesta.map { ($0.clave, $0.ruta) })
    }

    /// Motivos que impiden guardar. `volumenesNoMontados` sale de la detección. Si la persona ha protegido el disco
    /// del Mac, no se le ofrece y el backend lo rechaza al guardar.
    public func problemas(volumenesNoMontados: Set<String>) -> [String] {
        var motivos: [String] = []
        let biblioteca = (rutas["nvme"] ?? "").trimmingCharacters(in: .whitespaces)
        guard RaizModelos.rechazo(biblioteca: biblioteca) == nil else {
            return [TextosBrida.texto(
                "core.primera-ejecucion.elegir-biblioteca",
                respaldo: "Elige dónde guardar los modelos: en este Mac o en un disco conectado.")]
        }
        var volumenesAvisados: Set<String> = []
        for clave in Self.claves {
            let ruta = (rutas[clave] ?? "").trimmingCharacters(in: .whitespaces)
            if ruta.isEmpty {
                motivos.append(TextosZona02e.t("core.primera-ejecucion-brida.falta", Self.nombreVisible(clave)))
                continue
            }
            if !ruta.hasPrefix("/") {
                motivos.append(TextosZona02e.t("core.primera-ejecucion-brida.ruta-debe-ser-completa-empezando-por", Self.nombreVisible(clave)))
                continue
            }
            if ruta.split(separator: "/").contains("..") {
                motivos.append(TextosZona02e.t("core.primera-ejecucion-brida.ruta-no-puede-contener", Self.nombreVisible(clave)))
                continue
            }
            if let volumen = volumenesNoMontados.first(where: { ruta == $0 || ruta.hasPrefix($0 + "/") }),
               volumenesAvisados.insert(volumen).inserted {
                motivos.append(TextosZona02e.t("core.primera-ejecucion-brida.volumen-no-esta-conectado-conectalo-vuelve", volumen))
            }
        }
        return motivos
    }

    /// Cambios frente a la configuración vigente. Una raíz igual no aparece.
    public func cambios(frente actuales: [RaizPrimeraEjecucion]) -> [CambioRaizPrimeraEjecucion] {
        actuales.compactMap { actual in
            guard let nueva = rutas[actual.clave], nueva != actual.ruta else { return nil }
            return CambioRaizPrimeraEjecucion(clave: actual.clave, anterior: actual.ruta, nueva: nueva)
        }
    }
}

/// Cuerpo de `primera-ejecucion detectar --json-stdin`. `biblioteca` deriva la propuesta de esa biblioteca.
struct EntradaDetectarPrimeraEjecucion: Encodable {
    let versionContrato = 1
    let comprobaciones: [String]
    let biblioteca: String?

    enum CodingKeys: String, CodingKey {
        case comprobaciones, biblioteca
        case versionContrato = "version_contrato"
    }
}

/// Cuerpo de `primera-ejecucion guardar --json-stdin`. `confirmado` es obligatorio en el backend.
struct EntradaGuardarPrimeraEjecucion: Encodable {
    let versionContrato = 1
    let confirmado: Bool
    let raices: [String: String]

    enum CodingKeys: String, CodingKey {
        case confirmado, raices
        case versionContrato = "version_contrato"
    }
}

extension BackendCliente {
    /// Lectura de la detección. `comprobaciones` limita lo que se revisa («Revisar»).
    public func detectarPrimeraEjecucion(_ comprobaciones: [ComprobacionPrimeraEjecucion],
                                         biblioteca: String? = nil)
        async throws -> RespuestaDetectarPrimeraEjecucion {
        let cuerpo = try JSONEncoder().encode(
            EntradaDetectarPrimeraEjecucion(comprobaciones: comprobaciones.map(\.rawValue), biblioteca: biblioteca))
        return try await decodificarPrimeraEjecucion(.primeraEjecucionDetectar, jsonStdin: cuerpo)
    }

    /// Escritura de las raíces confirmadas. Sin `confirmado` el backend no escribe nada.
    public func guardarPrimeraEjecucion(_ plan: PlanRaicesPrimeraEjecucion)
        async throws -> RespuestaGuardarPrimeraEjecucion {
        let cuerpo = try JSONEncoder().encode(EntradaGuardarPrimeraEjecucion(confirmado: true, raices: plan.rutas))
        return try await decodificarPrimeraEjecucion(.primeraEjecucionGuardar, jsonStdin: cuerpo)
    }

    private func decodificarPrimeraEjecucion<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}

extension RespuestaDetectarPrimeraEjecucion {
    /// «Revisar» solo repite lo elegido: lo que la nueva respuesta no trae conserva su valor anterior.
    public func combinando(con nueva: RespuestaDetectarPrimeraEjecucion) -> RespuestaDetectarPrimeraEjecucion {
        RespuestaDetectarPrimeraEjecucion(
            estado: nueva.estado, error: nueva.error,
            mac: nueva.mac ?? mac, raices: nueva.raices ?? raices, disco: nueva.disco ?? disco,
            motores: nueva.motores ?? motores, modelos: nueva.modelos ?? modelos)
    }
}
