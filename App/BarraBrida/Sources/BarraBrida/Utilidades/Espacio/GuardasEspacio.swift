//
//  GuardasEspacio.swift — qué se puede mover a la Papelera y qué no
//
//  Las reglas de `limpieza.py`, para lo que hay fuera del almacén de modelos: solo dentro de lo que cada utilidad declara, nunca
//  a través de un enlace, nunca lo de Apple ni lo de Brida, y siempre el mismo archivo que se enseñó. Ante la duda, no.
//

import Darwin
import Foundation
import GestorModelosCore

/// Qué archivo es, sin fiarse de su nombre.
struct IdentidadArchivo: Hashable, Sendable {
    let disco: Int32
    let inodo: UInt64
    let tipo: UInt16

    init?(_ ruta: String) {
        var info = stat()
        guard lstat(ruta, &info) == 0 else { return nil }
        self.init(info)
    }

    init(_ info: stat) {
        disco = info.st_dev
        inodo = info.st_ino
        tipo = info.st_mode & S_IFMT
    }

    var esEnlace: Bool { tipo == S_IFLNK }
    var esCarpeta: Bool { tipo == S_IFDIR }
}

/// Por qué no se toca algo.
enum VetoEspacio: Error, Equatable, Sendable {
    case fuera, esEnlace, deApple, deBrida, conDisco, compartida, cambiado, abierto, sinSaber, appAbierta, noSePudo
}

/// Las carpetas del Mac que miran estas utilidades. Se pasan siempre: ninguna tiene valor por omisión, para que una prueba no
/// llegue a la carpeta personal por olvido.
struct LugaresMac: Sendable {
    let casa: URL
    /// Dónde hay apps instaladas.
    let apps: [URL]
    /// Lo de Brida y los modelos: ni ellas, ni lo que hay dentro, ni una carpeta que las contenga.
    let deBrida: [String]
    /// Dónde hay complementos y ayudantes sin app a la vista: el sonido, los paneles de ajustes, los servicios de fondo.
    let complementos: [URL]

    init(casa: URL, apps: [URL], deBrida: [String], complementos: [URL] = []) {
        self.complementos = complementos
        self.casa = URL(fileURLWithPath: Self.real(casa.path) ?? casa.path, isDirectory: true)
        self.apps = apps
        // Las de otro disco se dejan como están: uno de red que no contesta tendría esto esperando.
        self.deBrida = deBrida.map { $0.hasPrefix("/Volumes/") ? $0 : Self.real($0) ?? $0 }
    }

    /// Las de esta cuenta. `nil` si hay una lista de lo que es de Brida y no se entiende: sin saber qué proteger no se toca nada.
    /// Lee el disco: fuera del hilo principal.
    init?(rutas: RutasBarra) {
        let inventario = rutas.estado(InventarioAlmacenamientos.nombreArchivo), entorno = rutas.home.appendingPathComponent(".config/modelos-locales/rutas.env")
        var almacenes: [String] = []
        if IdentidadArchivo(inventario.path) != nil {
            guard let datos = try? Data(contentsOf: inventario), let leido = try? InventarioAlmacenamientos.decodificar(datos) else { return nil }
            almacenes = leido.almacenamientos.flatMap { Self.deBrida(en: $0.ruta) }
        }
        if IdentidadArchivo(entorno.path) != nil {
            guard let texto = try? String(contentsOf: entorno, encoding: .utf8) else { return nil }
            almacenes += Self.rutasDeModelos(texto)
        }
        let casa = rutas.home
        func suya(_ ruta: String) -> String { casa.appendingPathComponent(ruta).path }
        self.init(casa: casa, apps: [URL(fileURLWithPath: "/Applications", isDirectory: true), casa.appendingPathComponent("Applications", isDirectory: true)],
                  deBrida: almacenes
                      + [rutas.estadoDir.path, rutas.registroMotores.deletingLastPathComponent().path]
                      + [".config/brida", ".config/modelos-locales", ".gestor-modelos-app", ".minimax", ".local/share/gestor-modelos-app",
                         "Brida", "AI", ".cache/huggingface", ".cache/llama.cpp", ".cache/lm-studio", ".cache/torch", ".cache/mlx",
                         ".lmstudio", ".ollama", ".omlx", "Library/Caches/llama.cpp", "Library/Caches/huggingface"].map(suya),
                  complementos: [URL(fileURLWithPath: "/Library", isDirectory: true), casa.appendingPathComponent("Library", isDirectory: true)].flatMap { biblioteca in
                      ["Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/CLAP", "Audio/Plug-Ins/HAL", "PreferencePanes",
                       "Screen Savers", "QuickLook", "Services", "Input Methods", "Internet Plug-Ins"].map { biblioteca.appendingPathComponent($0, isDirectory: true) }
                  } + ["Extensions", "LaunchDaemons", "LaunchAgents", "PrivilegedHelperTools"].map { URL(fileURLWithPath: "/Library/" + $0, isDirectory: true) })
    }

    /// Lo que es de Brida en un almacenamiento: sus carpetas, si es un disco entero, o todo él, si es una carpeta.
    static func deBrida(en ruta: String) -> [String] {
        if ruta == "/" { return [] }
        let esDisco = ruta.hasPrefix("/Volumes/") && ruta.split(separator: "/").count == 2
        return esDisco ? ["AI", "Brida"].map { ruta + "/" + $0 } : [ruta]
    }

