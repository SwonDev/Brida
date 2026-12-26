//
//  AppsInstaladas.swift — qué apps hay y con qué identificadores firman
//
//  Lee los `Info.plist` de las carpetas de apps. Cada app trae los suyos y los de sus extensiones y ayudantes: con ellos se sabe
//  de quién es cada carpeta de la Biblioteca.
//

import AppKit
import Foundation

struct AppInstalada: Identifiable, Hashable, Sendable {
    let id: String
    let nombre: String
    let ruta: String
    let version: String?
    /// Los identificadores de sus extensiones y ayudantes.
    let propias: Set<String>
    var ultimoUso: Date?

    var deApple: Bool { GuardasEspacio.esDeApple(id) }
    var deBrida: Bool { GuardasEspacio.esDeBrida(id) }

    /// Si `candidato` puede ser suyo: para no tocar lo que esta app usa. Ante la duda, sí.
    func puedeUsar(_ candidato: String) -> Bool {
        let candidato = candidato.lowercased()
        return ([id] + propias).contains { Self.cuelga(candidato, de: $0.lowercased()) }
    }

    /// Si `candidato` es suyo sin duda: para ofrecerlo. No cuentan las piezas de terceros que lleva dentro, como un actualizador,
    /// que otras apps traen igual. Un identificador corto (`com.ejemplo`) abarcaría lo de todo un fabricante: solo vale entero.
    func esSuyo(_ candidato: String) -> Bool {
        let candidato = candidato.lowercased(), fabricante = id.lowercased().split(separator: ".").prefix(2)
        return ([id] + propias).contains { suyo in
            let suyo = suyo.lowercased(), partes = suyo.split(separator: ".")
            guard partes.prefix(2) == fabricante else { return false }
            return partes.count >= 3 ? Self.cuelga(candidato, de: suyo) : candidato == suyo
        }
    }

    private static func cuelga(_ candidato: String, de suyo: String) -> Bool { candidato == suyo || candidato.hasPrefix(suyo + ".") }

    init(id: String, nombre: String, ruta: String, version: String? = nil, propias: Set<String> = [], ultimoUso: Date? = nil) {
        self.id = id
        self.nombre = nombre
        self.ruta = ruta
        self.version = version
        self.propias = propias
        self.ultimoUso = ultimoUso
    }

    /// `nil` si no es una app con identificador.
    init?(en ruta: String) {
        guard let datos = Self.ficha(ruta), let id = datos["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        let archivo = URL(fileURLWithPath: ruta).deletingPathExtension().lastPathComponent
        self.init(id: id, nombre: archivo, ruta: ruta, version: datos["CFBundleShortVersionString"] as? String, propias: Self.deDentro(ruta, id: id))
    }

    static func ficha(_ ruta: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: ruta + "/Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    }

    private static func deDentro(_ ruta: String, id: String) -> Set<String> {
        let carpetas = ["Contents/PlugIns", "Contents/Extensions", "Contents/Library/LoginItems", "Contents/Library/SystemExtensions", "Contents/XPCServices",
                        "Contents/Frameworks", "Contents/Helpers"]
        var salida: Set<String> = []
        for carpeta in carpetas {
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: ruta + "/" + carpeta)) ?? []
            where ["app", "appex", "xpc", "systemextension"].contains((nombre as NSString).pathExtension) {
                if let suyo = ficha("\(ruta)/\(carpeta)/\(nombre)")?["CFBundleIdentifier"] as? String, suyo != id, !GuardasEspacio.esDeApple(suyo) {
                    salida.insert(suyo)
                }
            }
        }
        return salida
    }
}

enum BuscadorApps {
    /// Las apps de esas carpetas y de un nivel más adentro, como `Utilidades`.
    nonisolated static func buscar(en carpetas: [URL]) -> [AppInstalada] {
        var salida: [AppInstalada] = [], vistas: Set<String> = []
        func mirar(_ carpeta: String, nivel: Int) {
            for nombre in ((try? FileManager.default.contentsOfDirectory(atPath: carpeta)) ?? []).sorted() where !nombre.hasPrefix(".") {
                let ruta = carpeta + "/" + nombre
                if nombre.hasSuffix(".app") {
                    if vistas.insert(LugaresMac.real(ruta) ?? ruta).inserted, let app = AppInstalada(en: ruta) { salida.append(app) }
                } else if nivel == 0, IdentidadArchivo(ruta)?.esCarpeta == true {
                    mirar(ruta, nivel: 1)
                }
            }
        }
        for carpeta in carpetas { mirar(carpeta.path, nivel: 0) }
        return salida
    }

    /// Los identificadores de los complementos y ayudantes que hay en esas carpetas. De un arranque o un ayudante suelto, su nombre.
    nonisolated static func complementos(en carpetas: [URL]) -> Set<String> {
        Set(carpetas.flatMap { carpeta in
            ((try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? []).filter { !$0.hasPrefix(".") }.map { nombre in
                AppInstalada.ficha(carpeta.path + "/" + nombre)?["CFBundleIdentifier"] as? String ?? (nombre.hasSuffix(".plist") ? String(nombre.dropLast(6)) : nombre)
            }
        })
    }

    /// Cuándo se abrió por última vez, según Spotlight.
    nonisolated static func ultimoUso(_ ruta: String) -> Date? {
        MDItemCreate(nil, ruta as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date
    }
}

/// Lo que se sabe de las apps abiertas y de las que macOS conoce, esté donde esté cada una.
@MainActor
protocol AppsDelMac: AnyObject {
    /// Identificador y ruta de cada programa en marcha.
    func enMarcha() -> [(id: String, ruta: String?)]
    /// Dónde están las apps con ese identificador que macOS conoce, también fuera de las carpetas de siempre.
    var copias: @Sendable (String) -> [String] { get }
    /// Le pide que se cierre, como ⌘Q.
    func cerrar(_ id: String)
}

@MainActor
final class AppsDelMacReal: AppsDelMac {
    func enMarcha() -> [(id: String, ruta: String?)] {
        NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.bundleURL?.path) } }
    }
    let copias: @Sendable (String) -> [String] = { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).map(\.path).filter { !$0.contains("/.Trash/") } }
    func cerrar(_ id: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.terminate() }
    }
}
