import CryptoKit
import Foundation

public enum ErrorConfiguracionArchivoPerfil: Error, Sendable, Equatable, LocalizedError {
    case rutaInsegura
    case enlaceSimbolico
    case archivoAjeno
    case sinCambios
    case cambioConcurrente
    case perfilModificado
    case estadoNoValido

    public var errorDescription: String? {
        switch self {
        case .rutaInsegura:
            TextosBrida.texto("harness.error.perfil.ruta-insegura",
                              respaldo: "El perfil debe permanecer en el directorio reservado de Brida.")
        case .enlaceSimbolico:
            TextosBrida.texto("harness.error.perfil.enlace-simbolico",
                              respaldo: "La ruta contiene un enlace simbólico; Brida no ha escrito en ella.")
        case .archivoAjeno:
            TextosBrida.texto("harness.error.perfil.archivo-ajeno",
                              respaldo: "El archivo reservado ya contiene datos que Brida no reconoce; se conserva intacto.")
        case .sinCambios:
            TextosBrida.texto("harness.error.perfil.sin-cambios",
                              respaldo: "El perfil ya contiene esta configuración; no hay cambios que guardar.")
        case .cambioConcurrente:
            TextosBrida.texto("harness.error.perfil.cambio-concurrente",
                              respaldo: "El perfil cambió mientras se revisaba el diff. Vuelve a prepararlo.")
        case .perfilModificado:
            TextosBrida.texto("harness.error.perfil.perfil-modificado",
                              respaldo: "El perfil se editó después de conectarlo. Brida lo conserva para no perder esos cambios.")
        case .estadoNoValido:
            TextosBrida.texto("harness.error.perfil.estado-no-valido",
                              respaldo: "El registro local de perfiles no se pudo leer; se conserva el archivo existente.")
        }
    }
}

public struct PlanArchivoPerfil: Sendable, Equatable {
    public let harnessID: String
    public let archivoRelativo: String
    public let lineasDiff: [String]
    fileprivate let contenido: Data
    fileprivate let carpetaPropia: String?
    fileprivate let cambio: Cambio?

    /// Presente si el perfil ya era de Brida y pasa a otro contenido.
    fileprivate struct Cambio: Sendable, Equatable {
        /// Huella del archivo sobre el que se preparó; nil si alguien lo había borrado.
        let huellaPrevia: String?
        /// El perfil entero tal como lo escribe Brida, sin lo que añade el harness.
        let contenidoBrida: String
    }
}

public struct ResultadoAplicacionArchivoPerfil: Sendable, Equatable {
    public let archivoRelativo: String
    public let respaldoRelativo: String?
    public let lineasDiff: [String]
}

public struct ResultadoDeshacerArchivoPerfil: Sendable, Equatable {
    public let archivoRelativo: String
    public let seRestauroOriginal: Bool
}

/// Escritor para perfiles autónomos que el harness permite cargar con una
/// opción explícita, como `aider --config` y `cn --config`. Solo acepta la
/// carpeta reservada de Brida; nunca modifica el perfil predeterminado.
///
/// Un perfil puede tener además una carpeta propia, donde el harness guarda sus
/// sesiones y a menudo también ajustes en el mismo perfil. Brida la crea y al
/// deshacer la borra entera, haya escrito lo que haya escrito el harness.
public struct ConfiguracionReversibleArchivo {
    private struct Registro: Codable, Sendable {
        let harnessID: String
        let archivoRelativo: String
        let respaldoRelativo: String?
        let hashAplicado: String
        let habiaArchivo: Bool
        /// Ausente en los registros de perfiles sin carpeta propia.
        let carpetaPropia: String?
        /// Lo que escribió Brida, para saber después qué claves son suyas. Solo con carpeta propia.
        let contenidoBrida: String?
    }

    private struct Estado: Codable, Sendable {
        var registros: [String: Registro] = [:]
    }

    private let hogar: URL
    private let archivoEstado: URL
    private let manager = FileManager.default

    public init(hogar: URL, archivoEstado: URL) {
        self.hogar = hogar.standardizedFileURL
        self.archivoEstado = archivoEstado.standardizedFileURL
    }

