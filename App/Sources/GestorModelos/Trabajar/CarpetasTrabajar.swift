//
//  CarpetasTrabajar.swift — en qué carpetas se puede trabajar, y qué se dice de las que no
//

import Foundation
import GestorModelosCore

struct CarpetasTrabajar {
    var hogar = URL(filePath: CuentaSistema.actual.carpetaPersonal, directoryHint: .isDirectory)
    var existe: (URL) -> Bool = { url in
        var esCarpeta: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &esCarpeta) && esCarpeta.boolValue
    }
    /// Lo que dicen sus permisos, sin abrirla. Se mira cada vez que se dibuja.
    var acceso: (URL) -> Acceso = { url in
        let gestor = FileManager.default
        guard gestor.isReadableFile(atPath: url.path), gestor.isExecutableFile(atPath: url.path) else { return .ninguno }
        return gestor.isWritableFile(atPath: url.path) ? .completo : .soloLeer
    }
    /// Abrirla de verdad. En Documentos o en el Escritorio, macOS pregunta aquí si Brida puede entrar, y espera a la respuesta.
    var seAbre: @Sendable (URL) -> Bool = { url in
        guard let abierta = opendir(url.path) else { return errno == ENOENT }
        closedir(abierta)
        return true
    }

    enum Acceso { case completo, soloLeer, ninguno }

    /// La de Brida, que se crea sola. Es donde ya empiezan los programas.
    var propia: URL { hogar.appending(path: AperturaPrograma.carpetaTrabajo, directoryHint: .isDirectory).standardizedFileURL }

    enum Problema: Equatable {
        case noEsta
        /// La carpeta personal entera: el modelo tendría a mano las claves, el correo y todo lo demás.
        case demasiado
        /// De macOS, o un disco entero.
        case delSistema
        case sinPermiso
        /// La copia de una tarea: abrir ahí otro programa sería dejar dos en ella, y uno sin recinto.
        case esDeTarea

        var texto: String {
            switch self {
            case .noEsta: TextosZona02c.t("trabajar.carpeta.no-esta")
            case .demasiado: TextosZona02c.t("trabajar.carpeta.demasiado")
            case .delSistema: TextosZona02c.t("trabajar.carpeta.del-sistema")
            case .sinPermiso: TextosZona02c.t("trabajar.carpeta.sin-permiso")
            case .esDeTarea: TextosZona02c.t("trabajar.carpeta.es-de-tarea")
            }
        }
    }

    func problema(_ carpeta: URL) -> Problema? {
        let ruta = Self.comparable(carpeta), personal = Self.comparable(hogar)
        if ruta == personal || personal.hasPrefix(ruta == "/" ? "/" : ruta + "/") { return .demasiado }
        if Self.esDelSistema(ruta) { return .delSistema }
        if ruta.contains(/\/agentes\/proyectos\/[0-9a-f]{12}\/copias(\/|$)/) { return .esDeTarea }
        if carpeta.standardizedFileURL == propia, !existe(carpeta) { return nil }
        guard existe(carpeta) else { return .noEsta }
        return acceso(carpeta) == .ninguno ? .sinPermiso : nil
    }

    /// Lo mismo y abriéndola, justo antes de empezar. Fuera del hilo principal: puede esperar a que la persona conteste a macOS.
    func problemaAlAbrir(_ carpeta: URL) async -> Problema? {
        if let problema = problema(carpeta) { return problema }
        let seAbre = seAbre
        return await Task.detached { seAbre(carpeta) }.value ? nil : .sinPermiso
    }

    /// Lo que OMP leería de ella como suyo. Sus ajustes mandan sobre los de la persona: pueden apagar las preguntas, y lo demás se
    /// ejecuta nada más abrir la carpeta.
    func traeAjustesDeOmp(_ carpeta: URL) -> Bool {
        traeExtensionesDeOmp(carpeta) || [".mcp.json", "mcp.json", ".claude/.mcp.json", ".claude/mcp.json"].contains { hay($0, en: carpeta) }
            || [".codex/config.toml", "opencode.json", "opencode.jsonc", ".opencode/opencode.json", ".opencode/opencode.jsonc"]
            .contains { nombraServidores(carpeta.appending(path: $0)) }
    }

    /// Son de otros programas y casi siempre llevan otras cosas: OMP solo toma de ellos los servidores.
    private func nombraServidores(_ archivo: URL) -> Bool {
        var datos = stat()
        // Nada que no sea un archivo corriente: leer una tubería esperaría para siempre.
        guard stat(archivo.path, &datos) == 0, datos.st_mode & S_IFMT == S_IFREG, datos.st_size < 1_000_000 else { return false }
        return FileManager.default.contents(atPath: archivo.path)?.range(of: Data("mcp".utf8)) != nil
    }

    /// En ella o en una de encima: OMP sube a buscar complementos, que también se ejecutan. La personal no cuenta: lo que hay ahí es
    /// de la persona. Con los enlaces resueltos, que es donde se ve OMP.
    func traeExtensionesDeOmp(_ carpeta: URL) -> Bool {
        let personal = hogar.standardizedFileURL.resolvingSymlinksInPath().path
        return [carpeta.standardizedFileURL, carpeta.resolvingSymlinksInPath()].contains { empieza in
            var actual = empieza
            while actual.resolvingSymlinksInPath().path != personal {
                if hay(".omp", en: actual) { return true }
                guard actual.path != "/" else { return false }
                actual = actual.deletingLastPathComponent()
            }
            return false
        }
    }

    /// También un enlace que no lleva a ninguna parte: puede llevar dentro de un momento.
    private func hay(_ nombre: String, en carpeta: URL) -> Bool {
        var datos = stat()
        return lstat(carpeta.appending(path: nombre).path, &datos) == 0
    }

    /// El modelo puede mirar sus archivos, pero no cambiarlos.
    func soloSeLee(_ carpeta: URL) -> Bool { existe(carpeta) && acceso(carpeta) == .soloLeer }

    /// Sin enlaces, sin la otra forma de escribir el disco de datos y sin mayúsculas, que macOS no distingue.
    private static func comparable(_ carpeta: URL) -> String {
        let ruta = carpeta.standardizedFileURL.resolvingSymlinksInPath().path.lowercased(), datos = "/system/volumes/data"
        guard ruta.hasPrefix(datos + "/") else { return ruta }
        return URL(filePath: String(ruta.dropFirst(datos.count))).resolvingSymlinksInPath().path
    }

    private static func esDelSistema(_ ruta: String) -> Bool {
        let partes = ruta.split(separator: "/")
        guard let primera = partes.first else { return true }
        // Dentro de `/usr/local` y `/opt/homebrew` hay cosas de la persona; en lo demás de macOS, no.
        if ["system", "bin", "sbin", "cores", "dev"].contains(primera) { return true }
        if primera == "usr" { return partes.count < 3 || partes[1] != "local" }
        if primera == "volumes" { return partes.count <= 2 }
        return partes.count == 1
    }

    /// Como se escribe para una persona: `~/Documentos/web`.
    func visible(_ ruta: String) -> String {
        let personal = hogar.standardizedFileURL.path
        return ruta.hasPrefix(personal + "/") ? "~" + ruta.dropFirst(personal.count) : ruta
    }
}
