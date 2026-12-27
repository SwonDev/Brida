//
//  ConversacionesVLM.swift — historial local, sin copias de imágenes
//
//  Cada conversación ocupa un JSON versionado. Las imágenes se representan
//  por ruta y, cuando macOS lo permite, por un bookmark de acceso al original.
//

import Foundation
import Darwin
import GestorModelosCore

enum RolConversacionVLM: String, Codable, Sendable {
    case usuario
    case modelo
}

struct ReferenciaImagenConversacionVLM: Codable, Sendable, Equatable, Identifiable {
    var id: UUID = UUID()
    let ruta: String
    let nombre: String
    let mime: String
    let bookmark: Data?

    init(id: UUID = UUID(), ruta: String, nombre: String, mime: String, bookmark: Data? = nil) {
        self.id = id
        self.ruta = ruta
        self.nombre = nombre
        self.mime = mime
        self.bookmark = bookmark
    }
}

/// Otras maneras de seguir la conversación desde un mensaje: lo que había antes de editarlo o de regenerar la respuesta. Cada
/// una es ese mensaje y todo lo que vino detrás, así que volver a ella lo devuelve entero.
struct VersionesMensajeVLM: Codable, Sendable, Equatable {
    /// Las que no se ven, en orden.
    var otras: [[MensajeConversacionVLM]]
    /// El sitio de la que se ve entre todas.
    var actual: Int

    var total: Int { otras.count + 1 }
    var seEntienden: Bool { !otras.isEmpty && (0...otras.count).contains(actual) && otras.allSatisfy { !$0.isEmpty } }
}

struct MensajeConversacionVLM: Codable, Sendable, Equatable, Identifiable {
    var id: UUID = UUID()
    let rol: RolConversacionVLM
    let texto: String
    let creado: Date
    var imagenes: [ReferenciaImagenConversacionVLM]
    let documentos: [AdjuntoDocumentoConversacionVLM]
    let razonamiento: String?
    let truncado: Bool
    /// Cifras de la respuesta del modelo; ausentes en mensajes anteriores y en los del usuario.
    let metricas: MetricasRespuestaVLM?
    /// La persona detuvo la respuesta; lo escrito hasta entonces se conserva.
    let detenido: Bool
    /// Mensaje que el chat envía al modelo sin que la persona lo haya escrito (p. ej. el reintento tras confirmar).
    /// Se guarda para que el modelo tenga el contexto, pero no se pinta en la conversación.
    let interno: Bool?
    /// En un mensaje de la persona, el texto exacto que ha aceptado mandar al buscador; nada si no se busca.
    let consultaInternet: String?
    /// En una respuesta, lo que se buscó y las páginas que se le dieron al modelo.
    let busqueda: BusquedaRespuesta?
    /// En una respuesta, las herramientas que usó el Asistente y cómo acabó cada una.
    var pasos: PasosRespuesta?
    /// Se pidió de viva voz. Una palabra se puede oír mal, así que lo delicado pide permiso también al repetirlo o tras reabrir Brida.
    let dicho: Bool?
    /// En una respuesta, el modelo que la escribió; ausente en las de antes, que solo saben el de la conversación.
    let modelo: String?
    var versiones: VersionesMensajeVLM?

    /// Falso para los mensajes internos: el hilo los omite; el modelo sí los recibe.
    var visibleEnChat: Bool { interno != true }

    init(id: UUID = UUID(), rol: RolConversacionVLM, texto: String, creado: Date = .now,
         imagenes: [ReferenciaImagenConversacionVLM] = [], documentos: [AdjuntoDocumentoConversacionVLM] = [],
         razonamiento: String? = nil, truncado: Bool = false,
         metricas: MetricasRespuestaVLM? = nil, detenido: Bool = false, interno: Bool? = nil,
         consultaInternet: String? = nil, busqueda: BusquedaRespuesta? = nil, pasos: PasosRespuesta? = nil, dicho: Bool? = nil,
         modelo: String? = nil, versiones: VersionesMensajeVLM? = nil) {
        self.id = id
        self.rol = rol
        self.texto = texto
        self.creado = creado
        self.imagenes = imagenes
        self.documentos = documentos
        self.razonamiento = razonamiento
        self.truncado = truncado
        self.metricas = metricas
        self.detenido = detenido
        self.interno = interno
        self.consultaInternet = consultaInternet
        self.busqueda = busqueda
        self.pasos = pasos
        self.dicho = dicho
        self.modelo = modelo
        self.versiones = versiones
    }

