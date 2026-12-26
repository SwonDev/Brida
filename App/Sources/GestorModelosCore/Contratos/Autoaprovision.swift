//
//  Autoaprovision.swift — contrato de `modelos-control autoaprovision`
//

import Foundation

/// Evento de la app que pide una revisión. La coalescencia la hace el backend.
public enum MotivoAutoaprovision: String, Sendable, Equatable {
    case abrirEstudio = "abrir-estudio"
    case pestana
    case ocio
}

/// Decisión del disparador y estado durable de la última revisión.
public struct RespuestaAutoaprovision: Decodable, Sendable, Equatable {
    public struct Pasada: Decodable, Sendable, Equatable {
        public let estado: String?
        public let aplicado: Bool
        public let error: String?
        public let resumen: [String: Int]

        /// Campos de la versión 2 del resumen. Los estados v1 no permiten separar omitidos antiguos.
        public var actualizacionesManuales: Int { resumen["actualizacion_manual"] ?? 0 }
        public var omitidosContables: Int { resumen["version_resumen"] == 2 ? (resumen["omitidos"] ?? 0) : 0 }
        /// Motores del Estudio que siguen sin instalar porque su última versión no se pudo poner. Solo esto afecta a crear.
        public var motoresDeCrearQueFaltan: Int { resumen["sin_motor_de_crear"] ?? 0 }

        public init(estado: String? = "ok", aplicado: Bool = false, error: String? = nil,
                    resumen: [String: Int] = [:]) {
            self.estado = estado
            self.aplicado = aplicado
            self.error = error
            self.resumen = resumen
        }
    }

    public let error: ErrorContrato
    public let estado: String
    /// Ausentes cuando la orden falla.
    public let cursor: Int?
    public let enCurso: Bool?
    public let ultima: Pasada?

    private enum CodingKeys: String, CodingKey {
        case error, estado, cursor, ultima
        case enCurso = "en_curso"
    }
}
