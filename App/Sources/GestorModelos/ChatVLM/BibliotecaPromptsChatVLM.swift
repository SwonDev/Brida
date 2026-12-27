import Foundation
import GestorModelosCore
import Observation

nonisolated struct AjustesConversacionChatVLM: Codable, Sendable, Equatable {
    var systemPrompt: String
    var temperature: Double
    var topP: Double
    var maxTokens: Int

    static let predeterminados = AjustesConversacionChatVLM(
        systemPrompt: "", temperature: 0.7, topP: 1, maxTokens: SolicitudChatVLM.maxTokensPorDefecto
    )

    init(systemPrompt: String, temperature: Double, topP: Double, maxTokens: Int) {
        self.systemPrompt = String(systemPrompt.prefix(8_000))
        self.temperature = temperature.isFinite ? min(max(temperature, 0), 2) : 0.7
        self.topP = topP.isFinite ? min(max(topP, 0.01), 1) : 1
        self.maxTokens = min(max(maxTokens, 64), 65_536)
    }

    init(perfil: ParametrosChatPerfil?) {
        self.init(systemPrompt: perfil?.sistema ?? "", temperature: perfil?.temperatura ?? 0.7,
                  topP: perfil?.topP ?? 1, maxTokens: perfil?.maxTokens ?? SolicitudChatVLM.maxTokensPorDefecto)
    }

    var normalizados: AjustesConversacionChatVLM {
        AjustesConversacionChatVLM(systemPrompt: systemPrompt, temperature: temperature,
                                   topP: topP, maxTokens: maxTokens)
    }
}

nonisolated struct PresetChatVLM: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var nombre: String
    var instruccion: String
    var ajustes: AjustesConversacionChatVLM

    init(id: UUID = UUID(), nombre: String, instruccion: String,
         ajustes: AjustesConversacionChatVLM = .predeterminados) {
        self.id = id
        self.nombre = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        self.instruccion = instruccion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ajustes = ajustes
    }

    var esValido: Bool {
        (1...48).contains(nombre.count)
            && (1...4_000).contains(instruccion.count)
            && !nombre.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && !Self.conControles(instruccion) && !Self.conControles(ajustes.systemPrompt)
            && ajustes.systemPrompt.count <= 8_000
            && ajustes.temperature.isFinite && (0...2).contains(ajustes.temperature)
            && ajustes.topP.isFinite && (0.01...1).contains(ajustes.topP)
            && (64...65_536).contains(ajustes.maxTokens)
    }

    /// Un prompt puede tener varias líneas y sangrías; ningún otro carácter de control se vería.
    private static func conControles(_ texto: String) -> Bool {
        texto.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }
    }

    static func sugerencias(para entrada: String, biblioteca: [PresetChatVLM]) -> [PresetChatVLM] {
        guard entrada.first == "/", !entrada.contains(where: \.isWhitespace) else { return [] }
        let prefijo = String(entrada.dropFirst()).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return biblioteca.filter {
            let nombre = $0.nombre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return prefijo.isEmpty || nombre.hasPrefix(prefijo)
        }.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }
}

nonisolated protocol RepositorioBibliotecaChatVLM: Sendable {
    nonisolated func cargar() throws -> [PresetChatVLM]
    nonisolated func guardar(_ presets: [PresetChatVLM]) throws
    /// El archivo que también cambia el Asistente; `nil` si el repositorio no está en el disco.
    nonisolated var archivoCompartido: URL? { get }
}

extension RepositorioBibliotecaChatVLM {
    nonisolated var archivoCompartido: URL? { nil }
}

