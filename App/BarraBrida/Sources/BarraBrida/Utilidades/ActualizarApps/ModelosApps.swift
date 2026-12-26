//
//  ModelosApps.swift — lo que Homebrew cuenta de una actualización
//
//  Los JSON de `brew outdated` y `brew info` se leen con cuidado: si Homebrew añade campos, lo que se entiende sigue
//  valiendo. El texto de un fallo se queda en su última línea útil, sin llenar el panel.
//

import Foundation

enum ClaseApp: String, Sendable {
    case formula
    case cask

    var opcion: String { "--\(rawValue)" }
}

struct AppPendiente: Equatable, Sendable, Identifiable {
    /// Como la llama Homebrew, con su origen si no es el oficial: `usuario/toma/nombre`.
    let nombre: String
    let clase: ClaseApp
    var titulo: String
    let versionInstalada: String
    let versionNueva: String
    var descripcion = ""
    var tamanoDescarga: Int64?
    var requiereAdministrador = false
    /// Homebrew no cuenta qué es ni qué necesita: se enseña, pero no se actualiza desde aquí.
    var sinDetalles = false
    var urlCask: URL?
    var botellas: [String: URL] = [:]
    /// Las veces que se ha vuelto a empaquetar esa misma versión.
    var revisionBotella = 0

    var id: String { "\(clase.rawValue):\(nombre)" }
    var seElige: Bool { !requiereAdministrador && !sinDetalles }

    /// Lo que sale de `brew` y vuelve a entrar como argumento: ni opciones, ni rutas, ni direcciones.
    static func nombreValido(_ nombre: String) -> Bool {
        let partes = nombre.split(separator: "/", omittingEmptySubsequences: false)
        return partes.count <= 3 && partes.allSatisfy { parte in
            guard let primera = parte.unicodeScalars.first, parte != "..", !parte.contains("..") else { return false }
            let letras = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
            return letras.contains(primera) && parte.unicodeScalars.allSatisfy { letras.contains($0) || "@+._-".unicodeScalars.contains($0) }
        }
    }
}

struct BusquedaApps: Equatable, Sendable {
    var apps: [AppPendiente] = []
    /// Las que la persona ha fijado con `brew pin`: tienen versión nueva y no se tocan.
    var fijadas: [String] = []
    /// Los orígenes añadidos a mano. Su catálogo solo lo refresca `brew update`.
    var tomas: [String] = []
}

enum ResultadoApp: Equatable, Sendable {
    case exito
    case requiereAdministrador
    case fallo(detalle: String)
}

enum ResultadoInstalador: Equatable, Sendable {
    case abierto
    case revelado
    case fallo(String)
}

enum ErrorBrew: Error, Equatable, Sendable {
    case sinBrew
    case fallo(String)
    case sinRed
    /// Contesta algo que no se entiende.
    case ilegible
    /// Lo pendiente ya no es lo que se enseñó.
    case haCambiado
    case tiempoAgotado
    case salidaExcesiva
    case noArranco
    case cancelado

    /// Lo que se enseña cuando la orden no llegó a terminar.
    var mensaje: String {
        switch self {
        case .sinBrew: TextosActualizarApps.t("apps.error.sin-brew")
        case let .fallo(detalle): detalle
        case .sinRed: TextosActualizarApps.t("apps.error.sin-red")
        case .ilegible: TextosActualizarApps.t("apps.error.ilegible")
        case .haCambiado: TextosActualizarApps.t("apps.error.ha-cambiado")
        case .tiempoAgotado: TextosActualizarApps.t("apps.error.tiempo")
        case .salidaExcesiva: TextosActualizarApps.t("apps.error.salida")
        case .noArranco: TextosActualizarApps.t("apps.error.no-arranca")
        case .cancelado: TextosActualizarApps.t("apps.error.cancelado")
        }
    }
}

struct InfoFormula: Equatable, Sendable {
    let descripcion: String
    let revision: Int
    let botellas: [String: URL]
}

struct InfoCask: Equatable, Sendable {
    let nombre: String
    let descripcion: String
    let url: URL?
    let requiereAdministrador: Bool
}

enum BrewJSON {
    /// El JSON que interesa aunque Homebrew haya escrito avisos antes o después.
    static func datos(de texto: String) -> Data? {
        guard let inicio = texto.firstIndex(of: "{"), let fin = texto.lastIndex(of: "}"), inicio < fin else { return nil }
        return String(texto[inicio...fin]).data(using: .utf8)
    }

    static func objeto(_ texto: String) -> [String: Any]? {
        guard let datos = datos(de: texto) else { return nil }
        return (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any]
    }

