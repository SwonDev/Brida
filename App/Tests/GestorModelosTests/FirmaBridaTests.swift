import Foundation
import GestorModelosCore
import LocalAuthentication
import Security
import SeguridadLlaveroBrida
import Testing
@testable import GestorModelos

nonisolated struct FirmadorFalsoBrida: FirmadorConfirmacionesBrida {
    private static let clave = ClavePublicaFirmaBrida(
        der: Data([0x30, 0x00]), base64: Data([0x30, 0x00]).base64EncodedString(),
        huella: "sha256:prueba"
    )

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { Self.clave }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { Self.clave }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { Self.clave }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { huella == Self.clave.huella }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}

    func firmar(accion: String, huella: String,
                confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        guard confirmacion?.autoriza(accion: accion, huella: huella) == true else {
            throw ErrorFirmaBrida.confirmacionHumanaAusente
        }
        guard AccionFirmableBrida.desdeNombre(accion) != nil else { throw ErrorFirmaBrida.accionNoPermitida }
        guard !huella.isEmpty else { throw ErrorFirmaBrida.huellaVacia }
        let nonce = "nonce-prueba-0001"
        let bytes = FirmaBrida.mensaje(accion: accion, huella: huella,
                                       fecha: "1970-01-01T00:00:00Z", nonce: nonce)
        return DatosFirmaBrida(fecha: "1970-01-01T00:00:00Z", nonce: nonce,
                               valor: bytes.base64EncodedString())
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida {
        guard confirmacion?.autoriza(accion: "firma.rotar", huella: huellaClaveActual) == true else {
            throw ErrorFirmaBrida.confirmacionHumanaAusente
        }
        return DatosFirmaBrida(fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-rotacion",
                               valor: Data(clavePublicaNueva.utf8).base64EncodedString())
    }
}

nonisolated final class AlmacenMemoriaFirmaBrida: AlmacenClaveFirmaBrida, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valores: [String: Data] = [:]
    private var ranurasLeidasConAutorizacion: [String] = []

    func leer(slot: String) throws -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return valores[slot]
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        leerConAutorizacionSincrono(slot: slot)
    }

    private func leerConAutorizacionSincrono(slot: String) -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        ranurasLeidasConAutorizacion.append(slot)
        return valores[slot]
    }

    func lecturasAutorizadas() -> [String] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return ranurasLeidasConAutorizacion
    }

    func copiaValores() -> [String: Data] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return valores
    }

    func guardar(_ datos: Data, slot: String) throws {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        valores[slot] = datos
    }

    func borrar(slot: String) throws {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        valores.removeValue(forKey: slot)
    }
}

nonisolated final class MotorFirmaBridaSimulado: MotorCriptograficoFirmaBrida, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var mensajes: [Data] = []
    private let claveDER = Data([0x30, 0x00])
    private let firmaDER: Data

    init(bytesFirma: Int = 64) {
        firmaDER = Data(repeating: 0xA5, count: bytesFirma)
    }

    func generar() throws -> MaterialClaveFirmaBrida {
        MaterialClaveFirmaBrida(representacion: Data([0x01]), clavePublicaDER: claveDER)
    }

    func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida {
        MaterialClaveFirmaBrida(representacion: representacion, clavePublicaDER: claveDER)
    }

    func firmar(_ mensaje: Data, clave: Data) throws -> Data {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        mensajes.append(mensaje)
        return firmaDER
    }

    func mensajesFirmados() -> [Data] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return mensajes
    }
}

nonisolated final class SecuenciaNonceFirmaBrida: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valores: [String]

    init(_ valores: [String]) { self.valores = valores }

    func siguiente() throws -> String {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        guard !valores.isEmpty else { throw ErrorFirmaBrida.errorSistema("Secuencia de nonce agotada.") }
        return valores.removeFirst()
    }
}

/// Operaciones acotadas al llavero temporal de prueba. La implementación real usa la API
/// Security con una ruta explícita; nunca consulta ni modifica la lista del usuario.
nonisolated protocol EjecutorSeguridadLlavero {
    @discardableResult
    func ejecutar(_ argumentos: [String], en carpeta: URL) throws -> String
}

nonisolated struct EjecutorSeguridadSistema: EjecutorSeguridadLlavero {
    @discardableResult
    func ejecutar(_ argumentos: [String], en carpeta: URL) throws -> String {
        guard let operacion = argumentos.first else {
            throw LlaveroTemporalPrueba.Fallo.secuencia("falta la operación")
        }
        if operacion == "list-keychains" {
            throw LlaveroTemporalPrueba.Fallo.listaUsuarioProhibida
        }
        guard let ruta = argumentos.last,
              URL(fileURLWithPath: ruta).deletingLastPathComponent().standardizedFileURL
                == carpeta.standardizedFileURL else {
            throw LlaveroTemporalPrueba.Fallo.secuencia("ruta fuera del sandbox temporal")
        }

        var interaccionAnterior = DarwinBoolean(true)
        let estadoAnterior = brida_leer_interfaz(&interaccionAnterior)
        guard brida_fijar_interfaz(false) == errSecSuccess else {
            throw LlaveroTemporalPrueba.Fallo.security(errSecInteractionNotAllowed)
        }
        defer {
            if estadoAnterior == errSecSuccess {
                _ = brida_fijar_interfaz(interaccionAnterior.boolValue)
            }
        }

        switch operacion {
        case "create-keychain":
            guard argumentos.count == 4, argumentos[1] == "-p", !argumentos[2].isEmpty else {
                throw LlaveroTemporalPrueba.Fallo.secuencia("create-keychain sin contraseña o ruta explícita")
            }
            let clave = Data(argumentos[2].utf8)
            let estado = ruta.withCString { rutaPtr in
                clave.withUnsafeBytes { clavePtr in
                    brida_crear_llavero(rutaPtr, clavePtr.baseAddress, UInt32(clave.count))
                }
            }
            guard estado == errSecSuccess else {
                throw LlaveroTemporalPrueba.Fallo.security(estado)
            }
            return ""
        case "unlock-keychain":
            guard argumentos.count == 4, argumentos[1] == "-p", !argumentos[2].isEmpty else {
                throw LlaveroTemporalPrueba.Fallo.secuencia("unlock-keychain sin contraseña o ruta explícita")
            }
            let clave = Data(argumentos[2].utf8)
            let estado = ruta.withCString { rutaPtr in
                clave.withUnsafeBytes { clavePtr in
                    brida_desbloquear_llavero(rutaPtr, clavePtr.baseAddress, UInt32(clave.count))
                }
            }
            guard estado == errSecSuccess else { throw LlaveroTemporalPrueba.Fallo.security(estado) }
            return ""
        case "delete-keychain":
            guard argumentos.count == 2 else {
                throw LlaveroTemporalPrueba.Fallo.secuencia("delete-keychain requiere una ruta explícita")
            }
            let estado = ruta.withCString { brida_borrar_llavero($0) }
            guard estado == errSecSuccess else { throw LlaveroTemporalPrueba.Fallo.security(estado) }
            return ""
        default:
            throw LlaveroTemporalPrueba.Fallo.secuencia("orden no permitida: \(operacion)")
        }
    }
}

