//
//  ContratoRunner.swift — sobre común, errores del runner y seguimiento de trabajos
//
//  Decodificación estricta del sobre las órdenes de la app: `version_contrato`,
//  `estado` y `error` deben estar presentes. `job_id` es opcional (`modelo`,
//  `descargas`, `plan ejecutar`, `motor instalar` y `trabajo` lo emiten). El
//  contenido de stdin (con el token de `motores`) nunca se guarda ni se registra.
//

import Foundation

/// Envolvente mínima del contrato común. Los DTO específicos se decodifican aparte.
public struct SobreContratoComun: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    /// Las órdenes de lectura de `estado-app` y `motores` no emiten `estado`;
    /// las de trabajo sí.
    public let estado: String
    public let error: ErrorContrato
    public let jobId: String?

    public enum CodingKeys: String, CodingKey {
        case estado, error
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try contenedor.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try contenedor.decodeIfPresent(String.self, forKey: .estado) ?? "ok"
        error = try contenedor.decode(ErrorContrato.self, forKey: .error)
        jobId = try contenedor.decodeIfPresent(String.self, forKey: .jobId)
    }
}

public enum RunnerError: Error, Sendable, Equatable {
    /// Motivo constante: nunca se adjunta argv crudo (podría contener un token).
    case ordenDenegada
    case ordenDesconocida
    case stdinNoPermitido
    case stdinExcesivo
    case stdinNoEsJSON
    case salidaExcesiva
    case contratoInvalido
    case procesoNoDisponible
    case codigoSalida(Int32)
    case tiempoAgotado
    case cancelado
    /// La orden carga un motor, arranca un servicio o lanza un trabajo: el modo seguro la impide.
    case modoSeguro
    case falloContrato(ErrorContrato)
}

/// Resultado de una orden. `datos` se conserva sin parsear para los DTO de cada B.
public struct RespuestaRunner: Sendable, Equatable {
    public let orden: OrdenBackend
    public let codigoSalida: Int32
    public let datos: Data
    public let errorEstandar: Data
    public let contrato: SobreContratoComun?
    public var jobId: String? { contrato?.jobId }

    public init(orden: OrdenBackend, codigoSalida: Int32, datos: Data,
                errorEstandar: Data = Data(), contrato: SobreContratoComun? = nil) {
        self.orden = orden
        self.codigoSalida = codigoSalida
        self.datos = datos
        self.errorEstandar = errorEstandar
        self.contrato = contrato
    }

    /// Por qué no se pudo, si el servicio lo dijo. Va antes que cualquier «ha fallado antes de contestar», que sería mentira.
    public var motivo: ErrorBackend? {
        struct Respuesta: Decodable { let error: ErrorContrato }
        guard case let .fallo(codigo, mensaje)? = contrato?.error
            ?? (try? JSONDecoder().decode(Respuesta.self, from: datos))?.error else { return nil }
        return .fallo(codigo: codigo, mensaje: mensaje)
    }

    /// Propaga el motivo del servicio incluso cuando solo se recibió el sobre del error.
    public func comprobarSalida() throws {
        guard codigoSalida != 0 else { return }
        throw motivo ?? ErrorBackend.datosNoValidos("código de salida \(codigoSalida)")
    }

    /// Un trabajo cancelado o fallido contesta con su error y un código distinto de cero. Es cómo acabó, no un fallo de la consulta:
    /// quien lo sigue tiene que leerlo, o se queda esperando a un trabajo que ya no existe.
    public var esUnTrabajoAcabadoMal: Bool {
        struct Trabajo: Decodable { let job_id: String?; let estado: String? }
        switch orden {
        case .trabajoEstado, .trabajoCancelar: break
        default: return false
        }
        do {
            let trabajo = try JSONDecoder().decode(Trabajo.self, from: datos)
            return trabajo.job_id != nil && (trabajo.estado == "cancelado" || trabajo.estado == "fallido")
        } catch {
            return false   // no es un trabajo: el error lo cuenta quien compruebe la respuesta
        }
    }
}

/// Progreso seguro de una operación. Nunca contiene texto del prompt ni errores del motor.
public struct ProgresoBackend: Decodable, Sendable, Equatable {
    public let fase: String
    public let bytes: Int64?
    public let total: Int64?

    public init(fase: String, bytes: Int64? = nil, total: Int64? = nil) {
        self.fase = fase
        self.bytes = bytes
        self.total = total
    }
}

/// Seguimiento por id de los trabajos `modelo`, `descargas`, `plan ejecutar`,
/// `motor instalar` y `trabajo`. Solo se consulta bajo demanda.
public struct SeguimientoTrabajo: Sendable, Equatable {
    public let jobId: String
    public var familia: String
    public var estado: String
    public var error: ErrorContrato
    public var ultimaConsulta: Date
    public var terminal: Bool

    public init(jobId: String, familia: String, estado: String,
                error: ErrorContrato, ultimaConsulta: Date = Date(), terminal: Bool = false) {
        self.jobId = jobId
        self.familia = familia
        self.estado = estado
        self.error = error
        self.ultimaConsulta = ultimaConsulta
        self.terminal = terminal
    }
}

public func esEstadoTerminal(_ estado: String) -> Bool {
    ["completado", "fallido", "cancelado", "error"].contains(estado)
}
