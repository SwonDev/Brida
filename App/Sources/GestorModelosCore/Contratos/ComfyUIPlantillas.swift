//
//  ComfyUIPlantillas.swift — contratos de las órdenes del inspector ComfyUI accionable
//
//  `comfyui-lista-curada --json` (solo lectura) y `comfyui-guardar-plantilla --json-stdin`
//  (escribe un archivo nuevo en la biblioteca). Las dos devuelven el sobre común.
//

import Foundation

/// Nodos de las plantillas curadas del backend: la referencia contra la que se comparan los nodos ausentes.
public struct RespuestaListaCuradaComfyUI: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let nodos: [String]
    public let plantillas: [String]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case nodos, plantillas, error
        case versionContrato = "version_contrato"
    }
}

/// Resultado de guardar una plantilla validada. `ya_existia` indica que el mismo contenido ya estaba guardado.
public struct RespuestaGuardarPlantillaComfyUI: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let nombreArchivo: String?
    public let sha256: String?
    public let nodos: [String]?
    public let yaExistia: Bool?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case nombreArchivo = "nombre_archivo"
        case sha256, nodos, error
        case yaExistia = "ya_existia"
        case versionContrato = "version_contrato"
    }
}
