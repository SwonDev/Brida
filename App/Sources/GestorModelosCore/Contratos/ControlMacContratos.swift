//
//  ControlMacContratos.swift — contrato de `modelos-control mac-control`
//
//  Espejo de `mac_control.py`: si el Asistente puede manejar otras apps, qué falta para poder y la sesión abierta.
//  También el archivo que deja el supervisor de la sesión (`cua_cliente.py`), que la app vigila para enseñarla.
//

import Darwin
import Foundation

public struct ErrorControlMac: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String

    public init(codigo: String, mensaje: String) {
        self.codigo = codigo
        self.mensaje = mensaje
    }
}

public struct AppControlada: Codable, Sendable, Equatable {
    public let bundleID: String
    public let nombre: String

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case nombre
    }

    public init(bundleID: String, nombre: String) {
        self.bundleID = bundleID
        self.nombre = nombre
    }
}

/// Lo último que ha hecho el Asistente en la app.
public struct AccionControlMac: Codable, Sendable, Equatable {
    public enum Tipo: String, Codable, Sendable {
        case pulsar, escribir, elegir, tecla, desplazar
        case desconocida

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .desconocida
        }
    }

    public let tipo: Tipo
    public let nombre: String

    public init(tipo: Tipo, nombre: String) {
        self.tipo = tipo
        self.nombre = nombre
    }
}

public struct SesionControlMac: Codable, Sendable, Equatable {
    public let app: AppControlada
    public let desde: String
    public let accion: AccionControlMac?

    public init(app: AppControlada, desde: String, accion: AccionControlMac? = nil) {
        self.app = app
        self.desde = desde
        self.accion = accion
    }
}

public struct EstadoControlMac: Codable, Sendable, Equatable {
    public enum Situacion: String, Codable, Sendable {
        case sinInstalar = "sin_instalar"
        case sinPermisos = "sin_permisos"
        case listo
        case trabajando
        case rota

        /// Una situación que esta versión no conoce se trata como rota: la persona puede repararla.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .rota
        }
    }

    public let estado: Situacion?
    public let sesion: SesionControlMac?
    public let error: ErrorControlMac?

    public init(estado: Situacion?, sesion: SesionControlMac? = nil, error: ErrorControlMac? = nil) {
        self.estado = estado
        self.sesion = sesion
        self.error = error
    }
}

/// `cua-driver-sesion.json`: existe mientras dura la sesión. Solo se lee lo que la app necesita para enseñarla.
public struct ArchivoSesionControlMac: Decodable, Sendable {
    public static let nombre = "cua-driver-sesion.json"

    /// El proceso que mantiene la sesión. `inicio` es su marca de arranque: macOS reutiliza los PID.
    public struct Supervisor: Decodable, Sendable, Equatable {
        public let pid: Int32
        public let inicio: UInt64

        public var sigueVivo: Bool { pid > 1 && Self.marcaDeInicio(pid) == inicio }

        public static func marcaDeInicio(_ pid: Int32) -> UInt64? {
            var uso = rusage_info_v4()
            let leido = withUnsafeMutablePointer(to: &uso) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            return leido == 0 ? uso.ri_proc_start_abstime : nil
        }
    }

    public let supervisor: Supervisor
    public let app: AppControlada
    public let desde: String
    public let accion: AccionControlMac?

    public var sesion: SesionControlMac { SesionControlMac(app: app, desde: desde, accion: accion) }

    public static func leer(de carpeta: URL) -> Self? {
        try? JSONDecoder().decode(Self.self, from: Data(contentsOf: carpeta.appendingPathComponent(nombre)))
    }
}