    public func preparar(
        harnessID: String,
        archivoRelativo: String,
        contenido: String,
        lineasDiff: [String],
        carpetaPropia: String? = nil,
        respetandoEdiciones: Bool = true
    ) throws -> PlanArchivoPerfil {
        try validarID(harnessID)
        let destino = try urlSegura(archivoRelativo)
        try rechazarEnlaces(hasta: destino)
        let estado = try cargarEstado()
        if estado.registros[harnessID] != nil {
            return try prepararCambio(harnessID, archivoRelativo: archivoRelativo, contenido: contenido,
                                      respetandoEdiciones: respetandoEdiciones, en: estado)
        }
        if let carpetaPropia {
            let carpeta = try urlSegura(carpetaPropia)
            guard archivoRelativo.hasPrefix(carpetaPropia + "/") else {
                throw ErrorConfiguracionArchivoPerfil.rutaInsegura
            }
            // Una carpeta con contenido no la creó esta conexión: borrarla después se llevaría datos ajenos.
            if !manager.fileExists(atPath: destino.path), try tieneContenido(carpeta) {
                throw ErrorConfiguracionArchivoPerfil.archivoAjeno
            }
        }
        let existe = manager.fileExists(atPath: destino.path)
        let datosPropuestos = Data(contenido.utf8)
        if existe {
            let original = try Data(contentsOf: destino)
            if original == datosPropuestos { throw ErrorConfiguracionArchivoPerfil.sinCambios }
            throw ErrorConfiguracionArchivoPerfil.archivoAjeno
        }
        return PlanArchivoPerfil(harnessID: harnessID, archivoRelativo: archivoRelativo,
                                 lineasDiff: lineasDiff, contenido: datosPropuestos,
                                 carpetaPropia: carpetaPropia, cambio: nil)
    }

    public func tieneRegistro(harnessID: String) throws -> Bool {
        try cargarEstado().registros[harnessID] != nil
    }

    public func carpetaPropia(harnessID: String) throws -> String? {
        try cargarEstado().registros[harnessID]?.carpetaPropia
    }

    public func archivoRelativo(harnessID: String) throws -> String? {
        try cargarEstado().registros[harnessID]?.archivoRelativo
    }

    public func aplicar(_ plan: PlanArchivoPerfil) throws -> ResultadoAplicacionArchivoPerfil {
        try validarID(plan.harnessID)
        if let cambio = plan.cambio { return try aplicarCambio(plan, cambio) }
        let destino = try urlSegura(plan.archivoRelativo)
        try rechazarEnlaces(hasta: destino)
        guard !manager.fileExists(atPath: destino.path) else { throw ErrorConfiguracionArchivoPerfil.cambioConcurrente }
        if let carpeta = plan.carpetaPropia, try tieneContenido(urlSegura(carpeta)) {
            throw ErrorConfiguracionArchivoPerfil.cambioConcurrente
        }

        var estado = try cargarEstado()
        let respaldoRelativo: String? = nil
        do {
            try manager.createDirectory(at: destino.deletingLastPathComponent(),
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try plan.contenido.write(to: destino, options: .atomic)
            try manager.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: destino.path)
            estado.registros[plan.harnessID] = Registro(
                harnessID: plan.harnessID,
                archivoRelativo: plan.archivoRelativo,
                respaldoRelativo: respaldoRelativo,
                hashAplicado: Self.hash(plan.contenido),
                habiaArchivo: false,
                carpetaPropia: plan.carpetaPropia,
                contenidoBrida: plan.carpetaPropia.map { _ in String(decoding: plan.contenido, as: UTF8.self) }
            )
            try guardarEstado(estado)
        } catch {
            RegistroHarnesses.intentar("retirar un perfil a medio escribir") {
                try manager.removeItem(at: plan.carpetaPropia.map(urlSegura) ?? destino)
            }
            throw error
        }
        return ResultadoAplicacionArchivoPerfil(archivoRelativo: plan.archivoRelativo,
                                                 respaldoRelativo: respaldoRelativo,
                                                 lineasDiff: plan.lineasDiff)
    }