/// Llavero de un solo uso bajo el HOME aislado de BRIDA_TMP. Usa la API Security con ruta absoluta y
/// jamás entra en la lista de búsqueda real; si falta el sandbox, la prueba se detiene sin crear nada.
nonisolated struct LlaveroTemporalPrueba {
    nonisolated enum Fallo: Error, CustomStringConvertible {
        case security(OSStatus)
        case generacionContrasena
        case listaUsuarioProhibida
        case sandboxAusente
        case secuencia(String)
        case limpieza([String])

        var description: String {
            switch self {
            case .security(let codigo):
                return "la API Security terminó con código \(codigo)"
            case .generacionContrasena:
                return "no se pudo generar la contraseña del llavero temporal"
            case .listaUsuarioProhibida:
                return "la prueba tiene prohibido consultar o modificar la lista de búsqueda del usuario"
            case .sandboxAusente:
                return "falta BRIDA_TMP o HOME aislado; no se crea el llavero de prueba fuera del sandbox"
            case .secuencia(let detalle):
                return "operación de llavero temporal no válida: \(detalle)"
            case .limpieza(let errores):
                return "la limpieza del llavero temporal falló: " + errores.joined(separator: "; ")
            }
        }
    }

    let carpeta: URL
    let ruta: String
    let contrasena: String
    let seguridad: any EjecutorSeguridadLlavero

    static func crear(
        seguridad: any EjecutorSeguridadLlavero = EjecutorSeguridadSistema(),
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> LlaveroTemporalPrueba {
        let contrasena = try contrasenaAleatoria()
        let carpeta = try carpetaBase(entorno: entorno)
            .appendingPathComponent("brida-llavero-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let temporal = LlaveroTemporalPrueba(
            carpeta: carpeta,
            ruta: carpeta.appendingPathComponent(
                "brida-prueba-\(UUID().uuidString).keychain-db"
            ).path,
            contrasena: contrasena,
            seguridad: seguridad
        )
        do {
            try seguridad.ejecutar(
                ["create-keychain", "-p", temporal.contrasena, temporal.ruta], en: carpeta
            )
            // Crear y desbloquear usando exclusivamente la ruta del sandbox.
            try seguridad.ejecutar(
                ["unlock-keychain", "-p", temporal.contrasena, temporal.ruta], en: carpeta
            )
            return temporal
        } catch {
            // Misma limpieza ordenada que el teardown, con el fallo original incluido.
            throw Fallo.limpieza(temporal.erroresDeLimpieza(errorInicial: error))
        }
    }

    /// Teardown: limpia siempre, en orden, y lanza todos los errores juntos al final.
    func borrar() throws {
        let errores = erroresDeLimpieza()
        guard errores.isEmpty else { throw Fallo.limpieza(errores) }
    }

    /// Ejecuta el borrado y la retirada del sandbox aunque uno falle.
    func erroresDeLimpieza(errorInicial: Error? = nil) -> [String] {
        var errores: [String] = []
        if let errorInicial {
            errores.append("fallo durante la preparación del llavero temporal: \(errorInicial)")
        }

        // Borrar solo el llavero temporal propio, nunca uno ajeno.
        do {
            try seguridad.ejecutar(["delete-keychain", ruta], en: carpeta)
        } catch {
            errores.append("no se pudo borrar el llavero temporal \(ruta): \(error)")
        }

        // Retirar su carpeta aunque el borrado anterior haya fallado.
        if FileManager.default.fileExists(atPath: carpeta.path) {
            do {
                try FileManager.default.removeItem(at: carpeta)
            } catch {
                errores.append("no se pudo retirar la carpeta temporal \(carpeta.path): \(error)")
            }
        }

        return errores
    }

    private static func carpetaBase(entorno: [String: String]) throws -> URL {
        guard let raiz = entorno["BRIDA_TMP"], raiz.hasPrefix("/"),
              let rutaHome = entorno["HOME"], rutaHome.hasPrefix("/"),
              let usuario = getpwuid(getuid()) else {
            throw Fallo.sandboxAusente
        }
        let baseTemporal = URL(fileURLWithPath: raiz, isDirectory: true).standardizedFileURL
        let homeAislado = URL(fileURLWithPath: rutaHome, isDirectory: true).standardizedFileURL
        let homeCanonico = String(cString: usuario.pointee.pw_dir)
        guard homeAislado.path != baseTemporal.path,
              homeAislado.path.hasPrefix(baseTemporal.path + "/"),
              homeAislado.path != homeCanonico else {
            throw Fallo.sandboxAusente
        }
        return homeAislado.appendingPathComponent(".brida-llaveros", isDirectory: true)
    }

    private static func contrasenaAleatoria() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Fallo.generacionContrasena
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

}

/// Doble de las operaciones del llavero temporal: exige la secuencia de creación y desbloqueo,
/// comprueba una ruta explícita y permite forzar fallos sin invocar Security.
nonisolated final class SeguridadFalsaPrueba: EjecutorSeguridadLlavero, @unchecked Sendable {
    nonisolated enum Fallo: Error, CustomStringConvertible {
        case creacion, borrado
        case secuencia(String)

        var description: String {
            switch self {
            case .creacion: return "la seguridad falsa rechazó create-keychain"
            case .borrado: return "la seguridad falsa rechazó delete-keychain"
            case .secuencia(let detalle): return "secuencia de preparación incorrecta: \(detalle)"
            }
        }
    }

    static let preparacionObligatoria = ["create-keychain", "unlock-keychain"]
    private let cerrojo = NSLock()
    private var llamadas: [[String]] = []
    private var preparacion: [String] = []
    private var rutaCreada: String?
    var fallaCreacion = false
    var fallaBorrado = false

    init() {}

    private func validarNombre(_ ruta: String) throws {
        let nombre = (ruta as NSString).lastPathComponent
        guard nombre.hasPrefix("brida-prueba-"), nombre.hasSuffix(".keychain-db") else {
            throw Fallo.secuencia("nombre de llavero de prueba no válido: \(nombre)")
        }
    }
    private func exigir(_ esperada: [String]) throws {
        guard preparacion == esperada else {
            throw Fallo.secuencia("se esperaba \(esperada) y se vio \(preparacion)")
        }
    }

    @discardableResult
    func ejecutar(_ argumentos: [String], en carpeta: URL) throws -> String {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        llamadas.append(argumentos)
        switch argumentos.first {
        case "list-keychains":
            throw LlaveroTemporalPrueba.Fallo.listaUsuarioProhibida
        case "create-keychain":
            if fallaCreacion { throw Fallo.creacion }
            guard argumentos.count == 4, argumentos[1] == "-p", !argumentos[2].isEmpty else {
                throw Fallo.secuencia("create-keychain sin contraseña")
            }
            try validarNombre(argumentos[3])
            rutaCreada = argumentos[3]
            preparacion = ["create-keychain"]
            return ""
        case "unlock-keychain":
            try exigir(["create-keychain"])
            guard argumentos.count == 4, argumentos[1] == "-p",
                  !argumentos[2].isEmpty, argumentos[3] == rutaCreada else {
                throw Fallo.secuencia("unlock-keychain sin contraseña o ruta temporal")
            }
            try validarNombre(argumentos[3])
            preparacion.append("unlock-keychain")
            return ""
        case "delete-keychain":
            if rutaCreada != nil, preparacion != Self.preparacionObligatoria {
                throw Fallo.secuencia("no se borra sin desbloquear: \(preparacion)")
            }
            if fallaBorrado { throw Fallo.borrado }
            guard argumentos.count == 2, argumentos.last == rutaCreada else {
                throw Fallo.secuencia("delete-keychain sin la ruta temporal explícita")
            }
            return ""
        default:
            throw Fallo.secuencia("orden no simulada: \(argumentos.first ?? "")")
        }
    }

    func preparacionCompletada() -> [String] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return preparacion
    }

    func contieneLlamada(_ orden: String) -> Bool {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return llamadas.contains { $0.first == orden }
    }
}