    static func pendientes(_ texto: String) -> BusquedaApps? {
        guard let raiz = objeto(texto), let formulas = raiz["formulae"] as? [[String: Any]], let casks = raiz["casks"] as? [[String: Any]] else { return nil }
        var busqueda = BusquedaApps()
        for (filas, clase) in [(formulas, ClaseApp.formula), (casks, .cask)] {
            for fila in filas {
                guard let app = pendiente(fila, clase: clase) else { continue }
                if fila["pinned"] as? Bool == true { busqueda.fijadas.append(app.nombre) } else { busqueda.apps.append(app) }
            }
        }
        busqueda.apps.sort {
            $0.clase != $1.clase ? $0.clase == .formula : $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending
        }
        return busqueda
    }

    private static func pendiente(_ fila: [String: Any], clase: ClaseApp) -> AppPendiente? {
        guard let nombre = fila["name"] as? String, !nombre.isEmpty, let nueva = fila["current_version"] as? String, !nueva.isEmpty else { return nil }
        let instaladas = fila["installed_versions"] as? [String] ?? []
        return AppPendiente(nombre: nombre, clase: clase, titulo: nombre, versionInstalada: instaladas.isEmpty ? "—" : instaladas.joined(separator: ", "),
                            versionNueva: nueva, sinDetalles: !AppPendiente.nombreValido(nombre))
    }

    static func formulas(_ texto: String) -> [String: InfoFormula] {
        var salida: [String: InfoFormula] = [:]
        for fila in objeto(texto)?["formulae"] as? [[String: Any]] ?? [] {
            // El completo: es el que da la lista de pendientes para lo que no es del origen oficial.
            guard let nombre = fila["full_name"] as? String ?? fila["name"] as? String, !nombre.isEmpty else { continue }
            let estable = (fila["bottle"] as? [String: Any])?["stable"] as? [String: Any]
            let archivos = estable?["files"] as? [String: Any] ?? [:]
            salida[nombre] = InfoFormula(descripcion: fila["desc"] as? String ?? "", revision: estable?["rebuild"] as? Int ?? 0,
                                         botellas: archivos.compactMapValues { (($0 as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)) })
        }
        return salida
    }

    static func casks(_ texto: String) -> [String: InfoCask] {
        var salida: [String: InfoCask] = [:]
        for fila in objeto(texto)?["casks"] as? [[String: Any]] ?? [] {
            // Sin la lista de lo que instala no se sabe si necesita administrador.
            guard let token = fila["token"] as? String, !token.isEmpty, let artefactos = fila["artifacts"] as? [[String: Any]] else { continue }
            let nombre = (fila["name"] as? [String])?.first ?? fila["name"] as? String ?? ""
            let url = (fila["url"] as? String).flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
            salida[token] = InfoCask(nombre: nombre.isEmpty ? token : nombre, descripcion: fila["desc"] as? String ?? "", url: url,
                                     requiereAdministrador: artefactos.contains(where: necesitaAdministrador))
        }
        return salida
    }

    /// Un paquete, un instalador propio o algo que al quitarse toca lo que instaló un paquete.
    private static func necesitaAdministrador(_ artefacto: [String: Any]) -> Bool {
        if ["pkg", "installer", "keyboard_layout"].contains(where: { artefacto[$0] != nil }) { return true }
        return (artefacto["uninstall"] as? [[String: Any]] ?? []).contains { $0["pkgutil"] != nil || $0["kext"] != nil }
    }

    /// Por qué ha fallado, en palabras de Brida si es algo conocido. Si no, lo que diga Homebrew, acotado.
    static func motivo(_ salida: String, _ error: String) -> String {
        let todo = (error + "\n" + salida).lowercased()
        let conocidos = [
            ("ocupado", ["has already locked", "another active homebrew", "already in progress"]),
            ("sin-sitio", ["no space left on device"]),
            ("sin-red", ["could not resolve host", "failed to connect", "couldn't connect", "network is unreachable", "failed to download", "curl: (6)", "curl: (7)",
                         "curl: (28)", "curl: (35)"]),
            ("gestion-apps", ["app management permissions"]),
            ("permisos", ["is not writable", "are not writable", "permission denied @"]),
        ]
        if let conocido = conocidos.first(where: { _, pistas in pistas.contains { todo.contains($0) } }) { return TextosActualizarApps.t("apps.error.\(conocido.0)") }
        let lineas = (salida + "\n" + error).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning:") && !$0.hasPrefix("==>") }
        // La primera línea de error dice qué ha pasado; la última suele ser un consejo.
        guard let linea = lineas.first(where: { $0.hasPrefix("Error:") }) ?? lineas.last else { return "" }
        return TextosActualizarApps.t("apps.error.brew-dice", String(linea.replacing("Error:", with: "", maxReplacements: 1).trimmingCharacters(in: .whitespaces).prefix(240)))
    }

    /// Homebrew ha querido usar `sudo`. Por la orden, no por la palabra «password»: saldría con cualquier fallo de 1Password.
    static func pareceSudo(_ texto: String) -> Bool {
        let bajo = texto.lowercased()
        return ["sudo is unavailable", "sudo:", "/usr/bin/sudo", "`sudo`", "must be run as root"].contains { bajo.contains($0) }
    }
}