    public func deshacer(harnessID: String) throws -> ResultadoDeshacerArchivoPerfil {
        var estado = try cargarEstado()
        let (registro, destino) = try registroPropio(harnessID, en: estado)
        guard !registro.habiaArchivo, registro.respaldoRelativo == nil else {
            throw ErrorConfiguracionArchivoPerfil.estadoNoValido
        }
        if let carpetaPropia = registro.carpetaPropia {
            try retirarCarpeta(carpetaPropia, de: harnessID, estado: &estado)
            return ResultadoDeshacerArchivoPerfil(archivoRelativo: registro.archivoRelativo,
                                                   seRestauroOriginal: false)
        }
        let actual = try contenidoSinEditar(registro, en: destino)
        try manager.removeItem(at: destino)
        estado.registros.removeValue(forKey: harnessID)
        do {
            try guardarEstado(estado)
        } catch {
            RegistroHarnesses.intentar("reponer el perfil") { try actual.write(to: destino, options: .atomic) }
            PermisosBrida.restringir(destino, a: 0o600, motivo: "reversión del perfil de archivo completo")
            throw error
        }
        return ResultadoDeshacerArchivoPerfil(archivoRelativo: registro.archivoRelativo,
                                               seRestauroOriginal: registro.habiaArchivo)
    }

    /// Un perfil que Brida ya escribió pasa a otro contenido, por ejemplo con otro modelo. En una carpeta propia
    /// solo se tocan las claves de Brida, porque el harness guarda ahí también las suyas.
    private func prepararCambio(
        _ harnessID: String, archivoRelativo: String, contenido: String, respetandoEdiciones: Bool, en estado: Estado
    ) throws -> PlanArchivoPerfil {
        let (registro, destino) = try registroPropio(harnessID, en: estado)
        guard registro.archivoRelativo == archivoRelativo else { throw ErrorConfiguracionArchivoPerfil.estadoNoValido }
        let actual: Data?
        let propuesto: String
        if let anterior = registro.contenidoBrida {
            actual = try leer(destino)
            propuesto = try actual.map {
                try FusionadorPerfil.cambiar(String(decoding: $0, as: UTF8.self), de: anterior, a: contenido,
                                             archivo: archivoRelativo, respetandoEdiciones: respetandoEdiciones)
            } ?? contenido
        } else {
            actual = try contenidoSinEditar(registro, en: destino)
            propuesto = contenido
        }
        // El harness puede tener ya lo que se pide, por ejemplo si la persona cambió el modelo desde él: entonces
        // hay que apuntar igualmente que ahora esas claves son de Brida.
        guard Data(propuesto.utf8) != actual || registro.contenidoBrida.map({ $0 != contenido }) == true else {
            throw ErrorConfiguracionArchivoPerfil.sinCambios
        }
        let antes = String(decoding: actual ?? Data(), as: UTF8.self).components(separatedBy: "\n")
        let cambios = propuesto.components(separatedBy: "\n").difference(from: antes)
        let retiradas = cambios.removals.map { cambio in
            if case let .remove(_, linea, _) = cambio { "-\(linea)" } else { "" }
        }
        let nuevas = cambios.insertions.map { cambio in
            if case let .insert(_, linea, _) = cambio { "+\(linea)" } else { "" }
        }
        return PlanArchivoPerfil(
            harnessID: harnessID, archivoRelativo: archivoRelativo,
            lineasDiff: cambios.isEmpty ? [PlanPerfilHarness.lineaSinCambios]
                : ["--- a/\(archivoRelativo)", "+++ b/\(archivoRelativo)"] + retiradas + nuevas,
            contenido: Data(propuesto.utf8), carpetaPropia: registro.carpetaPropia,
            cambio: .init(huellaPrevia: actual.map(Self.hash), contenidoBrida: contenido)
        )
    }