nonisolated struct DirectorioBibliotecaChatVLM: RepositorioBibliotecaChatVLM {
    private static let limiteBytes = 2 * 1024 * 1024
    @RutaDeBrida private var directorio: URL

    /// Comprueba un cambio sin escribirlo: lo que enseña el Asistente antes de que la persona lo apruebe.
    private let ensayo: Bool

    init(directorio: URL? = nil, ensayo: Bool = false) {
        self.ensayo = ensayo
        _directorio = RutaDeBrida(directorio ?? AlmacenBrida.base().appendingPathComponent("biblioteca-chat", isDirectory: true))
    }

    nonisolated func cargar() throws -> [PresetChatVLM] {
        if FileManager.default.fileExists(atPath: directorio.path) { try validarDirectorio() }
        let url = archivo
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard valores.isRegularFile == true, valores.isSymbolicLink != true,
              url.path == url.resolvingSymlinksInPath().path,
              let tamano = valores.fileSize, tamano <= Self.limiteBytes else {
            throw ErrorBibliotecaChatVLM.archivoInvalido
        }
        let datos = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard datos.count <= Self.limiteBytes else { throw ErrorBibliotecaChatVLM.archivoInvalido }
        let presets: [PresetChatVLM]
        do { presets = try JSONDecoder().decode([PresetChatVLM].self, from: datos) }
        catch { throw ErrorBibliotecaChatVLM.archivoInvalido }
        guard presets.count <= 200, presets.allSatisfy(\.esValido),
              Set(presets.map { $0.nombre.lowercased() }).count == presets.count else {
            throw ErrorBibliotecaChatVLM.archivoInvalido
        }
        return presets.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    nonisolated func guardar(_ presets: [PresetChatVLM]) throws {
        guard presets.count <= 200, presets.allSatisfy(\.esValido),
              Set(presets.map { $0.nombre.lowercased() }).count == presets.count else {
            throw ErrorBibliotecaChatVLM.presetInvalido
        }
        guard !ensayo else { return }
        try prepararDirectorio()
        let datos = try JSONEncoder().encode(presets)
        guard datos.count <= Self.limiteBytes else { throw ErrorBibliotecaChatVLM.archivoInvalido }
        try datos.write(to: archivo, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }

    private var archivo: URL { directorio.appendingPathComponent("prompts.json") }
    nonisolated var archivoCompartido: URL? { archivo }

    private func prepararDirectorio() throws {
        if !FileManager.default.fileExists(atPath: directorio.path) {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        }
        try validarDirectorio()
    }

    private func validarDirectorio() throws {
        let valores: URLResourceValues
        do { valores = try directorio.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) }
        catch { throw ErrorBibliotecaChatVLM.archivoInvalido }
        guard valores.isDirectory == true, valores.isSymbolicLink != true,
              directorio.path == directorio.resolvingSymlinksInPath().path else {
            throw ErrorBibliotecaChatVLM.archivoInvalido
        }
    }
}

enum ErrorBibliotecaChatVLM: Error, Equatable {
    case archivoInvalido
    case presetInvalido
}

/// Los prompts guardados. Cada cambio parte de lo que hay en el disco: el Asistente escribe el mismo archivo.
@MainActor
@Observable
final class BibliotecaPromptsChat {
    private(set) var presets: [PresetChatVLM] = []
    private(set) var error: String?
    /// El archivo existe y no se entiende: se aparta antes de escribir otro en su sitio.
    private(set) var ilegible = false
    /// Se recuerda hasta decirlo, aunque el guardado que la apartó falle.
    @ObservationIgnored private var copiaSinAnunciar: URL?
    @ObservationIgnored private let repositorio: any RepositorioBibliotecaChatVLM
    @ObservationIgnored private let compartido: ArchivoCompartido

    /// Dice dónde ha quedado un archivo que no se entendía.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void

    init(repositorio: any RepositorioBibliotecaChatVLM,
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) }) {
        self.repositorio = repositorio
        self.anunciar = anunciar
        compartido = ArchivoCompartido { repositorio.archivoCompartido }
    }

    /// La lee fuera del hilo principal: al abrir el chat, un disco lento no lo detiene.
    func cargar() async {
        let repositorio = repositorio
        do { recibir(.success(try await compartido.leer(aparte: { try repositorio.cargar() }))) } catch { recibir(.failure(error)) }
    }

    /// La lee en el acto, para cambiarla sobre lo que hay ahora.
    func recargar() {
        recibir(Result { try compartido.leer { try repositorio.cargar() } })
    }

    /// Un archivo que no se entiende no borra lo que ya se veía. Sin lista, ya hay otra más nueva.
    private func recibir(_ lectura: Result<[PresetChatVLM]?, any Error>) {
        do {
            guard let leidos = try lectura.get() else { return }
            presets = leidos
            ilegible = false
            error = nil
        } catch {
            ilegible = true
            self.error = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.017", Self.causa(error))
        }
    }

    private static func causa(_ error: any Error) -> String {
        error is ErrorBibliotecaChatVLM ? OrdenPersonal.t("ilegible") : ErrorLegible.causaEnFrase(error)
    }

    /// Guarda uno nuevo o cambia el que ya se llama así.
    @discardableResult
    func guardar(nombre: String, instruccion: String, ajustes: AjustesConversacionChatVLM) -> Bool {
        cambiar(PresetChatVLM(nombre: nombre, instruccion: instruccion, ajustes: ajustes)) { preset, presets in
            if let indice = presets.firstIndex(where: { Self.iguales($0.nombre, preset.nombre) }) {
                presets[indice] = PresetChatVLM(id: presets[indice].id, nombre: preset.nombre,
                                                instruccion: preset.instruccion, ajustes: preset.ajustes)
            } else {
                guard presets.count < 200 else { return TextosZona02a.t("chat.biblioteca.llena") }
                presets.append(preset)
            }
            return nil
        }
    }

    /// Cambia uno en su sitio, también de nombre.
    @discardableResult
    func cambiar(_ preset: PresetChatVLM) -> Bool {
        cambiar(preset) { preset, presets in
            guard let indice = presets.firstIndex(where: { $0.id == preset.id }) else {
                return OrdenPersonal.t("no-esta", preset.nombre)
            }
            guard !presets.contains(where: { $0.id != preset.id && Self.iguales($0.nombre, preset.nombre) }) else {
                return OrdenPersonal.t("ya-existe", preset.nombre)
            }
            presets[indice] = preset
            return nil
        }
    }

    private static func iguales(_ uno: String, _ otro: String) -> Bool { uno.caseInsensitiveCompare(otro) == .orderedSame }

    private func cambiar(_ preset: PresetChatVLM,
                         _ cambio: (PresetChatVLM, inout [PresetChatVLM]) -> String?) -> Bool {
        guard preset.esValido else {
            error = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.014")
            return false
        }
        return cambiar { cambio(preset, &$0) }
    }

    @discardableResult
    func borrar(_ id: UUID) -> Bool {
        cambiar { presets in
            presets.removeAll { $0.id == id }
            return nil
        }
    }

    func limpiarError() { error = nil }

    /// `cambio` devuelve por qué no se puede, si no se puede.
    private func cambiar(_ cambio: (inout [PresetChatVLM]) -> String?) -> Bool {
        compartido.editar(releer: recargar) {
            var nuevos = presets
            if let motivo = cambio(&nuevos) {
                error = motivo
                return false
            }
            do {
                if ilegible, let archivo = repositorio.archivoCompartido {
                    guard let copia = AlmacenBrida.apartarDanado(archivo) else { throw ErrorBibliotecaChatVLM.archivoInvalido }
                    copiaSinAnunciar = copia
                    ilegible = false
                }
                try repositorio.guardar(nuevos)
                presets = nuevos.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
                error = copiaSinAnunciar.map(ArchivoApartado.aviso)
                copiaSinAnunciar = nil
                if let error { anunciar(error) }
                return true
            } catch {
                self.error = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.015", Self.causa(error))
                return false
            }
        }
    }
}

