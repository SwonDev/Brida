//
//  PlanApps.swift — todo lo que cambiaría Homebrew, no solo lo elegido
//
//  Actualizar un programa puede instalar o actualizar otros: los que necesita y los que dependen de él. `brew upgrade
//  --dry-run` lo cuenta sin tocar nada, y eso es lo que se enseña antes de aceptar.
//

import Foundation

struct CambioApp: Equatable, Sendable {
    let nombre: String
    /// «1.0 → 1.1», o solo la nueva si aún no está instalado.
    let version: String
    let bytes: Int64?
}

struct PlanApps: Equatable, Sendable {
    /// Lo elegido y lo que arrastra, por su nombre completo.
    var cambios: [CambioApp] = []
    /// Lo que no viene hecho y se compila en este Mac.
    var compila: [String] = []

    /// Lo que el plan dice de una de las elegidas. Una instalada con su otro nombre (`python3` por `python@3.14`) sale con
    /// ese: se reconoce por sus dos versiones.
    func cambio(de app: AppPendiente) -> CambioApp? {
        let instaladas = app.versionInstalada.components(separatedBy: ", ")
        let suyos = cambios.filter { $0.version.split(separator: " ").last.map(String.init) == app.versionNueva }
        return suyos.first { $0.nombre == app.nombre }
            ?? suyos.first { cambio in !cambio.nombre.contains("@") && instaladas.contains { cambio.version.hasPrefix($0 + " ") } }
    }

    /// Lo que cambia sin haberlo elegido.
    func arrastra(_ elegidas: [AppPendiente]) -> [CambioApp] {
        let suyos = elegidas.compactMap(cambio(de:))
        return cambios.filter { !suyos.contains($0) }
    }

    /// Lo que cuenta un ensayo: títulos «==> Would upgrade 2 dependents» y, debajo, una línea por programa.
    static func leer(_ texto: String) -> PlanApps {
        var plan = PlanApps(), cambia = false, compila = false
        for linea in texto.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !linea.isEmpty {
            if linea.hasPrefix("==>") {
                let titulo = linea.dropFirst(3).trimmingCharacters(in: .whitespaces)
                cambia = ["Would upgrade", "Would install", "Would reinstall"].contains { titulo.hasPrefix($0) }
                compila = titulo.hasSuffix("from source")
            } else if compila {
                plan.compila.append(linea)
            } else if cambia, let cambio = cambio(linea), !plan.cambios.contains(cambio) {
                plan.cambios.append(cambio)
            }
        }
        return plan
    }

    /// `git  2.97.0 -> 2.98.0  (24.7MB)`
    private static func cambio(_ linea: String) -> CambioApp? {
        var partes = linea.split(separator: " ").map(String.init)
        guard partes.count > 1 else { return nil }
        let bytes = partes.last.flatMap(tamano)
        if bytes != nil { partes.removeLast() }
        return CambioApp(nombre: partes[0], version: partes.dropFirst().joined(separator: " ").replacingOccurrences(of: "->", with: "→"), bytes: bytes)
    }

    private static func tamano(_ texto: String) -> Int64? {
        guard texto.hasPrefix("("), texto.hasSuffix(")") else { return nil }
        let dentro = texto.dropFirst().dropLast(), cifra = dentro.prefix { $0.isNumber || $0 == "." }
        let unidades = ["B": 1.0, "KB": 1e3, "MB": 1e6, "GB": 1e9]
        guard let valor = Double(cifra), let unidad = unidades[String(dentro.dropFirst(cifra.count))] else { return nil }
        return Int64(valor * unidad)
    }
}