    /// Reescribe solo el archivo: la carpeta propia, con las conversaciones, se conserva.
    private func aplicarCambio(
        _ plan: PlanArchivoPerfil, _ cambio: PlanArchivoPerfil.Cambio
    ) throws -> ResultadoAplicacionArchivoPerfil {
        var estado = try cargarEstado()
        let (registro, destino) = try registroPropio(plan.harnessID, en: estado)
        let actual = try leer(destino)
        guard actual.map(Self.hash) == cambio.huellaPrevia, registro.archivoRelativo == plan.archivoRelativo else {
            throw ErrorConfiguracionArchivoPerfil.cambioConcurrente
        }
        estado.registros[plan.harnessID] = Registro(
            harnessID: plan.harnessID, archivoRelativo: plan.archivoRelativo,
            respaldoRelativo: registro.respaldoRelativo, hashAplicado: Self.hash(plan.contenido),
            habiaArchivo: registro.habiaArchivo, carpetaPropia: registro.carpetaPropia,
            contenidoBrida: registro.carpetaPropia.map { _ in cambio.contenidoBrida }
        )
        do {
            try manager.createDirectory(at: destino.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try plan.contenido.write(to: destino, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destino.path)
            try guardarEstado(estado)
        } catch {
            if let actual {
                RegistroHarnesses.intentar("reponer el perfil") { try actual.write(to: destino, options: .atomic) }
                PermisosBrida.restringir(destino, a: 0o600, motivo: "cambio del perfil de archivo completo")
            } else {
                RegistroHarnesses.intentar("retirar un perfil a medio escribir") { try manager.removeItem(at: destino) }
            }
            throw error
        }
        return ResultadoAplicacionArchivoPerfil(archivoRelativo: plan.archivoRelativo, respaldoRelativo: nil,
                                                 lineasDiff: plan.lineasDiff)
    }

    private func registroPropio(_ harnessID: String, en estado: Estado) throws -> (Registro, URL) {
        try validarID(harnessID)
        guard let registro = estado.registros[harnessID] else {
            throw ErrorConfiguracionArchivoPerfil.estadoNoValido
        }
        let destino = try urlSegura(registro.archivoRelativo)
        try rechazarEnlaces(hasta: destino)
        return (registro, destino)
    }

    private func leer(_ destino: URL) throws -> Data? {
        manager.fileExists(atPath: destino.path) ? try Data(contentsOf: destino) : nil
    }

    /// Para un archivo suelto, que solo edita la persona: si ya no es el que dejó Brida, no se toca.
    private func contenidoSinEditar(_ registro: Registro, en destino: URL) throws -> Data {
        guard let actual = try leer(destino), Self.hash(actual) == registro.hashAplicado else {
            throw ErrorConfiguracionArchivoPerfil.perfilModificado
        }
        return actual
    }

    /// Borra lo que quedó de desconexiones que no se pudieron terminar.
    public func limpiarRetiradas() throws {
        let raiz = hogar.appending(path: ".config/brida/harnesses", directoryHint: .isDirectory)
        try rechazarEnlaces(hasta: raiz)
        guard manager.fileExists(atPath: raiz.path) else { return }
        for nombre in try manager.contentsOfDirectory(atPath: raiz.path) where nombre.hasPrefix(Self.prefijoRetirada)
            && UUID(uuidString: String(nombre.dropFirst(Self.prefijoRetirada.count))) != nil {
            borrar(raiz.appending(path: nombre, directoryHint: .isDirectory))
        }
    }

    private static let prefijoRetirada = ".retirada-"

    /// Aparta la carpeta con un cambio de nombre antes de borrarla: si el registro no se puede guardar vuelve a
    /// su sitio completa, y el harness nunca ve una carpeta a medio borrar.
    private func retirarCarpeta(_ relativa: String, de harnessID: String, estado: inout Estado) throws {
        let carpeta = try urlSegura(relativa)
        try rechazarEnlaces(hasta: carpeta)
        let existe = manager.fileExists(atPath: carpeta.path)
        let apartada = carpeta.deletingLastPathComponent()
            .appending(path: Self.prefijoRetirada + UUID().uuidString, directoryHint: .isDirectory)
        if existe { try manager.moveItem(at: carpeta, to: apartada) }
        estado.registros.removeValue(forKey: harnessID)
        do {
            try guardarEstado(estado)
        } catch {
            if existe { try manager.moveItem(at: apartada, to: carpeta) }
            throw error
        }
        if existe { borrar(apartada) }
    }

    /// Un harness puede dejar carpetas de solo lectura o elementos bloqueados, como la caché de módulos de Go: se
    /// les quita la protección y se repite. Lo que aun así no se pueda borrar lo retira `limpiarRetiradas`.
    private func borrar(_ apartada: URL) {
        do {
            try manager.removeItem(at: apartada)
        } catch {
            desproteger(apartada.path)
            RegistroHarnesses.intentar("borrar una carpeta desconectada") { try manager.removeItem(at: apartada) }
        }
    }

    /// Sin seguir enlaces simbólicos: pueden llevar a carpetas de la persona.
    private func desproteger(_ ruta: String) {
        var datos = stat()
        guard lstat(ruta, &datos) == 0 else { return }
        lchflags(ruta, 0)
        guard datos.st_mode & S_IFMT == S_IFDIR else { return }
        fchmodat(AT_FDCWD, ruta, 0o700, AT_SYMLINK_NOFOLLOW)
        for hijo in (try? manager.contentsOfDirectory(atPath: ruta)) ?? [] { desproteger(ruta + "/" + hijo) }
    }

    private func tieneContenido(_ carpeta: URL) throws -> Bool {
        guard manager.fileExists(atPath: carpeta.path) else { return false }
        return try !manager.contentsOfDirectory(atPath: carpeta.path).isEmpty
    }

    private func urlSegura(_ relativo: String) throws -> URL {
        guard relativo.hasPrefix(".config/brida/harnesses/"),
              !relativo.contains("\\"), !relativo.contains("\0") else {
            throw ErrorConfiguracionArchivoPerfil.rutaInsegura
        }
        let componentes = relativo.split(separator: "/")
        guard componentes.count >= 4,
              componentes.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ErrorConfiguracionArchivoPerfil.rutaInsegura
        }
        return hogar.appending(path: relativo).standardizedFileURL
    }

