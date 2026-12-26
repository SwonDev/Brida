import CryptoKit
import Darwin
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated private func huella(_ datos: Data) -> String {
    let digest = SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    return String(digest.prefix(64))
}

nonisolated private func estadoOperador(registrada: Bool, huella: String? = nil,
                                        registradaAlgunaVez: Bool, revocadaEl: String? = nil) throws
    -> EstadoOperadorFirmaBrida {
    let objeto: [String: Any] = [
        "registrada": registrada,
        "huella_clave": huella as Any? ?? NSNull(),
        "registrada_el": registrada ? "2026-12-26 10:00:00" : NSNull(),
        "revocada_el": revocadaEl as Any? ?? NSNull(),
        "registrada_alguna_vez": registradaAlgunaVez,
        "acciones": [],
        "mensaje": NSNull(),
    ]
    return try JSONDecoder().decode(EstadoOperadorFirmaBrida.self,
                                    from: JSONSerialization.data(withJSONObject: objeto))
}

nonisolated private final class FixtureProvisionOperador {
    let raiz: URL
    let casa: URL
    let bundle: URL

    init() throws {
        let raizBase: URL
        if let configurada = ProcessInfo.processInfo.environment["BRIDA_PRUEBAS_ROOT"] {
            guard !configurada.isEmpty, configurada.hasPrefix("/") else {
                throw ErrorProvisionOperador.escritura("La carpeta scratch configurada para la prueba no es absoluta.")
            }
            let candidata = URL(fileURLWithPath: configurada, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath()
            let hogares = [
                URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser,
            ].map { $0.standardizedFileURL.resolvingSymlinksInPath() }
            guard !hogares.contains(candidata) else {
                throw ErrorProvisionOperador.escritura("La prueba no puede usar el HOME real como scratch.")
            }
            var esDirectorio = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: candidata.path, isDirectory: &esDirectorio),
                  esDirectorio.boolValue else {
                throw ErrorProvisionOperador.escritura("La carpeta scratch configurada para la prueba no existe.")
            }
            raizBase = candidata
        } else {
            raizBase = FileManager.default.temporaryDirectory
                .standardizedFileURL.resolvingSymlinksInPath()
        }
        let raizUnica = raizBase.appendingPathComponent("provision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raizUnica, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        raiz = raizUnica
        casa = raiz.appendingPathComponent("casa", isDirectory: true)
        bundle = raiz.appendingPathComponent("Brida.app", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: casa, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try ponerPaquete(fuente: "fuente-a", binario: "ejecutable-a")
        } catch {
            do {
                try FileManager.default.removeItem(at: raizUnica)
            } catch {
                NSLog("La prueba no pudo retirar una carpeta scratch incompleta.")
            }
            throw error
        }
    }

    var helperInstalado: URL {
        casa.appendingPathComponent(".local/libexec/gestor-modelos/gestor-operador")
    }

    var manifiestoInstalado: URL {
        helperInstalado.deletingLastPathComponent().appendingPathComponent("gestor-operador.manifest.json")
    }

    func ponerPaquete(fuente: String, binario: String) throws {
        let helpers = bundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let ejecutable = helpers.appendingPathComponent("gestor-operador")
        let datos = Data(binario.utf8)
        try datos.write(to: ejecutable)
        guard chmod(ejecutable.path, 0o700) == 0 else { throw ErrorProvisionOperador.escritura("chmod de prueba") }
        let manifest = ManifestoPaqueteGestorOperador(versionDeclarada: "1",
                                                      huellaFuente: huella(Data(fuente.utf8)),
                                                      arquitectura: "arm64")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifiesto = resources.appendingPathComponent("gestor-operador.manifest.json")
        try encoder.encode(manifest).write(to: manifiesto)
    }

    func ponerPaqueteFirmado(fuente: String, codigoHelper: String) throws -> URL {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let helpers = contents.appendingPathComponent("Helpers", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

        let info: [String: String] = [
            "CFBundleExecutable": "Brida",
            "CFBundleIdentifier": "org.example.brida-proceso-tests",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
        ]
        let infoURL = contents.appendingPathComponent("Info.plist")
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: infoURL)

        let helper = helpers.appendingPathComponent("gestor-operador")
        try compilarYCerrarFirma(codigo: codigoHelper, destino: helper)
        let principal = macOS.appendingPathComponent("Brida")
        try compilarYCerrarFirma(codigo: "int main(void) { return 0; }", destino: principal)

        let manifest = ManifestoPaqueteGestorOperador(versionDeclarada: "1",
                                                      huellaFuente: huella(Data(fuente.utf8)),
                                                      arquitectura: "arm64")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifiesto = resources.appendingPathComponent("gestor-operador.manifest.json")
        try encoder.encode(manifest).write(to: manifiesto)
        try Data("recurso-sellado".utf8).write(to: resources.appendingPathComponent("recurso.bin"))
        try ejecutarHerramienta("/usr/bin/codesign",
                                argumentos: ["--force", "--sign", "-", "--timestamp=none", bundle.path])
        return helper
    }

    func compilarYCerrarFirma(codigo: String, destino: URL) throws {
        let fuente = raiz.appendingPathComponent("firmador-\(UUID().uuidString).c")
        try Data(codigo.utf8).write(to: fuente)
        try ejecutarHerramienta("/usr/bin/xcrun", argumentos: [
            "clang", "-target", "arm64-apple-macosx27.0", "-O2", "-o", destino.path, fuente.path,
        ])
        try ejecutarHerramienta("/usr/bin/codesign",
                                argumentos: ["--force", "--sign", "-", "--timestamp=none", destino.path])
        guard chmod(destino.path, 0o700) == 0 else {
            throw ErrorProvisionOperador.escritura("No se pudo marcar ejecutable el binario de prueba.")
        }
    }

    func ejecutarHerramienta(_ ejecutable: String, argumentos: [String]) throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: ejecutable)
        proceso.arguments = argumentos
        proceso.currentDirectoryURL = raiz
        proceso.environment = ["HOME": raiz.path, "PATH": "/usr/bin:/bin", "TMPDIR": raiz.path]
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        do {
            try proceso.run()
        } catch {
            throw ErrorProvisionOperador.escritura("No se pudo iniciar una herramienta local de prueba.")
        }
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0 else {
            throw ErrorProvisionOperador.escritura(
                "Falló una herramienta local de prueba (\(proceso.terminationStatus)): \(URL(fileURLWithPath: ejecutable).lastPathComponent)"
            )
        }
    }

    func alterarManifiesto(huellaFuente: String? = nil, arquitectura: String? = nil) throws {
        let url = bundle.appendingPathComponent("Contents/Resources/gestor-operador.manifest.json")
        let anterior = try JSONDecoder().decode(ManifestoPaqueteGestorOperador.self,
                                                from: Data(contentsOf: url))
        let nuevo = ManifestoPaqueteGestorOperador(
            versionDeclarada: anterior.versionDeclarada,
            huellaFuente: huellaFuente ?? anterior.huellaFuente,
            arquitectura: arquitectura ?? anterior.arquitectura
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(nuevo).write(to: url)
    }

    func limpiar() {
        do {
            try FileManager.default.removeItem(at: raiz)
        } catch {
            NSLog("La prueba no pudo retirar su carpeta temporal.")
        }
    }
}

private actor ClavesOperadorFalsas {
    private var pendientes: [String: [ClavePublicaOperadorProvision]] = [:]
    private var ultimas: [String: ClavePublicaOperadorProvision] = [:]
    private var consultas = 0

    func encolar(_ clave: ClavePublicaOperadorProvision, para fuente: String) {
        pendientes[fuente, default: []].append(clave)
    }

    func siguiente(para fuente: String) throws -> ClavePublicaOperadorProvision {
        consultas += 1
        if var cola = pendientes[fuente], !cola.isEmpty {
            let clave = cola.removeFirst()
            pendientes[fuente] = cola
            ultimas[fuente] = clave
            return clave
        }
        guard let clave = ultimas[fuente] else { throw ErrorProvisionOperador.clavePublicaInvalida }
        return clave
    }

    func totalConsultas() -> Int { consultas }
}