@Suite("Confirmación firmada", .serialized, .estadoDePruebaPropio)
@MainActor
struct FirmaBridaTests {
    private func firmador(nonces: [String], bytesFirma: Int = 64) -> (FirmaBrida, MotorFirmaBridaSimulado) {
        let motor = MotorFirmaBridaSimulado(bytesFirma: bytesFirma)
        let secuencia = SecuenciaNonceFirmaBrida(nonces)
        let firmador = FirmaBrida(
            almacenamiento: AlmacenMemoriaFirmaBrida(), motor: motor,
            ahora: { Date(timeIntervalSince1970: 0) }, nonce: { try secuencia.siguiente() }
        )
        return (firmador, motor)
    }

    private var rutaInstalada: String {
        "/Users/prueba/Applications/Brida.app/Contents/MacOS/Brida"
    }

    private var firmaEstable: FirmaEjecutableBrida {
        FirmaEjecutableBrida(
            identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
            esAdHoc: false,
            hoja: "aa11",
            valida: true,
            sellada: .certificado("aa11")
        )
    }

    private func modo(
        _ bundleIdentifier: String? = SeleccionAlmacenFirmaBrida.bundleIDInstalado,
        ruta: String? = nil,
        argumentos: [String] = ["Brida"],
        procesoPrueba: Bool = false,
        firma: FirmaEjecutableBrida? = nil
    ) -> SeleccionAlmacenFirmaBrida.Modo {
        SeleccionAlmacenFirmaBrida.modo(
            bundleIdentifier: bundleIdentifier,
            rutaEjecutable: ruta ?? rutaInstalada,
            rutasInstaladas: SeleccionAlmacenFirmaBrida.rutasInstaladas(casa: "/Users/prueba"),
            argumentos: argumentos,
            procesoPrueba: procesoPrueba,
            firma: firma ?? firmaEstable
        )
    }

    @Test("solo la app instalada en Aplicaciones con firma estable usa el llavero real")
    func seleccionAlmacenConIdentidadAnclada() {
        #expect(modo() == .instalado)
        #expect(modo(ruta: "/Applications/Brida.app/Contents/MacOS/Brida") == .instalado)
        #expect(modo(argumentos: ["Brida", "--seccion=inicio"]) == .aislado)
        #expect(modo(argumentos: ["Brida", SeleccionAlmacenFirmaBrida.argumentoRegistroClavePruebas]) == .instalado)
        #expect(modo(argumentos: ["Brida", SeleccionAlmacenFirmaBrida.argumentoRegistroClavePruebas, "extra"]) == .aislado)

        let adHoc = FirmaEjecutableBrida(
            identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
            esAdHoc: true, hoja: nil, valida: true
        )
        #expect(modo(firma: adHoc) == .aislado)

        let sinCertificado = FirmaEjecutableBrida(
            identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
            esAdHoc: false, hoja: nil, valida: true
        )
        #expect(modo(firma: sinCertificado) == .aislado)

        let firmaRota = FirmaEjecutableBrida(
            identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
            esAdHoc: false, hoja: "aa11",
            valida: false, sellada: .certificado("aa11")
        )
        #expect(modo(firma: firmaRota) == .aislado)
        #expect(modo("dev.swon.brida.tests") == .aislado)
        #expect(modo(procesoPrueba: true) == .aislado)
    }

