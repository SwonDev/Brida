//
//  BuscadorLimpieza.swift — encontrar lo que sobra, sin tocar nada
//
//  Va por lista de lo permitido: solo sale lo que se sabe de quién es y qué pasa al quitarlo. Lo que no se puede atribuir a una
//  app o a una herramienta no se enseña.
//

import Foundation

struct BuscadorLimpieza: Sendable {
    let guardas: GuardasEspacio
    let apps: [AppInstalada]
    /// Los identificadores de lo que está en marcha.
    let enMarcha: Set<String>
    /// Dónde están las apps con ese identificador que macOS conoce, estén donde estén.
    let copias: @Sendable (String) -> [String]
    /// Dónde guarda la persona sus proyectos.
    var proyectos: [String] = []
    /// Se puede mirar Descargas y Escritorio.
    var conDescargas = false
    /// Hay Acceso total al disco: se puede mirar dentro de los datos de otras apps.
    var conTodo = false
    var ahora = Date()

    static let diasInforme = 30.0, diasResto = 30.0, diasSesion = 90.0
    private var casa: String { guardas.lugares.casa.path }

    /// Dentro de dónde se puede mover algo a la Papelera desde aquí.
    var ambito: [String] {
        let biblioteca = ["Caches", "Logs", "HTTPStorages", "WebKit", "Saved Application State", "Application Scripts", "Application Support", "Preferences",
                          "Containers", "Group Containers", "LaunchAgents", "Developer/Xcode/DerivedData", "Developer/Xcode/iOS DeviceSupport",
                          "Developer/CoreSimulator"].map { "Library/" + $0 }
        let sueltas = [".npm", ".cache", ".bun/install", ".cargo/registry", ".gradle", ".local/share/claude/versions", ".claude/projects", ".codex/sessions",
                       "Downloads", "Desktop"]
        return (biblioteca + sueltas).map { casa + "/" + $0 } + proyectos
    }

    /// Todo lo que hay, sin medir.
    func buscar() -> [HallazgoLimpieza] {
        let instaladas = apps.filter { !$0.deApple && !$0.deBrida }
        var salida: [HallazgoLimpieza] = []
        salida += navegadores(instaladas)
        salida += deApps(instaladas)
        salida += desarrollo()
        salida += registros(instaladas)
        salida += asistentes()
        salida += restos()
        salida += proyectos.flatMap(deProyectos)
        if conDescargas || conTodo { salida += instaladores() }
        var vistas: Set<String> = []
        return salida.compactMap { hallazgo in
            var hallazgo = hallazgo
            // Una carpeta no sale dos veces, y lo que no se puede tocar no se enseña.
            hallazgo.piezas = hallazgo.piezas.filter { guardas.veto($0.ruta, ambito: ambito) == nil && vistas.insert($0.ruta).inserted }
            return hallazgo.piezas.isEmpty ? nil : hallazgo
        }
    }

    // MARK: Apps