nonisolated private struct RegistroPrueba: Sendable {
    let clavePublica: String
    let firma: DatosFirmaBrida?
}

private actor ClienteOperadorFalso: ClienteRegistroOperador {
    private var estado: EstadoRegistroOperador
    private var registros: [RegistroPrueba] = []

    init(estado: EstadoRegistroOperador) { self.estado = estado }

    func estadoRegistroOperador() async throws -> EstadoRegistroOperador { estado }

    func registrarOperadorProvision(clavePublica: String, firma: DatosFirmaBrida?) async throws
        -> EstadoOperadorFirmaBrida {
        if estado.operador.registradaAlgunaVez && firma == nil {
            throw ErrorProvisionOperador.firmaBridaNoDisponible
        }
        if let firma, firma.dominio != "real" {
            throw ErrorProvisionOperador.firmaBridaNoDisponible
        }
        guard let der = Data(base64Encoded: clavePublica) else {
            throw ErrorProvisionOperador.clavePublicaInvalida
        }
        let clave = try ClavePublicaOperadorProvision(der: der)
        let nuevo = try estadoOperador(registrada: true, huella: clave.huella,
                                       registradaAlgunaVez: true)
        registros.append(RegistroPrueba(clavePublica: clavePublica, firma: firma))
        estado = EstadoRegistroOperador(operador: nuevo, bridaRegistrada: estado.bridaRegistrada,
                                        huellaBrida: estado.huellaBrida)
        return nuevo
    }

    func cambiarRegistroBrida(_ huella: String?) throws {
        estado = EstadoRegistroOperador(operador: estado.operador,
                                        bridaRegistrada: huella != nil, huellaBrida: huella)
    }

    func registrosHechos() -> [RegistroPrueba] { registros }
}

private actor FirmasOperadorFalsas {
    private var huellas: [String] = []
    func anotar(_ huella: String) { huellas.append(huella) }
    func solicitadas() -> [String] { huellas }
}

nonisolated private struct FirmadorOperadorFalso: FirmadorConfirmacionesBrida, FirmadorRegistroOperador {
    let clave: ClavePublicaFirmaBrida
    let firmas: FirmasOperadorFalsas

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { clave }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { clave }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { clave }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { huella == clave.huella }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}
    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws
        -> DatosFirmaBrida { throw ErrorFirmaBrida.confirmacionHumanaAusente }
    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        throw ErrorFirmaBrida.confirmacionHumanaAusente
    }
    func firmarRegistroOperador(huella: String) async throws -> DatosFirmaBrida {
        await firmas.anotar(huella)
        return DatosFirmaBrida(fecha: "2026-12-26T10:00:00Z", nonce: "nonce-operador-prueba-01",
                               valor: Data(huella.utf8).base64EncodedString(), dominio: "real")
    }
}

nonisolated private func claveBridaPrueba() throws -> ClavePublicaFirmaBrida {
    let publica = P256.Signing.PrivateKey().publicKey.derRepresentation
    let digest = SHA256.hash(data: publica).map { String(format: "%02x", $0) }.joined()
    return ClavePublicaFirmaBrida(der: publica, base64: publica.base64EncodedString(),
                                  huella: "sha256:\(digest.prefix(32))")
}

nonisolated private func claveOperadorPrueba() throws -> ClavePublicaOperadorProvision {
    try ClavePublicaOperadorProvision(der: P256.Signing.PrivateKey().publicKey.derRepresentation)
}

nonisolated private func codigoCImprime(_ datos: Data, codigoSalida: Int32 = 0) -> String {
    let bytes = datos.map { String($0) }.joined(separator: ",")
    return """
    #include <stddef.h>
    #include <unistd.h>
    int main(void) {
        static const unsigned char salida[] = {\(bytes), 0};
        size_t escritos = 0;
        while (escritos < sizeof(salida) - 1) {
            ssize_t actual = write(STDOUT_FILENO, salida + escritos, sizeof(salida) - 1 - escritos);
            if (actual <= 0) return 3;
            escritos += (size_t)actual;
        }
        return \(codigoSalida);
    }
    """
}

nonisolated private func codigoCImprimeYMarca(_ datos: Data, marca: URL) -> String {
    let bytes = datos.map { String($0) }.joined(separator: ",")
    return """
    #include <fcntl.h>
    #include <stddef.h>
    #include <unistd.h>
    int main(void) {
        int fd = open(\(marca.path.debugDescription), O_WRONLY | O_CREAT | O_EXCL, 0600);
        if (fd >= 0) close(fd);
        static const unsigned char salida[] = {\(bytes), 0};
        return write(STDOUT_FILENO, salida, sizeof(salida) - 1) < 0;
    }
    """
}

nonisolated private final class ProcesoObservado: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var pid: pid_t?

    func guardar(_ valor: pid_t?) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        pid = valor
    }

    func leer() -> pid_t? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return pid
    }
}

nonisolated private final class DescriptoresObservados: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var marcas: [Bool]?

    func guardar(_ valores: [Bool]) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        marcas = valores
    }

    func leer() -> [Bool]? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return marcas
    }
}

nonisolated private final class ProcesoAuxiliarObservado: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var pid: pid_t?

    func guardar(_ valor: pid_t) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        pid = valor
    }

    func leer() -> pid_t? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return pid
    }

    func sigueVivo() -> Bool {
        guard let pid = leer() else { return false }
        return kill(pid, 0) == 0
    }

    func terminar() {
        guard let pid = leer() else { return }
        _ = kill(pid, SIGTERM)
        var estado: Int32 = 0
        while waitpid(pid, &estado, 0) < 0 && errno == EINTR {}
    }
}

nonisolated private final class InstanteRecogidaObservado: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var instante: UInt64?

    func guardar(_ valor: UInt64) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        instante = valor
    }

    func leer() -> UInt64? {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return instante
    }
}

nonisolated private final class SustitucionDirectorioFirmador: @unchecked Sendable {
    private let bloqueo = NSLock()
    private let directorioReal: URL
    private let respaldo: URL
    private let carpetaFalsa: URL
    private let binarioFalso: URL
    private let reponer: Bool
    private var lanzamientos = 0
    private var intercambioActivo = false

    init(directorioReal: URL, respaldo: URL, carpetaFalsa: URL, binarioFalso: URL, reponer: Bool = true) {
        self.directorioReal = directorioReal
        self.respaldo = respaldo
        self.carpetaFalsa = carpetaFalsa
        self.binarioFalso = binarioFalso
        self.reponer = reponer
    }

    func antesDelLanzamiento() throws {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        lanzamientos += 1
        guard lanzamientos == 2 else { return }
        try FileManager.default.moveItem(at: directorioReal, to: respaldo)
        try FileManager.default.createDirectory(at: carpetaFalsa, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: binarioFalso,
                                         to: carpetaFalsa.appendingPathComponent("gestor-operador"))
        try FileManager.default.moveItem(at: carpetaFalsa, to: directorioReal)
        intercambioActivo = true
    }

    func despuesDelLanzamiento() throws {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        guard intercambioActivo else { return }
        guard reponer else {
            intercambioActivo = false
            return
        }
        let carpetaCargada = directorioReal.deletingLastPathComponent()
            .appendingPathComponent(".gestor-modelos-cargado", isDirectory: true)
        try FileManager.default.moveItem(at: directorioReal, to: carpetaCargada)
        try FileManager.default.moveItem(at: respaldo, to: directorioReal)
        try FileManager.default.removeItem(at: carpetaCargada)
        intercambioActivo = false
    }

    func numeroDeLanzamientos() -> Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return lanzamientos
    }
}