    @Test("una compilación sin certificado usa claves en archivos en cualquier carpeta, y solo si se declara así")
    func compilacionSinCertificado() {
        func adHoc(_ sellada: IdentidadSelladaBrida?, valida: Bool = true) -> FirmaEjecutableBrida {
            FirmaEjecutableBrida(identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
                                 esAdHoc: true, hoja: nil, valida: valida, sellada: sellada)
        }
        #expect(modo(firma: adHoc(.adHoc)) == .local)
        #expect(modo(ruta: "/Users/prueba/Otra carpeta/Brida.app/Contents/MacOS/Brida", firma: adHoc(.adHoc)) == .local)
        // Volver a firmar sin certificado una Brida firmada no abre este modo.
        #expect(modo(firma: adHoc(.equipo("ABCDE12345"))) == .aislado)
        #expect(modo(firma: adHoc(.adHoc, valida: false)) == .aislado)
        #expect(modo(argumentos: ["Brida", "--almacen=/tmp/x"], firma: adHoc(.adHoc)) == .aislado)
        #expect(modo(procesoPrueba: true, firma: adHoc(.adHoc)) == .aislado)
        #expect(modo("dev.swon.brida.pruebas", firma: adHoc(.adHoc)) == .aislado)
        // Una firma con certificado que se declara ad hoc no baja su garantía en silencio.
        let firmada = FirmaEjecutableBrida(identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado,
                                           esAdHoc: false, hoja: "aa11", valida: true, sellada: .adHoc)
        #expect(modo(firma: firmada) == .aislado)
    }

    @Test("publicada con el certificado del proyecto, guarda sus claves en archivos: el llavero no la reconocería de una versión a otra")
    func certificadoDelProyecto() {
        func firmada(hoja: String, _ sellada: IdentidadSelladaBrida, valida: Bool = true) -> FirmaEjecutableBrida {
            FirmaEjecutableBrida(identificador: SeleccionAlmacenFirmaBrida.bundleIDInstalado, esAdHoc: false, hoja: hoja,
                                 valida: valida, sellada: sellada)
        }
        #expect(modo(firma: firmada(hoja: "aa11", .proyecto("aa11"))) == .local)
        #expect(modo(firma: firmada(hoja: "bb22", .proyecto("aa11"))) == .aislado, "Vuelta a firmar por otro")
        #expect(modo(firma: firmada(hoja: "aa11", .proyecto("aa11"), valida: false)) == .aislado)
    }

    @Test("una copia con el mismo bundle id fuera de Aplicaciones no usa el llavero real")
    func copiaFueraDeApplicationsNoUsaElLlaveroReal() {
        #expect(modo(ruta: "/tmp/GestorModelos") == .aislado)
        #expect(modo(ruta: "/Users/prueba/Applications/Brida Pruebas.app/Contents/MacOS/Brida") == .aislado)
        #expect(modo(ruta: "/Users/prueba/Applications/Brida Pruebas.app.antes-20261126T093031Z/Contents/MacOS/Brida") == .aislado)
        #expect(modo(ruta: "/Users/prueba/Applications/Brida.app.respaldo-20261126T100403Z/Contents/MacOS/Brida") == .aislado)
        #expect(modo(ruta: "") == .aislado)
    }

    @Test("sin bundle o con la firma de otro ejecutable se usa el almacén aislado")
    func sinBundleOFirmaAjenaSeAisla() {
        #expect(modo(nil) == .aislado)
        let firmaAjena = FirmaEjecutableBrida(
            identificador: "app.GestorModelosTests", esAdHoc: false,
            hoja: "aa11", valida: true, sellada: .certificado("aa11")
        )
        #expect(modo(firma: firmaAjena) == .aislado)
    }