    private func validarDentroDelHogar(_ url: URL) throws {
        let prefijo = hogar.path.hasSuffix("/") ? hogar.path : hogar.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(prefijo) else {
            throw ErrorConfiguracionArchivoPerfil.rutaInsegura
        }
    }

    private func rechazarEnlaces(hasta url: URL) throws {
        try validarDentroDelHogar(url)
        var actual = hogar
        let componentes = url.pathComponents.dropFirst(hogar.pathComponents.count)
        for componente in componentes {
            actual.append(path: componente)
            if let valores = try? actual.resourceValues(forKeys: [.isSymbolicLinkKey]),
               valores.isSymbolicLink == true {
                throw ErrorConfiguracionArchivoPerfil.enlaceSimbolico
            }
        }
    }

    private func crearDirectorioPrivado(_ url: URL) throws {
        try validarDentroDelHogar(url)
        try rechazarEnlaces(hasta: url)
        try manager.createDirectory(at: url, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
    }

    private func cargarEstado() throws -> Estado {
        do {
            guard manager.fileExists(atPath: archivoEstado.path) else { return Estado() }
            try validarDentroDelHogar(archivoEstado)
            try rechazarEnlaces(hasta: archivoEstado)
            return try JSONDecoder().decode(Estado.self, from: Data(contentsOf: archivoEstado))
        } catch let error as ErrorConfiguracionArchivoPerfil { throw error }
        catch { throw ErrorConfiguracionArchivoPerfil.estadoNoValido }
    }

    private func guardarEstado(_ estado: Estado) throws {
        try crearDirectorioPrivado(archivoEstado.deletingLastPathComponent())
        let datos = try JSONEncoder().encode(estado)
        try datos.write(to: archivoEstado, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivoEstado.path)
    }

    private func validarID(_ id: String) throws {
        guard !id.isEmpty, id.count <= 64,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw ErrorConfiguracionArchivoPerfil.rutaInsegura
        }
    }

    private static func hash(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }
}