nonisolated private struct ClaveCompartidaFirmadorPrueba: Decodable {
    let publica: String
    let privada: String
}

nonisolated private func raizPaquetePruebasFirmador() throws -> URL {
    let inicios = [
        URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
    ]
    for inicio in inicios {
        var carpeta = inicio.standardizedFileURL
        for _ in 0..<12 {
            let clave = carpeta.appendingPathComponent("backend/gestor_modelos/pruebas/_firma_clave.py")
            if FileManager.default.fileExists(atPath: clave.path) { return carpeta }
            let padre = carpeta.deletingLastPathComponent()
            if padre.path == carpeta.path { break }
            carpeta = padre
        }
    }
    throw ErrorProvisionOperador.escritura("No se encontró el backend aislado de la prueba de firma.")
}

nonisolated private func pythonPruebasFirmador() throws -> URL {
    let entorno = ProcessInfo.processInfo.environment
    let directorios = (entorno["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    for nombre in ["python3.12", "python3"] {
        for directorio in directorios {
            let candidato = URL(fileURLWithPath: directorio, isDirectory: true).appendingPathComponent(nombre)
            if FileManager.default.isExecutableFile(atPath: candidato.path) { return candidato }
        }
    }
    throw ErrorProvisionOperador.escritura("No se encontró Python para la prueba criptográfica aislada.")
}

nonisolated private func ejecutarProcesoDePrueba(_ proceso: Process) throws -> (codigo: Int32, salida: Data, error: Data) {
    let salida = Pipe()
    proceso.standardInput = FileHandle.nullDevice
    proceso.standardOutput = salida
    proceso.standardError = salida
    try proceso.run()
    let datosSalida = salida.fileHandleForReading.readDataToEndOfFile()
    proceso.waitUntilExit()
    return (proceso.terminationStatus, datosSalida, Data())
}

nonisolated private func generarClaveConFirmaClave(
    en fixture: FixtureProvisionOperador
) throws -> (clave: ClavePublicaOperadorProvision, privada: URL, backend: URL) {
    let raiz = try raizPaquetePruebasFirmador()
    let backend = raiz.appendingPathComponent("backend", isDirectory: true)
    let carpetaClave = fixture.raiz.appendingPathComponent("clave-firma-python", isDirectory: true)
    let temporales = fixture.raiz.appendingPathComponent("tmp-clave-python", isDirectory: true)
    for carpeta in [carpetaClave, temporales] {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
    let codigo = """
    import json
    import os
    import sys
    sys.path.insert(0, sys.argv[1])
    from gestor_modelos.pruebas._firma_clave import Clave
    os.umask(0o077)
    clave = Clave(sys.argv[2])
    print(json.dumps({"publica": clave.publica, "privada": clave.priv}))
    """
    let proceso = Process()
    proceso.executableURL = try pythonPruebasFirmador()
    proceso.arguments = ["-B", "-c", codigo, backend.path, carpetaClave.path]
    proceso.currentDirectoryURL = backend
    proceso.environment = [
        "HOME": fixture.casa.path,
        "CFFIXED_USER_HOME": fixture.casa.path,
        "TMPDIR": temporales.path,
        "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/bin:/bin",
        "PYTHONDONTWRITEBYTECODE": "1",
    ]
    let resultado = try ejecutarProcesoDePrueba(proceso)
    guard resultado.codigo == 0 else {
        throw ErrorProvisionOperador.escritura("_firma_clave no pudo generar la clave P-256 aislada.")
    }
    let objeto = try JSONDecoder().decode(ClaveCompartidaFirmadorPrueba.self, from: resultado.salida)
    guard let der = Data(base64Encoded: objeto.publica) else {
        throw ErrorProvisionOperador.escritura("_firma_clave devolvió una clave pública inválida.")
    }
    let rutaPrivada = URL(fileURLWithPath: objeto.privada).standardizedFileURL
    guard rutaPrivada.path.hasPrefix(fixture.raiz.standardizedFileURL.path + "/"),
          FileManager.default.fileExists(atPath: rutaPrivada.path) else {
        throw ErrorProvisionOperador.escritura("La clave privada de prueba salió de su carpeta aislada.")
    }
    return (try ClavePublicaOperadorProvision(der: der), rutaPrivada, backend)
}

nonisolated private func validarClaveConPython(
    _ clave: ClavePublicaOperadorProvision, privada: URL, backend: URL,
    fixture: FixtureProvisionOperador
) throws -> String {
    let bridaTmp = fixture.raiz
    let pruebas = bridaTmp.appendingPathComponent("pruebas-gestor", isDirectory: true)
    let sandbox = pruebas.appendingPathComponent("firmador-\(UUID().uuidString)", isDirectory: true)
    let hogar = sandbox.appendingPathComponent("home", isDirectory: true)
    let temporales = sandbox.appendingPathComponent("tmp", isDirectory: true)
    let aislado = sandbox.appendingPathComponent("prueba", isDirectory: true)
    let datos = aislado.appendingPathComponent("datos", isDirectory: true)
    for carpeta in [hogar, temporales, aislado, datos] {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
    let proceso = Process()
    proceso.executableURL = try pythonPruebasFirmador()
    proceso.arguments = [
        "-B", "-m", "unittest",
        "gestor_modelos.pruebas.test_firmador_provision.TestProvisionFirmador.test_acepta_la_clave_registrada_por_el_provisionador_en_ambos_dias",
        "-v",
    ]
    proceso.currentDirectoryURL = backend
    proceso.environment = [
        "HOME": hogar.path,
        "CFFIXED_USER_HOME": hogar.path,
        "TMPDIR": temporales.path,
        "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/bin:/bin",
        "PYTHONPATH": backend.path,
        "PYTHONDONTWRITEBYTECODE": "1",
        "BRIDA_TMP": bridaTmp.path,
        "GESTOR_PRUEBA": aislado.path,
        "GESTOR_PRUEBA_RAIZ": datos.path,
        "GESTOR_TEST_INTERNO": "1",
        "BRIDA_FIRMADOR_TEST_PRIV": privada.path,
        "BRIDA_FIRMADOR_TEST_HUELLA": clave.huella,
    ]
    let resultado = try ejecutarProcesoDePrueba(proceso)
    let salida = String(decoding: resultado.salida + resultado.error, as: UTF8.self)
    guard resultado.codigo == 0 else {
        throw ErrorProvisionOperador.escritura(
            "Python no aceptó la clave provisionada en los dos días: \(String(salida.suffix(1600)))"
        )
    }
    return salida
}

nonisolated private func clienteInicial(brida: String? = nil, operador: EstadoOperadorFirmaBrida? = nil) throws
    -> ClienteOperadorFalso {
    let op = try operador ?? estadoOperador(registrada: false, registradaAlgunaVez: false)
    return ClienteOperadorFalso(estado: EstadoRegistroOperador(operador: op,
                                                               bridaRegistrada: brida != nil,
                                                               huellaBrida: brida))
}

nonisolated private func provisionador(_ fixture: FixtureProvisionOperador, claves: ClavesOperadorFalsas,
                           inyectarFallo: @escaping ProvisionadorGestorOperador.InyectarFallo = { _ in })
    -> ProvisionadorGestorOperador {
    let ejecutar: ProvisionadorGestorOperador.EjecutarClave = { binario, _ in
        let url = binario.deletingLastPathComponent().appendingPathComponent("gestor-operador.manifest.json")
        let datos = try Data(contentsOf: url)
        let manifest = try JSONDecoder().decode(ManifestoGestorOperador.self, from: datos)
        return try await claves.siguiente(para: manifest.huellaFuente)
    }
    return ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                       ejecutarClave: ejecutar, verificarFirma: { _ in true },
                                       validarPaquete: { _ in true },
                                       inyectarFallo: inyectarFallo)
}

/// La app de prueba no la ejecuta nadie: aquí solo cuenta que su sello esté entero.
nonisolated private let selloEnOrden: ProvisionadorGestorOperador.ValidarPaquete = { bundle in
    guard let requisito = ProcesoFirmadorOperador.requisitoDesignado(de: bundle) else { return false }
    return ProcesoFirmadorOperador.validarApp(bundle, requisito: requisito)
}

nonisolated private func cdhashDePrueba(_ ruta: URL) throws -> Data {
    guard let cdhash = ProcesoFirmadorOperador.cdhashFirmado(ruta) else {
        throw ErrorProvisionOperador.firmaInvalida
    }
    return cdhash
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_rechazaProcesoConCdhashDistintoSinEjecutarlo() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    let marker = fixture.raiz.appendingPathComponent("marca-impostor")
    let legitimo = fixture.raiz.appendingPathComponent("legitimo")
    let impostor = fixture.raiz.appendingPathComponent("impostor")
    try fixture.compilarYCerrarFirma(codigo: codigoCImprime(Data(respuesta + Data([0x0A]))), destino: legitimo)
    try fixture.compilarYCerrarFirma(
        codigo: codigoCImprimeYMarca(Data(respuesta + Data([0x0A])), marca: marker), destino: impostor
    )
    let observado = ProcesoObservado()
    let puntos = ProcesoFirmadorOperador.PuntosControl(
        despuesDeLanzarSuspendido: { pid in observado.guardar(pid) }
    )

    do {
        _ = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: impostor, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(legitimo),
            puntosControl: puntos
        )
        Issue.record("aceptó el proceso que no coincide con el cdhash esperado")
    } catch ErrorProvisionOperador.procesoNoValido {
        // El proceso debe morir antes de entrar en main y antes de leer stdout.
    }

    #expect(!FileManager.default.fileExists(atPath: marker.path))
    if let pid = observado.leer() {
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
    } else {
        Issue.record("no se observó el PID suspendido")
    }
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_drenaLasDosTuberiasYLimitaLaSalida() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let codigo = """
    #include <string.h>
    #include <unistd.h>
    int main(void) {
        char bloque[4096];
        memset(bloque, 'x', sizeof(bloque));
        for (int i = 0; i < 17; i++) {
            if (write(STDOUT_FILENO, bloque, sizeof(bloque)) < 0) return 2;
            if (write(STDERR_FILENO, bloque, sizeof(bloque)) < 0) return 3;
        }
        return 0;
    }
    """
    let ejecutable = fixture.raiz.appendingPathComponent("salida-grande")
    try fixture.compilarYCerrarFirma(codigo: codigo, destino: ejecutable)
    let observado = ProcesoObservado()
    let puntos = ProcesoFirmadorOperador.PuntosControl(
        despuesDeLanzarSuspendido: { pid in observado.guardar(pid) }
    )

    do {
        _ = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: ejecutable, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(ejecutable),
            puntosControl: puntos
        )
        Issue.record("aceptó la salida que supera el límite")
    } catch ErrorProvisionOperador.archivoDemasiadoGrande {
        // La lectura simultánea de stdout y stderr debe evitar que el hijo se bloquee al llenar ambas.
    }

    if let pid = observado.leer() {
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
    } else {
        Issue.record("no se observó el PID de salida grande")
    }
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_agotaElPlazoRecogeElHijoYRechazaSalidaVacia() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let colgado = fixture.raiz.appendingPathComponent("colgado")
    try fixture.compilarYCerrarFirma(codigo: "#include <unistd.h>\nint main(void) { for (;;) sleep(1); }", destino: colgado)
    let observado = ProcesoObservado()
    let puntos = ProcesoFirmadorOperador.PuntosControl(
        despuesDeLanzarSuspendido: { pid in observado.guardar(pid) }
    )
    do {
        _ = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: colgado, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(colgado),
            puntosControl: puntos
        )
        Issue.record("aceptó un helper que no termina")
    } catch ErrorProvisionOperador.procesoAgotado {
        // El runner debe matar el grupo y recoger el proceso al llegar a diez segundos.
    }
    if let pid = observado.leer() {
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
    } else {
        Issue.record("no se observó el PID del proceso colgado")
    }

    let vacio = fixture.raiz.appendingPathComponent("vacio")
    try fixture.compilarYCerrarFirma(codigo: "int main(void) { return 0; }", destino: vacio)
    do {
        _ = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: vacio, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(vacio)
        )
        Issue.record("aceptó stdout vacío")
    } catch ErrorProvisionOperador.procesoNoValido {
        // Una salida vacía no puede aportar una clave pública.
    }
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_noHeredaDescriptoresAjenoAlHelper() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    let descriptor = open(fixture.raiz.appendingPathComponent("descriptor-prueba").path,
                          O_RDONLY | O_CREAT, 0o600)
    guard descriptor > STDERR_FILENO else {
        Issue.record("no se pudo abrir un descriptor de prueba")
        return
    }
    defer { _ = Darwin.close(descriptor) }
    let codigo = """
    #include <fcntl.h>
    #include <stddef.h>
    #include <unistd.h>
    int main(void) {
        if (fcntl(\(descriptor), F_GETFD) != -1) return 8;
        static const unsigned char salida[] = {\(respuesta.map { String($0) }.joined(separator: ",")), 10, 0};
        return write(STDOUT_FILENO, salida, sizeof(salida) - 1) < 0;
    }
    """
    let ejecutable = fixture.raiz.appendingPathComponent("sin-descriptores-heredados")
    try fixture.compilarYCerrarFirma(codigo: codigo, destino: ejecutable)
    let resultado = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
        binario: ejecutable, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(ejecutable)
    )
    #expect(resultado == clave)
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_marcaCloexecEnLosCuatroDescriptores() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    let ejecutable = fixture.raiz.appendingPathComponent("fd-cloexec")
    try fixture.compilarYCerrarFirma(
        codigo: codigoCImprime(Data(respuesta + Data([0x0A]))), destino: ejecutable
    )
    let observado = DescriptoresObservados()
    let puntos = ProcesoFirmadorOperador.PuntosControl(despuesDeCrearTuberias: { descriptores in
        observado.guardar(descriptores.map { descriptor in
            let flags = fcntl(descriptor, F_GETFD)
            return flags >= 0 && (flags & FD_CLOEXEC) != 0
        })
    })

    let resultado = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
        binario: ejecutable, casa: fixture.casa, cdhashEsperado: try cdhashDePrueba(ejecutable),
        puntosControl: puntos
    )

    #expect(resultado == clave)
    #expect(observado.leer() == Array(repeating: true, count: 4))
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_noEsperaAlEOFDeUnProcesoAjeno() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    let ejecutable = fixture.raiz.appendingPathComponent("salida-inmediata")
    try fixture.compilarYCerrarFirma(
        codigo: codigoCImprime(Data(respuesta + Data([0x0A]))), destino: ejecutable
    )
    let ajeno = ProcesoAuxiliarObservado()
    let instanteRecogida = InstanteRecogidaObservado()
    let instanteRetorno = InstanteRecogidaObservado()
    let procesoVivoAlRetorno = DescriptoresObservados()
    defer { ajeno.terminar() }
    let casa = fixture.casa
    let puntos = ProcesoFirmadorOperador.PuntosControl(despuesDeCrearTuberias: { descriptores in
        let retenedor = Process()
        retenedor.executableURL = URL(fileURLWithPath: "/bin/sleep")
        retenedor.arguments = ["15"]
        retenedor.currentDirectoryURL = casa
        retenedor.environment = [
            "HOME": casa.path,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": casa.path,
        ]
        retenedor.standardInput = FileHandle.nullDevice
        retenedor.standardOutput = FileHandle(fileDescriptor: descriptores[1], closeOnDealloc: false)
        retenedor.standardError = FileHandle(fileDescriptor: descriptores[3], closeOnDealloc: false)
        try retenedor.run()
        ajeno.guardar(retenedor.processIdentifier)
    }, alRecogerHelper: { instanteRecogida.guardar($0) })

    // Mide la devolución de la clave desde que waitpid recoge al helper; el proceso ajeno conserva los writers.
    // Captura el retorno y el writer vivo en la tarea llamadora, sin sumar la cola del runner de pruebas.
    let casaDePrueba = fixture.casa
    let resultado = try await Task.detached(priority: .userInitiated) {
        let clave = try await ProcesoFirmadorOperador.ejecutarClaveSistema(
            binario: ejecutable, casa: casaDePrueba, cdhashEsperado: try cdhashDePrueba(ejecutable),
            puntosControl: puntos
        )
        procesoVivoAlRetorno.guardar([ajeno.sigueVivo()])
        instanteRetorno.guardar(DispatchTime.now().uptimeNanoseconds)
        return clave
    }.value

    #expect(resultado == clave)
    if let inicio = instanteRecogida.leer(), let fin = instanteRetorno.leer() {
        #expect(fin >= inicio)
        #expect(fin - inicio < 2_000_000_000)
    } else {
        Issue.record("no se observaron la recogida y devolución de la clave")
    }
    if let vivo = procesoVivoAlRetorno.leer() {
        #expect(vivo == [true])
    } else {
        Issue.record("no se observó el writer al devolver la clave")
    }
    #expect((try FileManager.default.contentsOfDirectory(atPath: fixture.casa.path)).isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_reconoceLaClaveConElBinarioAnteriorSiLaFuenteNoCambia() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    _ = try fixture.ponerPaqueteFirmado(
        fuente: "fuente-a", codigoHelper: codigoCImprime(Data(respuesta + Data([0x0A])))
    )
    let cliente = try clienteInicial()
    let manager = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                              validarPaquete: selloEnOrden)
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    guard case .listo = await manager.comprobar(cliente: cliente, firmador: firmador) else {
        Issue.record("no completó la primera alta del helper real")
        return
    }
    let binarioAnterior = try Data(contentsOf: fixture.helperInstalado)
    let manifiestoAnterior = try Data(contentsOf: fixture.manifiestoInstalado)

    let helperRecompilado = try fixture.ponerPaqueteFirmado(
        fuente: "fuente-a",
        codigoHelper: "__attribute__((used)) static const char variante[] = \"recompilacion-2\";\n"
            + codigoCImprime(Data(respuesta + Data([0x0A])))
    )
    #expect(try Data(contentsOf: helperRecompilado) != binarioAnterior)
    let segunda = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let estado) = segunda else {
        Issue.record("la recompilación de igual fuente impidió reconocer la clave existente")
        return
    }
    #expect(estado.huellaClave == clave.huella)
    #expect(try Data(contentsOf: fixture.helperInstalado) == binarioAnterior)
    #expect(try Data(contentsOf: fixture.manifiestoInstalado) == manifiestoAnterior)
    #expect(await cliente.registrosHechos().count == 1)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_rechazaElSelloDeAppConRecursosOHelperAlterados() async throws {
    for componente in ["recurso", "manifiesto", "helper"] {
        let fixture = try FixtureProvisionOperador()
        defer { fixture.limpiar() }
        let clave = try claveOperadorPrueba()
        let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
        let helper = try fixture.ponerPaqueteFirmado(
            fuente: "fuente-a", codigoHelper: codigoCImprime(Data(respuesta + Data([0x0A])))
        )
        let alterado: URL
        switch componente {
        case "recurso":
            alterado = fixture.bundle.appendingPathComponent("Contents/Resources/recurso.bin")
        case "manifiesto":
            alterado = fixture.bundle.appendingPathComponent("Contents/Resources/gestor-operador.manifest.json")
        default:
            alterado = helper
        }
        try Data("alterado".utf8).write(to: alterado)
        let cliente = try clienteInicial()
        let manager = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                              validarPaquete: selloEnOrden)
        let resultado = await manager.comprobar(
            cliente: cliente, firmador: FirmadorOperadorFalso(clave: try claveBridaPrueba(),
                                                               firmas: FirmasOperadorFalsas())
        )
        guard case .fallo = resultado else {
            Issue.record("el sello de App aceptó el componente alterado: \(componente)")
            continue
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.helperInstalado.path))
        #expect(await cliente.registrosHechos().isEmpty)
    }
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_rechazaUnaAppModificadaYVueltaASellar() throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    _ = try fixture.ponerPaqueteFirmado(fuente: "fuente-a", codigoHelper: "int main(void) { return 0; }")
    let original = try #require(ProcesoFirmadorOperador.requisitoDesignado(de: fixture.bundle))
    #expect(ProcesoFirmadorOperador.validarApp(fixture.bundle, requisito: original))

    try Data("alterado".utf8).write(to: fixture.bundle.appendingPathComponent("Contents/Resources/recurso.bin"))
    try fixture.ejecutarHerramienta("/usr/bin/codesign",
                                    argumentos: ["--force", "--sign", "-", "--timestamp=none", fixture.bundle.path])

    #expect(selloEnOrden(fixture.bundle))
    #expect(!ProcesoFirmadorOperador.validarApp(fixture.bundle, requisito: original))
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_rechazaLaAppSustituidaEnDiscoConEstaAbierta() throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    _ = try fixture.ponerPaqueteFirmado(fuente: "fuente-a", codigoHelper: "int main(void) { return 0; }")
    // La app puesta en su sitio cumple su propio requisito; el proceso que ya estaba abierto, no.
    let suyo = try #require(ProcesoFirmadorOperador.requisitoDesignado(de: fixture.bundle))
    #expect(ProcesoFirmadorOperador.validarApp(fixture.bundle, requisito: suyo))
    #expect(!ProcesoFirmadorOperador.validarAppPropia(fixture.bundle, enDisco: fixture.bundle))
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_porDefectoSoloAceptaLaAppQueLoLanza() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    _ = try fixture.ponerPaqueteFirmado(fuente: "fuente-a", codigoHelper: "int main(void) { return 0; }")
    let ejecutable = try #require(Bundle.main.executableURL)
    #expect(ProcesoFirmadorOperador.validarAppPropia(ejecutable))
    #expect(selloEnOrden(fixture.bundle))
    #expect(!ProcesoFirmadorOperador.validarAppPropia(fixture.bundle))

    let cliente = try clienteInicial()
    let manager = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle)
    let resultado = await manager.comprobar(
        cliente: cliente,
        firmador: FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    )
    guard case .fallo(let mensaje) = resultado else {
        Issue.record("instaló el firmador de una app que no es la que lo lanza")
        return
    }
    #expect(mensaje == ErrorProvisionOperador.appAjena.localizedDescription)
    #expect(!FileManager.default.fileExists(atPath: fixture.helperInstalado.path))
    #expect(await cliente.registrosHechos().isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_ejecutaElHelperYLaClaveSeAceptaEnLosDosDias() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let generada = try generarClaveConFirmaClave(en: fixture)
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": generada.clave.base64],
                                               options: [.sortedKeys])
    let salida = Data(respuesta + Data([0x0A]))
    _ = try fixture.ponerPaqueteFirmado(fuente: "fuente-a", codigoHelper: codigoCImprime(salida))

    let cliente = try clienteInicial()
    let manager = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                              validarPaquete: selloEnOrden)
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    let resultado = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let registrada) = resultado else {
        Issue.record("el proceso falso no instaló y registró su clave pública")
        return
    }
    #expect(registrada.huellaClave == generada.clave.huella)
    let registros = await cliente.registrosHechos()
    #expect(registros.count == 1)
    #expect(registros.first?.clavePublica == generada.clave.base64)

    let python = try validarClaveConPython(generada.clave, privada: generada.privada,
                                            backend: generada.backend, fixture: fixture)
    #expect(python.contains("test_acepta_la_clave_registrada_por_el_provisionador_en_ambos_dias"))
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_mapeaErrorDeLlaveroSinIntentarloEnBucle() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let json = #"{"error":"El llavero de prueba está bloqueado"}"#
    let respuesta = Data((json + "\n").utf8)
    _ = try fixture.ponerPaqueteFirmado(fuente: "fuente-a", codigoHelper: codigoCImprime(respuesta, codigoSalida: 1))
    let cliente = try clienteInicial()
    // Reloj fijo: con el equipo cargado pasan más de los 30 s del aplazamiento entre las dos llamadas.
    let instante = Date(timeIntervalSince1970: 1_800_000_000)
    let manager = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                              validarPaquete: selloEnOrden, ahora: { instante })
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())

    let primero = await manager.comprobar(cliente: cliente, firmador: firmador)
    let segundo = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .fallo(let mensaje) = primero else {
        Issue.record("el helper falso no expuso el error del llavero")
        return
    }
    #expect(mensaje.localizedCaseInsensitiveContains("llavero"))
    guard case .reintentoAplazado = segundo else {
        Issue.record("el error del llavero no aplazó el segundo intento")
        return
    }
    #expect(await cliente.registrosHechos().isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_verificaFirmaRealSinHOMEReal() throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }

    #expect(ProcesoFirmadorOperador.verificarFirmaSistema(URL(fileURLWithPath: "/usr/bin/true")))
    #expect(!ProcesoFirmadorOperador.verificarFirmaSistema(
        fixture.bundle.appendingPathComponent("Contents/Helpers/gestor-operador")
    ))
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_registraPrimeroOperadorYDespuesBridaSinRotarLaClave() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    await runner.encolar(clave, para: huella(Data("fuente-a".utf8)))
    let cliente = try clienteInicial()
    let firmas = FirmasOperadorFalsas()
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: firmas)
    let manager = provisionador(fixture, claves: runner)

    let primera = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let registrada) = primera else { Issue.record("no completó la primera alta"); return }
    #expect(registrada.huellaClave == clave.huella)
    #expect(await cliente.registrosHechos().count == 1)
    #expect(await cliente.registrosHechos().first?.firma == nil)
    #expect(await firmas.solicitadas().isEmpty)

    let huellaBrida = try claveBridaPrueba().huella
    try await cliente.cambiarRegistroBrida(huellaBrida)
    let segunda = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let conservada) = segunda else { Issue.record("la segunda pasada no fue estable"); return }
    #expect(conservada.huellaClave == clave.huella)
    #expect(await cliente.registrosHechos().count == 1)
    // El alta vuelve a pedir la clave a la copia idéntica a la del paquete; la segunda pasada la lee una vez.
    #expect(await runner.totalConsultas() == 3)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_admiteLaAltaInicialDespuesDeRegistrarBrida() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    await runner.encolar(clave, para: huella(Data("fuente-a".utf8)))
    let brida = try claveBridaPrueba()
    let cliente = try clienteInicial(brida: brida.huella)
    let firmas = FirmasOperadorFalsas()
    let resultado = await provisionador(fixture, claves: runner).comprobar(
        cliente: cliente, firmador: FirmadorOperadorFalso(clave: brida, firmas: firmas)
    )
    guard case .listo = resultado else { Issue.record("no registró la clave con Brida ya activa"); return }
    #expect(await cliente.registrosHechos().count == 1)
    #expect(await cliente.registrosHechos().first?.firma == nil)
    #expect(await firmas.solicitadas().isEmpty)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_recompilacionEquivalenteConservaElBinarioYLaClave() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    let hashFuente = huella(Data("fuente-a".utf8))
    await runner.encolar(clave, para: hashFuente)
    let cliente = try clienteInicial()
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    let manager = provisionador(fixture, claves: runner)
    let inicial = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo = inicial else { Issue.record("no instaló el binario inicial"); return }
    let antes = try Data(contentsOf: fixture.helperInstalado)
    let manifiestoAntes = try Data(contentsOf: fixture.manifiestoInstalado)

    try fixture.ponerPaquete(fuente: "fuente-a", binario: "recompilacion-equivalente")
    let resultado = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo = resultado else { Issue.record("la recompilación equivalente alteró el alta"); return }
    #expect(try Data(contentsOf: fixture.helperInstalado) == antes)
    #expect(try Data(contentsOf: fixture.manifiestoInstalado) == manifiestoAntes)
    #expect(await cliente.registrosHechos().count == 1)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_rechazaManifiestoInvalidoOFirmaAusente() async throws {
    for caso in ["huella", "arquitectura", "firma"] {
        let fixture = try FixtureProvisionOperador()
        defer { fixture.limpiar() }
        if caso == "huella" {
            try fixture.alterarManifiesto(huellaFuente: "sha256-invalida")
        } else if caso == "arquitectura" {
            try fixture.alterarManifiesto(arquitectura: "x86_64")
        }
        let runner = ClavesOperadorFalsas()
        let cliente = try clienteInicial()
        let firmaValida = caso != "firma"
        let manager = ProvisionadorGestorOperador(
            carpetaPersonal: fixture.casa, bundle: fixture.bundle,
            ejecutarClave: { _, _ in try await runner.siguiente(para: huella(Data("fuente-a".utf8))) },
            verificarFirma: { _ in firmaValida }, validarPaquete: { _ in true }
        )
        let resultado = await manager.comprobar(
            cliente: cliente,
            firmador: FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
        )
        guard case .fallo = resultado else {
            Issue.record("aceptó un manifiesto o una firma inválidos: \(caso)")
            continue
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.helperInstalado.path))
        #expect(await cliente.registrosHechos().isEmpty)
    }
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_cambioDeFuenteRotaConFirmaDeBrida() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let claveAnterior = try claveOperadorPrueba()
    let claveNueva = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    let hashA = huella(Data("fuente-a".utf8))
    let hashB = huella(Data("fuente-b".utf8))
    await runner.encolar(claveAnterior, para: hashA)
    await runner.encolar(claveNueva, para: hashB)
    let estadoAnterior = try estadoOperador(registrada: true, huella: claveAnterior.huella,
                                             registradaAlgunaVez: true)
    let brida = try claveBridaPrueba()
    let cliente = try clienteInicial(brida: brida.huella, operador: estadoAnterior)
    let firmas = FirmasOperadorFalsas()
    let firmador = FirmadorOperadorFalso(clave: brida, firmas: firmas)
    let manager = provisionador(fixture, claves: runner)
    let sinCambios = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo = sinCambios else { Issue.record("no reconoció la clave ya registrada"); return }

    try fixture.ponerPaquete(fuente: "fuente-b", binario: "ejecutable-b")
    let rotada = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let final) = rotada else { Issue.record("no completó la rotación firmada"); return }
    #expect(final.huellaClave == claveNueva.huella)
    #expect(await firmas.solicitadas() == [claveNueva.huella])
    let registros = await cliente.registrosHechos()
    #expect(registros.count == 1)
    #expect(registros.first?.firma?.dominio == "real")
}

