//
//  CategoriasX.swift — categorías que se llenan solas con lo guardado de X
//
//  Una categoría es un nombre y unas pistas. Se calcula al leer la lista, sin modelo ni red: vale para lo que ya
//  estaba guardado y para lo que llegue después, y una publicación puede estar en varias.
//
//  Muchos nombres son también palabras corrientes («blood», «rune»), así que una pista puede pedir compañía:
//   · `github.com/anomalyco/blood*`  un enlace que empieza así (sin asterisco, ese y lo que cuelga de él)
//   · `@usuario`                     quien la escribe
//   · `blood + anomaly`              las dos cosas, en cualquier orden
//   · `written in blood`             la frase tal cual
//
//  El servicio lee el mismo archivo con las mismas reglas (`backend/gestor_modelos/categorias_x.py`) y también lo escribe
//  cuando la persona se lo pide al Asistente: por eso el cerrojo es un archivo.
//

import Darwin
import Foundation

public struct CategoriaX: Codable, Equatable, Identifiable, Sendable {
    public static let maximoPistas = 40
    public static let maximoPista = 120
    public static let maximoNombre = 40

    public let id: UUID
    public var nombre: String
    public var pistas: [String]
    /// Identificadores de publicaciones puestas o quitadas a mano: mandan sobre las pistas.
    public var incluidas: Set<String>
    public var excluidas: Set<String>

    public init(id: UUID = UUID(), nombre: String, pistas: [String], incluidas: Set<String> = [], excluidas: Set<String> = []) {
        self.id = id
        self.nombre = nombre
        self.pistas = pistas
        self.incluidas = incluidas
        self.excluidas = excluidas
    }

    /// Lista para guardar, o `nil` si no tiene un nombre que valga. Sin pistas, la pista es su nombre.
    public var limpia: CategoriaX? {
        let nombre = TextoAjenoX.limpio(nombre)
        guard (1...Self.maximoNombre).contains(nombre.count) else { return nil }
        var copia = self
        copia.nombre = nombre
        var vistas = Set<String>()
        copia.pistas = pistas.map(TextoAjenoX.limpio)
            .filter { $0.contains { $0.isLetter || $0.isNumber } && $0.count <= Self.maximoPista && vistas.insert(TextoAjenoX.comparable($0)).inserted }
            .prefix(Self.maximoPistas).map(\.self)
        if copia.pistas.isEmpty, incluidas.isEmpty { copia.pistas = [nombre] }
        return copia
    }

    /// Cómo se enseña: las de serie, en el idioma de la app mientras nadie les cambie el nombre.
    public var titulo: String {
        guard let indice = Self.deSerie.firstIndex(where: { $0.id == id && $0.nombre == nombre }) else { return nombre }
        return TextosZona02e.t("x.categoria.serie.\(indice + 1)")
    }

