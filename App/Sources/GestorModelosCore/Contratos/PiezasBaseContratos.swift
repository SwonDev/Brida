//
//  PiezasBaseContratos.swift — contrato de `base piezas`, `base instalar <pieza>` y `base preparar omp`
//
//  Las herramientas que Brida usa y que un Mac recién estrenado no trae. El backend sabe
//  cuáles faltan, de dónde se bajan y cómo se comprueban; la app las explica y ofrece instalarlas.
//

import Foundation

public struct PiezaBase: Codable, Sendable, Equatable, Identifiable {
    public static let ffmpeg = "ffmpeg"
    /// Las instala macOS con su propio diálogo.
    public static let herramientasApple = "herramientas-apple"
    /// El terminal donde se abren los programas.
    public static let tern = "tern"
    /// El programa principal. Con el Tern que instala Brida, lo mantiene Tern.
    public static let omp = "omp"

    public let id: String
    public let instalada: Bool
    /// Lo que se descarga; nil si no lo descarga Brida.
    public let bytes: Int64?
    /// Lo que ocupa ya puesta, aproximado; nil si no se sabe.
    public let ocupa: Int64?
    /// Lo que lleva la descarga en curso; nil si no hay ninguna.
    public let bajados: Int64?
    /// Estuvo en este Mac y la persona lo quitó: Brida no lo vuelve a poner por su cuenta.
    public let retirada: Bool?
}

public struct RespuestaPiezasBase: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let piezas: [PiezaBase]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, piezas, error
    }
}

public struct RespuestaInstalarPieza: Codable, Sendable, Equatable {
    public enum Resultado: String, Codable, Sendable {
        case instalada
        case yaEstaba = "ya_estaba"
        /// macOS ha abierto su instalador: la pieza estará cuando la persona lo termine.
        case instaladorAbierto = "instalador_abierto"
    }

    public let versionContrato: Int
    public let estado: String
    public let pieza: String
    public let resultado: Resultado?
    /// Solo al preparar un programa: con qué ejecutable se abre.
    public let ejecutable: String?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, pieza, resultado, ejecutable, error
    }
}