/// Un proceso del usuario puede dejar su propio binario y un manifiesto coherente con él.
nonisolated private func suplantarFirmador(_ fixture: FixtureProvisionOperador, binario: Data) throws {
    let original = try JSONDecoder().decode(ManifestoGestorOperador.self,
                                            from: Data(contentsOf: fixture.manifiestoInstalado))
    let falso = ManifestoGestorOperador(versionDeclarada: original.versionDeclarada,
                                        huellaFuente: original.huellaFuente,
                                        huellaBinario: huella(binario), arquitectura: original.arquitectura)
    try binario.write(to: fixture.helperInstalado)
    guard chmod(fixture.helperInstalado.path, 0o700) == 0 else {
        throw ErrorProvisionOperador.escritura("chmod de prueba")
    }
    try JSONEncoder().encode(falso).write(to: fixture.manifiestoInstalado)
}

/// `seRepone`: el impostor devuelve el binario legítimo a su sitio mientras se ejecuta.
@Test(.estadoDePruebaPropio, arguments: [true, false], [true, false])
nonisolated func provisionFirmador_nuncaAvalaLaClaveDeUnBinarioSuplantado(claveConservada: Bool, seRepone: Bool) async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let registrada = try claveOperadorPrueba()
    let legitima = claveConservada ? registrada : try claveOperadorPrueba()
    let impostora = try claveOperadorPrueba()
    let binarioFalso = Data("impostor".utf8)
    let brida = try claveBridaPrueba()
    let firmas = FirmasOperadorFalsas()
    let firmador = FirmadorOperadorFalso(clave: brida, firmas: firmas)
    let cliente = try clienteInicial(brida: brida.huella, operador: estadoOperador(
        registrada: true, huella: registrada.huella, registradaAlgunaVez: true))
    let inicial = ProvisionadorGestorOperador(carpetaPersonal: fixture.casa, bundle: fixture.bundle,
                                             ejecutarClave: { _, _ in registrada }, verificarFirma: { _ in true },
                                             validarPaquete: { _ in true })
    guard case .listo = await inicial.comprobar(cliente: cliente, firmador: firmador) else {
        Issue.record("no instaló el binario inicial"); return
    }
    try suplantarFirmador(fixture, binario: binarioFalso)

    let manager = ProvisionadorGestorOperador(
        carpetaPersonal: fixture.casa, bundle: fixture.bundle,
        ejecutarClave: { binario, _ in
            guard try Data(contentsOf: binario) == binarioFalso else { return legitima }
            if seRepone { try Data("ejecutable-a".utf8).write(to: binario) }
            return impostora
        },
        verificarFirma: { _ in true }, validarPaquete: { _ in true })
    guard case .listo(let final) = await manager.comprobar(cliente: cliente, firmador: firmador) else {
        Issue.record("no reparó el binario suplantado"); return
    }
    #expect(final.huellaClave == legitima.huella)
    #expect(await firmas.solicitadas() == (claveConservada ? [] : [legitima.huella]))
    #expect(try Data(contentsOf: fixture.helperInstalado) == Data("ejecutable-a".utf8))
}

