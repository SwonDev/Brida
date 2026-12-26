//
//  ResumenMotor.swift — un motor en una línea: qué versión se usa y cómo está
//
//  La app y la barra de menús dicen lo mismo de cada motor porque lo sacan de aquí. El dato es de `motores --json`; el
//  servicio decide la situación y escribe el porqué en el idioma de la persona.
//

import Foundation

/// En qué está un motor, en una de cinco palabras. La decide el servicio (`situacion`); el porqué va en el detalle.
public enum SituacionMotor: String, Sendable, Equatable {
    case enUso = "en_uso", instalado, actualizacion, noInstalado = "no_instalado", problema

    public var texto: String {
        switch self {
        case .enUso: TextosZona02e.t("motores.situacion.en-uso")
        case .instalado: TextosZona02e.t("motores.situacion.instalado")
        case .actualizacion: TextosZona02e.t("motores.situacion.actualizacion")
        case .noInstalado: TextosZona02e.t("motores.situacion.no-instalado")
        case .problema: TextosZona02e.t("motores.situacion.problema")
        }
    }

    /// Un servicio anterior no la dice: se deduce de sus versiones.
    public static func deducida(instalada: String?, disponible: String?, pendiente: Bool?, externo: Bool) -> SituacionMotor {
        if instalada == nil, !externo { return .noInstalado }
        return VersionMotor.esPosterior(disponible, a: instalada) ?? (pendiente == true) ? .actualizacion : .instalado
    }

    /// Hay una versión puesta, funcione o no.
    public func hayVersionPuesta(_ version: String?) -> Bool { version != nil || ![.noInstalado, .problema].contains(self) }
}

/// Cómo se escriben y se comparan las versiones de los motores.
public enum VersionMotor {
    /// La que se enseña: de una ruta, solo su última carpeta.
    public static func visible(_ version: String?) -> String? {
        guard let version, !version.isEmpty else { return nil }
        guard version.hasPrefix("/") else { return version }
        return version.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init)
    }

    /// «B12680» y «b12680» son la misma versión de llama.cpp: se escribe en minúsculas.
    public static func normalizada(_ version: String) -> String {
        let limpia = version.trimmingCharacters(in: .whitespaces)
        return limpia.range(of: #"^[bB]\d+$"#, options: .regularExpression) != nil ? limpia.lowercased() : limpia
    }

    /// Si `nueva` va después de `instalada`; `nil` si no se pueden comparar: solo se comparan versiones numéricas con la
    /// misma forma (b12716, 0.1.0, v0.46.0).
    public static func esPosterior(_ nueva: String?, a instalada: String?) -> Bool? {
        guard let instalada, let nueva, let actual = numeros(instalada),
              let candidata = numeros(nueva), actual.count == candidata.count else { return nil }
        return actual.lexicographicallyPrecedes(candidata)
    }

    private static func numeros(_ texto: String) -> [Int]? {
        var partes: [Int] = []
        var actual = ""
        for caracter in texto.lowercased().trimmingCharacters(in: .whitespaces) {
            if caracter.isNumber {
                actual.append(caracter)
            } else if caracter == "b" || caracter == "v" {
                guard actual.isEmpty else { return nil } // prefijo solo al principio
            } else if caracter == "." || caracter == "-" || caracter == "_" {
                guard !actual.isEmpty, let numero = Int(actual) else { return nil }
                partes.append(numero)
                actual = ""
            } else {
                return nil
            }
        }
        if !actual.isEmpty {
            guard let numero = Int(actual) else { return nil }
            partes.append(numero)
        }
        return partes.isEmpty ? nil : partes
    }
}

public struct ResumenMotor: Identifiable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    /// La que se usa. Nil si no hay ninguna activa.
    public let version: String?
    /// La que se puede poner, solo si hay actualización.
    public let nueva: String?
    public let situacion: SituacionMotor
    /// Por qué está así, en una frase del servicio. Nil si la palabra ya lo dice todo.
    public let porque: String?

    public init(_ motor: MotorCatalogo) {
        let instalada = VersionMotor.visible(motor.versionInstalada)
        id = motor.id
        nombre = NombreModelo.motorPresentable(motor.id) ?? motor.id
        version = instalada.map(VersionMotor.normalizada)
        situacion = motor.situacion.flatMap(SituacionMotor.init) ?? .deducida(
            instalada: instalada, disponible: motor.versionDisponible, pendiente: motor.actualizacionPendiente,
            externo: motor.externo == true)
        nueva = situacion == .actualizacion ? motor.versionDisponible.map(VersionMotor.normalizada) : nil
        porque = motor.situacionDetalle
    }

    public var instalado: Bool { situacion.hayVersionPuesta(version) }
    public var hayActualizacion: Bool { situacion == .actualizacion }

    /// Lo que se lee debajo del nombre. `enMarcha`: ese motor contesta ahora con un modelo, y eso lo sabe quien pregunta.
    public func frase(enMarcha: Bool = false) -> String {
        if let porque, !porque.isEmpty { return porque }
        if let nueva, nueva != version { return TextosZona02e.t("motores.situacion.nueva-version", nueva) }
        return (enMarcha && situacion == .instalado ? .enUso : situacion).texto
    }

    /// Lo que pide atención va antes; dentro de cada grupo, por nombre.
    public static func ordenados(_ motores: [ResumenMotor]) -> [ResumenMotor] {
        func puesto(_ motor: ResumenMotor) -> Int {
            switch motor.situacion {
            case .problema: 0
            case .actualizacion: 1
            case .enUso, .instalado: 2
            case .noInstalado: 3
            }
        }
        return motores.sorted {
            let (a, b) = (puesto($0), puesto($1))
            return a == b ? $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending : a < b
        }
    }
}