    private enum CodingKeys: String, CodingKey {
        case id, rol, texto, creado, imagenes, documentos, razonamiento, truncado, metricas, detenido, interno
        case consultaInternet, busqueda, pasos, dicho, modelo, versiones
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        rol = try c.decode(RolConversacionVLM.self, forKey: .rol)
        texto = try c.decode(String.self, forKey: .texto)
        creado = try c.decode(Date.self, forKey: .creado)
        imagenes = try c.decode([ReferenciaImagenConversacionVLM].self, forKey: .imagenes)
        documentos = (try? c.decodeIfPresent([AdjuntoDocumentoConversacionVLM].self, forKey: .documentos)) ?? []
        razonamiento = try c.decodeIfPresent(String.self, forKey: .razonamiento)
        truncado = try c.decode(Bool.self, forKey: .truncado)
        metricas = try c.decodeIfPresent(MetricasRespuestaVLM.self, forKey: .metricas)
        detenido = try c.decodeIfPresent(Bool.self, forKey: .detenido) ?? false
        interno = try c.decodeIfPresent(Bool.self, forKey: .interno)
        consultaInternet = Self.siSeEntiende { try c.decodeIfPresent(String.self, forKey: .consultaInternet) }
        busqueda = Self.siSeEntiende { try c.decodeIfPresent(BusquedaRespuesta.self, forKey: .busqueda) }
        pasos = Self.siSeEntiende { try c.decodeIfPresent(PasosRespuesta.self, forKey: .pasos) }
        // Si no se entiende, se supone que sí: solo hace preguntar de más.
        dicho = c.contains(.dicho) ? Self.siSeEntiende { try c.decodeIfPresent(Bool.self, forKey: .dicho) } ?? true : nil
        modelo = Self.siSeEntiende { try c.decodeIfPresent(String.self, forKey: .modelo) }
        versiones = Self.siSeEntiende { try c.decodeIfPresent(VersionesMensajeVLM.self, forKey: .versiones) }
            .flatMap { $0.seEntienden ? $0 : nil }
    }

    /// Unas fuentes que no se entienden no impiden abrir la conversación.
    private static func siSeEntiende<Valor>(_ leer: () throws -> Valor?) -> Valor? {
        do { return try leer() } catch { return nil }
    }
}

