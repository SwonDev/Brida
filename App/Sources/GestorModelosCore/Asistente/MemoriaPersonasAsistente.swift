//
//  MemoriaPersonasAsistente.swift — memoria explícita y personas del Asistente
//
//  Dos colecciones pequeñas, locales y borrables:
//  - Memoria: hechos que la persona guarda con una acción explícita («Recordar» en un
//    mensaje o alta manual). Cada hecho lleva su origen (conversación, mensaje y fecha).
//    Solo viaja al sistema de un chat que haya activado la memoria.
//  - Personas: nombre, instrucciones, modelo y herramientas opcionales. Se aplican a un chat y no
//    cambian nada en los demás.
//
//  Se guarda en la carpeta de estado de Brida, o en la del almacén de la ranura o de las pruebas.
//  Lo que dejó una versión anterior en `<volumen NVMe>/AI/brida-asistente` se copia una vez. Sin
//  carpeta válida no se crea nada y la operación falla con un error accionable. El Asistente añade,
//  corrige y olvida datos en el mismo archivo, siempre con la aprobación de la persona.
//

import Foundation

// MARK: - Modelo

/// De dónde sale un hecho. Si la conversación se borra, el hecho sigue y su origen se
/// muestra como «conversación borrada» (el título queda como copia).
public struct OrigenHechoAsistente: Codable, Sendable, Equatable {
    public var conversacionID: UUID
    public var mensajeID: UUID?
    public var conversacionTitulo: String
    public var fecha: Date

    public init(conversacionID: UUID, mensajeID: UUID?, conversacionTitulo: String, fecha: Date) {
        self.conversacionID = conversacionID
        self.mensajeID = mensajeID
        self.conversacionTitulo = String(conversacionTitulo.prefix(120))
        self.fecha = fecha
    }
}

/// Hecho que la persona ha pedido recordar. Nunca se crea sin una acción del usuario.
public struct HechoAsistente: Codable, Sendable, Equatable, Identifiable {
    public static let limiteCaracteres = 500

    public var id: UUID
    public var texto: String
    /// nil cuando el hecho se escribió a mano en la memoria.
    public var origen: OrigenHechoAsistente?
    public var creado: Date
    public var editado: Date?

    public init(id: UUID = UUID(), texto: String, origen: OrigenHechoAsistente? = nil,
                creado: Date = .now, editado: Date? = nil) {
        self.id = id
        self.texto = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        self.origen = origen
        self.creado = creado
        self.editado = editado
    }

    public var esValido: Bool {
        (1...Self.limiteCaracteres).contains(texto.count) && !ControlTextoAsistente.tieneControl(texto)
    }
}

/// Persona del Asistente: cómo responde, con qué modelo y qué herramientas puede usar.
/// `herramientas` es la lista de herramientas brida_mcp que la sesión de esta persona puede
/// usar; una lista vacía deja la sesión sin herramientas. Los documentos antiguos no traen el
/// campo y se decodifican con lista vacía.
public struct PersonaAsistente: Codable, Sendable, Equatable, Identifiable {
    public static let limiteNombre = 48
    public static let limiteInstrucciones = 8_000
    /// Máximo de herramientas por persona: el catálogo canónico tiene 7; el margen cubre
    /// catálogos futuros sin admitir documentos desmedrados.
    public static let limiteHerramientas = 32
    public static let limiteNombreHerramienta = 64

    public var id: UUID
    public var nombre: String
    public var instrucciones: String
    /// nil conserva el modelo del chat.
    public var modelo: String?
    /// Herramientas brida_mcp disponibles en la sesión de esta persona. Normalizada al init:
    /// sin espacios sobrantes, sin vacíos y sin duplicados. Vacía = sin herramientas.
    public var herramientas: [String]

    public init(id: UUID = UUID(), nombre: String, instrucciones: String, modelo: String? = nil,
                herramientas: [String] = []) {
        self.id = id
        self.nombre = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        self.instrucciones = instrucciones.trimmingCharacters(in: .whitespacesAndNewlines)
        let modeloLimpio = modelo?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelo = (modeloLimpio?.isEmpty ?? true) ? nil : modeloLimpio
        self.herramientas = Self.normalizarHerramientas(herramientas)
    }