/// Sustituye la carpeta justo antes del segundo lanzamiento; con `seRepone`, la restaura antes de validar el hijo.
@Test(.estadoDePruebaPropio, arguments: [true, false])
nonisolated func provisionFirmador_noAvalaSiElBinarioCambiaMientrasSeConsulta(seRepone: Bool) async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let respuesta = try JSONSerialization.data(withJSONObject: ["clave_publica": clave.base64])
    let paqueteHelper = try fixture.ponerPaqueteFirmado(
        fuente: "fuente-a", codigoHelper: codigoCImprime(Data(respuesta + Data([0x0A])))
    )
    let brida = try claveBridaPrueba()
    let antigua = try claveOperadorPrueba()
    let firmas = FirmasOperadorFalsas()
    let cliente = try clienteInicial(brida: brida.huella, operador: estadoOperador(
        registrada: true, huella: antigua.huella, registradaAlgunaVez: true))
    let marca = fixture.raiz.appendingPathComponent("marca-impostor")
    let falso = fixture.raiz.appendingPathComponent("firmador-impostor")
    try fixture.compilarYCerrarFirma(
        codigo: codigoCImprimeYMarca(Data(respuesta + Data([0x0A])), marca: marca), destino: falso
    )
    let directorio = fixture.helperInstalado.deletingLastPathComponent()
    let sustitucion = SustitucionDirectorioFirmador(
        directorioReal: directorio,
        respaldo: directorio.deletingLastPathComponent().appendingPathComponent(".gestor-modelos-original"),
        carpetaFalsa: directorio.deletingLastPathComponent().appendingPathComponent(".gestor-modelos-falso"),
        binarioFalso: falso,
        reponer: seRepone
    )
    let puntos = ProcesoFirmadorOperador.PuntosControl(
        antesDeLanzar: { try sustitucion.antesDelLanzamiento() },
        despuesDeLanzarSuspendido: { _ in try sustitucion.despuesDelLanzamiento() }
    )
    let manager = ProvisionadorGestorOperador(
        carpetaPersonal: fixture.casa, bundle: fixture.bundle,
        validarPaquete: selloEnOrden, puntosControlProceso: puntos
    )
    let resultado = await manager.comprobar(
        cliente: cliente, firmador: FirmadorOperadorFalso(clave: brida, firmas: firmas))
    guard case .fallo = resultado else {
        Issue.record("aceptó la clave del proceso cargado durante el intercambio de carpeta")
        return
    }
    #expect(sustitucion.numeroDeLanzamientos() == 2)
    #expect(!FileManager.default.fileExists(atPath: marca.path))
    #expect(await firmas.solicitadas().isEmpty)
    #expect(await cliente.registrosHechos().isEmpty)
    if seRepone {
        #expect(try Data(contentsOf: fixture.helperInstalado) == Data(contentsOf: paqueteHelper))
    }
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_falloTrasPromoverBinarioRestauraBinarioYManifiestoAnteriores() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    await runner.encolar(clave, para: huella(Data("fuente-a".utf8)))
    let cliente = try clienteInicial()
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    let inicial = await provisionador(fixture, claves: runner).comprobar(cliente: cliente, firmador: firmador)
    guard case .listo = inicial else { Issue.record("no instaló el binario base"); return }
    let binarioAnterior = try Data(contentsOf: fixture.helperInstalado)
    let manifiestoAnterior = try Data(contentsOf: fixture.manifiestoInstalado)
    try fixture.ponerPaquete(fuente: "fuente-b", binario: "ejecutable-b")
    let manager = provisionador(fixture, claves: runner) { paso in
        if case .binarioPromovido = paso { throw ErrorProvisionOperador.procesoNoValido }
    }
    let resultado = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .fallo = resultado else { Issue.record("el fallo intermedio no se informó"); return }
    #expect(try Data(contentsOf: fixture.helperInstalado) == binarioAnterior)
    #expect(try Data(contentsOf: fixture.manifiestoInstalado) == manifiestoAnterior)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_falloTrasPromoverManifiestoRestauraBinarioYManifiestoAnteriores() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    await runner.encolar(clave, para: huella(Data("fuente-a".utf8)))
    let cliente = try clienteInicial()
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    guard case .listo = await provisionador(fixture, claves: runner).comprobar(
        cliente: cliente, firmador: firmador
    ) else {
        Issue.record("no instaló el binario base antes de probar la vuelta atrás")
        return
    }
    let binarioAnterior = try Data(contentsOf: fixture.helperInstalado)
    let manifiestoAnterior = try Data(contentsOf: fixture.manifiestoInstalado)
    try fixture.ponerPaquete(fuente: "fuente-b", binario: "ejecutable-b")
    let manager = provisionador(fixture, claves: runner) { paso in
        if case .manifiestoPromovido = paso { throw ErrorProvisionOperador.procesoNoValido }
    }

    let resultado = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .fallo = resultado else {
        Issue.record("el fallo tras promover el manifiesto no se informó")
        return
    }
    #expect(try Data(contentsOf: fixture.helperInstalado) == binarioAnterior)
    #expect(try Data(contentsOf: fixture.manifiestoInstalado) == manifiestoAnterior)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_reparaBinarioDaniadoSinPermisoYEnlaceSimbolico() async throws {
    for mutacion in ["dañado", "sin-ejecucion", "ilegible", "manifiesto-ilegible", "enlace"] {
        let fixture = try FixtureProvisionOperador()
        defer { fixture.limpiar() }
        let clave = try claveOperadorPrueba()
        let runner = ClavesOperadorFalsas()
        let hashFuente = huella(Data("fuente-a".utf8))
        await runner.encolar(clave, para: hashFuente)
        let cliente = try clienteInicial()
        let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
        let manager = provisionador(fixture, claves: runner)
        guard case .listo = await manager.comprobar(cliente: cliente, firmador: firmador) else {
            Issue.record("no instaló el helper inicial para \(mutacion)"); continue
        }
        switch mutacion {
        case "dañado":
            try Data("alterado".utf8).write(to: fixture.helperInstalado)
        case "sin-ejecucion":
            guard chmod(fixture.helperInstalado.path, 0o600) == 0 else {
                Issue.record("no pudo quitar el bit de ejecución"); continue
            }
        case "ilegible", "manifiesto-ilegible":
            let ruta = mutacion == "ilegible" ? fixture.helperInstalado : fixture.manifiestoInstalado
            guard chmod(ruta.path, mutacion == "ilegible" ? 0o100 : 0) == 0 else {
                Issue.record("no pudo quitar el permiso de lectura"); continue
            }
        default:
            let alternativo = fixture.raiz.appendingPathComponent("fuera-del-destino")
            try Data("conservar".utf8).write(to: alternativo)
            try FileManager.default.removeItem(at: fixture.helperInstalado)
            guard symlink(alternativo.path, fixture.helperInstalado.path) == 0 else {
                Issue.record("no pudo preparar el enlace simbólico"); continue
            }
        }
        let reparado = await manager.comprobar(cliente: cliente, firmador: firmador)
        guard case .listo = reparado else { Issue.record("no reparó \(mutacion)"); continue }
        #expect(try Data(contentsOf: fixture.helperInstalado) == Data("ejecutable-a".utf8))
        var estado = stat()
        #expect(lstat(fixture.helperInstalado.path, &estado) == 0)
        #expect((estado.st_mode & S_IFMT) == S_IFREG)
        #expect((estado.st_mode & 0o111) != 0)
        if mutacion == "enlace" {
            #expect(try Data(contentsOf: fixture.raiz.appendingPathComponent("fuera-del-destino")) == Data("conservar".utf8))
        }
    }
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_clavePerdidaGeneraUnaNuevaYLaRegistraConAval() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let anterior = try claveOperadorPrueba()
    let nueva = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    let hashFuente = huella(Data("fuente-a".utf8))
    await runner.encolar(anterior, para: hashFuente)
    await runner.encolar(nueva, para: hashFuente)
    let estado = try estadoOperador(registrada: true, huella: anterior.huella,
                                    registradaAlgunaVez: true)
    let brida = try claveBridaPrueba()
    let cliente = try clienteInicial(brida: brida.huella, operador: estado)
    let firmas = FirmasOperadorFalsas()
    let firmador = FirmadorOperadorFalso(clave: brida, firmas: firmas)
    let manager = provisionador(fixture, claves: runner)
    guard case .listo = await manager.comprobar(cliente: cliente, firmador: firmador) else {
        Issue.record("no reconoció la clave anterior"); return
    }
    let resultado = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .listo(let registrada) = resultado else { Issue.record("no reparó la clave perdida"); return }
    #expect(registrada.huellaClave == nueva.huella)
    #expect(await firmas.solicitadas() == [nueva.huella])
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_llaveBloqueadaNoAbreBucleDeIntentos() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let llamadas = ContadorLlamadas()
    let manager = ProvisionadorGestorOperador(
        carpetaPersonal: fixture.casa, bundle: fixture.bundle,
        ejecutarClave: { _, _ in
            await llamadas.incrementar()
            throw ErrorProvisionOperador.llaveroNoDisponible
        }, verificarFirma: { _ in true }, validarPaquete: { _ in true },
        ahora: { Date(timeIntervalSince1970: 1_000) }
    )
    let cliente = try clienteInicial()
    let firmador = FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    let primero = await manager.comprobar(cliente: cliente, firmador: firmador)
    let segundo = await manager.comprobar(cliente: cliente, firmador: firmador)
    guard case .fallo(let mensaje) = primero else { Issue.record("no mostró el bloqueo del llavero"); return }
    #expect(mensaje.localizedCaseInsensitiveContains("llavero"))
    guard case .reintentoAplazado = segundo else { Issue.record("no limitó el reintento"); return }
    #expect(await llamadas.total() == 1)
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_comprobacionNoReviveUnaClaveRevocadaExpresamente() async throws {
    let fixture = try FixtureProvisionOperador()
    defer { fixture.limpiar() }
    let clave = try claveOperadorPrueba()
    let runner = ClavesOperadorFalsas()
    await runner.encolar(clave, para: huella(Data("fuente-a".utf8)))
    let revocada = try estadoOperador(registrada: false, huella: clave.huella,
                                     registradaAlgunaVez: true, revocadaEl: "2026-12-26 10:00:00")
    let cliente = try clienteInicial(operador: revocada)
    let manager = provisionador(fixture, claves: runner)
    let resultado = await manager.comprobar(
        cliente: cliente, firmador: FirmadorOperadorFalso(clave: try claveBridaPrueba(), firmas: FirmasOperadorFalsas())
    )
    guard case .revocada(let estado) = resultado else { Issue.record("la salud reactivó una clave revocada"); return }
    #expect(estado.revocadaEl != nil)
    #expect(await cliente.registrosHechos().isEmpty)
}