struct ConversacionVLM: Codable, Sendable, Equatable, Identifiable {
    static let limiteTitulo = 512
    static var etiquetaComparacion: String { TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.002") }
    var id: UUID = UUID()
    var titulo: String
    var tituloManual: Bool
    var creada: Date
    var actualizada: Date
    var modelo: String
    var razonamiento: RazonamientoVLM
    var mensajes: [MensajeConversacionVLM]
    var fijada: Bool
    /// Identidad de la carpeta local; nil conserva la bandeja «Sin carpeta».
    var carpetaID: UUID?
    /// Identificador del harness usado por última vez; nil representa el modelo directo.
    var harness: String?
    /// Etiquetas libres del historial (p. ej. «comparación»).
    var etiquetas: [String]
    /// Detalle estructurado cuando la conversación proviene de comparar respuestas lado a lado.
    var comparacion: RegistroComparacionVLM?
    var ajustesChat: AjustesConversacionChatVLM?
    var ramaDe: UUID?
    /// Persona aplicada a este chat; nil conserva las instrucciones del propio chat.
    var personaID: UUID?
    /// La memoria explícita solo viaja a los chats que la activan.
    var memoriaActiva: Bool
    /// Una herramienta o una búsqueda trajo texto que no es de la persona ni de Brida. No se deshace, y pasa a sus ramas.
    var leyoDeFuera = false
    /// Se habló de ella junto a una sección que enseña cosas de la persona, como lo guardado de X. Sigue siendo así aunque
    /// luego se abra en el Asistente.
    var vioLoPrivado = false

    init(id: UUID = UUID(), titulo: String = TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.001"), tituloManual: Bool = false,
         creada: Date = .now, actualizada: Date = .now, modelo: String,
         razonamiento: RazonamientoVLM = .off, mensajes: [MensajeConversacionVLM] = [],
         fijada: Bool = false, carpetaID: UUID? = nil, harness: String? = nil,
         etiquetas: [String] = [], comparacion: RegistroComparacionVLM? = nil,
         ajustesChat: AjustesConversacionChatVLM? = nil, ramaDe: UUID? = nil,
         personaID: UUID? = nil, memoriaActiva: Bool = false) {
        self.id = id
        self.titulo = titulo
        self.tituloManual = tituloManual
        self.creada = creada
        self.actualizada = actualizada
        self.modelo = modelo
        self.razonamiento = razonamiento
        self.mensajes = mensajes
        self.fijada = fijada
        self.carpetaID = carpetaID
        self.harness = harness
        self.etiquetas = etiquetas
        self.comparacion = comparacion
        self.ajustesChat = ajustesChat
        self.ramaDe = ramaDe
        self.personaID = personaID
        self.memoriaActiva = memoriaActiva
    }

    private enum CodingKeys: String, CodingKey {
        case id, titulo, tituloManual, creada, actualizada, modelo, razonamiento, mensajes, fijada, carpetaID, harness, etiquetas, comparacion
        case ajustesChat, ramaDe, personaID, memoriaActiva, leyoDeFuera, vioLoPrivado
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        titulo = try c.decode(String.self, forKey: .titulo)
        tituloManual = (try? c.decodeIfPresent(Bool.self, forKey: .tituloManual)) ?? false
        creada = try c.decode(Date.self, forKey: .creada)
        actualizada = try c.decode(Date.self, forKey: .actualizada)
        modelo = try c.decode(String.self, forKey: .modelo)
        razonamiento = (try? c.decodeIfPresent(RazonamientoVLM.self, forKey: .razonamiento)) ?? .off
        mensajes = try c.decode([MensajeConversacionVLM].self, forKey: .mensajes)
        // Documentos escritos antes de esta versión no tenían el campo.
        fijada = (try? c.decodeIfPresent(Bool.self, forKey: .fijada)) ?? false
        carpetaID = try c.decodeIfPresent(UUID.self, forKey: .carpetaID)
        harness = try c.decodeIfPresent(String.self, forKey: .harness)
        etiquetas = (try? c.decodeIfPresent([String].self, forKey: .etiquetas)) ?? []
        comparacion = try? c.decodeIfPresent(RegistroComparacionVLM.self, forKey: .comparacion)
        ajustesChat = try? c.decodeIfPresent(AjustesConversacionChatVLM.self, forKey: .ajustesChat)
        ramaDe = try? c.decodeIfPresent(UUID.self, forKey: .ramaDe)
        // Copias y chats anteriores no tienen estos campos: sin persona y sin memoria.
        personaID = try? c.decodeIfPresent(UUID.self, forKey: .personaID)
        memoriaActiva = (try? c.decodeIfPresent(Bool.self, forKey: .memoriaActiva)) ?? false
        leyoDeFuera = (try? c.decodeIfPresent(Bool.self, forKey: .leyoDeFuera))
            // Las de antes no lo anotaban: con herramientas o búsquedas pudo entrar.
            ?? (harness != nil || mensajes.contains { $0.busqueda != nil })
        vioLoPrivado = try c.decodeIfPresent(Bool.self, forKey: .vioLoPrivado) ?? false
    }

    mutating func alternarFijacion() {
        fijada.toggle()
    }

    func ramificar(desde mensajeID: UUID) -> ConversacionVLM? {
        guard let indice = mensajes.firstIndex(where: { $0.id == mensajeID }) else { return nil }
        var rama = self
        rama.id = UUID()
        rama.ramaDe = id
        rama.titulo = String(titulo.prefix(Self.limiteTitulo - 8)) + TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.005")
        rama.tituloManual = true
        rama.creada = .now
        rama.actualizada = .now
        // Las otras versiones se quedan en la de origen: la rama es lo que se ve.
        rama.mensajes = mensajes.prefix(through: indice).map {
            var mensaje = $0
            mensaje.versiones = nil
            return mensaje
        }
        rama.fijada = false
        return rama
    }

    // MARK: Versiones

    /// `nueva` ocupa el sitio de `anterior`, que se conserva entera como otra versión.
    static func conVersion(_ nueva: MensajeConversacionVLM, detrasDe anterior: ArraySlice<MensajeConversacionVLM>) -> MensajeConversacionVLM {
        guard !anterior.isEmpty else { return nueva }
        var nueva = nueva
        let todas = todasLasVersiones(anterior)
        nueva.versiones = VersionesMensajeVLM(otras: todas, actual: todas.count)
        return nueva
    }

    private static func todasLasVersiones(_ cola: ArraySlice<MensajeConversacionVLM>) -> [[MensajeConversacionVLM]] {
        var vista = Array(cola)
        guard let versiones = vista.first?.versiones else { return [vista] }
        vista[0].versiones = nil
        var todas = versiones.otras
        todas.insert(vista, at: versiones.actual)
        return todas
    }

    /// Deja a la vista la versión `indice` de un mensaje, con lo que venía detrás. Falso si no la hay.
    mutating func mostrarVersion(_ indice: Int, de mensajeID: UUID) -> Bool {
        guard let sitio = mensajes.firstIndex(where: { $0.id == mensajeID }), let versiones = mensajes[sitio].versiones,
              versiones.actual != indice, (0..<versiones.total).contains(indice) else { return false }
        var todas = Self.todasLasVersiones(mensajes[sitio...])
        var cola = todas.remove(at: indice)
        cola[0].versiones = VersionesMensajeVLM(otras: todas, actual: indice)
        mensajes.replaceSubrange(sitio..., with: cola)
        return true
    }

    /// Los mensajes que se ven y los de sus otras versiones.
    var mensajesConVersiones: [MensajeConversacionVLM] { Self.conVersiones(mensajes) }

    private static func conVersiones(_ mensajes: [MensajeConversacionVLM]) -> [MensajeConversacionVLM] {
        mensajes.flatMap { [$0] + conVersiones($0.versiones?.otras.flatMap(\.self) ?? []) }
    }

    mutating func actualizarTituloAutomatico(conTexto texto: String, contieneImagen: Bool,
                                              contieneDocumento: Bool = false) {
        guard !tituloManual else { return }
        let limpio = texto.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if limpio.isEmpty {
            titulo = contieneDocumento ? TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.003") : (contieneImagen ? TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.004") : TextosZona02a.t("zona02a.chatvlmconversacionesvlmswift.006"))
        } else {
            titulo = String(limpio.prefix(56))
            if limpio.count > 56 { titulo += "…" }
        }
    }

    mutating func renombrar(_ valor: String) -> Bool {
        let limpio = valor.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return false }
        titulo = String(limpio.prefix(Self.limiteTitulo))
        tituloManual = true
        return true
    }
}

