//
//  AlmacenPerfilesHarness.swift — los perfiles de harness que ha escrito Brida
//
//  Un solo sitio para la app y la barra: qué está conectado, con qué modelo y qué ha decidido la persona.
//  Las dos escriben desde procesos distintos, así que cada cambio va dentro de un cerrojo de archivo.
//

import Foundation

public struct PlanPerfilHarness: Sendable, Equatable {
    fileprivate enum Escritura: Sendable, Equatable {
        case claves(PlanConfiguracionHarness)
        case archivo(PlanArchivoPerfil)
        /// El archivo ya está como se pide: solo queda apuntar qué ha elegido la persona.
        case eleccion
    }

    public let harnessID: String
    fileprivate let escritura: Escritura
    fileprivate let modelo: ModeloPerfilHarness
    fileprivate let api: ApiUnificadaHarness?
    fileprivate let servidor: ServidorGestor?

    public var lineasDiff: [String] {
        switch escritura {
        case let .claves(plan): plan.lineasDiff
        case let .archivo(plan): plan.lineasDiff
        case .eleccion: [Self.lineaSinCambios]
        }
    }

    static var lineaSinCambios: String {
        TextosBrida.texto("harness.diff.solo-eleccion",
                          respaldo: "El archivo ya tiene este modelo. Solo se guarda que lo has elegido tú.")
    }
}

public enum ResultadoPerfilHarness: Sendable, Equatable {
    case claves(archivo: String, respaldo: String?, rutas: Int)
    case archivo(String)
}

public struct ConexionHarness: Codable, Sendable, Equatable {
    public let modelo: ModeloPerfilHarness
    /// La hizo Brida al detectar el harness, no la persona desde la app.
    public let automatica: Bool
    /// Lo que el perfil lleva escrito de la API unificada, si la usa.
    public let api: ApiUnificadaHarness?
    /// El gestor que lleva escrito el perfil, si va directo a uno. Las conexiones anteriores no lo guardaban.
    public var servidor: ServidorGestor?
}

public struct DecisionesHarness: Codable, Sendable, Equatable {
    /// Harnesses que la persona desconectó: Brida no los vuelve a conectar por su cuenta.
    public var omitidos: Set<String> = []
    public var conexiones: [String: ConexionHarness] = [:]
    public var avisosDescartados: Set<String> = []

    public init() {}
}

public enum ErrorAlmacenPerfilesHarness: Error, Sendable, Equatable, LocalizedError {
    case ocupado

    public var errorDescription: String? {
        TextosBrida.texto("harness.almacen.ocupado",
                          respaldo: "Brida está guardando otra conexión. Inténtalo de nuevo.")
    }
}

public struct AlmacenPerfilesHarness: Sendable {
    public let hogar: URL
    private let base: URL

    /// `soporte` es la carpeta `Application Support` de esa misma carpeta personal.
    public init(hogar: URL, soporte: URL) {
        self.hogar = hogar.standardizedFileURL
        base = soporte.appending(path: "Brida/Harnesses", directoryHint: .isDirectory)
    }

    public init(hogar: URL) {
        self.init(hogar: hogar, soporte: hogar.appending(path: "Library/Application Support", directoryHint: .isDirectory))
    }

    /// Vale igual para la primera conexión y para pasar a otro modelo un harness ya conectado. Lo que Brida rehace
    /// por su cuenta va `respetandoEdiciones`: si alguien cambió una de sus claves, falla en vez de sustituirla.
    public func preparar(
        harnessID: String, perfil: PerfilConfiguracionHarness, respetandoEdiciones: Bool = false
    ) throws -> PlanPerfilHarness {
        let servidor = perfil.endpoint.flatMap { ServidorGestor.en($0, hogar: hogar) }
        let escritura: PlanPerfilHarness.Escritura
        do {
            escritura = try prepararEscritura(harnessID, perfil: perfil, respetandoEdiciones: respetandoEdiciones)
        } catch {
            let sinCambios = error as? ErrorConfiguracionArchivoPerfil == .sinCambios
                || error as? ErrorConfiguracionReversible == .noHayCambios
            let elegida = ConexionHarness(modelo: perfil.modelo, automatica: false, api: perfil.api, servidor: servidor)
            guard sinCambios, !respetandoEdiciones, let conexion = try decisiones().conexiones[harnessID],
                  conexion != elegida else { throw error }
            escritura = .eleccion
        }
        return PlanPerfilHarness(harnessID: harnessID, escritura: escritura, modelo: perfil.modelo, api: perfil.api,
                                 servidor: servidor)
    }

    private func prepararEscritura(
        _ harnessID: String, perfil: PerfilConfiguracionHarness, respetandoEdiciones: Bool
    ) throws -> PlanPerfilHarness.Escritura {
        if let contenido = perfil.contenidoArchivo {
            let diff = ["--- /dev/null", "+++ b/\(perfil.archivoRelativo)"]
                + contenido.split(separator: "\n", omittingEmptySubsequences: false).map { "+\($0)" }
            return .archivo(try archivos.preparar(
                harnessID: harnessID, archivoRelativo: perfil.archivoRelativo, contenido: contenido, lineasDiff: diff,
                carpetaPropia: perfil.carpetaPropia, respetandoEdiciones: respetandoEdiciones))
        }
        return .claves(try claves.preparar(harnessID: harnessID, archivoRelativo: perfil.archivoRelativo,
                                           campos: perfil.campos))
    }