    /// Limpia espacios, quita vacíos y duplicados conservando el orden de primera aparición.
    static func normalizarHerramientas(_ herramientas: [String]) -> [String] {
        var vistos = Set<String>()
        var resultado: [String] = []
        for crudo in herramientas {
            let limpio = crudo.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !limpio.isEmpty, !vistos.contains(limpio) else { continue }
            vistos.insert(limpio)
            resultado.append(limpio)
        }
        return resultado
    }

    public var esValida: Bool {
        (1...Self.limiteNombre).contains(nombre.count)
            && instrucciones.count <= Self.limiteInstrucciones
            && !ControlTextoAsistente.tieneControl(nombre)
            && !ControlTextoAsistente.tieneControl(instrucciones)
            && herramientas.count <= Self.limiteHerramientas
            && herramientas.allSatisfy {
                !$0.isEmpty && $0.count <= Self.limiteNombreHerramienta
                    && !ControlTextoAsistente.tieneControl($0)
            }
    }

    // Decodificación compatible: los documentos antiguos no traen `herramientas`.
    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        id = try contenedor.decode(UUID.self, forKey: .id)
        nombre = try contenedor.decode(String.self, forKey: .nombre)
        instrucciones = try contenedor.decode(String.self, forKey: .instrucciones)
        modelo = try contenedor.decodeIfPresent(String.self, forKey: .modelo)
        herramientas = Self.normalizarHerramientas(
            try contenedor.decodeIfPresent([String].self, forKey: .herramientas) ?? [])
    }
}

/// Contenido completo de `memoria-personas.json`.
public struct DocumentoMemoriaPersonasAsistente: Codable, Sendable, Equatable {
    public static let limiteHechos = 1_000
    public static let limitePersonas = 100
    public static let versionFormato = 1

    public var version: Int
    public var hechos: [HechoAsistente]
    public var personas: [PersonaAsistente]

    public init(version: Int = DocumentoMemoriaPersonasAsistente.versionFormato,
                hechos: [HechoAsistente] = [], personas: [PersonaAsistente] = []) {
        self.version = version
        self.hechos = hechos
        self.personas = personas
    }

    public var esValido: Bool {
        hechos.count <= Self.limiteHechos
            && hechos.allSatisfy(\.esValido)
            && personas.count <= Self.limitePersonas
            && personas.allSatisfy(\.esValida)
            && Set(personas.map { $0.nombre.lowercased() }).count == personas.count
    }
}

/// Utilidades compartidas: textos sin caracteres de control.
enum ControlTextoAsistente {
    static func tieneControl(_ texto: String) -> Bool {
        texto.unicodeScalars.contains { scalar in
            // Permite saltos de línea y tabulador; rechaza el resto de controles.
            scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t"
        }
    }
}

// MARK: - Errores

public enum ErrorMemoriaPersonasAsistente: Error, Equatable, Sendable {
    /// No hay carpeta de datos válida (sin volumen NVMe configurado o detectado): no se crea nada.
    case volumenNoMontado
    /// Un proceso de pruebas intentó escribir fuera de su carpeta temporal: falla cerrado.
    case fueraDePruebas
    case documentoInvalido
    case hechoInvalido
    case personaInvalida
    case personaDuplicada
    case limiteAlcanzado
    case noEncontrado
    case lecturaInvalida
    /// El Asistente ha cambiado lo mismo que la persona estaba editando.
    case cambiadoPorFuera
    /// La memoria se ha borrado, pero queda alguna copia suya en el disco.
    case quedanCopias