/// Carpeta del historial. Su identidad no depende del nombre visible.
struct CarpetaConversacionesVLM: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var nombre: String
    let creada: Date
    var actualizada: Date

    init(id: UUID = UUID(), nombre: String, creada: Date = .now, actualizada: Date? = nil) {
        self.id = id
        self.nombre = nombre
        self.creada = creada
        self.actualizada = actualizada ?? creada
    }

    static func nombreNormalizado(_ valor: String) -> String? {
        let nombre = valor.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nombre.isEmpty, nombre.count <= 64,
              !nombre.contains("/"), !nombre.contains("\\"),
              !nombre.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return nombre
    }
}

/// La versión que declara un archivo de Brida, aunque el resto tenga una forma que esta no conoce.
struct VersionDeArchivo: Decodable {
    private let version: Int

    static func leer(_ datos: Data) -> Int? { (try? JSONDecoder().decode(Self.self, from: datos))?.version }
}

protocol RepositorioConversacionesVLM: Sendable {
    var directorioBusquedaSemantica: URL? { get }
    func cargar() throws -> [ConversacionVLM]
    func guardar(_ conversacion: ConversacionVLM) throws
    func borrar(id: UUID) throws
    func cargarCarpetas() throws -> [CarpetaConversacionesVLM]
    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws
    /// Guarda aparte lo dañado y devuelve dónde ha quedado: una conversación dañada no deja sin historial a las demás. Lo
    /// de otra versión de Brida se queda en su sitio, por si se vuelve a ella, salvo que se vaya a escribir encima
    /// (`deOtraVersion`). Si el disco no deja leer, lanza y no toca nada más.
    func apartarIlegibles(deOtraVersion: Bool) throws -> [URL]
}

