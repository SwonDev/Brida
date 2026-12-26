// Provisionamiento privado del firmador que usa el backend para sus acciones automáticas.

import CryptoKit
import Darwin
import Foundation
import GestorModelosCore

nonisolated protocol FirmadorRegistroOperador: Sendable {
    func firmarRegistroOperador(huella: String) async throws -> DatosFirmaBrida
}

nonisolated struct EstadoRegistroOperador: Sendable, Equatable {
    let operador: EstadoOperadorFirmaBrida
    let bridaRegistrada: Bool
    let huellaBrida: String?
}

nonisolated protocol ClienteRegistroOperador: Sendable {
    func estadoRegistroOperador() async throws -> EstadoRegistroOperador
    func registrarOperadorProvision(clavePublica: String, firma: DatosFirmaBrida?) async throws
        -> EstadoOperadorFirmaBrida
}

extension BackendCliente: ClienteRegistroOperador {
    func estadoRegistroOperador() async throws -> EstadoRegistroOperador {
        let estado = try await estadoFirma()
        if case let .fallo(codigo, mensaje) = estado.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        guard let operador = estado.operador else {
            throw ErrorProvisionOperador.estadoAusente
        }
        return EstadoRegistroOperador(operador: operador,
                                      bridaRegistrada: estado.registrada,
                                      huellaBrida: estado.huellaClave)
    }

    func registrarOperadorProvision(clavePublica: String, firma: DatosFirmaBrida?) async throws
        -> EstadoOperadorFirmaBrida {
        let respuesta = try await registrarOperador(clavePublica: clavePublica, firma: firma)
        if case let .fallo(codigo, mensaje) = respuesta.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return respuesta.operador
    }
}

nonisolated struct ClavePublicaOperadorProvision: Sendable, Equatable {
    let der: Data
    let base64: String
    let huella: String

    init(der: Data) throws {
        _ = try P256.Signing.PublicKey(derRepresentation: der)
        let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        self.der = der
        base64 = der.base64EncodedString()
        huella = "sha256:\(digest.prefix(32))"
    }
}

nonisolated struct ManifestoGestorOperador: Codable, Sendable, Equatable {
    let versionDeclarada: String
    let huellaFuente: String
    let huellaBinario: String
    let arquitectura: String

    enum CodingKeys: String, CodingKey {
        case versionDeclarada = "version_declarada"
        case huellaFuente = "huella_fuente"
        case huellaBinario = "huella_binario"
        case arquitectura
    }
}

nonisolated struct ManifestoPaqueteGestorOperador: Codable, Sendable, Equatable {
    let versionDeclarada: String
    let huellaFuente: String
    let arquitectura: String

    enum CodingKeys: String, CodingKey {
        case versionDeclarada = "version_declarada"
        case huellaFuente = "huella_fuente"
        case arquitectura
    }
}

enum ResultadoProvisionGestorOperador: Sendable, Equatable {
    case listo(EstadoOperadorFirmaBrida)
    case pendienteBrida
    case revocada(EstadoOperadorFirmaBrida)
    case fallo(String)
    case reintentoAplazado(String)
}

enum PasoProvisionGestorOperador: Sendable {
    case binarioPromovido
    case manifiestoPromovido
}

enum ErrorProvisionOperador: LocalizedError {
    case paqueteIncompleto
    case firmaInvalida
    case appAjena
    case manifiestoInvalido
    case clavePublicaInvalida
    case estadoAusente
    case firmaBridaNoDisponible
    case altaNoConfirmada
    case llaveroNoDisponible
    case procesoNoValido
    case procesoAgotado
    case directorioInseguro
    case destinoNoRegular
    case archivoDemasiadoGrande
    case escritura(String)