    public var mensaje: String {
        switch self {
        case .volumenNoMontado:
            return TextosZona02e.t("asistente.memoria.error-volumen")
        case .fueraDePruebas:
            return TextosZona02e.t("asistente.memoria.error-solo-pruebas")
        case .documentoInvalido, .lecturaInvalida:
            return TextosZona02e.t("asistente.memoria.error-archivo")
        case .hechoInvalido:
            return TextosZona02e.t("asistente.memoria.error-hecho")
        case .personaInvalida:
            return TextosZona02e.t("asistente.memoria.error-persona")
        case .personaDuplicada:
            return TextosZona02e.t("asistente.memoria.error-duplicada")
        case .limiteAlcanzado:
            return TextosZona02e.t("asistente.memoria.error-limite")
        case .noEncontrado:
            return TextosZona02e.t("asistente.memoria.error-no-encontrado")
        case .cambiadoPorFuera:
            return TextosZona02e.t("edicion-compartida.aviso-uno")
        case .quedanCopias:
            return TextosZona02e.t("asistente.memoria.error-quedan-copias")
        }
    }
}

// MARK: - Repositorio

/// Lee y escribe `memoria-personas.json` en un directorio. El directorio se inyecta en las
/// pruebas; en la app lo resuelve `DirectorioMemoriaPersonasAsistente.porOmision()`.
public struct DirectorioMemoriaPersonasAsistente: Sendable {
    public static let limiteBytes = 4 * 1024 * 1024
    public static let nombreArchivo = "memoria-personas.json"

    @RutaDeBrida public var directorio: URL

    /// Comprueba un cambio sin escribirlo: lo que enseña el Asistente antes de que la persona lo apruebe.
    public let ensayo: Bool

    public init(directorio: URL, ensayo: Bool = false) {
        self.ensayo = ensayo
        _directorio = RutaDeBrida(directorio)
    }