enum ErrorRepositorioConversacionesVLM: Error, Equatable {
    case directorioInvalido
    case documentoInvalido
    case metadatosInvalidos
    case versionNoCompatible(Int)
    case documentoDemasiadoGrande
}

extension RepositorioConversacionesVLM {
    var directorioBusquedaSemantica: URL? { nil }

    func apartarIlegibles(deOtraVersion: Bool) throws -> [URL] { [] }

    /// Los repositorios transitorios existentes siguen representando un historial sin carpetas.
    func cargarCarpetas() throws -> [CarpetaConversacionesVLM] { [] }

    /// No se acepta guardar carpetas en un repositorio que no haya implementado su persistencia.
    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws {
        guard carpetas.isEmpty else { throw ErrorRepositorioConversacionesVLM.metadatosInvalidos }
    }
}

struct DirectorioConversacionesVLM: RepositorioConversacionesVLM {
    private struct Documento: Codable {
        let version: Int
        let conversacion: ConversacionVLM
    }

    private struct DocumentoCarpetas: Codable {
        let version: Int
        let carpetas: [CarpetaConversacionesVLM]
    }

    static let versionActual = 1
    static let limiteArchivo = 10 * 1024 * 1024
    private static let limiteMetadatos = 1024 * 1024
    private static let nombreArchivoMetadatos = ".metadatos-carpetas.json"

    @RutaDeBrida var directorio: URL
    private let fileManager: FileManager

    var directorioBusquedaSemantica: URL? { directorio }

    init(directorio: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        _directorio = RutaDeBrida(directorio ?? AlmacenBrida.base().appendingPathComponent("conversaciones", isDirectory: true))
    }

    func cargar() throws -> [ConversacionVLM] {
        OrdenConversacionesChatVLM.ordenadas(try archivosDeConversacion().map(leer))
    }

    func apartarIlegibles(deOtraVersion: Bool) throws -> [URL] {
        var copias: [URL] = []
        func apartar(_ archivo: URL, por error: ErrorRepositorioConversacionesVLM) throws {
            if case .versionNoCompatible = error, !deOtraVersion { return }
            if let copia = AlmacenBrida.apartarDanado(archivo) {
                copias.append(copia)
            } else if fileManager.fileExists(atPath: archivo.path) {   // si ya no está, lo ha apartado otra ventana
                throw error
            }
        }
        for archivo in try archivosDeConversacion() {
            do { _ = try leer(archivo) } catch let error as ErrorRepositorioConversacionesVLM {
                try apartar(archivo, por: error)
            }
        }
        do { _ = try cargarCarpetas() } catch let error as ErrorRepositorioConversacionesVLM {
            guard error != .directorioInvalido else { throw error }
            try apartar(archivoMetadatos, por: error)
        }
        return copias
    }

    private func archivosDeConversacion() throws -> [URL] {
        guard fileManager.fileExists(atPath: directorio.path) else { return [] }
        try validarDirectorio()
        return try fileManager.contentsOfDirectory(at: directorio,
                                                   includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                   options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "json" && !AlmacenBrida.esCopiaApartada($0) }
    }

    /// Una conversación. `ErrorRepositorioConversacionesVLM` es que no se entiende; otro error, que el disco no la da.
    private func leer(_ archivo: URL) throws -> ConversacionVLM {
        let valores = try archivo.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard valores.isRegularFile == true, valores.isSymbolicLink != true,
              let tamano = valores.fileSize, tamano <= Self.limiteArchivo else {
            throw ErrorRepositorioConversacionesVLM.documentoDemasiadoGrande
        }
        let datos = try Data(contentsOf: archivo, options: [.mappedIfSafe])
        guard datos.count <= Self.limiteArchivo else {
            throw ErrorRepositorioConversacionesVLM.documentoDemasiadoGrande
        }
        let documento: Documento
        do {
            documento = try Self.decodificador().decode(Documento.self, from: datos)
        } catch {
            throw Self.otraVersion(datos) ?? .documentoInvalido
        }
        guard documento.version == Self.versionActual else {
            throw ErrorRepositorioConversacionesVLM.versionNoCompatible(documento.version)
        }
        guard archivo.deletingPathExtension().lastPathComponent.lowercased()
                == documento.conversacion.id.uuidString.lowercased() else {
            throw ErrorRepositorioConversacionesVLM.documentoInvalido
        }
        return documento.conversacion
    }