    @Test("un proceso de pruebas se detecta por entorno, ruta o extensión del bundle")
    func procesoDePruebaSeDetecta() {
        #expect(SeleccionAlmacenFirmaBrida.esProcesoDePrueba(
            entorno: ["SWIFT_TESTING": "1"], rutaEjecutable: rutaInstalada, extensionBundle: "app"
        ))
        #expect(SeleccionAlmacenFirmaBrida.esProcesoDePrueba(
            entorno: ["XCTestBundlePath": "/tmp/X.xctest"], rutaEjecutable: rutaInstalada,
            extensionBundle: "app"
        ))
        #expect(SeleccionAlmacenFirmaBrida.esProcesoDePrueba(
            entorno: [:], rutaEjecutable: rutaInstalada, extensionBundle: "xctest"
        ))
        #expect(SeleccionAlmacenFirmaBrida.esProcesoDePrueba(
            entorno: [:],
            rutaEjecutable: "/tmp/GestorModelosTests.xctest/Contents/MacOS/GestorModelosTests",
            extensionBundle: "app"
        ))
        #expect(!SeleccionAlmacenFirmaBrida.esProcesoDePrueba(
            entorno: [:], rutaEjecutable: rutaInstalada, extensionBundle: "app"
        ))
    }

    @Test("fuera de la Brida instalada el llavero real ni se consulta ni bloquea")
    func llaveroRealNoSeConsultaEnPruebas() async throws {
        // El motivo del rechazo distingue «ni se intentó» de una consulta que falló o agotó su espera.
        let sinConsultar = ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.027"))
        let sinAutorizar = ErrorFirmaBrida.errorSistema(TextosZona02b.texto("zona02b.firmabridaswift.012"))
        let almacen = KeychainClaveFirmaBrida(esperaMaximaSegundos: 1)
        #expect(throws: sinConsultar) { try almacen.leer(slot: "activa") }
        await #expect(throws: sinAutorizar) { try await almacen.leerConAutorizacion(slot: "activa") }
        #expect(throws: sinConsultar) { try almacen.guardar(Data([0x01]), slot: "activa") }
        #expect(throws: sinConsultar) { try almacen.borrar(slot: "activa") }
    }

    @Test("el llavero bloquea la interfaz por defecto y solo la autoriza bajo petición")
    func politicaInterfazKeychain() {
        var consultaNormal: [String: Any] = [:]
        KeychainClaveFirmaBrida.aplicarPoliticaInterfaz(permitir: false, en: &consultaNormal)
        let contextoNormal = consultaNormal[kSecUseAuthenticationContext as String] as? LAContext
        #expect(contextoNormal?.interactionNotAllowed == true)

        var consultaExplicita: [String: Any] = [:]
        KeychainClaveFirmaBrida.aplicarPoliticaInterfaz(permitir: true, en: &consultaExplicita)
        let contextoExplicita = consultaExplicita[kSecUseAuthenticationContext as String] as? LAContext
        #expect(contextoExplicita?.interactionNotAllowed == false)
    }

    /// Ejecuta código de la API Security del proceso sin permitir que abra un diálogo:
    /// si algo pidiera autorización, fallaría en vez de esperar a una persona.
    private func sinPedirContrasena<T>(_ cuerpo: () throws -> T) rethrows -> T {
        var permitida = DarwinBoolean(true)
        let codigo = brida_leer_interfaz(&permitida)
        let anterior = codigo == errSecSuccess ? permitida.boolValue : true
        _ = brida_fijar_interfaz(false)
        defer { _ = brida_fijar_interfaz(anterior) }
        return try cuerpo()
    }

    @Test("el puente al llavero abre un llavero temporal propio y crea la ACL sin tocar el del usuario")
    func puenteLlavero() throws {
        let temporal = try LlaveroTemporalPrueba.crear()
        defer {
            do {
                try temporal.borrar()
            } catch {
                Issue.record("La lista de llaveros del usuario cambió al borrar el llavero temporal: \(error)")
            }
        }

        let apertura = sinPedirContrasena { () -> (SecKeychain?, OSStatus) in
            var codigo: OSStatus = errSecSuccess
            let llavero = temporal.ruta.withCString { brida_abrir_llavero($0, &codigo) }
            return (llavero, codigo)
        }
        guard let llavero = apertura.0, apertura.1 == errSecSuccess else {
            Issue.record("No se pudo abrir el llavero temporal de la prueba (\(apertura.1))")
            return
        }
        let estado = sinPedirContrasena { () -> (OSStatus, SecKeychainStatus) in
            var valor = SecKeychainStatus()
            let codigo = brida_estado_llavero(llavero, &valor)
            return (codigo, valor)
        }
        #expect(estado.0 == errSecSuccess)
        #expect(estado.1 & kSecUnlockStateStatus != 0)

        var estadoAcceso: OSStatus = errSecSuccess
        let acceso = sinPedirContrasena {
            brida_crear_acceso_local("Prueba del puente" as CFString, &estadoAcceso)
        }
        #expect(estadoAcceso == errSecSuccess)
        #expect(acceso != nil)
    }

    @Test("la guarda rechaza list-keychains y las pruebas no lanzan el binario security")
    func guardaListaLlavero() throws {
        let origen = try String(contentsOfFile: #filePath, encoding: .utf8)
        let llamadaProceso = "Pro" + "cess("
        let rutaSecurity = "/usr/bin/" + "security"
        #expect(!origen.contains(llamadaProceso))
        #expect(!origen.contains(rutaSecurity))
        let ejecutor = EjecutorSeguridadSistema()
        let sandbox = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BRIDA_TMP"] ?? "/", isDirectory: true)
        let rutaPrueba = sandbox.appendingPathComponent("no-usar.keychain-db").path
        var errorCapturado: String?
        do {
            try ejecutor.ejecutar(["list-keychains", "-d", "user", "-s", rutaPrueba], en: sandbox)
            Issue.record("la guarda debía impedir list-keychains")
        } catch {
            errorCapturado = String(describing: error)
        }
        #expect(errorCapturado == LlaveroTemporalPrueba.Fallo.listaUsuarioProhibida.description)
    }

    @Test("crear y borrar usa solo una ruta temporal explícita")
    func llaveroTemporalConRutaExplicita() throws {
        let seguridad = SeguridadFalsaPrueba()
        let temporal = try LlaveroTemporalPrueba.crear(seguridad: seguridad)
        defer { try? FileManager.default.removeItem(at: temporal.carpeta) }
        let home = try #require(ProcessInfo.processInfo.environment["HOME"])
        let raizTemporal = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"])
        #expect(temporal.carpeta.path.hasPrefix(home + "/.brida-llaveros/"))
        #expect(temporal.carpeta.path.hasPrefix(raizTemporal + "/"))
        #expect(temporal.ruta.hasPrefix(temporal.carpeta.path + "/"))
        #expect(temporal.ruta.hasSuffix(".keychain-db"))
        #expect(!temporal.ruta.contains("login.keychain"))
        #expect(!seguridad.contieneLlamada("list-keychains"))
        try temporal.borrar()
        #expect(seguridad.contieneLlamada("delete-keychain"))
    }

    @Test("el preflight se activa por entorno si SwiftUI consume el argumento")
    func preflightLlaveroAceptaArgumentoConsumidoPorSwiftUI() {
        let argumentosSinOrden = ["Brida"]
        let entornoInstalador = ["BRIDA_VERIFICAR_LLVAVERO_PREINSTALACION": "1"]
        #expect(VerificacionLlaveroBridaPreinstalacion.solicitudRecibida(
            argumentos: argumentosSinOrden, entorno: entornoInstalador
        ))
        #expect(VerificacionLlaveroBridaPreinstalacion.argumentosPermitidos([]))
        #expect(!VerificacionLlaveroBridaPreinstalacion.argumentosPermitidos(["--otra-orden"]))
    }

    @Test("el preflight mantiene el valor por defecto y valida el modo interactivo configurable")
    func configuracionPreflightLlavero() {
        #expect(VerificacionLlaveroBridaPreinstalacion.esperaConfigurada(entorno: [:]) == 2)
        #expect(VerificacionLlaveroBridaPreinstalacion.interfazPermitida(entorno: [:]) == false)
        #expect(VerificacionLlaveroBridaPreinstalacion.esperaConfigurada(entorno: [
            VerificacionLlaveroBridaPreinstalacion.variableEspera: "120"
        ]) == 120)
        #expect(VerificacionLlaveroBridaPreinstalacion.interfazPermitida(entorno: [
            VerificacionLlaveroBridaPreinstalacion.variableInterfaz: "1"
        ]) == true)
        #expect(VerificacionLlaveroBridaPreinstalacion.esperaConfigurada(entorno: [
            VerificacionLlaveroBridaPreinstalacion.variableEspera: "0"
        ]) == nil)
        #expect(VerificacionLlaveroBridaPreinstalacion.esperaConfigurada(entorno: [
            VerificacionLlaveroBridaPreinstalacion.variableEspera: "601"
        ]) == nil)
        #expect(VerificacionLlaveroBridaPreinstalacion.interfazPermitida(entorno: [
            VerificacionLlaveroBridaPreinstalacion.variableInterfaz: "yes"
        ]) == nil)
    }

    @Test("el preflight solo lee desde la app instalada, nunca desde una copia temporal")
    func preflightSoloLeeDesdeRutaInstalada() {
        let instalada = "/Users/prueba/Applications/Brida.app/Contents/MacOS/Brida"
        let temporal = "/Users/prueba/Applications/.brida-instalar.AbC123/Brida.app/Contents/MacOS/Brida"
        let fueraDeApplications = "/Users/prueba/Descargas/Brida.app/Contents/MacOS/Brida"
        #expect(VerificacionLlaveroBridaPreinstalacion.rutaDeConfianza(instalada, esperada: instalada))
        #expect(!VerificacionLlaveroBridaPreinstalacion.rutaDeConfianza(temporal, esperada: temporal))
        #expect(!VerificacionLlaveroBridaPreinstalacion.rutaDeConfianza(fueraDeApplications, esperada: fueraDeApplications))
        #expect(!VerificacionLlaveroBridaPreinstalacion.rutaDeConfianza(instalada, esperada: ""))
        #expect(!VerificacionLlaveroBridaPreinstalacion.rutaDeConfianza(instalada, esperada: temporal))
    }

    @Test("exportación y registro admiten activación por entorno sin aflojar argumentos")
    func exportacionYRegistroAceptanArgumentoConsumidoPorSwiftUI() {
        #expect(ExportarClaveBridaPruebas.solicitudRecibida(
            argumentos: ["Brida"], entorno: [ExportarClaveBridaPruebas.variableEntorno: "1"]
        ))
        #expect(ExportarClaveBridaPruebas.argumentosPermitidos([]))
        #expect(!ExportarClaveBridaPruebas.argumentosPermitidos(["--otra-orden"]))
        #expect(ExportarClaveBridaPruebas.argumentosPermitidos([
            SeleccionAlmacenFirmaBrida.argumentoExportarClavePruebas, "--almacen=/Volumes/X/Brida/builds/ranuras/6/almacen"]))
        #expect(!ExportarClaveBridaPruebas.argumentosPermitidos(["--almacen=/a", "--almacen=/b"]))
        #expect(RegistroClaveBridaPruebas.solicitudRecibida(
            argumentos: ["Brida"], entorno: [RegistroClaveBridaPruebas.variableEntorno: "1"]
        ))
        #expect(RegistroClaveBridaPruebas.argumentosPermitidos([]))
        #expect(!RegistroClaveBridaPruebas.argumentosPermitidos(["--otra-orden"]))
    }

    @Test("las apps de pruebas usan almacén persistente de archivo y motor de software")
    func componentesPredeterminadosAislados() {
        let componentes = SeleccionAlmacenFirmaBrida.componentesPredeterminados()
        #expect(componentes.almacenamiento is AlmacenClaveFirmaBridaArchivo)
        #expect(componentes.motor is MotorCriptograficoFirmaBridaTemporal)
    }

    @Test("el almacén de pruebas persiste la clave con permisos privados y separa ruta y firma")
    func almacenPersistenteAisladoPorRutaYFirma() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let identidad = SeleccionAlmacenFirmaBrida.ambitoAlmacenAislado(
            bundleIdentifier: "dev.swon.brida.pruebas.2",
            rutaEjecutable: "/Users/prueba/Applications/Brida Pruebas 2.app/Contents/MacOS/Brida",
            huellaFirma: "certificado:prueba"
        )
        let mismoÁmbito = SeleccionAlmacenFirmaBrida.ambitoAlmacenAislado(
            bundleIdentifier: "dev.swon.brida.pruebas.2",
            rutaEjecutable: "/Users/prueba/Applications/Brida Pruebas 2.app/Contents/MacOS/Brida",
            huellaFirma: "certificado:prueba"
        )
        let otraRuta = SeleccionAlmacenFirmaBrida.ambitoAlmacenAislado(
            bundleIdentifier: "dev.swon.brida.pruebas.2",
            rutaEjecutable: "/Users/prueba/Applications/Brida Pruebas 3.app/Contents/MacOS/Brida",
            huellaFirma: "certificado:prueba"
        )
        let otraFirma = SeleccionAlmacenFirmaBrida.ambitoAlmacenAislado(
            bundleIdentifier: "dev.swon.brida.pruebas.2",
            rutaEjecutable: "/Users/prueba/Applications/Brida Pruebas 2.app/Contents/MacOS/Brida",
            huellaFirma: "certificado:distinto"
        )
        #expect(identidad == mismoÁmbito)
        #expect(identidad != otraRuta)
        #expect(identidad != otraFirma)

        let carpeta = base.appendingPathComponent(identidad, isDirectory: true)
        let primerAlmacen = AlmacenClaveFirmaBridaArchivo(directorio: carpeta)
        let segundoAlmacen = AlmacenClaveFirmaBridaArchivo(directorio: carpeta)
        let aislado = AlmacenClaveFirmaBridaArchivo(
            directorio: base.appendingPathComponent(otraRuta, isDirectory: true)
        )
        let clave = Data(repeating: 0x42, count: 32)
        try primerAlmacen.guardar(clave, slot: "activa")
        #expect(try segundoAlmacen.leer(slot: "activa") == clave)
        #expect(try aislado.leer(slot: "activa") == nil)
        let atributos = try FileManager.default.attributesOfItem(
            atPath: carpeta.appendingPathComponent("activa.p256").path
        )
        let permisos = (atributos[.posixPermissions] as? NSNumber)?.intValue ?? -1
        #expect(permisos & 0o077 == 0)
        try segundoAlmacen.borrar(slot: "activa")
        #expect(try primerAlmacen.leer(slot: "activa") == nil)
    }

    @Test("los argumentos de capturas seleccionan almacenamiento aislado")
    func argumentosDeCapturaAislanElAlmacen() {
        #expect(ArgumentosCaptura.requiereAlmacenAislado(en: ["Brida", "--seccion=inicio"]))
        #expect(ArgumentosCaptura.requiereAlmacenAislado(en: ["Brida", "--captura-vlm=1"]))
        #expect(!ArgumentosCaptura.requiereAlmacenAislado(en: ["Brida"]))
    }

    @Test("el firmador compartido en el proceso de pruebas usa clave temporal")
    func firmadorCompartidoAisladoDurantePruebas() async throws {
        #expect(SeleccionAlmacenFirmaBrida.modoActual() == .aislado)
        let firmador = FirmaBrida.compartida
        let creada = try await firmador.asegurarClave()
        #expect(try await firmador.claveLocal() == creada)
    }

    @Test("la autorización manual solo lee la clave activa y no modifica el almacén")
    func autorizacionManualSoloLeeClaveActiva() async throws {
        let almacenamiento = AlmacenMemoriaFirmaBrida()
        let motor = MotorFirmaBridaSimulado()
        try almacenamiento.guardar(Data([0x01]), slot: "activa")
        try almacenamiento.guardar(Data([0x02]), slot: "pendiente")
        let antes = almacenamiento.copiaValores()
        let firmador = FirmaBrida(almacenamiento: almacenamiento, motor: motor)

        let clave = try await firmador.autorizarClaveLocal()

        #expect(clave != nil)
        #expect(almacenamiento.lecturasAutorizadas() == ["activa"])
        #expect(almacenamiento.copiaValores() == antes)
    }

    @Test("firma exactamente UTF-8, sin salto final, con nonce distinto por operación")
    func mensajeExactoYNonceUnico() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001", "nonce-prueba-0002"])
        _ = try await firmador.asegurarClave()
        let primera = try await firmador.firmar(
            accion: "benchmark.ejecutar", huella: "sha256:abc", confirmacion: .trasClicExplicito(accion: "benchmark.ejecutar", huella: "sha256:abc")
        )
        let segunda = try await firmador.firmar(
            accion: "benchmark.ejecutar", huella: "sha256:abc", confirmacion: .trasClicExplicito(accion: "benchmark.ejecutar", huella: "sha256:abc")
        )
        let esperada = "brida-confirmacion:v1\nbenchmark.ejecutar\nsha256:abc\n1970-01-01T00:00:00Z\nnonce-prueba-0001"

        #expect(primera.algoritmo == "ecdsa-p256-sha256")
        #expect(primera.fecha == "1970-01-01T00:00:00Z")
        #expect(primera.nonce == "nonce-prueba-0001")
        #expect(Data(base64Encoded: primera.valor) == Data(repeating: 0xA5, count: 64))
        #expect(String(decoding: motor.mensajesFirmados()[0], as: UTF8.self) == esperada)
        #expect(!esperada.hasSuffix("\n"))
        #expect(primera.nonce != segunda.nonce)
        #expect(motor.mensajesFirmados().count == 2)
    }

    @Test("sin clic explícito falla antes de solicitar una firma al motor")
    func rechazaSinClic() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001"])
        _ = try await firmador.asegurarClave()

        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "plan.ejecutar", huella: "sha256:abc", confirmacion: nil
            )
        }

        #expect(motor.mensajesFirmados().isEmpty)
    }

    @Test("una confirmación no se puede reutilizar con otra acción ni otra huella")
    func confirmacionLigadaAlPlan() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001"])
        _ = try await firmador.asegurarClave()
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: "plan.ejecutar", huella: "sha256:abc"
        )

        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "benchmark.ejecutar", huella: "sha256:abc", confirmacion: confirmacion
            )
        }
        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "plan.ejecutar", huella: "sha256:otra", confirmacion: confirmacion
            )
        }

        #expect(motor.mensajesFirmados().isEmpty)
    }

    @Test("una marca queda vinculada a acción y huella y solo se consume una vez")
    func confirmacionLigadaYDeUnSoloUso() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001", "nonce-prueba-0002"])
        _ = try await firmador.asegurarClave()
        let confirmacion = ConfirmacionHumana.trasClicExplicito(
            accion: "plan.ejecutar", huella: "sha256:abc"
        )

        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "benchmark.ejecutar", huella: "sha256:abc", confirmacion: confirmacion
            )
        }
        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "plan.ejecutar", huella: "sha256:otra", confirmacion: confirmacion
            )
        }
        _ = try await firmador.firmar(
            accion: "plan.ejecutar", huella: "sha256:abc", confirmacion: confirmacion
        )
        await #expect(throws: ErrorFirmaBrida.confirmacionHumanaAusente) {
            try await firmador.firmar(
                accion: "plan.ejecutar", huella: "sha256:abc", confirmacion: confirmacion
            )
        }

        #expect(motor.mensajesFirmados().count == 1)
    }

    @Test("rechaza acciones fuera de la tabla firmable antes de usar la clave")
    func accionNoPermitida() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001"])
        _ = try await firmador.asegurarClave()

        await #expect(throws: ErrorFirmaBrida.accionNoPermitida) {
            try await firmador.firmar(
                accion: "probar-pendientes", huella: "sha256:abc", confirmacion: .trasClicExplicito(accion: "probar-pendientes", huella: "sha256:abc")
            )
        }

        #expect(motor.mensajesFirmados().isEmpty)
    }

    @Test("firma cualquier acción publicada por el backend aunque la versión aún no la conozca")
    func accionDinamicaPublicadaPorBackend() async throws {
        let (firmador, motor) = self.firmador(nonces: ["nonce-prueba-0001"])
        _ = try await firmador.asegurarClave()
        await firmador.actualizarAccionesPermitidas(AccionFirmableBrida.nombresContrato.union(["accion.nueva"]))

        let firma = try await firmador.firmar(
            accion: "accion.nueva", huella: "sha256:abc",
            confirmacion: .trasClicExplicito(accion: "accion.nueva", huella: "sha256:abc")
        )

        #expect(firma.algoritmo == "ecdsa-p256-sha256")
        #expect(motor.mensajesFirmados().count == 1)
        #expect(String(decoding: motor.mensajesFirmados()[0], as: UTF8.self).contains("\naccion.nueva\n"))
    }

    @Test("nonce y firma DER respetan los tamaños aceptados por el backend")
    func limitesDeNonceYFirma() async throws {
        for longitud in [16, 64] {
            let valor = String(repeating: "a", count: longitud)
            let (firmador, _) = self.firmador(nonces: [valor])
            _ = try await firmador.asegurarClave()
            let firma = try await firmador.firmar(
                accion: "operador.revocar", huella: "sha256:abc",
                confirmacion: .trasClicExplicito(accion: "operador.revocar", huella: "sha256:abc")
            )
            #expect(firma.nonce.count == longitud)
        }
        for longitud in [15, 65] {
            let valor = String(repeating: "a", count: longitud)
            let (firmador, _) = self.firmador(nonces: [valor])
            _ = try await firmador.asegurarClave()
            await #expect(throws: ErrorFirmaBrida.errorSistema("El generador devolvió un nonce inválido.")) {
                try await firmador.firmar(
                    accion: "operador.revocar", huella: "sha256:abc",
                    confirmacion: .trasClicExplicito(accion: "operador.revocar", huella: "sha256:abc")
                )
            }
        }
        for longitud in [8, 80] {
            let (firmador, _) = self.firmador(nonces: ["nonce-prueba-0001"], bytesFirma: longitud)
            _ = try await firmador.asegurarClave()
            let firma = try await firmador.firmar(
                accion: "operador.revocar", huella: "sha256:abc",
                confirmacion: .trasClicExplicito(accion: "operador.revocar", huella: "sha256:abc")
            )
            #expect(Data(base64Encoded: firma.valor)?.count == longitud)
        }
        for longitud in [7, 81] {
            let (firmador, _) = self.firmador(nonces: ["nonce-prueba-0001"], bytesFirma: longitud)
            _ = try await firmador.asegurarClave()
            await #expect(throws: ErrorFirmaBrida.errorSistema(
                "La firma DER no cumple el tamaño permitido por el servicio local (8–80 bytes)."
            )) {
                try await firmador.firmar(
                    accion: "operador.revocar", huella: "sha256:abc",
                    confirmacion: .trasClicExplicito(accion: "operador.revocar", huella: "sha256:abc")
                )
            }
        }
    }

    @Test("si delete-keychain falla, la limpieza retira el sandbox temporal")
    func limpiezaConBorradoFallidoNoOmitePasos() throws {
        let seguridad = SeguridadFalsaPrueba()
        let temporal = try LlaveroTemporalPrueba.crear(seguridad: seguridad)
        seguridad.fallaBorrado = true
        do {
            try temporal.borrar()
            Issue.record("borrar debía fallar cuando delete-keychain falla")
        } catch {
            #expect(String(describing: error).contains("no se pudo borrar el llavero temporal"))
        }
        #expect(seguridad.contieneLlamada("delete-keychain"))
        #expect(!FileManager.default.fileExists(atPath: temporal.carpeta.path))
    }

    @Test("si crear falla, acumula el fallo del borrado sin consultar listas")
    func crearFallidoUsaLaMismaLimpieza() {
        let seguridad = SeguridadFalsaPrueba()
        seguridad.fallaCreacion = true
        seguridad.fallaBorrado = true
        do {
            _ = try LlaveroTemporalPrueba.crear(seguridad: seguridad)
            Issue.record("crear debía fallar cuando create-keychain falla")
        } catch {
            let mensaje = String(describing: error)
            #expect(mensaje.contains("fallo durante la preparación del llavero temporal"))
            #expect(mensaje.contains("no se pudo borrar el llavero temporal"))
        }
        #expect(seguridad.contieneLlamada("delete-keychain"))
        #expect(!seguridad.contieneLlamada("list-keychains"))
    }

    @Test("crear desbloquea el llavero de prueba en orden y con ruta absoluta")
    func preparacionCreaYDesbloquea() throws {
        let seguridad = SeguridadFalsaPrueba()
        let temporal = try LlaveroTemporalPrueba.crear(seguridad: seguridad)
        defer { try? FileManager.default.removeItem(at: temporal.carpeta) }
        #expect(seguridad.preparacionCompletada() == SeguridadFalsaPrueba.preparacionObligatoria)
        #expect(URL(fileURLWithPath: temporal.ruta).isFileURL)
        #expect(temporal.ruta.hasPrefix(temporal.carpeta.path + "/"))
        #expect((temporal.ruta as NSString).lastPathComponent.hasPrefix("brida-prueba-"))
        #expect((temporal.ruta as NSString).lastPathComponent.hasSuffix(".keychain-db"))
        try temporal.borrar()
    }

    @Test("falta BRIDA_TMP falla cerrado antes de crear un llavero")
    func sinSandboxNoCreaLlavero() {
        let seguridad = SeguridadFalsaPrueba()
        #expect(throws: LlaveroTemporalPrueba.Fallo.self) {
            try LlaveroTemporalPrueba.crear(seguridad: seguridad, entorno: ["HOME": "/private/tmp/casa-aislada"])
        }
        #expect(!seguridad.contieneLlamada("create-keychain"))
    }
}
