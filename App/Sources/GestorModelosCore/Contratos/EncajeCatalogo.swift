//
//  EncajeCatalogo.swift — si un modelo publicado cabe en este Mac y cuánto ocupa
//
//  Lo calcula el gestor (`encaje.py`) con la versión que Brida descargaría. La fila de un explorador, la
//  ficha y la descarga leen esta misma respuesta; la app no compara tamaños por su cuenta.
//

import Foundation

/// Otra versión del mismo modelo, más ligera y publicada en otro repositorio, que sí cabe en este Mac.
public struct VersionQueCabe: Codable, Sendable, Equatable {
    public let repo: String
    public let bytes: Int?
    public let memoriaGib: Double?

    public enum CodingKeys: String, CodingKey {
        case repo, bytes
        case memoriaGib = "memoria_gib"
    }

    public init(repo: String, bytes: Int?, memoriaGib: Double?) {
        self.repo = repo
        self.bytes = bytes
        self.memoriaGib = memoriaGib
    }
}

public struct EncajeCatalogo: Codable, Sendable, Equatable {
    /// Nil: no se sabe, y `razon` dice por qué.
    public let cabe: Bool?
    /// Lo que se descarga. Nil si no hay una versión que Brida pueda bajar entera.
    public let bytes: Int?
    /// La memoria que usaría y la que este Mac puede dar a un modelo.
    public let memoriaGib: Double?
    public let topeGib: Double?
    /// `cabe`, `no_cabe`, `justo`, `complemento`, `piezas_sueltas`, `sin_motor`, `sin_medida`, `sin_archivos`,
    /// `pesos_aparte`, `varios_modelos`, `no_descargable`, `cuenta`, `limite` o `sin_respuesta`.
    public let razon: String
    /// La que Brida descarga cuando el original no cabe o no se puede usar tal cual. Nil si no se ha encontrado ninguna.
    public var version: VersionQueCabe?
    /// Ya se sabe del original, y falta mirar si otra versión suya sirve en este Mac.
    public var buscaVersion: Bool?

    public enum CodingKeys: String, CodingKey {
        case cabe, bytes, razon, version
        case buscaVersion = "busca_version"
        case memoriaGib = "memoria_gib"
        case topeGib = "tope_gib"
    }

    public init(cabe: Bool?, bytes: Int?, memoriaGib: Double?, topeGib: Double?, razon: String,
                version: VersionQueCabe? = nil, buscaVersion: Bool? = nil) {
        self.cabe = cabe
        self.bytes = bytes
        self.memoriaGib = memoriaGib
        self.topeGib = topeGib
        self.razon = razon
        self.version = version
        self.buscaVersion = buscaVersion
    }

    /// Se ha comprobado que no cabe y no hay otra versión que sí.
    public var noCabeNinguna: Bool { cabe == false && version == nil }

    /// En la lista lleva a su ficha en vez de descargarse: allí se explica y, si se puede bajar, se baja con su aviso.
    public var seDecideEnLaFicha: Bool { !admiteDescarga || noCabeNinguna }

    /// Hay algo que Brida puede bajar entero, quepa o no. Lo que no se pudo preguntar se deja pedir: el plan lo mira otra vez
    /// y, si falta la cuenta, dice cómo ponerla.
    public var admiteDescarga: Bool {
        version != nil || sePuedeReintentar || razon == "cuenta"
            || bytes != nil && ["cabe", "no_cabe", "justo", "complemento", "sin_medida"].contains(razon)
    }

    /// No se pudo preguntar: vale la pena volver a intentarlo.
    public static let sinRespuesta = EncajeCatalogo(cabe: nil, bytes: nil, memoriaGib: nil, topeGib: nil,
                                                    razon: "sin_respuesta")
    public var sePuedeReintentar: Bool { razon == "sin_respuesta" || razon == "limite" }
}

extension ItemCatalogo {
    /// El mismo resultado con su encaje, puesto también donde lo leen las vistas que ya existían.
    public func con(encaje: EncajeCatalogo) -> ItemCatalogo {
        var copia = self
        copia.encaje = encaje
        copia.cabeAhora = encaje.cabe
        copia.bytesTotal = encaje.bytes
        return copia
    }
}