    /// Las rutas que usan los modelos en esta cuenta, según el archivo que Brida mantiene.
    static func rutasDeModelos(_ texto: String) -> [String] {
        texto.split(separator: "\n").compactMap { linea in
            guard linea.hasPrefix("export "), let igual = linea.firstIndex(of: "=") else { return nil }
            var valor = linea[linea.index(after: igual)...]
            // Entre comillas hasta que se cierran; sin ellas, hasta el primer espacio. Detrás puede ir un comentario.
            if let comilla = valor.first, comilla == "\"" || comilla == "'" { valor = valor.dropFirst().prefix { $0 != comilla } } else { valor = valor.prefix { $0 != " " } }
            return valor.hasPrefix("/") && valor.count > 1 ? String(valor) : nil
        }
    }

    func en(_ relativa: String) -> URL { casa.appendingPathComponent(relativa) }

    /// La ruta sin enlaces, o `nil` si no existe.
    static func real(_ ruta: String) -> String? {
        guard let puntero = realpath(ruta, nil) else { return nil }
        defer { free(puntero) }
        return String(cString: puntero)
    }
}

/// `true` si `ruta` es `carpeta` o está dentro.
func estaDentro(_ ruta: String, de carpeta: String) -> Bool {
    ruta == carpeta || ruta.hasPrefix(carpeta.hasSuffix("/") ? carpeta : carpeta + "/")
}

struct GuardasEspacio: Sendable {
    let lugares: LugaresMac

    /// Los nombres con los que Apple firma lo suyo, también dentro de un grupo de apps.
    static func esDeApple(_ id: String) -> Bool {
        let id = id.lowercased()
        return ["com.apple.", "group.com.apple.", "systemgroup.com.apple."].contains { id.hasPrefix($0) } || id == "com.apple"
    }

    /// Los comienzos de los identificadores de Brida: los de siempre y el de quien firma esta copia.
    private static let familias: [String] = {
        let propio = (Bundle.main.object(forInfoDictionaryKey: "BridaIdentificador") as? String ?? "").lowercased().split(separator: ".")
        return ["dev.brida", "ai.gestor-modelos-app"] + (propio.count >= 3 ? [propio.prefix(2).joined(separator: ".")] : [])
    }()

    static func esDeBrida(_ id: String) -> Bool {
        let id = id.lowercased()
        return id == "brida" || id.hasPrefix("brida.") || id.hasPrefix("brida-") || familias.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Lo que dice la tabla de montajes. macOS deja mover una carpeta con otro disco montado dentro, y al vaciar la Papelera se
    /// borraría lo de ese disco. Y de un disco de red no se puede saber quién más lo está usando.
    static func vetoDeMontaje(_ real: String, _ montajes: [EntradaMontaje]) -> VetoEspacio? {
        if montajes.contains(where: { estaDentro($0.puntoMontaje, de: real) }) { return .conDisco }
        let suyo = montajes.filter { estaDentro(real, de: $0.puntoMontaje) }.max { $0.puntoMontaje.count < $1.puntoMontaje.count }
        return suyo?.esDeRed == true ? .compartida : nil
    }

    /// Por qué no se puede tocar `ruta`, o `nil`. `ambito`: las carpetas dentro de las que se busca; ellas mismas tampoco se tocan.
    func veto(_ ruta: String, ambito: [String]) -> VetoEspacio? {
        guard let identidad = IdentidadArchivo(ruta) else { return .cambiado }
        if identidad.esEnlace { return .esEnlace }
        // Un enlace por el camino llevaría a otro sitio: la ruta tiene que ser ya la de verdad.
        guard let real = LugaresMac.real(ruta), real == ruta else { return .esEnlace }
        // La más ancha: así se miran todos los nombres que hay desde ella.
        let carpeta = ambito.compactMap(LugaresMac.real).filter { real != $0 && estaDentro(real, de: $0) }.min { $0.count < $1.count }
        guard let carpeta else { return .fuera }
        // Casi todos los discos dan por iguales las mayúsculas y las minúsculas: para proteger, también aquí.
        let bajo = real.lowercased()
        if lugares.deBrida.contains(where: { suya in
            let suya = suya.lowercased()
            return estaDentro(bajo, de: suya) || estaDentro(suya, de: bajo)
        }) { return .deBrida }
        if let veto = Self.vetoDeMontaje(real, TablaMontajesSistema().entradas()) { return veto }
        let biblioteca = lugares.casa.path + "/Library"
        if real == lugares.casa.path || real == biblioteca { return .fuera }
        if real.hasPrefix("/System/") || real.hasPrefix("/usr/") || real.hasPrefix("/Library/Apple/") { return .deApple }
        // Solo desde ahí: el nombre de la carpeta personal o el de un disco no dicen de quién es lo de dentro.
        let nombres = real.dropFirst(carpeta.count).split(separator: "/").map(String.init)
        if nombres.contains(where: Self.esDeApple) { return .deApple }
        if nombres.contains(where: Self.esDeBrida) { return .deBrida }
        return nil
    }
}
