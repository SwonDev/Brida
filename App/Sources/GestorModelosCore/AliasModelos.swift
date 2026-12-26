//
//  AliasModelos.swift — nombre propio de un modelo dentro de Brida
//
//  El alias solo cambia cómo Brida rotula el modelo en el Inventario. No toca
//  el identificador, el archivo ni el nombre con el que lo sirve el motor, así
//  que ningún programa conectado deja de encontrarlo. Se guarda en un único
//  archivo JSON versionado dentro de los datos de Brida (`AlmacenBrida`).
//

import Foundation

public enum ErrorAliasModelo: Error, Equatable, Sendable {
    case demasiadoLargo(maximo: Int)
    case caracteresNoValidos
    /// Otro modelo ya se llama así; lleva el nombre con el que lo muestra Brida.
    case enUso(por: String)

    public var mensaje: String {
        switch self {
        case let .demasiadoLargo(maximo):
            return TextosZona02e.t("core.alias-modelos.alias-admite-hasta-caracteres", maximo)
        case .caracteresNoValidos:
            return TextosZona02e.t("core.alias-modelos.alias-no-puede-llevar-saltos-linea")
        case let .enUso(nombre):
            return TextosZona02e.t("core.alias-modelos.ese-nombre-ya-usa-elige-otro", nombre)
        }
    }
}

public enum ValidacionAliasModelo {
    public static let longitudMaxima = 60

    /// Quita los espacios de los extremos y junta los repetidos del interior.
    public static func normalizar(_ texto: String) -> String {
        texto.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Clave de comparación: sin mayúsculas ni tildes, para que «Rápido» y «rapido» choquen.
    public static func clave(_ texto: String) -> String {
        normalizar(texto).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Devuelve el alias normalizado o el motivo por el que no vale. Un texto vacío
    /// (tras normalizar) devuelve `nil`: significa «quitar el alias».
    /// - Parameters:
    ///   - paraId: modelo al que se le pone; su propio nombre no cuenta como choque.
    ///   - otrosNombres: id → nombre con el que Brida muestra a los demás modelos
    ///     (su alias si lo tienen, su nombre visible si no).
    public static func validar(_ texto: String, paraId: String,
                               otrosNombres: [String: String]) throws -> String? {
        let limpio = normalizar(texto)
        if limpio.isEmpty { return nil }
        if limpio.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw ErrorAliasModelo.caracteresNoValidos
        }
        guard limpio.count <= longitudMaxima else {
            throw ErrorAliasModelo.demasiadoLargo(maximo: longitudMaxima)
        }
        let buscada = clave(limpio)
        for (id, nombre) in otrosNombres.sorted(by: { $0.key < $1.key })
        where id != paraId && clave(nombre) == buscada {
            throw ErrorAliasModelo.enUso(por: nombre)
        }
        return limpio
    }
}

/// Contenido de `aliasModelos.json`. Versionado: una versión mayor que la conocida
/// se lee sin interpretar (lista vacía) y nunca se reescribe encima.
public struct EstadoAliasModelos: Codable, Equatable, Sendable {
    public static let versionActual = 1

    public var version: Int
    /// Id del modelo (el del backend) → alias.
    public var alias: [String: String]

    public init(version: Int = EstadoAliasModelos.versionActual, alias: [String: String] = [:]) {
        self.version = version
        self.alias = alias
    }

    /// `true` si el archivo lo escribió una versión más nueva y esta no debe pisarlo.
    public var esDeVersionPosterior: Bool { version > Self.versionActual }

    /// Distingue «no hay alias» de «hay un archivo que no se puede leer».
    public static func seEntiende(_ datos: Data?) -> Bool {
        guard let datos else { return false }
        do { return try JSONDecoder().decode(EstadoAliasModelos.self, from: datos).version > 0 } catch { return false }
    }

    public static func decodificar(_ datos: Data?) -> EstadoAliasModelos {
        guard let datos, let estado = try? JSONDecoder().decode(EstadoAliasModelos.self, from: datos) else {
            return EstadoAliasModelos()
        }
        if estado.esDeVersionPosterior { return EstadoAliasModelos(version: estado.version) }
        // Un alias que ya no pasa la validación (archivo editado a mano) se ignora.
        let validos = estado.alias.filter {
            (try? ValidacionAliasModelo.validar($0.value, paraId: $0.key, otrosNombres: [:])) != nil
        }
        return EstadoAliasModelos(alias: validos)
    }

    public func codificado() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try codificador.encode(self)
    }
}
