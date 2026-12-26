//
//  FlujosComfyUI.swift — contratos de `comfyui-flujos`
//
//  Los flujos oficiales que trae el ComfyUI instalado: cuáles se pueden usar
//  aquí, qué pide cada uno y su importación como plantilla del Estudio.
//

import Foundation

/// Por qué un flujo no se puede usar; `texto` llega ya en el idioma de la app.
public struct MotivoFlujoComfyUI: Decodable, Sendable, Equatable {
    public let codigo: String
    public let texto: String
}

/// `comfyui-flujos --json`.
public struct RespuestaFlujosComfyUI: Decodable, Sendable, Equatable {
    public let comfyui: String?
    public let paquete: String?
    public let flujos: [FlujoComfyUI]
}

public struct FlujoComfyUI: Decodable, Sendable, Equatable, Identifiable {
    public let flujo: String
    public let titulo: String
    public let descripcion: String
    public let seccion: String
    /// `nil` si no se puede usar.
    public let tipo: TipoGeneracion?
    public let modo: ModoGeneracion?
    public var importado: Bool
    public let motivo: MotivoFlujoComfyUI?
    /// Identificador de la plantilla con la que Brida lo guarda; es el que figura en las recetas.
    public let plantilla: String

    public var id: String { flujo }
}

/// La plantilla que guardó Brida al importar un flujo.
public struct FlujoImportado: Decodable, Sendable, Equatable {
    public let id: String
    public let version: Int
    /// `false` si ComfyUI ha cambiado el flujo desde entonces.
    public let alDia: Bool

    public var lote: String { "flujo:\(id)" }
    public var plantilla: PlantillaGenerar { PlantillaGenerar(id: id, version: version) }

    private enum CodingKeys: String, CodingKey {
        case id, version
        case alDia = "al_dia"
    }
}

/// Lo que pide el flujo: un texto presente trae el ejemplo de ComfyUI; ausente, no se pide.
public struct UsoFlujoComfyUI: Decodable, Sendable, Equatable {
    public let prompt: String?
    public let negativo: String?
    public let letra: String?
    public let entradas: [String]
    public let parametros: [String: ReglaParametroGenerar]
}

public struct PiezaFlujoComfyUI: Decodable, Sendable, Equatable {
    public let nombre: String?
    public let carpeta: String
    public let repo: String?
    public let instalada: Bool
}

/// `comfyui-flujos analizar --json-stdin`.
public struct AnalisisFlujoComfyUI: Decodable, Sendable, Equatable {
    public let flujo: String
    public let titulo: String
    public let descripcion: String
    public let tipo: TipoGeneracion?
    public let modo: ModoGeneracion?
    public let motivo: MotivoFlujoComfyUI?
    public let importado: FlujoImportado?
    public let uso: UsoFlujoComfyUI?
    public let piezas: [PiezaFlujoComfyUI]
}

/// `comfyui-flujos importar` y `comfyui-flujos quitar`.
public struct RespuestaImportarFlujo: Decodable, Sendable, Equatable {
    public let flujo: String
    public let importado: FlujoImportado?
}

public struct EntradaFlujoComfyUI: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let flujo: String

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case flujo
    }
}

extension ReglaParametroGenerar {
    /// Salto entre dos valores válidos.
    public var paso: Int { Swift.max(1, rejilla?.last ?? multiplo ?? 1) }

    /// El valor válido más cercano: dentro de los límites y sobre la rejilla que pide el modelo.
    public func ajustado(_ valor: Int) -> Int {
        let base = rejilla?.first ?? 0
        let abajo = Int(min ?? 0), arriba = Int(max ?? Double(Int32.max))
        let cercano = base + Int((Double(valor - base) / Double(paso)).rounded()) * paso
        if cercano < abajo { return cercano + ((abajo - cercano + paso - 1) / paso) * paso }
        if cercano > arriba { return cercano - ((cercano - arriba + paso - 1) / paso) * paso }
        return cercano
    }
}