    /// Con las que empieza quien no ha tocado ninguna, de lo más concreto a lo más general: una publicación se enseña en la
    /// primera que le toca. Los nombres de los proyectos de Anomaly son además palabras corrientes, y por eso piden compañía.
    public static let deSerie = [
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000001")!, nombre: "Blood", pistas: [
            "github.com/anomalyco/blood*", "written in blood", "escrito en blood", "bloodlang", "awesome-blood", "blood lang",
            "blood + anomaly", "blood + anomalyco", "blood + opencode", "blood + rune", "blood + rust", "blood + zig", "blood + compiler",
            "blood + compilador", "blood + programming", "blood + language", "blood + lenguaje", "blood + github", "用 blood", "blood + 语言"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000002")!, nombre: "Rune", pistas: [
            "github.com/anomalyco/rune*", "github.com/anomalyco/opencode-rune", "github.com/anomalyco/anomaly-rune-ui", "built with rune",
            "hecho con rune", "awesome-rune", "rune-kit", "rune + anomaly", "rune + anomalyco", "rune + opencode", "rune + blood", "rune + rust",
            "rune + gpui", "rune + native ui", "rune + framework", "rune + github", "rune + 框架"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000003")!, nombre: "Rust", pistas: [
            "rust", "rustc", "rustlang", "cargo + crate", "crates.io", "github.com/rust-lang/*", "escrito en rust",
            "written in rust", "gpui", "tokio", "tauri", "borrow checker", "用 rust"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000004")!, nombre: "Motores", pistas: [
            "mlx", "mlx-lm", "llama.cpp", "ollama", "vllm", "sglang", "lm studio", "omlx", "mtplx", "github.com/ggml-org/*",
            "github.com/ml-explore/*", "inference engine", "motor de inferencia", "speculative decoding", "kv cache", "tok/s",
            "tokens/s", "tokens per second", "quantization", "cuantización", "推理引擎", "量化"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000005")!, nombre: "Modelos", pistas: [
            "huggingface.co/*", "civitai.com/models/*", "open weights", "open-weight", "pesos abiertos", "gguf", "safetensors",
            "lora", "qwen", "gemma", "llama", "mistral", "deepseek", "glm", "kimi", "text-to-image", "text-to-video", "开源模型", "权重"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000006")!, nombre: "Desarrollo", pistas: [
            "github.com/*", "gitlab.com/*", "codeberg.org/*", "open source", "open-source", "código abierto", "typescript",
            "javascript", "python", "swift", "swiftui", "sdk", "cli", "compiler", "compilador", "framework", "coding", "programar",
            "developer tools", "开源", "编程"]),
        CategoriaX(id: UUID(uuidString: "B10D0000-0000-4000-8000-000000000007")!, nombre: "IA", pistas: [
            "ai", "ia", "llm", "llms", "agent", "agents", "agente", "agentes", "mcp", "prompt", "claude", "chatgpt", "gpt", "openai",
            "anthropic", "gemini", "codex", "machine learning", "inteligencia artificial", "artificial intelligence", "人工智能", "大模型",
            "智能体"]),
    ]
}

/// Una publicación preparada para buscar pistas en ella.
public struct BuscableX: Sendable {
    let autor: String
    let texto: String
    let direcciones: [String]
    let identificadores: Set<String>

    private static let maximoTexto = 16_000

    public init(_ elemento: ElementoX) {
        let entidades = elemento.marcador?.entidades ?? []
        let enlaces = elemento.publicaciones.flatMap(\.enlaces).filter { !$0.acortado }.map(\.url.absoluteString) + entidades.flatMap(\.urlsFuente)
        let escrito = elemento.publicaciones.map(\.texto) + [elemento.marcador?.resumen ?? ""] + entidades.map(\.nombre)
        autor = elemento.raiz.usuario.lowercased()
        direcciones = enlaces.map(Self.direccion)
        texto = TextoAjenoX.comparable(String(escrito.joined(separator: "\n").prefix(Self.maximoTexto)) + "\n" + direcciones.joined(separator: "\n"))
        identificadores = Set(elemento.publicaciones.map(\.identificador))
    }

    /// Una dirección sin lo que no la distingue.
    static func direccion(_ texto: String) -> String {
        var resto = Substring(texto.lowercased())
        for principio in ["https://", "http://", "www."] where resto.hasPrefix(principio) { resto = resto.dropFirst(principio.count) }
        while resto.hasSuffix("/") { resto = resto.dropLast() }
        return resto.hasPrefix("hf.co/") ? "huggingface.co/" + resto.dropFirst("hf.co/".count) : String(resto)
    }

    public func casa(con categoria: CategoriaX) -> Bool {
        if !identificadores.isDisjoint(with: categoria.excluidas) { return false }
        return !identificadores.isDisjoint(with: categoria.incluidas) || categoria.pistas.contains(where: lleva)
    }