private actor ContadorLlamadas {
    private var valor = 0
    func incrementar() { valor += 1 }
    func total() -> Int { valor }
}

@Test(.estadoDePruebaPropio) nonisolated func provisionFirmador_firmaAutomaticaDeAltaSoloAdmiteProduccionYAccionDeclarada() async throws {
    let almacenamiento = AlmacenMemoriaFirmaBrida()
    let motor = MotorFirmaBridaSimulado()
    let huellaOperador = "sha256:" + String(repeating: "a", count: 32)
    let produccion = FirmaBrida(almacenamiento: almacenamiento, motor: motor,
                                nonce: { "nonce-alta-operador-0001" }, dominio: { "real" })
    await produccion.actualizarAccionesPermitidas([AccionFirmableBrida.operadorRegistrar.rawValue])
    _ = try await produccion.asegurarClave()
    let firma = try await produccion.firmarRegistroOperador(huella: huellaOperador)
    let esperado = FirmaBrida.mensajeDominio("real", accion: "operador.registrar", huella: huellaOperador,
                                             fecha: firma.fecha, nonce: firma.nonce)
    #expect(firma.dominio == "real")
    #expect(await motor.mensajesFirmados() == [esperado])

    await produccion.actualizarAccionesPermitidas([])
    do {
        _ = try await produccion.firmarRegistroOperador(huella: huellaOperador)
        Issue.record("firmó una acción retirada de la allowlist")
    } catch let error as ErrorFirmaBrida {
        #expect(error == .accionNoPermitida)
    }

    let ranura = FirmaBrida(almacenamiento: almacenamiento, motor: motor,
                            nonce: { "nonce-alta-operador-0002" }, dominio: { "ranura:1" })
    await ranura.actualizarAccionesPermitidas([AccionFirmableBrida.operadorRegistrar.rawValue])
    do {
        _ = try await ranura.firmarRegistroOperador(huella: huellaOperador)
        Issue.record("firmó una alta de operador fuera del dominio real")
    } catch let error as ErrorFirmaBrida {
        #expect(error == .accionNoPermitida)
    }
}