enum TipoAdjuntoDocumentoChatVLM: String, Codable, Sendable {
    case texto
    case pdf
    case docx
    case imagen
}

struct AdjuntoDocumentoConversacionVLM: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    let nombre: String
    let tipo: TipoAdjuntoDocumentoChatVLM
    let contenido: String
    /// No es un archivo: es el mensaje de la persona, que no cabía en el suyo. Ausente en los adjuntos y en los de antes.
    let esMensaje: Bool?

    nonisolated init(id: UUID = UUID(), nombre: String, tipo: TipoAdjuntoDocumentoChatVLM, contenido: String, esMensaje: Bool? = nil) {
        self.id = id
        self.nombre = String(nombre.prefix(255))
        self.tipo = tipo
        self.contenido = contenido
        self.esMensaje = esMensaje
    }

    nonisolated var etiquetaTipo: String {
        switch tipo {
        case .texto: TextosZona02a.t("zona02a.chatvlmbibliotecapromptschatvlms.001")
        case .pdf: "PDF"
        case .docx: "DOCX"
        case .imagen: TextosZona02a.t("chat.documento.texto-de-imagen")
        }
    }
}

enum ErrorExtractorAdjuntoChatVLM: Error, Equatable {
    case tipoNoAdmitido
    case lectura(ErrorLecturaAdjunto)
}