    func guardar(_ conversacion: ConversacionVLM) throws {
        try prepararDirectorio()
        let documento = Documento(version: Self.versionActual, conversacion: conversacion)
        let datos = try Self.codificador().encode(documento)
        guard datos.count <= Self.limiteArchivo else {
            throw ErrorRepositorioConversacionesVLM.documentoDemasiadoGrande
        }
        let destino = archivo(id: conversacion.id)
        try datos.write(to: destino, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
    }

    func borrar(id: UUID) throws {
        try conBloqueoDeIndice {
            let destino = archivo(id: id)
            if fileManager.fileExists(atPath: destino.path) {
                let valores = try destino.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard valores.isRegularFile == true, valores.isSymbolicLink != true else {
                    throw ErrorRepositorioConversacionesVLM.documentoInvalido
                }
                try fileManager.removeItem(at: destino)
            }
            let indice = archivoIndiceBusqueda(id: id)
            if fileManager.fileExists(atPath: indice.path) {
                let valores = try indice.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard valores.isRegularFile == true || valores.isSymbolicLink == true else {
                    throw ErrorRepositorioConversacionesVLM.documentoInvalido
                }
                try fileManager.removeItem(at: indice)
            }
        }
    }

    private nonisolated final class RegistroBloqueosIndice: @unchecked Sendable {
        static let compartido = RegistroBloqueosIndice()
        private let guardia = NSLock()
        private var bloqueos: [ClaveDirectorio: NSLock] = [:]

        private struct ClaveDirectorio: Hashable {
            let dev: dev_t
            let ino: ino_t
        }

        func lock(para estado: stat) -> NSLock {
            let clave = ClaveDirectorio(dev: estado.st_dev, ino: estado.st_ino)
            guardia.lock()
            defer { guardia.unlock() }
            if let existente = bloqueos[clave] {
                return existente
            }
            let nuevo = NSLock()
            bloqueos[clave] = nuevo
            return nuevo
        }
    }

    nonisolated static func ejecutarConBloqueoDeIndiceParaPruebas<T>(en directorio: URL, _ operacion: () throws -> T) throws -> T {
        try conBloqueoDeIndice(en: directorio, operacion)
    }

    private func conBloqueoDeIndice<T>(_ operacion: () throws -> T) throws -> T {
        try Self.conBloqueoDeIndice(en: directorio, operacion)
    }

    private nonisolated static func conBloqueoDeIndice<T>(en directorio: URL, _ operacion: () throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: directorio.path) else { return try operacion() }
        let descriptorDirectorio = Darwin.open(directorio.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard descriptorDirectorio >= 0 else { throw ErrorRepositorioConversacionesVLM.directorioInvalido }
        defer { _ = Darwin.close(descriptorDirectorio) }
        var estadoDirectorio = stat()
        guard Darwin.fstat(descriptorDirectorio, &estadoDirectorio) == 0,
              (estadoDirectorio.st_mode & S_IFMT) == S_IFDIR,
              estadoDirectorio.st_uid == getuid() else {
            throw ErrorRepositorioConversacionesVLM.directorioInvalido
        }
        // `Darwin.lockf` es por proceso en POSIX/macOS; el lock intra-proceso evita que dos hilos
        // de la misma app entren a la vez o liberen el lock POSIX al cerrar su descriptor.
        let lockHilo = RegistroBloqueosIndice.compartido.lock(para: estadoDirectorio)
        lockHilo.lock()
        defer { lockHilo.unlock() }
        let descriptorBloqueo = Darwin.openat(
            descriptorDirectorio,
            ".busqueda-conversaciones.lock",
            O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptorBloqueo >= 0 else { throw ErrorRepositorioConversacionesVLM.directorioInvalido }
        defer { _ = Darwin.close(descriptorBloqueo) }
        guard Darwin.fchmod(descriptorBloqueo, mode_t(0o600)) == 0,
              Darwin.lockf(descriptorBloqueo, F_LOCK, 0) == 0 else {
            throw ErrorRepositorioConversacionesVLM.directorioInvalido
        }
        defer { _ = Darwin.lockf(descriptorBloqueo, F_ULOCK, 0) }
        return try operacion()
    }

    func cargarCarpetas() throws -> [CarpetaConversacionesVLM] {
        guard fileManager.fileExists(atPath: directorio.path) else { return [] }
        try validarDirectorio()
        let url = archivoMetadatos
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard valores.isRegularFile == true, valores.isSymbolicLink != true,
              let tamano = valores.fileSize, tamano <= Self.limiteMetadatos else {
            throw ErrorRepositorioConversacionesVLM.metadatosInvalidos
        }
        let datos = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard datos.count <= Self.limiteMetadatos else {
            throw ErrorRepositorioConversacionesVLM.metadatosInvalidos
        }
        let documento: DocumentoCarpetas
        do {
            documento = try Self.decodificador().decode(DocumentoCarpetas.self, from: datos)
        } catch {
            throw Self.otraVersion(datos) ?? .metadatosInvalidos
        }
        guard documento.version == Self.versionActual else {
            throw ErrorRepositorioConversacionesVLM.versionNoCompatible(documento.version)
        }
        guard Self.carpetasValidas(documento.carpetas) else {
            throw ErrorRepositorioConversacionesVLM.metadatosInvalidos
        }
        return documento.carpetas
    }

    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws {
        guard Self.carpetasValidas(carpetas) else {
            throw ErrorRepositorioConversacionesVLM.metadatosInvalidos
        }
        try prepararDirectorio()
        let datos = try Self.codificador().encode(DocumentoCarpetas(version: Self.versionActual, carpetas: carpetas))
        guard datos.count <= Self.limiteMetadatos else {
            throw ErrorRepositorioConversacionesVLM.documentoDemasiadoGrande
        }
        try datos.write(to: archivoMetadatos, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivoMetadatos.path)
    }

    private func archivo(id: UUID) -> URL {
        directorio.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
    }

    private func archivoIndiceBusqueda(id: UUID) -> URL {
        directorio.appendingPathComponent(".busqueda-conversaciones-\(id.uuidString.lowercased()).json")
    }

    private var archivoMetadatos: URL {
        directorio.appendingPathComponent(Self.nombreArchivoMetadatos)
    }

    private static func carpetasValidas(_ carpetas: [CarpetaConversacionesVLM]) -> Bool {
        let ids = carpetas.map(\.id)
        let nombres = carpetas.map { $0.nombre.lowercased() }
        return Set(ids).count == ids.count
            && Set(nombres).count == nombres.count
            && carpetas.allSatisfy { carpeta in
                let limpio = carpeta.nombre.trimmingCharacters(in: .whitespacesAndNewlines)
                return !limpio.isEmpty
                    && limpio == carpeta.nombre
                    && carpeta.nombre.count <= 64
                    && !carpeta.nombre.contains("/")
                    && !carpeta.nombre.contains("\\")
                    && !carpeta.nombre.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            }
    }

    private func validarDirectorio() throws {
        let valores = try directorio.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard valores.isDirectory == true, valores.isSymbolicLink != true else {
            throw ErrorRepositorioConversacionesVLM.directorioInvalido
        }
    }

    private func prepararDirectorio() throws {
        if !fileManager.fileExists(atPath: directorio.path) {
            try fileManager.createDirectory(at: directorio, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        }
        try validarDirectorio()
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
    }

    /// Lo que no se entiende porque lo escribió otra versión de Brida, que pudo cambiar la forma.
    private static func otraVersion(_ datos: Data) -> ErrorRepositorioConversacionesVLM? {
        guard let version = VersionDeArchivo.leer(datos), version != versionActual else { return nil }
        return .versionNoCompatible(version)
    }

    private static func codificador() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func decodificador() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