    func lleva(_ pista: String) -> Bool {
        let partes = pista.components(separatedBy: " + ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !partes.isEmpty && partes.allSatisfy(llevaParte)
    }

    private func llevaParte(_ parte: String) -> Bool {
        if parte.hasPrefix("@") { return parte.dropFirst().lowercased() == autor }
        let sitio = parte.split(separator: "/", maxSplits: 1).first ?? ""
        if parte.contains("/"), !parte.contains(" "), parte.contains("://") || sitio.contains(".") {
            if parte.hasSuffix("*") {
                let principio = Self.direccion(String(parte.dropLast()))
                return direcciones.contains { $0.hasPrefix(principio) }
            }
            let principio = Self.direccion(parte)
            return direcciones.contains { una in una == principio || ["/", "?", "#"].contains { una.hasPrefix(principio + $0) } }
        }
        return Self.contiene(texto, TextoAjenoX.comparable(parte))
    }

    /// La palabra entera: «rune» no está en «prune». Solo separan las letras y cifras latinas; el chino no separa palabras.
    static func contiene(_ texto: String, _ palabra: String) -> Bool {
        let (donde, que) = (Array(texto.utf8), Array(palabra.utf8))
        guard let primera = que.first, let ultima = que.last, donde.count >= que.count else { return false }
        func letra(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) }
        for inicio in 0...(donde.count - que.count) where donde[inicio] == primera {
            let fin = inicio + que.count
            if donde[inicio..<fin].elementsEqual(que), !(letra(primera) && inicio > 0 && letra(donde[inicio - 1])),
               !(letra(ultima) && fin < donde.count && letra(donde[fin])) { return true }
        }
        return false
    }
}