/// Texto de un documento del chat. Lo lee el mismo lector que los adjuntos del Asistente, más el lector DOCX.
nonisolated enum ExtractorAdjuntoChatVLM {
    static let extensionesTexto: Set<String> = Set("""
    txt md markdown mdx csv tsv log out err trace json jsonl ndjson xml yaml yml toml ini cfg conf config env properties \
    tex bib diff patch rst adoc org html htm xhtml css scss sass less js mjs cjs jsx ts tsx swift m mm py pyi rb php rs \
    c h cc cpp cxx hpp hh cs java kt kts go sh bash zsh fish ps1 bat cmd sql graphql gql proto r lua pl pm dart scala \
    ex exs erl hrl hs lhs clj cljs cljc vue svelte astro gradle cmake mk tf hcl nim zig asm s
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    static let nombresTexto: Set<String> = [
        "makefile", "dockerfile", "readme", "license", "licence", "changelog", "authors", "notice", "copying", ".env",
    ]
    static let extensiones: Set<String> = extensionesTexto.union(["pdf", "docx"])
    static let maximoBytes = ArchivoAdjuntoChatVLM.maximoBytes

    /// Qué documento es, por extensión o por nombre sin extensión. Nil si no es un documento del chat.
    static func tipo(para origen: URL) -> TipoAdjuntoDocumentoChatVLM? {
        let ext = origen.pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if ext == "docx" { return .docx }
        if extensionesTexto.contains(ext) { return .texto }
        if ext.isEmpty, nombresTexto.contains(origen.lastPathComponent.lowercased()) { return .texto }
        return nil
    }

    @concurrent
    nonisolated static func extraer(_ origen: URL, caracteres: Int = LimitesTextoChatVLM.sinContexto)
        async throws(ErrorExtractorAdjuntoChatVLM) -> AdjuntoDocumentoConversacionVLM {
        guard let tipo = tipo(para: origen), tipo != .imagen else { throw .tipoNoAdmitido }
        var limites = LimitesLecturaAdjunto()
        limites.bytes = maximoBytes
        limites.caracteres = caracteres
        do {
            let texto: String
            if tipo == .pdf {
                texto = try LectorAdjuntosAsistente.leer(.archivo(origen), tipo: .informeCierre, limites: limites)
            } else if tipo == .docx {
                texto = try LectorDOCX.leer(.archivo(origen), limites: limites)
            } else {
                texto = try LectorAdjuntosAsistente.leer(.archivo(origen), tipo: .texto, limites: limites)
            }
            return AdjuntoDocumentoConversacionVLM(nombre: origen.lastPathComponent, tipo: tipo, contenido: texto)
        } catch { throw .lectura(error) }
    }
}