    private static let cachesWeb = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache", "GrShaderCache",
                                    "ShaderCache", "CachedData", "CachedExtensionVSIXs", "component_crx_cache"]

    private struct Navegador { let id: String, nombre: String, caches: [String], perfiles: String? }
    private static let navegadores = [
        Navegador(id: "com.google.Chrome", nombre: "Chrome", caches: ["Google/Chrome", "com.google.Chrome"], perfiles: "Google/Chrome"),
        Navegador(id: "com.brave.Browser", nombre: "Brave", caches: ["BraveSoftware/Brave-Browser", "com.brave.Browser"], perfiles: "BraveSoftware/Brave-Browser"),
        Navegador(id: "com.microsoft.edgemac", nombre: "Edge", caches: ["Microsoft Edge", "com.microsoft.edgemac"], perfiles: "Microsoft Edge"),
        Navegador(id: "com.vivaldi.Vivaldi", nombre: "Vivaldi", caches: ["Vivaldi", "com.vivaldi.Vivaldi"], perfiles: "Vivaldi"),
        Navegador(id: "com.operasoftware.Opera", nombre: "Opera", caches: ["com.operasoftware.Opera"], perfiles: "com.operasoftware.Opera"),
        Navegador(id: "company.thebrowser.Browser", nombre: "Arc", caches: ["Arc", "company.thebrowser.Browser"], perfiles: "Arc/User Data"),
        Navegador(id: "org.mozilla.firefox", nombre: "Firefox", caches: ["Firefox", "org.mozilla.firefox"], perfiles: nil),
    ]

    private func navegadores(_ instaladas: [AppInstalada]) -> [HallazgoLimpieza] {
        Self.navegadores.compactMap { navegador in
            guard instaladas.contains(where: { $0.id == navegador.id }) else { return nil }
            var rutas = navegador.caches.map { biblioteca("Caches/" + $0) }
            if let perfiles = navegador.perfiles.map({ biblioteca("Application Support/" + $0) }) {
                rutas += cachesWeb(perfiles)
                rutas += contenido(perfiles).filter { $0 == "Default" || $0.hasPrefix("Profile ") }.flatMap { cachesWeb(perfiles + "/" + $0) }
            }
            return hallazgo(.navegadores, navegador.nombre, .seRehace, rutas, duenas: [navegador.id])
        }
    }

    /// Las cachés de cada app: las de la Biblioteca y, en las que son una web por dentro, las que guardan con sus datos.
    private func deApps(_ instaladas: [AppInstalada]) -> [HallazgoLimpieza] {
        let deNavegador = Set(Self.navegadores.map(\.id))
        let caches = contenido(biblioteca("Caches")), datos = contenido(biblioteca("Application Support"))
        return instaladas.filter { !deNavegador.contains($0.id) }.compactMap { app in
            var rutas = caches.filter { esDe(app, $0) }.map { biblioteca("Caches/" + $0) }
            for carpeta in datos where esDe(app, carpeta) { rutas += cachesWeb(biblioteca("Application Support/" + carpeta)) }
            if conTodo {
                rutas += ([app.id] + app.propias).map { biblioteca("Containers/\($0)/Data/Library/Caches") }
            }
            return hallazgo(.caches, app.nombre, .seRehace, rutas.filter { !Self.cachesConDatos.contains(($0 as NSString).lastPathComponent.lowercased()) && !guardaAlgo($0) },
                            duenas: [app.id])
        }
    }

    /// Se llaman caché y no se vuelven a crear: las imágenes del portapapeles en Raycast, las listas de Surge o la música sin conexión.
    private static let cachesConDatos: Set = ["com.raycast.macos", "com.nssurge.surge-mac", "com.spotify.client", "com.jetbrains.toolbox", "jetbrains"]
    /// Lo que dicen los nombres de dentro cuando una app guarda ahí algo de la persona.
    private static let nombresConDatos: Set = ["clipboard", "localhistory", "drafts", "recordings", "backups", "autosave", "autosaves", "recovery", "recovered", "offline", "downloads", "documents"]

    private func guardaAlgo(_ carpeta: String) -> Bool {
        let dentro = contenido(carpeta)
        return dentro.contains { Self.nombresConDatos.contains($0.lowercased()) }
            || dentro.contains { hija in contenido(carpeta + "/" + hija).contains { Self.nombresConDatos.contains($0.lowercased()) } }
    }

    private func esDe(_ app: AppInstalada, _ carpeta: String) -> Bool {
        app.esSuyo(carpeta) || carpeta.compare(app.nombre, options: .caseInsensitive) == .orderedSame
    }

    private func cachesWeb(_ carpeta: String) -> [String] { Self.cachesWeb.map { carpeta + "/" + $0 }.filter { IdentidadArchivo($0)?.esCarpeta == true } }

    private func registros(_ instaladas: [AppInstalada]) -> [HallazgoLimpieza] {
        let carpetas = contenido(biblioteca("Logs"))
        var salida = instaladas.compactMap { app in
            hallazgo(.registros, app.nombre, .registro, carpetas.filter { esDe(app, $0) }.map { biblioteca("Logs/" + $0) }, duenas: [app.id])
        }
        let informes = contenido(biblioteca("Logs/DiagnosticReports")).filter { ["ips", "crash", "diag", "hang", "spin"].contains(($0 as NSString).pathExtension) }
            .map { biblioteca("Logs/DiagnosticReports/" + $0) }.filter { dias(desde: $0) >= Self.diasInforme }
        // Sin nombre: la vista pone el suyo, en el idioma de la app.
        if let viejos = hallazgo(.registros, "", .informes, informes) { salida.append(viejos) }
        return salida
    }

    // MARK: Herramientas

    /// Lo que cada herramienta documenta como su caché: vaciarla solo cuesta volver a descargar o a compilar.
    private func desarrollo() -> [HallazgoLimpieza] {
        // Con la herramienta en marcha no se toca, aunque en ese instante no tenga nada abierto.
        func una(_ nombre: String, _ detalle: DetalleLimpieza, _ rutas: [String], _ programas: Set<String>, duenas: Set<String> = []) -> HallazgoLimpieza? {
            var suyo = hallazgo(.desarrollo, nombre, detalle, rutas.map { casa + "/" + $0 }, duenas: duenas)
            for indice in suyo?.piezas.indices ?? 0..<0 { suyo?.piezas[indice].programas = programas }
            return suyo
        }
        let xcode: Set = ["com.apple.dt.Xcode"], swift: Set = ["swift", "swift-build", "swift-test", "swift-package", "swiftc", "swift-frontend", "xcodebuild", "swbbuildservice"]
        let derivados = contenido(biblioteca("Developer/Xcode/DerivedData")).map { "Library/Developer/Xcode/DerivedData/" + $0 }
        return [
            una("Xcode", .seCompila, derivados, swift.union(["clang", "ibtoold", "actool"]), duenas: xcode),
            una("CoreSimulator", .seRehace, ["Library/Developer/CoreSimulator/Caches"], ["simctl", "xcodebuild"], duenas: ["com.apple.iphonesimulator"]),
            una("Swift Package Manager", .seDescarga, ["Library/Caches/" + "org.swift.swiftpm"], swift, duenas: xcode),
            una("Homebrew", .seDescarga, ["Library/Caches/Homebrew"], ["brew"]),
            una("npm", .seDescarga, [".npm/_cacache", ".npm/_logs"], ["npm", "npx", "npm-cli", "npx-cli"]),
            una("pnpm", .seDescarga, ["Library/Caches/pnpm"], ["pnpm", "pnpx"]),
            una("Yarn", .seDescarga, ["Library/Caches/Yarn"], ["yarn", "yarnpkg"]),
            una("Bun", .seDescarga, [".bun/install/cache"], ["bun", "bunx"]),
            una("Deno", .seDescarga, ["Library/Caches/deno"], ["deno"]),
            una("node-gyp", .seDescarga, ["Library/Caches/node-gyp"], ["node-gyp", "npm", "pnpm", "yarn"]),
            una("Electron", .seDescarga, ["Library/Caches/electron", "Library/Caches/electron-builder"], ["electron-builder", "npm", "pnpm", "yarn"]),
            una("pip", .seDescarga, ["Library/Caches/pip"], ["pip", "pip3"]),
            una("uv", .seDescarga, [".cache/uv"], ["uv", "uvx"]),
            una("Poetry", .seDescarga, ["Library/Caches/pypoetry/cache", "Library/Caches/pypoetry/artifacts"], ["poetry"]),
            una("Cargo", .seDescarga, [".cargo/registry/cache", ".cargo/registry/src"], ["cargo", "rustc", "rust-analyzer"]),
            una("Go", .seCompila, ["Library/Caches/go-build"], ["go", "gopls"]),
            una("Gradle", .seDescarga, [".gradle/caches"], ["gradle", "gradlew", "java"]),
            una("CocoaPods", .seDescarga, ["Library/Caches/CocoaPods"], ["pod"]),
            una("Composer", .seDescarga, ["Library/Caches/composer"], ["composer", "php"]),
        ].compactMap(\.self)
    }

    /// Versiones que Claude Code ya no usa y sesiones que nadie abre desde hace tres meses.
    private func asistentes() -> [HallazgoLimpieza] {
        var salida: [HallazgoLimpieza] = []
        let versiones = casa + "/.local/share/claude/versions"
        // Sin saber cuál se usa no sobra ninguna.
        if let actual = LugaresMac.real(casa + "/.local/bin/claude"), estaDentro(actual, de: versiones) {
            let sobran = contenido(versiones).map { versiones + "/" + $0 }.filter { !estaDentro(actual, de: $0) }
            if let viejas = hallazgo(.asistentes, "Claude Code", .versionAnterior, sobran) { salida.append(viejas) }
        }
        func quietas(_ carpetas: [String]) -> [String] {
            carpetas.filter { IdentidadArchivo($0)?.esCarpeta == true && diasQuieta($0) >= Self.diasSesion }
        }
        // Lo que Claude Code ha aprendido de un proyecto está junto a sus sesiones, y no caduca con ellas.
        func sinMemoria(_ proyecto: String) -> [String] {
            guard IdentidadArchivo(proyecto + "/memory") != nil else { return [proyecto] }
            return ((try? FileManager.default.contentsOfDirectory(atPath: proyecto)) ?? []).sorted().filter { $0.lowercased() != "memory" }.map { proyecto + "/" + $0 }
        }
        let claude = casa + "/.claude/projects", codex = casa + "/.codex/sessions"
        if let suyas = hallazgo(.asistentes, "Claude Code", .sesiones, quietas(contenido(claude).map { claude + "/" + $0 }).flatMap(sinMemoria)) { salida.append(suyas) }
        let meses = contenido(codex).flatMap { ano in contenido(codex + "/" + ano).map { "\(codex)/\(ano)/\($0)" } }
        if let suyas = hallazgo(.asistentes, "Codex", .sesiones, quietas(meses)) { salida.append(suyas) }
        return salida
    }

    // MARK: Restos

    private static let dominios: Set = ["com", "org", "net", "io", "ai", "app", "dev", "co", "me", "de", "eu", "us", "uk", "es", "fr", "it", "nl", "ch", "cn", "jp", "ru",
                                        "se", "no", "fi", "dk", "pl", "cz", "br", "ca", "au", "in", "kr", "tw", "so", "tv", "sh", "gg", "im", "ly", "cc", "xyz", "tech",
                                        "studio", "software", "design", "info", "biz", "pro", "team", "group", "company", "tools", "codes", "page", "one"]

    /// El identificador que lleva una carpeta de la Biblioteca, si lo que lleva es justo eso.
    static func identificador(_ nombre: String) -> String? {
        var id = nombre
        for cola in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(cola) { id.removeLast(cola.count) }
        let partes = id.split(separator: ".", omittingEmptySubsequences: false)
        guard partes.count >= 3, dominios.contains(partes[0].lowercased()),
              partes.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }) else { return nil }
        return id
    }

    /// De quién es un identificador: el dominio, o el dominio y la cuenta en los sitios que comparten muchos.
    private static func fabricante(_ id: String) -> String {
        let partes = id.lowercased().split(separator: ".")
        let compartidos: Set = ["com.github", "io.github", "com.gitlab", "io.gitlab", "com.electron", "com.googlecode", "net.sourceforge", "com.setapp"]
        let dos = partes.prefix(2).joined(separator: ".")
        return compartidos.contains(dos) ? partes.prefix(3).joined(separator: ".") : dos
    }

    /// Solo macOS los crea, y para una app. Sin ninguno, la carpeta puede ser de una herramienta de terminal: la de Vercel guarda en
    /// una con nombre de app la sesión abierta.
    private static let rastros: Set = ["HTTPStorages", "WebKit", "Saved Application State", "Application Scripts", "Preferences", "Containers"]

    /// Si macOS conoce la app, o aquella de la que cuelga: `com.ejemplo.App.ayudante` es de `com.ejemplo.App`.
    private func conoce(_ id: String) -> Bool {
        let partes = id.split(separator: ".")
        return (3...max(3, partes.count)).contains { !copias(partes.prefix($0).joined(separator: ".")).isEmpty }
    }

    /// Carpetas con el identificador de una app que ya no está. Si queda otra del mismo fabricante, o un complemento suyo, no se
    /// ofrece: puede ser suya.
    private func restos() -> [HallazgoLimpieza] {
        let vivos = Set((apps.flatMap { [$0.id] + $0.propias } + enMarcha + BuscadorApps.complementos(en: guardas.lugares.complementos)).map(Self.fabricante))
        var porId: [String: [String]] = [:], deApp: Set<String> = []
        var sitios = ["Caches", "Logs", "HTTPStorages", "WebKit", "Saved Application State", "Application Scripts", "Application Support", "Preferences"]
        if conTodo { sitios.append("Containers") }
        for sitio in sitios {
            for nombre in contenido(biblioteca(sitio)) {
                guard let id = Self.identificador(nombre), !GuardasEspacio.esDeApple(id), !GuardasEspacio.esDeBrida(id), !Self.herramientas.contains(id.lowercased()),
                      !vivos.contains(Self.fabricante(id)) else { continue }
                porId[id, default: []].append(biblioteca("\(sitio)/\(nombre)"))
                if Self.rastros.contains(sitio) { deApp.insert(id) }
            }
        }
        var salida = porId.sorted { $0.key < $1.key }.compactMap { id, rutas -> HallazgoLimpieza? in
            guard deApp.contains(id), rutas.allSatisfy({ diasQuieta($0) >= Self.diasResto }), !conoce(id) else { return nil }
            return hallazgo(.restos, id, .appBorrada, rutas)
        }
        for nombre in contenido(biblioteca("LaunchAgents")) where nombre.hasSuffix(".plist") {
            let ruta = biblioteca("LaunchAgents/" + nombre)
            guard let programa = ArranquesMac.programa(ruta), programa.hasPrefix("/"), !programa.hasPrefix("/Volumes/"), Self.noEsta(programa),
                  !estaDentro(programa, de: "/private/tmp"), !estaDentro(programa, de: "/tmp") else { continue }
            if let roto = hallazgo(.restos, (nombre as NSString).deletingPathExtension, .arranqueRoto, [ruta]) { salida.append(roto) }
        }
        return salida
    }

    /// Que no se deje mirar no es que no esté.
    private static func noEsta(_ ruta: String) -> Bool {
        var info = stat()
        return lstat(ruta, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    /// Cachés de herramientas sin app, con nombre de app: ya salen en «Desarrollo».
    private static let herramientas: Set = ["org.swift.swiftpm", "org.swift.foundation"]

    // MARK: Descargas

    private func instaladores() -> [HallazgoLimpieza] {
        ["Downloads", "Desktop"].flatMap { carpeta in
            contenido(casa + "/" + carpeta).compactMap { nombre -> HallazgoLimpieza? in
                let ruta = "\(casa)/\(carpeta)/\(nombre)", clase = (nombre as NSString).pathExtension.lowercased()
                guard let identidad = IdentidadArchivo(ruta), !identidad.esEnlace, clase == "mpkg" || clase == "pkg" || !identidad.esCarpeta,
                      ["pkg", "mpkg", "iso", "xip"].contains(clase) || (clase == "dmg" && ImagenDeInstalador.es(ruta)) || (clase == "zip" && ZipConApp.lleva(ruta)) else { return nil }
                return hallazgo(.instaladores, nombre, .instalador(carpeta), [ruta])
            }
        }
    }

    // MARK: Proyectos

    private func deProyectos(_ raiz: String) -> [HallazgoLimpieza] {
        BuscadorProyectos(raiz: raiz).buscar().compactMap { artefacto in
            let proyecto = (artefacto as NSString).deletingLastPathComponent
            var suyo = hallazgo(.proyectos, (artefacto as NSString).lastPathComponent, .proyecto(proyecto), [artefacto])
            for indice in suyo?.piezas.indices ?? 0..<0 { suyo?.piezas[indice].carpeta = proyecto }
            return suyo
        }
    }

    // MARK: Ayudas

    private func biblioteca(_ relativa: String) -> String { casa + "/Library/" + relativa }

    private func contenido(_ carpeta: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: carpeta)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func hallazgo(_ clase: ClaseLimpieza, _ nombre: String, _ detalle: DetalleLimpieza, _ rutas: [String], duenas: Set<String> = []) -> HallazgoLimpieza? {
        let piezas = rutas.compactMap { PiezaEspacio($0) }.filter { !$0.identidad.esEnlace }
        guard !piezas.isEmpty else { return nil }
        return HallazgoLimpieza(clase: clase, nombre: nombre, detalle: detalle, piezas: piezas, duenas: duenas,
                                veto: duenas.isDisjoint(with: enMarcha) ? nil : .appAbierta)
    }

    /// Con todo medido, lo último que cambió a cualquier hondura: `diasQuieta` solo mira arriba, para no recorrerlo todo dos veces.
    func sigueQuieto(_ hallazgo: HallazgoLimpieza, cambio: Date?) -> Bool {
        let dias: Double? = switch hallazgo.detalle {
        case .appBorrada: Self.diasResto
        case .sesiones: Self.diasSesion
        default: nil
        }
        guard let dias else { return true }
        return cambio.map { ahora.timeIntervalSince($0) >= dias * 86_400 } ?? false
    }

    private func dias(desde ruta: String) -> Double {
        var info = stat()
        guard lstat(ruta, &info) == 0 else { return 0 }
        return ahora.timeIntervalSince1970 / 86_400 - Double(info.st_mtimespec.tv_sec) / 86_400
    }

    /// Los días que lleva quieta, mirando lo que hay en sus dos primeros niveles. Sin poder mirarlo, cero.
    private func diasQuieta(_ ruta: String) -> Double {
        guard IdentidadArchivo(ruta)?.esCarpeta == true else { return dias(desde: ruta) }
        guard let dentro = try? FileManager.default.contentsOfDirectory(atPath: ruta) else { return 0 }
        var menos = dias(desde: ruta)
        for nombre in dentro {
            let hija = ruta + "/" + nombre
            menos = min(menos, dias(desde: hija))
            for nieta in (try? FileManager.default.contentsOfDirectory(atPath: hija)) ?? [] { menos = min(menos, dias(desde: hija + "/" + nieta)) }
        }
        return menos
    }
}