/// Las categorías de la persona, en `X/categorias.json`.
public actor AlmacenCategoriasX {
    public enum Fallo: Error, Equatable, Sendable { case ilegible, otraVersion, nombreNoValido, demasiadas, ocupado }

    public static let maximas = 60
    private static let version = 1
    private struct Version: Decodable { let version: Int }
    private struct Contenido: Codable { let version: Int; let categorias: [CategoriaX] }

    private let archivo: URL

    public init(archivo: URL) { self.archivo = archivo }

    /// Sin archivo, las de serie. Uno que no se entiende no se toca.
    public func todas() throws -> [CategoriaX] {
        guard FileManager.default.fileExists(atPath: archivo.path) else { return CategoriaX.deSerie }
        do {
            let datos = try Data(contentsOf: archivo)
            guard try JSONDecoder().decode(Version.self, from: datos).version == Self.version else { throw Fallo.otraVersion }
            return try JSONDecoder().decode(Contenido.self, from: datos).categorias
        } catch let fallo as Fallo {
            throw fallo
        } catch {
            throw Fallo.ilegible
        }
    }

    /// Las que van en una copia de seguridad: `nil` si la persona no ha cambiado las de serie.
    public func paraCopia() throws -> [CategoriaX]? {
        FileManager.default.fileExists(atPath: archivo.path) ? try todas() : nil
    }

    /// Las de una copia. Al fusionar se añaden las que aquí no están, por id y por nombre; mandan las de aquí.
    public func restaurar(_ importadas: [CategoriaX], fusionar: Bool) throws {
        let importadas = importadas.compactMap(\.limpia)
        let habia = FileManager.default.fileExists(atPath: archivo.path)
        try cambiar(leyendo: fusionar) { categorias in
            guard fusionar, habia else { categorias = importadas; return }
            var ids = Set(categorias.map(\.id)), nombres = Set(categorias.map { TextoAjenoX.comparable($0.nombre) })
            for una in importadas where categorias.count < Self.maximas && !ids.contains(una.id) {
                guard nombres.insert(TextoAjenoX.comparable(una.nombre)).inserted else { continue }
                ids.insert(una.id)
                categorias.append(una)
            }
        }
    }

    /// Vuelve a las de serie.
    public func olvidar() throws {
        if FileManager.default.fileExists(atPath: archivo.path) { try FileManager.default.removeItem(at: archivo) }
    }

    public static func sonValidas(_ categorias: [CategoriaX]) -> Bool {
        categorias.count <= maximas && Set(categorias.map(\.id)).count == categorias.count
            && Set(categorias.map { TextoAjenoX.comparable($0.nombre) }).count == categorias.count
            && categorias.allSatisfy { $0.limpia != nil }
    }

    /// Crea una categoría o cambia la que tenga ese id. Dos no pueden llamarse igual.
    public func guardar(_ categoria: CategoriaX) throws {
        guard let limpia = categoria.limpia else { throw Fallo.nombreNoValido }
        try cambiar { categorias in
            let clave = TextoAjenoX.comparable(limpia.nombre)
            guard !categorias.contains(where: { $0.id != limpia.id && TextoAjenoX.comparable($0.nombre) == clave }) else { throw Fallo.nombreNoValido }
            if let indice = categorias.firstIndex(where: { $0.id == limpia.id }) {
                categorias[indice] = limpia
            } else {
                guard categorias.count < Self.maximas else { throw Fallo.demasiadas }
                categorias.append(limpia)
            }
        }
    }

    public func quitar(_ id: UUID) throws {
        try cambiar { $0.removeAll { $0.id == id } }
    }

    /// Pone o quita a mano una publicación, aunque sus pistas digan otra cosa.
    public func poner(_ publicacion: String, en id: UUID, _ dentro: Bool) throws { try poner([publicacion], en: id, dentro) }

    public func poner(_ publicaciones: [String], en id: UUID, _ dentro: Bool) throws {
        try cambiar { categorias in
            guard let indice = categorias.firstIndex(where: { $0.id == id }) else { return }
            if dentro {
                categorias[indice].excluidas.subtract(publicaciones)
                categorias[indice].incluidas.formUnion(publicaciones)
            } else {
                categorias[indice].incluidas.subtract(publicaciones)
                categorias[indice].excluidas.formUnion(publicaciones)
            }
        }
    }

    private func cambiar(leyendo: Bool = true, _ cambio: (inout [CategoriaX]) throws -> Void) throws {
        let carpeta = archivo.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let descriptor = open(carpeta.appendingPathComponent(".categorias.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        var intentos = 0
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            intentos += 1
            guard intentos < 6 else { throw Fallo.ocupado }
            usleep(50_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        var categorias = leyendo ? try todas() : []
        try cambio(&categorias)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try EscrituraAtomicaX.publicar(try codificador.encode(Contenido(version: Self.version, categorias: categorias)), en: archivo)
    }
}

// MARK: - Repositorios y enlaces

/// Un enlace de lo guardado, con las publicaciones que lo llevan.
public struct RecursoX: Equatable, Identifiable, Sendable {
    public enum Clase: String, CaseIterable, Sendable { case repositorio, modelo, articulo, video, web }

    public let clase: Clase
    public let nombre: String
    public let url: URL
    /// Lo que el propio sitio dijo de él: su licencia, si se comprobó.
    public private(set) var licencia: String?
    public private(set) var descripcion: String? = nil
    public private(set) var estrellas: Int? = nil
    public private(set) var lenguaje: String? = nil
    /// El de Descubrir, si se guardó desde ahí.
    public private(set) var hallazgo: String? = nil
    /// La última que lo guardó, delante.
    public internal(set) var publicaciones: [UUID]

    public var id: String { BuscableX.direccion(url.absoluteString) }

    /// Los recursos de esas publicaciones, los más mencionados delante. Un repositorio enlazado por dentro (un archivo,
    /// un issue) cuenta como el repositorio.
    public static func de(_ elementos: [ElementoX]) -> [RecursoX] {
        var orden: [String] = [], porId: [String: RecursoX] = [:]
        for elemento in elementos {
            let entidades = elemento.marcador?.entidades ?? []
            let enlaces = elemento.publicaciones.flatMap(\.enlaces).filter { !$0.acortado }.map(\.url)
                + entidades.flatMap(\.urlsFuente).compactMap(URL.init(string:))
            for url in enlaces {
                guard let recurso = recurso(url, entidades: entidades, de: elemento.id) else { continue }
                if porId[recurso.id] == nil {
                    orden.append(recurso.id)
                    porId[recurso.id] = recurso
                } else {
                    if porId[recurso.id]?.publicaciones.contains(elemento.id) == false { porId[recurso.id]?.publicaciones.append(elemento.id) }
                    // Una publicación pudo comprobarlo y otra no.
                    porId[recurso.id]?.completar(con: recurso)
                }
            }
        }
        return orden.compactMap { porId[$0] }.enumerated()
            .sorted { ($1.element.publicaciones.count, $0.offset) < ($0.element.publicaciones.count, $1.offset) }.map(\.element)
    }

    /// Los mismos y, detrás, lo guardado en Descubrir que no nombra ninguna publicación.
    public static func de(_ elementos: [ElementoX], y hallazgos: [DescubiertoX.Hallazgo]) -> [RecursoX] {
        var recursos = de(elementos)
        var sitio = Dictionary(recursos.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { uno, _ in uno })
        for hallazgo in hallazgos where hallazgo.guardado && hallazgo.clase != .publicacion {
            guard var suyo = recurso(hallazgo.enlace, entidades: [], de: nil) else { continue }
            suyo.hallazgo = hallazgo.id
            suyo.descripcion = hallazgo.descripcion ?? (suyo.clase == .web ? hallazgo.titulo : nil)
            (suyo.estrellas, suyo.lenguaje) = (hallazgo.datos?.estrellas, hallazgo.datos?.lenguaje)
            if let ya = sitio[suyo.id] {
                recursos[ya].completar(con: suyo)
            } else {
                sitio[suyo.id] = recursos.count
                recursos.append(suyo)
            }
        }
        return recursos
    }

    private static func recurso(_ enlace: URL, entidades: [EntidadX], de id: UUID?) -> RecursoX? {
        guard enlace.scheme?.lowercased() == "https", let sitio = enlace.host?.lowercased().replacing(/^www\./, with: ""),
              !["x.com", "twitter.com", "t.co", "pic.x.com"].contains(sitio) else { return nil }
        let referencia = ExtractoraX.referencia(enlace)
        let url = referencia?.url ?? enlace
        let partes = url.pathComponents.filter { $0 != "/" }
        let clase: Clase
        var nombre = BuscableX.direccion(url.absoluteString)
        switch sitio {
        case "github.com", "gitlab.com", "codeberg.org":
            clase = partes.count >= 2 ? .repositorio : .web
            if partes.count >= 2 { nombre = partes.prefix(2).joined(separator: "/") }
        case "huggingface.co", "hf.co", "civitai.com":
            clase = referencia.map { $0.tipo == .tecnica ? .articulo : .modelo } ?? .web
            if let referencia { nombre = sitio == "civitai.com" ? referencia.nombre : referencia.id }
        case "arxiv.org": (clase, nombre) = (.articulo, referencia?.nombre ?? nombre)
        case "youtube.com", "youtu.be", "vimeo.com": clase = .video
        default: clase = .web
        }
        let direccion = url.absoluteString.lowercased()
        let entidad = entidades.first { $0.urlsFuente.contains { $0.lowercased() == direccion } }
        let ficha = entidad?.investigacion
        return RecursoX(clase: clase, nombre: nombre, url: url, licencia: ficha?.licenciaSpdx.valor, descripcion: ficha?.descripcion,
                        estrellas: ficha?.estrellas, lenguaje: ficha?.lenguaje, publicaciones: id.map { [$0] } ?? [])
    }

    private mutating func completar(con otro: RecursoX) {
        licencia = licencia ?? otro.licencia
        hallazgo = hallazgo ?? otro.hallazgo
        descripcion = descripcion ?? otro.descripcion
        estrellas = estrellas ?? otro.estrellas
        lenguaje = lenguaje ?? otro.lenguaje
    }
}
