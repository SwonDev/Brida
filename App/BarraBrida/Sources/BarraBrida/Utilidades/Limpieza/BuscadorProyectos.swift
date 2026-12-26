//
//  BuscadorProyectos.swift — lo que un proyecto vuelve a generar solo
//
//  `node_modules`, `target`, `.build`… solo cuentan si al lado está el archivo que los genera, y si Git no guarda nada de dentro.
//  Sin poder preguntárselo a Git, no se ofrecen.
//

import Foundation

struct BuscadorProyectos: Sendable {
    let raiz: String
    var git = Self.gitInstalado
    static let hondura = 6

    /// Qué lo genera. `dudosos`: nombres que a veces son código, así que Git tiene que ignorarlos expresamente.
    private static let artefactos: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"], ".svelte-kit": ["package.json"], ".turbo": ["package.json"],
        ".parcel-cache": ["package.json"], ".angular": ["package.json"], "target": ["Cargo.toml", "pom.xml"], ".build": ["Package.swift"],
        ".venv": ["pyproject.toml", "requirements.txt", "setup.py"], "venv": ["pyproject.toml", "requirements.txt", "setup.py"],
        ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], "Pods": ["Podfile.lock"], ".dart_tool": ["pubspec.yaml"],
        "dist": ["package.json", "pyproject.toml"], "build": ["package.json", "pubspec.yaml", "build.gradle", "build.gradle.kts", "CMakeLists.txt"], "out": ["package.json"],
    ]
    private static let dudosos: Set = ["dist", "build", "out", "venv", "target"]

    /// El `git` de verdad: el de `/usr/bin` abre un aviso de macOS si faltan las herramientas.
    static let gitInstalado: String? = ["/opt/homebrew/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                                        "/Applications/Xcode.app/Contents/Developer/usr/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) }

    func buscar() -> [String] {
        var salida: [String] = []
        mirar(raiz, nivel: 0, repositorio: repositorio(de: raiz), en: &salida)
        return salida
    }

    private func mirar(_ carpeta: String, nivel: Int, repositorio: String?, en salida: inout [String]) {
        guard nivel <= Self.hondura, !Task.isCancelled, let nombres = try? FileManager.default.contentsOfDirectory(atPath: carpeta) else { return }
        let hay = Set(nombres), repositorio = hay.contains(".git") ? carpeta : repositorio
        for nombre in nombres.sorted() {
            let ruta = carpeta + "/" + nombre
            if let generan = Self.artefactos[nombre], !hay.isDisjoint(with: generan) {
                if vale(ruta, nombre: nombre, repositorio: repositorio) { salida.append(ruta) }
                continue
            }
            guard !nombre.hasPrefix("."), nombre != "node_modules", nombre != "Library", IdentidadArchivo(ruta)?.esCarpeta == true else { continue }
            mirar(ruta, nivel: nivel + 1, repositorio: repositorio, en: &salida)
        }
    }

    private func vale(_ ruta: String, nombre: String, repositorio: String?) -> Bool {
        guard IdentidadArchivo(ruta)?.esCarpeta == true, IdentidadArchivo(ruta + "/.git") == nil else { return false }
        // Claves para publicar contratos: viven en `target/deploy` y no se vuelven a generar.
        if tieneRepositorio(ruta, nombre: nombre) || (Self.deSalida.contains(nombre) && tieneTrabajo(ruta)) { return false }
        let claves = (try? FileManager.default.contentsOfDirectory(atPath: ruta + "/deploy")) ?? []
        if claves.contains(where: { $0.hasSuffix("-keypair.json") }) { return false }
        guard let repositorio else { return !Self.dudosos.contains(nombre) || (nombre == "target" && IdentidadArchivo(ruta + "/CACHEDIR.TAG") != nil) }
        guard let git else { return false }
        guard let guardados = Self.preguntar(git, ["-C", repositorio, "ls-files", "-z", "--", ruta]), guardados.codigo == 0, guardados.salida.isEmpty else { return false }
        return !Self.dudosos.contains(nombre) || Self.preguntar(git, ["-C", repositorio, "check-ignore", "-q", "--", ruta])?.codigo == 0
    }

    /// Un repositorio metido dentro (`pip install -e`, el sitio que se publica desde `build`) puede tener trabajo sin subir. Los de
    /// `.build` los descarga SwiftPM.
    private func tieneRepositorio(_ ruta: String, nombre: String) -> Bool {
        guard nombre != ".build" else { return false }
        func hay(_ carpeta: String, _ hondura: Int) -> Bool {
            guard IdentidadArchivo(carpeta)?.esCarpeta == true else { return false }
            if IdentidadArchivo(carpeta + "/.git") != nil { return true }
            return hondura > 0 && ((try? FileManager.default.contentsOfDirectory(atPath: carpeta)) ?? []).contains { hay(carpeta + "/" + $0, hondura - 1) }
        }
        return hay(ruta, 2)
    }

    /// Donde un programa deja lo que hace: también vídeos, documentos o modelos que nadie vuelve a generar solo.
    private static let deSalida: Set = ["dist", "build", "out"]
    private static let trabajo: Set = ["mp4", "mov", "mkv", "webm", "avi", "m4v", "wav", "aif", "aiff", "flac", "psd", "blend", "fcpxml", "sketch", "fig", "pdf", "docx", "xlsx", "pptx",
                                       "pages", "numbers", "key", "sqlite", "sqlite3", "gguf", "safetensors", "ckpt", "onnx", "p12", "jks", "keystore", "mobileprovision", "env"]
    private static let maximoMirado = 50_000

    private func tieneTrabajo(_ ruta: String) -> Bool {
        guard let dentro = FileManager.default.enumerator(atPath: ruta) else { return true }
        var vistos = 0
        while let nombre = dentro.nextObject() as? String {
            vistos += 1
            let archivo = (nombre as NSString).lastPathComponent
            if vistos > Self.maximoMirado || archivo.hasPrefix(".env") || Self.trabajo.contains((archivo as NSString).pathExtension.lowercased()) { return true }
        }
        return false
    }

    private func repositorio(de ruta: String) -> String? {
        var actual = ruta
        while actual != "/" {
            if IdentidadArchivo(actual + "/.git") != nil { return actual }
            actual = (actual as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Sin ganchos, sin red, sin avisos y sin escribir en el repositorio: su configuración es de quien lo hizo, y puede nombrar
    /// programas. Si algo de eso le hace falta, falla y no se ofrece nada.
    private static func preguntar(_ git: String, _ argumentos: [String]) -> (codigo: Int32, salida: Data)? {
        let proceso = Process(), tubo = Pipe()
        proceso.executableURL = URL(fileURLWithPath: git)
        proceso.arguments = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never", "-c", "core.sshCommand=/usr/bin/false",
                             "-c", "credential.helper="] + argumentos
        proceso.environment = ["GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none", "GIT_ASKPASS": "/usr/bin/false",
                               "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "HOME": NSHomeDirectory()]
        proceso.standardOutput = tubo
        proceso.standardError = FileHandle.nullDevice
        proceso.standardInput = FileHandle.nullDevice
        do { try proceso.run() } catch { return nil }
        let datos = tubo.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        return proceso.terminationReason == .exit ? (proceso.terminationStatus, datos) : nil
    }
}

/// Una imagen de disco cerrada, como las que se reparten. Una cifrada o en la que se puede escribir es donde alguien guarda sus cosas.
enum ImagenDeInstalador {
    static func es(_ ruta: String) -> Bool {
        guard let archivo = FileHandle(forReadingAtPath: ruta) else { return false }
        defer { try? archivo.close() }
        guard let largo = try? archivo.seekToEnd(), largo >= 512, (try? archivo.seek(toOffset: largo - 512)) != nil else { return false }
        return (try? archivo.read(upToCount: 4)) == Data("koly".utf8)
    }
}

/// Si un `.zip` no trae más que apps o instaladores, con sus notas. Lee solo su índice, sin abrir nada.
enum ZipConApp {
    static func lleva(_ ruta: String) -> Bool {
        guard let archivo = FileHandle(forReadingAtPath: ruta) else { return false }
        defer { try? archivo.close() }
        guard let largo = try? archivo.seekToEnd(), largo > 22 else { return false }
        let cola = min(largo, 65_557)
        guard (try? archivo.seek(toOffset: largo - cola)) != nil, let final = try? archivo.read(upToCount: Int(cola)),
              let fin = final.range(of: Data([0x50, 0x4B, 0x05, 0x06]), options: .backwards)?.lowerBound, final.endIndex - fin >= 22 else { return false }
        let indice = numero(final, fin + 12, 4), donde = numero(final, fin + 16, 4)
        guard indice > 0, indice < 8 << 20, UInt64(donde + indice) <= largo, (try? archivo.seek(toOffset: UInt64(donde))) != nil,
              let entradas = try? archivo.read(upToCount: indice) else { return false }
        var aqui = entradas.startIndex, instala = false
        while aqui + 46 <= entradas.endIndex, numero(entradas, aqui, 4) == 0x0201_4B50 {
            let nombre = numero(entradas, aqui + 28, 2), desde = aqui + 46
            guard desde + nombre <= entradas.endIndex else { return false }
            let primero = String(String(decoding: entradas[desde..<desde + nombre], as: UTF8.self).split(separator: "/").first ?? "")
            switch (primero as NSString).pathExtension.lowercased() {
            case "app", "pkg", "dmg": instala = true
            case "txt", "md", "rtf", "html", "webloc", "url": break
            // Con cualquier otra cosa al lado puede ser una copia de lo de la persona.
            default: if primero != "__MACOSX", primero != ".DS_Store" { return false }
            }
            aqui = desde + nombre + numero(entradas, aqui + 30, 2) + numero(entradas, aqui + 32, 2)
        }
        return instala
    }

    private static func numero(_ datos: Data, _ donde: Data.Index, _ bytes: Int) -> Int {
        (0..<bytes).reduce(0) { $0 | Int(datos[donde + $1]) << (8 * $1) }
    }
}