    /// Devuelve nil si el archivo ya estaba como se pide y solo había que apuntar la elección.
    @discardableResult
    public func aplicar(_ plan: PlanPerfilHarness, automatica: Bool) throws -> ResultadoPerfilHarness? {
        try conCerrojo {
            var decisiones = try decisiones()
            let resultado: ResultadoPerfilHarness?
            switch plan.escritura {
            case let .claves(plan):
                let aplicado = try claves.aplicar(plan)
                resultado = .claves(archivo: aplicado.archivoRelativo, respaldo: aplicado.respaldoRelativo,
                                    rutas: aplicado.rutasAnadidas.count)
            case let .archivo(plan):
                resultado = .archivo(try archivos.aplicar(plan).archivoRelativo)
            case .eleccion:
                guard decisiones.conexiones[plan.harnessID] != nil else {
                    throw ErrorConfiguracionArchivoPerfil.cambioConcurrente
                }
                resultado = nil
            }
            decisiones.conexiones[plan.harnessID] = ConexionHarness(modelo: plan.modelo, automatica: automatica,
                                                                    api: plan.api, servidor: plan.servidor)
            decisiones.omitidos.remove(plan.harnessID)
            try guardar(decisiones)
            return resultado
        }
    }

    /// Retira lo que Brida escribió y recuerda que la persona no lo quiere: Brida no volverá a conectarlo sola.
    /// La decisión se guarda antes de borrar nada, para que un fallo a medias no la pierda.
    @discardableResult
    public func deshacer(harnessID: String) throws -> ResultadoPerfilHarness {
        try conCerrojo {
            let previas = try decisiones()
            var decisiones = previas
            decisiones.conexiones[harnessID] = nil
            decisiones.omitidos.insert(harnessID)
            try guardar(decisiones)
            do {
                if try archivos.tieneRegistro(harnessID: harnessID) {
                    return .archivo(try archivos.deshacer(harnessID: harnessID).archivoRelativo)
                }
                let deshecho = try claves.deshacer(harnessID: harnessID)
                return .claves(archivo: deshecho.archivoRelativo, respaldo: nil, rutas: deshecho.rutasRetiradas.count)
            } catch {
                RegistroHarnesses.intentar("recuperar la conexión que no se pudo deshacer") { try guardar(previas) }
                throw error
            }
        }
    }

    /// Termina de borrar lo que una desconexión anterior no pudo.
    public func limpiarRetiradas() throws {
        try conCerrojo { try archivos.limpiarRetiradas() }
    }

    public func estaConectado(_ harnessID: String) throws -> Bool {
        if try claves.tieneRegistro(harnessID: harnessID) { return true }
        return try archivos.tieneRegistro(harnessID: harnessID)
    }

    /// Carpeta que se borrará entera al desconectarlo; nil si el perfil solo añadió claves o un archivo.
    public func carpetaPropia(de harnessID: String) throws -> String? {
        try archivos.carpetaPropia(harnessID: harnessID)
    }

    /// El archivo de ajustes que Brida tocó al conectarlo; nil si no está conectado.
    public func archivo(de harnessID: String) throws -> String? {
        try archivos.archivoRelativo(harnessID: harnessID) ?? claves.archivoRelativo(harnessID: harnessID)
    }

    /// Un registro ilegible se trata como «sin decisiones» solo si el archivo no existe; si existe y no se
    /// entiende, el error sube: conectar a ciegas podría repetir algo que la persona quitó.
    public func decisiones() throws -> DecisionesHarness {
        guard FileManager.default.fileExists(atPath: archivoDecisiones.path) else { return DecisionesHarness() }
        return try JSONDecoder().decode(DecisionesHarness.self, from: Data(contentsOf: archivoDecisiones))
    }

    public func descartarAviso(_ clave: String) throws {
        try conCerrojo {
            var decisiones = try decisiones()
            decisiones.avisosDescartados.insert(clave)
            try guardar(decisiones)
        }
    }

    // MARK: Interno

    private var archivoDecisiones: URL { base.appending(path: "decisiones.json") }

    private var claves: ConfiguracionReversibleJSONC {
        ConfiguracionReversibleJSONC(
            directorioUsuario: hogar,
            directorioRespaldo: base.appending(path: "Backups", directoryHint: .isDirectory),
            archivoEstado: base.appending(path: "configuraciones.json")
        )
    }

    private var archivos: ConfiguracionReversibleArchivo {
        ConfiguracionReversibleArchivo(hogar: hogar, archivoEstado: base.appending(path: "perfiles-independientes.json"))
    }

    private func guardar(_ decisiones: DecisionesHarness) throws {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        try codificador.encode(decisiones).write(to: archivoDecisiones, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivoDecisiones.path)
    }

    private func conCerrojo<T>(_ trabajo: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(base.appending(path: ".cerrojo").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw ErrorAlmacenPerfilesHarness.ocupado }
        defer { close(descriptor) }
        // Cada operación dura milisegundos: esperar un poco basta y nunca deja la interfaz colgada.
        for _ in 0..<40 {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return try trabajo() }
            usleep(25_000)
        }
        throw ErrorAlmacenPerfilesHarness.ocupado
    }
}
