//
//  BuscadorRestosApp.swift — lo que una app ha dejado en la Biblioteca
//
//  Suyo es lo que lleva su identificador exacto, uno que cuelga de él o el de una de sus extensiones. Lo que solo se llama igual
//  se enseña aparte y sin marcar. Si otra app instalada también lo usa, no sale.
//

import Foundation
import Security

/// Por qué algo se enseña sin marcar.
enum DudaResto: String, Sendable {
    /// Solo coincide el nombre: puede ser de otra cosa.
    case nombre
    /// Es suyo, pero dentro puede haber algo de la persona: documentos, fotos, proyectos o modelos.
    case documentos
    /// Hay otra copia de la app en otro sitio, que lo usa igual.
    case copia
}

struct RestoApp: Identifiable, Equatable, Sendable {
    var pieza: PiezaEspacio
    var duda: DudaResto?
    var completa = true
    var id: String { pieza.ruta }
}

struct BuscadorRestosApp: Sendable {
    let guardas: GuardasEspacio
    let app: AppInstalada
    /// Las demás apps instaladas, también otra copia de la misma.
    let otras: [AppInstalada]
    /// Dónde están las apps con ese identificador que macOS conoce, también fuera de las carpetas de siempre.
    let copias: @Sendable (String) -> [String]
    /// Hay Acceso total al disco: se puede mirar en los datos que macOS guarda aparte.
    var conTodo = false

    private static let sitios = ["Caches", "Logs", "HTTPStorages", "WebKit", "Saved Application State", "Application Scripts", "Application Support", "Preferences",
                                 "Preferences/ByHost", "Cookies"]
    private static let aparte = ["Containers", "Group Containers"]

    static func ambito(_ guardas: GuardasEspacio) -> [String] {
        (sitios + aparte + ["LaunchAgents"]).map { guardas.lugares.casa.path + "/Library/" + $0 }
    }

    func buscar() -> [RestoApp] {
        var salida: [RestoApp] = []
        let conCopia = hayFuera(app.id)
        func anadir(_ ruta: String, porNombre: Bool) {
            guard guardas.veto(ruta, ambito: Self.ambito(guardas)) == nil, let pieza = PiezaEspacio(ruta) else { return }
            salida.append(RestoApp(pieza: pieza, duda: porNombre ? .nombre : conCopia ? .copia : Self.conDocumentos(ruta) ? .documentos : nil))
        }
        let repetido = otras.contains { $0.nombre.caseInsensitiveCompare(app.nombre) == .orderedSame }
        for sitio in Self.sitios + (conTodo ? ["Containers"] : []) {
            for nombre in contenido(sitio) {
                if esSuyo(nombre) {
                    anadir(biblioteca("\(sitio)/\(nombre)"), porNombre: false)
                } else if ["Caches", "Logs", "Application Support"].contains(sitio), !repetido, nombre.caseInsensitiveCompare(app.nombre) == .orderedSame {
                    anadir(biblioteca("\(sitio)/\(nombre)"), porNombre: true)
                }
            }
        }
        for nombre in contenido("LaunchAgents") where nombre.hasSuffix(".plist") {
            let ruta = biblioteca("LaunchAgents/" + nombre)
            if esSuyo(nombre) || ArranquesMac.programa(ruta).map({ estaDentro($0, de: app.ruta) }) == true { anadir(ruta, porNombre: false) }
        }
        if conTodo {
            let deOtras = Set(otras.flatMap { Self.grupos($0.ruta) })
            for grupo in Self.gruposPropios(app.ruta).subtracting(deOtras) { anadir(biblioteca("Group Containers/" + grupo), porNombre: false) }
        }
        return salida
    }

    private func esSuyo(_ nombre: String) -> Bool {
        var id = nombre
        for cola in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(cola) { id.removeLast(cola.count) }
        guard app.esSuyo(id), !otras.contains(where: { $0.puedeUsar(id) }) else { return false }
        // `com.ejemplo.App.beta` puede ser otra app, guardada en otro sitio.
        return id.caseInsensitiveCompare(app.id) == .orderedSame || !hayFuera(id)
    }

    /// Hay una app con ese identificador que no es esta ni va dentro de ella.
    private func hayFuera(_ id: String) -> Bool {
        let esta = LugaresMac.real(app.ruta) ?? app.ruta
        return copias(id).contains { !estaDentro(LugaresMac.real($0) ?? $0, de: esta) }
    }

