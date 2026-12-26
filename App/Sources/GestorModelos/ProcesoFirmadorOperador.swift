import Darwin
import Foundation
import Security

/// Ejecuta el helper solo después de comprobar la imagen que cargó el núcleo.
nonisolated enum ProcesoFirmadorOperador {
    struct PuntosControl: Sendable {
        let antesDeLanzar: (@Sendable () throws -> Void)?
        let despuesDeCrearTuberias: (@Sendable ([Int32]) throws -> Void)?
        let despuesDeLanzarSuspendido: (@Sendable (pid_t?) throws -> Void)?
        /// Registra el instante en que `waitpid` recoge al helper.
        let alRecogerHelper: (@Sendable (UInt64) -> Void)?

        init(antesDeLanzar: (@Sendable () throws -> Void)? = nil,
             despuesDeCrearTuberias: (@Sendable ([Int32]) throws -> Void)? = nil,
             despuesDeLanzarSuspendido: (@Sendable (pid_t?) throws -> Void)? = nil,
             alRecogerHelper: (@Sendable (UInt64) -> Void)? = nil) {
            self.antesDeLanzar = antesDeLanzar
            self.despuesDeCrearTuberias = despuesDeCrearTuberias
            self.despuesDeLanzarSuspendido = despuesDeLanzarSuspendido
            self.alRecogerHelper = alRecogerHelper
        }
    }

    private struct Resultado {
        let codigo: Int32
        let salida: Data
    }

    private static let maximoSalida = 64 * 1024
    private static let plazoNanosegundos: UInt64 = 10_000_000_000
    private static let flagsSelloApp = SecCSFlags(
        rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
    )
    private static let flagsCodigo = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
    private static let flagsInformacionFirma = SecCSFlags(rawValue: kSecCSSigningInformation)

    static func ejecutarClaveSistema(binario: URL, casa: URL, cdhashEsperado: Data,
                                     puntosControl: PuntosControl = .init()) async throws
        -> ClavePublicaOperadorProvision {
        let proceso = try await Task.detached(priority: .utility) {
            try ejecutar(binario: binario, argumentos: ["clave"], casa: casa,
                         cdhashEsperado: cdhashEsperado, puntosControl: puntosControl)
        }.value
        let objeto: [String: Any]
        do {
            guard let decodificado = try JSONSerialization.jsonObject(with: proceso.salida) as? [String: Any] else {
                throw ErrorProvisionOperador.procesoNoValido
            }
            objeto = decodificado
        } catch let error as ErrorProvisionOperador {
            throw error
        } catch {
            throw ErrorProvisionOperador.procesoNoValido
        }
        if proceso.codigo != 0 {
            if let mensaje = objeto["error"] as? String,
               mensaje.localizedCaseInsensitiveContains("llavero") {
                throw ErrorProvisionOperador.llaveroNoDisponible
            }
            throw ErrorProvisionOperador.clavePublicaInvalida
        }
        guard let base64 = objeto["clave_publica"] as? String,
              let der = Data(base64Encoded: base64) else {
            throw ErrorProvisionOperador.clavePublicaInvalida
        }
        do {
            return try ClavePublicaOperadorProvision(der: der)
        } catch {
            throw ErrorProvisionOperador.clavePublicaInvalida
        }
    }

    /// La app está entera y es la misma que ejecuta este proceso, no solo una app con el sello en orden.
    /// `enDisco` es de dónde sale el requisito; sin él, el archivo del que arrancó este proceso.
    static func validarAppPropia(_ bundle: URL, enDisco: URL? = nil) -> Bool {
        guard let requisito = requisitoDelProceso(enDisco: enDisco.flatMap(codigoEstatico)) else { return false }
        return validarApp(bundle, requisito: requisito)
    }

    static func validarApp(_ bundle: URL, requisito: SecRequirement) -> Bool {
        guard let codigo = codigoEstatico(en: bundle) else { return false }
        return SecStaticCodeCheckValidity(codigo, flagsSelloApp, requisito) == errSecSuccess
    }

    static func requisitoDesignado(de ruta: URL) -> SecRequirement? {
        codigoEstatico(en: ruta).flatMap(requisitoDesignado)
    }

    /// Requisito designado de este proceso. Se lee del archivo en disco, que pudo sustituirse con la app
    /// abierta: por eso se exige que también lo cumpla la imagen que cargó el núcleo.
    private static func requisitoDelProceso(enDisco: SecStaticCode?) -> SecRequirement? {
        var proceso: SecCode?
        var estatico: SecStaticCode?
        guard SecCodeCopySelf([], &proceso) == errSecSuccess, let proceso,
              SecCodeCopyStaticCode(proceso, [], &estatico) == errSecSuccess, let estatico,
              let requisito = requisitoDesignado(enDisco ?? estatico),
              SecCodeCheckValidity(proceso, [], requisito) == errSecSuccess else { return nil }
        return requisito
    }

    private static func requisitoDesignado(_ codigo: SecStaticCode) -> SecRequirement? {
        var requisito: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(codigo, [], &requisito) == errSecSuccess else { return nil }
        return requisito
    }

    static func verificarFirmaSistema(_ ruta: URL) -> Bool {
        guard let codigo = codigoEstatico(en: ruta) else { return false }
        return SecStaticCodeCheckValidity(codigo, flagsCodigo, nil)
            == errSecSuccess
    }

    static func cdhashFirmado(_ ruta: URL) -> Data? {
        guard let codigo = codigoEstatico(en: ruta) else { return nil }
        var informacion: CFDictionary?
        guard SecCodeCopySigningInformation(codigo, flagsInformacionFirma, &informacion) == errSecSuccess,
              let datos = informacion as? [String: Any],
              let cdhash = datos[kSecCodeInfoUnique as String] as? Data,
              cdhash.count == 20 else { return nil }
        return cdhash
    }

    private static func codigoEstatico(en ruta: URL) -> SecStaticCode? {
        var codigo: SecStaticCode?
        guard SecStaticCodeCreateWithPath(ruta as CFURL, [], &codigo) == errSecSuccess else { return nil }
        return codigo
    }

    private static func requisitoCdhash(_ cdhash: Data) throws -> SecRequirement {
        guard cdhash.count == 20 else { throw ErrorProvisionOperador.procesoNoValido }
        let hexadecimal = cdhash.map { String(format: "%02X", $0) }.joined()
        var requisito: SecRequirement?
        let expresion = "cdhash H\"\(hexadecimal)\"" as CFString
        guard SecRequirementCreateWithString(expresion, [], &requisito) == errSecSuccess,
              let requisito else { throw ErrorProvisionOperador.procesoNoValido }
        return requisito
    }

    private static func validarProceso(_ pid: pid_t, cdhash: Data) throws {
        let requisito = try requisitoCdhash(cdhash)
        let atributos = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        var invitado: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, atributos, [], &invitado) == errSecSuccess,
              let invitado,
              SecCodeCheckValidity(invitado, [], requisito) == errSecSuccess else {
            throw ErrorProvisionOperador.procesoNoValido
        }
    }

    private static func ejecutar(binario: URL, argumentos: [String], casa: URL,
                                 cdhashEsperado: Data, puntosControl: PuntosControl) throws -> Resultado {
        var salidaLectura: Int32 = -1
        var salidaEscritura: Int32 = -1
        var errorLectura: Int32 = -1
        var errorEscritura: Int32 = -1
        defer {
            cerrar(&salidaLectura)
            cerrar(&salidaEscritura)
            cerrar(&errorLectura)
            cerrar(&errorEscritura)
        }
        try crearTuberiaCloexec(lectura: &salidaLectura, escritura: &salidaEscritura)
        try crearTuberiaCloexec(lectura: &errorLectura, escritura: &errorEscritura)

        do {
            try puntosControl.despuesDeCrearTuberias?([
                salidaLectura, salidaEscritura, errorLectura, errorEscritura,
            ])
        } catch {
            throw ErrorProvisionOperador.procesoNoValido
        }

        guard hacerNoBloqueante(salidaLectura), hacerNoBloqueante(errorLectura) else {
            throw ErrorProvisionOperador.procesoNoValido
        }
        var acciones: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&acciones) == 0 else {
            throw ErrorProvisionOperador.procesoNoValido
        }
        defer { posix_spawn_file_actions_destroy(&acciones) }
        let accionesCorrectas = posix_spawn_file_actions_adddup2(&acciones, salidaEscritura, STDOUT_FILENO) == 0
            && posix_spawn_file_actions_adddup2(&acciones, errorEscritura, STDERR_FILENO) == 0
            && posix_spawn_file_actions_addopen(&acciones, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0
            && posix_spawn_file_actions_addclose(&acciones, salidaLectura) == 0
            && posix_spawn_file_actions_addclose(&acciones, errorLectura) == 0
            && posix_spawn_file_actions_addclose(&acciones, salidaEscritura) == 0
            && posix_spawn_file_actions_addclose(&acciones, errorEscritura) == 0
            && casa.path.withCString { posix_spawn_file_actions_addchdir(&acciones, $0) } == 0
        guard accionesCorrectas else { throw ErrorProvisionOperador.procesoNoValido }

        var atributos: posix_spawnattr_t?
        guard posix_spawnattr_init(&atributos) == 0 else { throw ErrorProvisionOperador.procesoNoValido }
        defer { posix_spawnattr_destroy(&atributos) }
        let flags = Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)
        guard posix_spawnattr_setpgroup(&atributos, 0) == 0,
              posix_spawnattr_setflags(&atributos, flags) == 0 else {
            throw ErrorProvisionOperador.procesoNoValido
        }

        var argumentosC = try crearPunterosC([binario.path] + argumentos)
        defer { liberarPunterosC(argumentosC) }
        let entorno = ["HOME=\(casa.path)", "PATH=/usr/bin:/bin", "TMPDIR=\(casa.path)"]
        var entornoC = try crearPunterosC(entorno)
        defer { liberarPunterosC(entornoC) }
        do {
            try puntosControl.antesDeLanzar?()
        } catch {
            throw ErrorProvisionOperador.procesoNoValido
        }

        var pid: pid_t = 0
        let codigoSpawn = binario.path.withCString { ruta in
            argumentosC.withUnsafeBufferPointer { argv in
                entornoC.withUnsafeBufferPointer { envp in
                    posix_spawn(&pid, ruta, &acciones, &atributos, argv.baseAddress!, envp.baseAddress!)
                }
            }
        }
        guard codigoSpawn == 0 else {
            throw ErrorProvisionOperador.procesoNoValido
        }
        cerrar(&salidaEscritura)
        cerrar(&errorEscritura)
        do {
            try puntosControl.despuesDeLanzarSuspendido?(pid)
            try validarProceso(pid, cdhash: cdhashEsperado)
        } catch {
            matarYRecoger(pid, hijoReapido: false)
            if let error = error as? ErrorProvisionOperador { throw error }
            throw ErrorProvisionOperador.procesoNoValido
        }
        guard kill(pid, SIGCONT) == 0 else {
            matarYRecoger(pid, hijoReapido: false)
            throw ErrorProvisionOperador.procesoNoValido
        }
        return try esperar(pid: pid, salidaFD: &salidaLectura, errorFD: &errorLectura,
                           puntosControl: puntosControl)
    }

    private static func esperar(pid: pid_t, salidaFD: inout Int32, errorFD: inout Int32,
                                puntosControl: PuntosControl) throws -> Resultado {
        var salida = Data()
        var error = Data()
        var hijoReapido = false
        var estado: Int32 = 0
        let limite = DispatchTime.now().uptimeNanoseconds &+ plazoNanosegundos

        while salidaFD >= 0 || errorFD >= 0 || !hijoReapido {
            let ahora = DispatchTime.now().uptimeNanoseconds
            guard ahora < limite else {
                matarYRecoger(pid, hijoReapido: hijoReapido)
                throw ErrorProvisionOperador.procesoAgotado
            }
            let restante = limite - ahora
            let esperaMilisegundos = Int32(min(UInt64(100), max(UInt64(1), restante / 1_000_000)))
            var descriptores: [pollfd] = []
            if salidaFD >= 0 {
                descriptores.append(pollfd(fd: salidaFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0))
            }
            if errorFD >= 0 {
                descriptores.append(pollfd(fd: errorFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0))
            }
            let estadoPoll = descriptores.withUnsafeMutableBufferPointer {
                poll($0.baseAddress, nfds_t($0.count), esperaMilisegundos)
            }
            if estadoPoll < 0 && errno != EINTR {
                matarYRecoger(pid, hijoReapido: hijoReapido)
                throw ErrorProvisionOperador.procesoNoValido
            }
            if estadoPoll > 0 {
                do {
                    for descriptor in descriptores where descriptor.revents != 0 {
                        if descriptor.fd == salidaFD,
                           try drenar(salidaFD, hacia: &salida) {
                            cerrar(&salidaFD)
                        } else if descriptor.fd == errorFD,
                                  try drenar(errorFD, hacia: &error) {
                            cerrar(&errorFD)
                        }
                    }
                } catch {
                    matarYRecoger(pid, hijoReapido: hijoReapido)
                    throw error
                }
            }
            if !hijoReapido {
                let resultadoEspera = waitpid(pid, &estado, WNOHANG)
                if resultadoEspera == pid {
                    hijoReapido = true
                    puntosControl.alRecogerHelper?(DispatchTime.now().uptimeNanoseconds)
                    do {
                        if salidaFD >= 0 {
                            _ = try drenar(salidaFD, hacia: &salida)
                            cerrar(&salidaFD)
                        }
                        if errorFD >= 0 {
                            _ = try drenar(errorFD, hacia: &error)
                            cerrar(&errorFD)
                        }
                    } catch {
                        matarYRecoger(pid, hijoReapido: true)
                        throw error
                    }
                } else if resultadoEspera < 0 && errno != EINTR {
                    matarYRecoger(pid, hijoReapido: true)
                    throw ErrorProvisionOperador.procesoNoValido
                }
            }
        }

        let codigo = (estado & 0x7F) == 0 ? (estado >> 8) & 0xFF : 128 + (estado & 0x7F)
        return Resultado(codigo: codigo, salida: salida)
    }

    /// Devuelve `true` solo cuando el descriptor ha alcanzado EOF.
    private static func drenar(_ descriptor: Int32, hacia datos: inout Data) throws -> Bool {
        var bloque = [UInt8](repeating: 0, count: 8192)
        while true {
            let cantidad = bloque.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, $0.count)
            }
            if cantidad > 0 {
                guard cantidad <= maximoSalida - datos.count else {
                    throw ErrorProvisionOperador.archivoDemasiadoGrande
                }
                datos.append(contentsOf: bloque.prefix(cantidad))
                continue
            }
            if cantidad == 0 { return true }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return false }
            throw ErrorProvisionOperador.procesoNoValido
        }
    }

    private static func hacerNoBloqueante(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }

    // `FD_CLOEXEC` se aplica justo después de `pipe()`; si otro proceso hereda un
    // escritor en esa ventana, solo retrasa el EOF, no el resultado del helper, y lo acota el drenaje tras `waitpid`.
    private static func crearTuberiaCloexec(lectura: inout Int32, escritura: inout Int32) throws {
        var extremos = [Int32](repeating: -1, count: 2)
        guard pipe(&extremos) == 0 else { throw ErrorProvisionOperador.procesoNoValido }
        lectura = extremos[0]
        escritura = extremos[1]
        guard marcarCierreAlEjecutar(lectura), marcarCierreAlEjecutar(escritura) else {
            cerrar(&lectura)
            cerrar(&escritura)
            throw ErrorProvisionOperador.procesoNoValido
        }
    }

    private static func marcarCierreAlEjecutar(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFD)
        return flags >= 0 && fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) == 0
    }

    private static func matarYRecoger(_ pid: pid_t, hijoReapido: Bool) {
        _ = kill(-pid, SIGKILL)
        if !hijoReapido {
            _ = kill(pid, SIGKILL)
            var estado: Int32 = 0
            while waitpid(pid, &estado, 0) < 0 && errno == EINTR {}
        }
    }

    private static func cerrar(_ descriptor: inout Int32) {
        guard descriptor >= 0 else { return }
        _ = Darwin.close(descriptor)
        descriptor = -1
    }

    private static func crearPunterosC(_ cadenas: [String]) throws -> [UnsafeMutablePointer<CChar>?] {
        var resultado: [UnsafeMutablePointer<CChar>?] = []
        for cadena in cadenas {
            guard let puntero = strdup(cadena) else {
                liberarPunterosC(resultado)
                throw ErrorProvisionOperador.procesoNoValido
            }
            resultado.append(puntero)
        }
        resultado.append(nil)
        return resultado
    }

    private static func liberarPunterosC(_ punteros: [UnsafeMutablePointer<CChar>?]) {
        for puntero in punteros.compactMap({ $0 }) { free(puntero) }
    }
}
