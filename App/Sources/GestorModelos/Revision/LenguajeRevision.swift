//
//  LenguajeRevision.swift — en qué lenguaje está un archivo, por su nombre o por su primera línea
//

import Foundation

nonisolated enum LenguajeRevision: String, Sendable, Hashable, CaseIterable {
    case swift, rust, python, javascript, typescript, tsx, json, html, css, scss
    case c, cpp, go, java, kotlin, shell, yaml, toml, markdown, sql, gml
    case desconocido

    /// Lo que no se reconoce se queda sin colores. `primeraLinea` dice con qué programa se ejecuta uno sin extensión.
    static func de(ruta: String?, primeraLinea: String? = nil) -> LenguajeRevision {
        guard let ruta else { return .desconocido }
        let nombre = (ruta.split(separator: "/").last.map(String.init) ?? ruta).lowercased()
        if let conocido = nombresConocidos[nombre] { return conocido }
        if let punto = nombre.lastIndex(of: "."), let suyo = porExtension[String(nombre[nombre.index(after: punto)...])] { return suyo }
        return primeraLinea.flatMap(deEjecutable) ?? .desconocido
    }

    /// El de una valla de Markdown: ```` ```swift ````.
    static func de(valla: String) -> LenguajeRevision {
        let nombre = valla.lowercased()
        return LenguajeRevision(rawValue: nombre) ?? porExtension[nombre] ?? .desconocido
    }

    /// `#!/usr/bin/env python3` y los demás.
    private static func deEjecutable(_ linea: String) -> LenguajeRevision? {
        guard linea.hasPrefix("#!") else { return nil }
        let programas = linea.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "/" })
        for programa in programas.reversed() {
            if programa.hasPrefix("python") { return .python }
            if ["sh", "bash", "zsh", "dash", "ksh", "fish"].contains(programa) { return .shell }
            if ["node", "deno", "bun"].contains(programa) { return .javascript }
            if programa == "swift" { return .swift }
        }
        return nil
    }

    private static let nombresConocidos: [String: LenguajeRevision] = [
        "makefile": .shell, "gnumakefile": .shell, "dockerfile": .shell, "containerfile": .shell,
        ".bashrc": .shell, ".bash_profile": .shell, ".zshrc": .shell, ".zshenv": .shell, ".zprofile": .shell, ".profile": .shell,
        "cargo.lock": .toml, "package.resolved": .json, ".swift-format": .json,
    ]

    private static let porExtension: [String: LenguajeRevision] = [
        "swift": .swift,
        "rs": .rust,
        "py": .python, "pyi": .python, "pyw": .python,
        "js": .javascript, "jsx": .javascript, "mjs": .javascript, "cjs": .javascript,
        "ts": .typescript, "mts": .typescript, "cts": .typescript, "tsx": .tsx,
        "json": .json, "jsonc": .json, "json5": .json, "jsonl": .json, "webmanifest": .json, "xcstrings": .json, "yy": .json, "yyp": .json,
        "html": .html, "htm": .html, "xhtml": .html, "xml": .html, "svg": .html, "plist": .html, "entitlements": .html,
        "vue": .html, "svelte": .html,
        "css": .css, "scss": .scss, "sass": .scss, "less": .scss,
        "c": .c, "h": .c, "m": .c, "metal": .cpp, "glsl": .c, "vsh": .c, "fsh": .c, "vert": .c, "frag": .c,
        "cpp": .cpp, "cc": .cpp, "cxx": .cpp, "c++": .cpp, "hpp": .cpp, "hh": .cpp, "hxx": .cpp, "h++": .cpp, "mm": .cpp,
        "go": .go,
        "java": .java,
        "kt": .kotlin, "kts": .kotlin,
        "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "ksh": .shell, "command": .shell, "mk": .shell,
        "yaml": .yaml, "yml": .yaml,
        "toml": .toml,
        "md": .markdown, "markdown": .markdown, "mdx": .markdown,
        "sql": .sql,
        "gml": .gml,
    ]
}