    /// Donde una app con sus datos aparte guarda los documentos de la persona: se borraría lo que ha hecho con ella.
    static func conDocumentos(_ ruta: String) -> Bool {
        // macOS pone ahí enlaces a las carpetas de siempre: solo cuentan las que son de verdad.
        (["Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures"].map { "/Data/" + $0 } + ["/Documents"]).contains { carpeta in
            IdentidadArchivo(ruta + carpeta)?.esCarpeta == true
                && ((try? FileManager.default.contentsOfDirectory(atPath: ruta + carpeta)) ?? ["?"]).contains { !$0.hasPrefix(".") }
        }
    }

    /// Los grupos que dice usar una app: carpetas compartidas. Vale para no tocarlas, también si su firma está mal.
    static func grupos(_ ruta: String) -> Set<String> { firma(ruta, comprobada: false)?.grupos ?? [] }

    /// Los que son suyos sin duda: su firma vale y el grupo lleva su equipo delante. Cualquiera puede escribir el de otro.
    static func gruposPropios(_ ruta: String) -> Set<String> {
        guard let firma = firma(ruta, comprobada: true), let equipo = firma.equipo else { return [] }
        return suyos(firma.grupos, de: equipo)
    }

    static func suyos(_ grupos: Set<String>, de equipo: String) -> Set<String> { equipo.isEmpty ? [] : grupos.filter { $0.hasPrefix(equipo + ".") } }

    private static func firma(_ ruta: String, comprobada: Bool) -> (equipo: String?, grupos: Set<String>)? {
        var codigo: SecStaticCode?, datos: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: ruta) as CFURL, [], &codigo) == errSecSuccess, let codigo else { return nil }
        // Sin repasar cada recurso, que en una app grande tarda: los permisos van en la firma del programa.
        if comprobada {
            var exigencia: SecRequirement?
            guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &exigencia) == errSecSuccess,
                  SecStaticCodeCheckValidity(codigo, SecCSFlags(rawValue: kSecCSDoNotValidateResources), exigencia) == errSecSuccess else { return nil }
        }
        guard SecCodeCopySigningInformation(codigo, SecCSFlags(rawValue: kSecCSSigningInformation), &datos) == errSecSuccess, let datos = datos as? [String: Any] else { return nil }
        let permisos = datos[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return (datos[kSecCodeInfoTeamIdentifier as String] as? String, Set(permisos?["com.apple.security.application-groups"] as? [String] ?? []))
    }

    private func biblioteca(_ relativa: String) -> String { guardas.lugares.casa.path + "/Library/" + relativa }
    private func contenido(_ sitio: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: biblioteca(sitio))) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }
}

/// Los arranques que una app deja puestos.
protocol ArranquesDelMac: Sendable {
    /// Lo para. Quitar su archivo no basta: seguiría en marcha hasta cerrar la sesión.
    func parar(_ plist: String) async
    /// Lo pone en marcha otra vez, si al final la app se queda.
    func volver(_ plist: String) async
}

struct ArranquesMac: ArranquesDelMac {
    static func ficha(_ plist: String) -> [String: Any]? {
        (try? Data(contentsOf: URL(fileURLWithPath: plist))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    }

    static func programa(_ plist: String) -> String? {
        let datos = ficha(plist)
        return datos?["Program"] as? String ?? (datos?["ProgramArguments"] as? [String])?.first
    }

    @concurrent
    func parar(_ plist: String) async { if let etiqueta = Self.etiqueta(plist) { Self.launchctl(["bootout", "gui/\(getuid())/\(etiqueta)"]) } }

    @concurrent
    func volver(_ plist: String) async { if Self.etiqueta(plist) != nil { Self.launchctl(["bootstrap", "gui/\(getuid())", plist]) } }

    private static func etiqueta(_ plist: String) -> String? {
        guard let etiqueta = ficha(plist)?["Label"] as? String, !GuardasEspacio.esDeApple(etiqueta), !GuardasEspacio.esDeBrida(etiqueta) else { return nil }
        return etiqueta
    }

    private static func launchctl(_ argumentos: [String]) {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proceso.arguments = argumentos
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        if (try? proceso.run()) != nil { proceso.waitUntilExit() }
    }
}

/// Con qué nombre la conoce Homebrew, que la seguiría contando como instalada.
enum HomebrewApps {
    static func nombre(de ruta: String, en caskroom: String = "/opt/homebrew/Caskroom") -> String? {
        let app = (ruta as NSString).lastPathComponent, gestor = FileManager.default
        for nombre in (try? gestor.contentsOfDirectory(atPath: caskroom)) ?? [] where !nombre.hasPrefix(".") {
            for version in (try? gestor.contentsOfDirectory(atPath: caskroom + "/" + nombre)) ?? [] where !version.hasPrefix(".") {
                if (try? gestor.destinationOfSymbolicLink(atPath: "\(caskroom)/\(nombre)/\(version)/\(app)")) == ruta { return nombre }
            }
        }
        return nil
    }
}