    /// Carpeta de esta instancia: el almacén de la ranura o de las pruebas (`AlmacenBrida.base()`,
    /// siempre aislado), o `<estado>/asistente` en producción, donde `<estado>` es `rutas.estado()`.
    /// `nil` si esa carpeta no existe.
    public static func porOmision(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> DirectorioMemoriaPersonasAsistente? {
        if let texto = AlmacenBrida.valor(en: argumentos, entorno: entorno) {
            guard let almacen = AlmacenBrida.rutaValida(texto, entorno: entorno) else { return nil }
            return DirectorioMemoriaPersonasAsistente(directorio: almacen.appendingPathComponent("asistente", isDirectory: true))
        }
        let aislado = AlmacenBrida.esBundleDePruebas(identificadorBundle)
            || AlmacenBrida.esProcesoDePruebas(argumentos: argumentos, entorno: entorno)
        if aislado {
            let base = AlmacenBrida.base(argumentos: argumentos, entorno: entorno,
                                         identificadorBundle: identificadorBundle)
            return DirectorioMemoriaPersonasAsistente(directorio: base.appendingPathComponent("asistente", isDirectory: true))
        }
        guard let estado = RaizEstadoMemoria.resolver(entorno: entorno, home: home) else { return nil }
        return DirectorioMemoriaPersonasAsistente(directorio: estado.appendingPathComponent("asistente", isDirectory: true))
    }

    /// Ubicación antigua en el volumen NVMe (`<volumen>/AI/brida-asistente`). Solo sirve como
    /// origen de la migración a `<estado>/asistente`. `nil` en pruebas, con `--almacen` o sin
    /// volumen válido.
    public static func legadoNVMe(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier
    ) -> DirectorioMemoriaPersonasAsistente? {
        let aislado = AlmacenBrida.esBundleDePruebas(identificadorBundle)
            || AlmacenBrida.esProcesoDePruebas(argumentos: argumentos, entorno: entorno)
        guard !aislado, AlmacenBrida.valor(en: argumentos, entorno: entorno) == nil,
              let volumen = RaizNVMeMemoria.resolver(entorno: entorno) else { return nil }
        return DirectorioMemoriaPersonasAsistente(
            directorio: volumen.appendingPathComponent("AI/brida-asistente", isDirectory: true))
    }

    /// En un proceso de pruebas solo se escribe dentro de su carpeta temporal. Cualquier otra
    /// ruta falla cerrado antes de crear nada.
    func verificarAmbitoDePruebas() throws {
        guard AlmacenBrida.esProcesoDePruebas() else { return }
        let temporal = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let destino = directorio.resolvingSymlinksInPath().standardizedFileURL.path
        let prefijo = temporal.hasSuffix("/") ? temporal : temporal + "/"
        guard destino.hasPrefix(prefijo) else { throw ErrorMemoriaPersonasAsistente.fueraDePruebas }
    }

    public func cargar() throws -> DocumentoMemoriaPersonasAsistente {
        let url = archivo
        guard FileManager.default.fileExists(atPath: url.path) else { return DocumentoMemoriaPersonasAsistente() }
        let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard valores.isRegularFile == true, valores.isSymbolicLink != true,
              let tamano = valores.fileSize, tamano <= Self.limiteBytes else {
            throw ErrorMemoriaPersonasAsistente.lecturaInvalida
        }
        let datos = try Data(contentsOf: url)
        let documento: DocumentoMemoriaPersonasAsistente
        do { documento = try JSONDecoder().decode(DocumentoMemoriaPersonasAsistente.self, from: datos) }
        catch { throw ErrorMemoriaPersonasAsistente.lecturaInvalida }
        guard documento.esValido else { throw ErrorMemoriaPersonasAsistente.lecturaInvalida }
        return documento
    }

    /// `nil` si no hay archivo.
    public func siExiste() throws -> DocumentoMemoriaPersonasAsistente? {
        FileManager.default.fileExists(atPath: archivo.path) ? try cargar() : nil
    }

    public func guardar(_ documento: DocumentoMemoriaPersonasAsistente) throws {
        guard documento.esValido else { throw ErrorMemoriaPersonasAsistente.documentoInvalido }
        guard !ensayo else { return }
        try verificarAmbitoDePruebas()
        try prepararDirectorio()
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let datos = try codificador.encode(documento)
        guard datos.count <= Self.limiteBytes else { throw ErrorMemoriaPersonasAsistente.limiteAlcanzado }
        try datos.write(to: archivo, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }

    /// Las copias de un archivo que no se entendía. Llevan dentro los recuerdos y las personas de entonces.
    public func copiasApartadas() throws -> [URL] { try AlmacenBrida.copiasApartadas(de: archivo) }

    public func borrarCopiasApartadas() throws {
        guard !ensayo else { return }
        try verificarAmbitoDePruebas()
        for copia in try copiasApartadas() { try FileManager.default.removeItem(at: copia) }
    }

    /// Borra el archivo de memoria y personas. No toca nada más.
    public func borrarTodo() throws {
        guard !ensayo else { return }
        try verificarAmbitoDePruebas()
        if FileManager.default.fileExists(atPath: archivo.path) {
            try FileManager.default.removeItem(at: archivo)
        }
    }

    /// Migración no destructiva: copia la memoria de `antiguo` solo si aquí todavía no hay archivo.
    /// Valida el origen con `cargar()` y nunca escribe ni borra en `antiguo`. Devuelve `true` si
    /// copió algo.
    @discardableResult
    public func migrarDesde(_ antiguo: DirectorioMemoriaPersonasAsistente) throws -> Bool {
        try verificarAmbitoDePruebas()
        guard !FileManager.default.fileExists(atPath: archivo.path),
              FileManager.default.fileExists(atPath: antiguo.archivo.path) else { return false }
        try guardar(try antiguo.cargar())
        return true
    }

    public var archivo: URL { directorio.appendingPathComponent(Self.nombreArchivo) }

    private func prepararDirectorio() throws {
        if !FileManager.default.fileExists(atPath: directorio.path) {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }
}

/// Volumen de la biblioteca `AI` donde vive la memoria: la regla única de la biblioteca
/// (`rutas._detectar_nvme`), nunca un recorrido propio de `/Volumes`.
public enum RaizNVMeMemoria {
    public static func resolver(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> URL? {
        if let configurado = configurada(entorno: entorno, home: home) {
            return volumenValido(configurado) ? configurado : nil
        }
        return BibliotecaNvme.detectar(
            configURL: AlmacenamientoConfig.destinos.almacenamiento, detector: detector)
    }

    static func configurada(entorno: [String: String], home: URL) -> URL? {
        RaicesBrida.ruta(clave: "nvme", entorno: entorno, home: home)
    }

    /// Volumen válido: es un directorio con `AI/` en el mismo dispositivo, distinto del de `/`.
    static func volumenValido(_ volumen: URL) -> Bool {
        guard let dispositivoVolumen = dispositivo(volumen.path),
              let dispositivoRaiz = dispositivo("/"),
              dispositivoVolumen != dispositivoRaiz,
              let dispositivoAI = dispositivo(volumen.appendingPathComponent("AI").path),
              dispositivoAI == dispositivoVolumen
        else { return false }
        return true
    }

    private static func dispositivo(_ ruta: String) -> dev_t? {
        var info = stat()
        guard stat(ruta, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return info.st_dev
    }
}

/// Lee una ruta de `raices.json` (en `BRIDA_CONFIG_DIR` o `~/.config/brida`). Acepta `~` y exige
/// una ruta absoluta sin `..`.
enum RaicesBrida {
    static func ruta(clave: String, entorno: [String: String], home: URL) -> URL? {
        let config = entorno["BRIDA_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? home.appendingPathComponent(".config/brida").path
        let archivo = URL(fileURLWithPath: config, isDirectory: true).appendingPathComponent("raices.json")
        guard let datos = try? Data(contentsOf: archivo),
              let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let texto = objeto[clave] as? String
        else { return nil }
        let recortada = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandida: String
        if recortada == "~" {
            expandida = home.path
        } else if recortada.hasPrefix("~/") {
            expandida = home.appendingPathComponent(String(recortada.dropFirst(2))).path
        } else {
            expandida = recortada
        }
        guard expandida.hasPrefix("/"), !expandida.split(separator: "/").contains("..") else { return nil }
        return URL(fileURLWithPath: expandida, isDirectory: true).standardizedFileURL
    }
}

/// Carpeta de estado del usuario (`rutas.estado()`), la misma que usa el resto de Brida: la que declara
/// `raices.json` o, sin ella, la que ya existe. La memoria y las personas son estado, no datos pesados.
/// Si no es un directorio existente, no hay carpeta.
public enum RaizEstadoMemoria {
    public static func resolver(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let estado = RaizEstadoBrida.resolver(home: home, entorno: entorno)
        var esDirectorio: ObjCBool = false
        guard FileManager.default.fileExists(atPath: estado.path, isDirectory: &esDirectorio),
              esDirectorio.boolValue else { return nil }
        return estado
    }
}

// MARK: - Composición del sistema

/// Compone el mensaje de sistema que recibe el modelo: persona, instrucciones del chat y,
/// solo si el chat tiene la memoria activa, los hechos guardados.
public enum ComponerSistemaAsistente {
    public static let limiteTotal = 8_000
    static let encabezadoMemoria = "Datos que la persona usuaria ha pedido recordar (úsalos solo si son pertinentes):"

    public static func componer(instrucciones: String, persona: PersonaAsistente?,
                                hechos: [HechoAsistente], memoriaActiva: Bool) -> String {
        var partes: [String] = []
        if let persona, !persona.instrucciones.isEmpty { partes.append(persona.instrucciones) }
        let propias = instrucciones.trimmingCharacters(in: .whitespacesAndNewlines)
        if !propias.isEmpty { partes.append(propias) }
        if memoriaActiva, !hechos.isEmpty {
            var bloque = encabezadoMemoria
            for hecho in hechos {
                // Un dato puede venir de una respuesta que citaba una página o un documento.
                let linea = "\n- " + MarcasDeTurno.quitar(hecho.texto)
                if bloque.count + linea.count > limiteTotal { break }
                bloque += linea
            }
            if bloque != encabezadoMemoria { partes.append(bloque) }
        }
        return String(partes.joined(separator: "\n\n").prefix(limiteTotal))
    }
}