    var errorDescription: String? {
        switch self {
        case .paqueteIncompleto:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.001")
        case .firmaInvalida:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.002")
        case .appAjena:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.031")
        case .manifiestoInvalido:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.003")
        case .clavePublicaInvalida:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.004")
        case .estadoAusente:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.005")
        case .firmaBridaNoDisponible:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.006")
        case .altaNoConfirmada:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.007")
        case .llaveroNoDisponible:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.008")
        case .procesoNoValido:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.009")
        case .procesoAgotado:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.010")
        case .directorioInseguro:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.011")
        case .destinoNoRegular:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.012")
        case .archivoDemasiadoGrande:
            return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.013")
        case .escritura(let mensaje):
            return mensaje
        }
    }
}

private enum ArchivoAnterior {
    case ausente
    case regular(Data, mode_t)
    case enlace(String)
}

/// Instala el helper solo desde el bundle firmado y registra únicamente la clave que él publica.
/// El actor serializa las llamadas de arranque y del botón de salud.
actor ProvisionadorGestorOperador {
    typealias EjecutarClave = @Sendable (URL, URL) async throws -> ClavePublicaOperadorProvision
    typealias VerificarFirma = @Sendable (URL) -> Bool
    typealias ValidarPaquete = @Sendable (URL) -> Bool
    typealias InyectarFallo = @Sendable (PasoProvisionGestorOperador) throws -> Void

    static let compartido = ProvisionadorGestorOperador()
    private static let versionEsperada = "1"
    private static let maximoArchivo = 128 * 1024 * 1024

    private let carpetaPersonal: URL
    private let bundle: URL
    private let ejecutarClave: EjecutarClave?
    private let verificarFirma: VerificarFirma
    private let validarPaquete: ValidarPaquete
    private let puntosControlProceso: ProcesoFirmadorOperador.PuntosControl
    private let inyectarFallo: InyectarFallo
    private let ahora: @Sendable () -> Date
    private var ultimoFallo: Date?
    private var ultimoMensaje: String?

    init(carpetaPersonal: URL? = nil, bundle: URL? = nil,
         ejecutarClave: EjecutarClave? = nil,
         verificarFirma: @escaping VerificarFirma = { ProcesoFirmadorOperador.verificarFirmaSistema($0) },
         validarPaquete: @escaping ValidarPaquete = { ProcesoFirmadorOperador.validarAppPropia($0) },
         puntosControlProceso: ProcesoFirmadorOperador.PuntosControl = .init(),
         inyectarFallo: @escaping InyectarFallo = { _ in },
         ahora: @escaping @Sendable () -> Date = { Date() }) {
        self.carpetaPersonal = carpetaPersonal
            ?? URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
        self.bundle = bundle ?? Bundle.main.bundleURL
        self.ejecutarClave = ejecutarClave
        self.verificarFirma = verificarFirma
        self.validarPaquete = validarPaquete
        self.puntosControlProceso = puntosControlProceso
        self.inyectarFallo = inyectarFallo
        self.ahora = ahora
    }

    func comprobar(cliente: any ClienteRegistroOperador,
                   firmador: any FirmadorConfirmacionesBrida) async -> ResultadoProvisionGestorOperador {
        if let ultimoFallo, ahora().timeIntervalSince(ultimoFallo) < 30 {
            return .reintentoAplazado(ultimoMensaje ?? ErrorProvisionOperador.llaveroNoDisponible.localizedDescription)
        }

        do {
            let fuente = try leerPaqueteFirmado()
            _ = try instalarSiHaceFalta(fuente)

            var clave = try await consultarClave(rutaFirmador)
            let remoto = try await cliente.estadoRegistroOperador()
            // La consulta de reconocimiento exige el cdhash del archivo instalado y no avala nada.
            // Así una recompilación de la misma fuente no fuerza reinstalación ni cambia la clave.
            // Si no coincide, la segunda consulta exige el cdhash del binario sellado en el paquete.
            if remoto.operador.registrada, remoto.operador.huellaClave == clave.huella {
                ultimoFallo = nil
                ultimoMensaje = nil
                return .listo(remoto.operador)
            }
            if !remoto.operador.registrada, remoto.operador.revocadaEl != nil {
                // Una revocación explícita desde Privacidad es una decisión del usuario. La salud repara
                // el archivo, pero nunca reactiva por su cuenta una clave que se revocó deliberadamente.
                ultimoFallo = nil
                ultimoMensaje = nil
                return .revocada(remoto.operador)
            }

            // La clave que puede registrarse o avalarse procede de un proceso cuyo cdhash coincide
            // con el ejecutable del paquete, comprobado mientras el hijo sigue suspendido.
            _ = try instalarSiHaceFalta(fuente, exigirIdentico: true)
            clave = try await consultarClave(rutaFirmador, cdhashPaquete: fuente.cdhash)
            if remoto.operador.registrada, remoto.operador.huellaClave == clave.huella {
                ultimoFallo = nil
                ultimoMensaje = nil
                return .listo(remoto.operador)
            }

            var firma: DatosFirmaBrida?
            if remoto.operador.registradaAlgunaVez {
                guard remoto.bridaRegistrada else {
                    return .pendienteBrida
                }
                guard let claveBrida = try await firmador.claveLocal(),
                      claveBrida.huella == remoto.huellaBrida,
                      let firmadorRegistro = firmador as? any FirmadorRegistroOperador else {
                    throw ErrorProvisionOperador.firmaBridaNoDisponible
                }
                firma = try await firmadorRegistro.firmarRegistroOperador(huella: clave.huella)
            }

            let registrado = try await cliente.registrarOperadorProvision(clavePublica: clave.base64, firma: firma)
            guard registrado.registrada, registrado.huellaClave == clave.huella else {
                throw ErrorProvisionOperador.altaNoConfirmada
            }
            ultimoFallo = nil
            ultimoMensaje = nil
            return .listo(registrado)
        } catch {
            let mensaje = Self.mensajeVisible(error)
            ultimoFallo = ahora()
            ultimoMensaje = mensaje
            return .fallo(mensaje)
        }
    }

    private var rutaFirmador: URL {
        carpetaPersonal.appendingPathComponent(".local/libexec/gestor-modelos/gestor-operador")
    }

    private func consultarClave(_ binario: URL, cdhashPaquete: Data? = nil) async throws
        -> ClavePublicaOperadorProvision {
        if let ejecutarClave { return try await ejecutarClave(binario, carpetaPersonal) }
        guard let cdhash = cdhashPaquete ?? ProcesoFirmadorOperador.cdhashFirmado(binario) else {
            throw ErrorProvisionOperador.firmaInvalida
        }
        return try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: binario, casa: carpetaPersonal, cdhashEsperado: cdhash,
            puntosControl: puntosControlProceso
        )
    }

    private var rutaManifiestoInstalado: URL {
        rutaFirmador.deletingLastPathComponent().appendingPathComponent("gestor-operador.manifest.json")
    }

    private func leerPaqueteFirmado() throws ->
        (binario: Data, manifiesto: ManifestoGestorOperador, cdhash: Data?) {
        guard validarPaquete(bundle) else { throw ErrorProvisionOperador.appAjena }
        let helpers = bundle.appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
        let origen = helpers.appendingPathComponent("gestor-operador")
        let recursos = bundle.appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        let manifiestoURL = recursos.appendingPathComponent("gestor-operador.manifest.json")
        guard Self.esArchivoRegularEjecutable(origen),
              let manifiestoDatos = try Self.leerArchivoRegular(manifiestoURL) else {
            throw ErrorProvisionOperador.paqueteIncompleto
        }
        let paquete: ManifestoPaqueteGestorOperador
        do {
            paquete = try JSONDecoder().decode(ManifestoPaqueteGestorOperador.self, from: manifiestoDatos)
        } catch {
            throw ErrorProvisionOperador.manifiestoInvalido
        }
        guard Self.manifiestoPaqueteValido(paquete) else { throw ErrorProvisionOperador.manifiestoInvalido }
        let binario = try Self.leerBytes(origen)
        guard !binario.isEmpty else { throw ErrorProvisionOperador.paqueteIncompleto }
        guard verificarFirma(origen) else { throw ErrorProvisionOperador.firmaInvalida }
        let cdhash: Data?
        if ejecutarClave == nil {
            guard let firmado = ProcesoFirmadorOperador.cdhashFirmado(origen) else {
                throw ErrorProvisionOperador.firmaInvalida
            }
            cdhash = firmado
        } else {
            cdhash = nil
        }
        let instalado = ManifestoGestorOperador(versionDeclarada: paquete.versionDeclarada,
                                                huellaFuente: paquete.huellaFuente,
                                                huellaBinario: Self.sha256(binario),
                                                arquitectura: paquete.arquitectura)
        return (binario, instalado, cdhash)
    }

    private func instalarSiHaceFalta(
        _ fuente: (binario: Data, manifiesto: ManifestoGestorOperador, cdhash: Data?),
        exigirIdentico: Bool = false
    ) throws -> Bool {
        try asegurarDirectoriosPrivados()
        if try !exigirIdentico && instaladoValidoYEquivalente(a: fuente.manifiesto) { return false }

        let anteriorBinario = try capturar(rutaFirmador)
        let anteriorManifiesto = try capturar(rutaManifiestoInstalado)
        let temporalBinario = try escribirTemporal(fuente.binario, permisos: 0o700)
        defer {
            Self.retiraTemporal(temporalBinario)
        }
        let temporalManifiesto = try escribirTemporal(try JSONEncoder.brida.encode(fuente.manifiesto), permisos: 0o600)
        defer { Self.retiraTemporal(temporalManifiesto) }

        guard verificarFirma(temporalBinario) else { throw ErrorProvisionOperador.firmaInvalida }
        var binarioPromovido = false
        var manifiestoPromovido = false
        do {
            try Self.renombrar(temporalBinario, a: rutaFirmador)
            binarioPromovido = true
            try inyectarFallo(.binarioPromovido)
            try Self.renombrar(temporalManifiesto, a: rutaManifiestoInstalado)
            manifiestoPromovido = true
            try inyectarFallo(.manifiestoPromovido)
            guard try instaladoValidoYEquivalente(a: fuente.manifiesto) else {
                throw ErrorProvisionOperador.manifiestoInvalido
            }
            try Self.sincronizarDirectorio(rutaFirmador.deletingLastPathComponent())
            return true
        } catch {
            do {
                if manifiestoPromovido { try restaurar(anteriorManifiesto, en: rutaManifiestoInstalado) }
                if binarioPromovido { try restaurar(anteriorBinario, en: rutaFirmador) }
                try Self.sincronizarDirectorio(rutaFirmador.deletingLastPathComponent())
            } catch {
                throw ErrorProvisionOperador.escritura(
                    TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.014")
                )
            }
            throw error
        }
    }

    private func instaladoValidoYEquivalente(a esperado: ManifestoGestorOperador) throws -> Bool {
        guard Self.esArchivoRegularEjecutable(rutaFirmador),
              let datosManifesto = Self.leerInstalado(rutaManifiestoInstalado) else { return false }
        let instalado: ManifestoGestorOperador
        do {
            instalado = try JSONDecoder().decode(ManifestoGestorOperador.self, from: datosManifesto)
        } catch {
            return false
        }
        guard Self.manifiestoValido(instalado),
              instalado.versionDeclarada == esperado.versionDeclarada,
              instalado.huellaFuente == esperado.huellaFuente else { return false }
        guard let binario = Self.leerInstalado(rutaFirmador),
              Self.sha256(binario) == instalado.huellaBinario else { return false }
        return verificarFirma(rutaFirmador)
    }

    private func asegurarDirectoriosPrivados() throws {
        guard Self.esDirectorioPropio(carpetaPersonal, exigirSinEscrituraCompartida: true) else {
            throw ErrorProvisionOperador.directorioInseguro
        }
        let directorios = [
            carpetaPersonal.appendingPathComponent(".local", isDirectory: true),
            carpetaPersonal.appendingPathComponent(".local/libexec", isDirectory: true),
            rutaFirmador.deletingLastPathComponent(),
        ]
        for directorio in directorios {
            var estado = stat()
            if lstat(directorio.path, &estado) == 0 {
                guard (estado.st_mode & S_IFMT) == S_IFDIR,
                      estado.st_uid == getuid(), (estado.st_mode & 0o022) == 0 else {
                    throw ErrorProvisionOperador.directorioInseguro
                }
            } else if errno == ENOENT {
                guard mkdir(directorio.path, 0o700) == 0 else {
                    throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.015"))
                }
                guard chmod(directorio.path, 0o700) == 0 else {
                    throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.016"))
                }
            } else {
                throw ErrorProvisionOperador.directorioInseguro
            }
        }
        guard chmod(rutaFirmador.deletingLastPathComponent().path, 0o700) == 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.017"))
        }
    }

    private func escribirTemporal(_ datos: Data, permisos: mode_t) throws -> URL {
        let directorio = rutaFirmador.deletingLastPathComponent()
        let ruta = directorio.appendingPathComponent(".gestor-operador.\(UUID().uuidString).tmp")
        let descriptor = open(ruta.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, permisos)
        guard descriptor >= 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.018"))
        }
        var conservar = false
        defer {
            if !conservar {
                _ = Darwin.close(descriptor)
                Self.retiraTemporal(ruta)
            }
        }
        var fallo: Error?
        datos.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var escrito = 0
            while escrito < bytes.count {
                let resultado = Darwin.write(descriptor, base.advanced(by: escrito), bytes.count - escrito)
                if resultado < 0 {
                    if errno == EINTR { continue }
                    fallo = ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.019"))
                    return
                }
                escrito += resultado
            }
        }
        if let fallo { throw fallo }
        guard fchmod(descriptor, permisos) == 0, fsync(descriptor) == 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.020"))
        }
        conservar = true
        _ = Darwin.close(descriptor)
        return ruta
    }

    private func capturar(_ ruta: URL) throws -> ArchivoAnterior {
        var estado = stat()
        guard lstat(ruta.path, &estado) == 0 else {
            if errno == ENOENT { return .ausente }
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.021"))
        }
        switch estado.st_mode & S_IFMT {
        case S_IFREG:
            // Un archivo ilegible o desmedido no sirve como copia anterior: se sustituye y, si la
            // instalación falla, no hay nada útil que reponer.
            guard let datos = Self.leerInstalado(ruta) else { return .ausente }
            return .regular(datos, estado.st_mode & 0o777)
        case S_IFLNK:
            return .enlace(try Self.leerDestinoEnlace(ruta))
        default:
            throw ErrorProvisionOperador.destinoNoRegular
        }
    }

    private func restaurar(_ anterior: ArchivoAnterior, en ruta: URL) throws {
        switch anterior {
        case .ausente:
            var estado = stat()
            if lstat(ruta.path, &estado) == 0 {
                guard (estado.st_mode & S_IFMT) != S_IFDIR else { throw ErrorProvisionOperador.destinoNoRegular }
                guard unlink(ruta.path) == 0 else {
                    throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.022"))
                }
            } else if errno != ENOENT {
                throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.023"))
            }
        case .regular(let datos, let permisos):
            let temporal = try escribirTemporal(datos, permisos: permisos)
            defer { Self.retiraTemporal(temporal) }
            try Self.renombrar(temporal, a: ruta)
        case .enlace(let destino):
            let temporal = ruta.deletingLastPathComponent()
                .appendingPathComponent(".gestor-operador.\(UUID().uuidString).tmp")
            guard symlink(destino, temporal.path) == 0 else {
                throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.024"))
            }
            defer { Self.retiraTemporal(temporal) }
            try Self.renombrar(temporal, a: ruta)
        }
    }

    private static func leerArchivoRegular(_ ruta: URL) throws -> Data? {
        var estado = stat()
        guard lstat(ruta.path, &estado) == 0,
              (estado.st_mode & S_IFMT) == S_IFREG,
              estado.st_size >= 0, estado.st_size <= maximoArchivo else { return nil }
        do {
            return try Data(contentsOf: ruta)
        } catch {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.025"))
        }
    }

    /// Lee un archivo ya instalado; `nil` si falta, no es regular, es desmedido o no se puede leer. Todo eso se repara.
    private static func leerInstalado(_ ruta: URL) -> Data? {
        do {
            return try leerArchivoRegular(ruta)
        } catch {
            return nil
        }
    }

    private static func leerBytes(_ ruta: URL) throws -> Data {
        guard let datos = try leerArchivoRegular(ruta) else { throw ErrorProvisionOperador.paqueteIncompleto }
        return datos
    }

    private static func esArchivoRegularEjecutable(_ ruta: URL) -> Bool {
        var estado = stat()
        return lstat(ruta.path, &estado) == 0
            && (estado.st_mode & S_IFMT) == S_IFREG
            && (estado.st_mode & 0o111) != 0
            && estado.st_size >= 0
            && estado.st_size <= maximoArchivo
    }

    private static func esDirectorioPropio(_ ruta: URL, exigirSinEscrituraCompartida: Bool) -> Bool {
        var estado = stat()
        guard lstat(ruta.path, &estado) == 0,
              (estado.st_mode & S_IFMT) == S_IFDIR,
              estado.st_uid == getuid() else { return false }
        return !exigirSinEscrituraCompartida || (estado.st_mode & 0o022) == 0
    }

    private static func manifiestoValido(_ manifiesto: ManifestoGestorOperador) -> Bool {
        manifiesto.versionDeclarada == versionEsperada
            && manifiesto.arquitectura == "arm64"
            && esHash(manifiesto.huellaFuente)
            && esHash(manifiesto.huellaBinario)
    }

    private static func manifiestoPaqueteValido(_ manifiesto: ManifestoPaqueteGestorOperador) -> Bool {
        manifiesto.versionDeclarada == versionEsperada
            && manifiesto.arquitectura == "arm64"
            && esHash(manifiesto.huellaFuente)
    }

    private static func esHash(_ valor: String) -> Bool {
        valor.utf8.count == 64 && valor.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func sha256(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }

    private static func renombrar(_ origen: URL, a destino: URL) throws {
        guard Darwin.rename(origen.path, destino.path) == 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.026"))
        }
    }

    private static func sincronizarDirectorio(_ directorio: URL) throws {
        let descriptor = open(directorio.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.027"))
        }
        defer { _ = Darwin.close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.028"))
        }
    }

    private static func leerDestinoEnlace(_ ruta: URL) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let cantidad = buffer.withUnsafeMutableBufferPointer { puntero in
            readlink(ruta.path, puntero.baseAddress, puntero.count)
        }
        guard cantidad >= 0 else {
            throw ErrorProvisionOperador.escritura(TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.029"))
        }
        return String(decoding: buffer.prefix(cantidad).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func retiraTemporal(_ ruta: URL) {
        var estado = stat()
        guard lstat(ruta.path, &estado) == 0 else { return }
        do {
            try FileManager.default.removeItem(at: ruta)
        } catch {
            NSLog("Brida no pudo retirar un temporal privado del firmador.")
        }
    }

    private static func mensajeVisible(_ error: Error) -> String {
        if let provision = error as? ErrorProvisionOperador {
            return provision.localizedDescription
        }
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return mensaje
        }
        return TextosZona02b.texto("zona02b.provisionadorgestoroperadorswift.030")
    }

}

nonisolated extension JSONEncoder {
    static var brida: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
