import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Contrato de firma", .estadoDePruebaPropio)
@MainActor
struct ContratoFirmaTests {
    @Test("la captura real del backend publica las acciones y límites del contrato")
    func accionesCoincidenConFirmaEstado() throws {
        let datos = try Fixture.datos("firma_estado_backend_real")
        let remoto = try JSONDecoder().decode(RespuestaEstadoFirmaBrida.self, from: datos)
        // La captura real se refrescó con las acciones `modelo.*` del backend. El backend puede publicar
        // acciones que esta versión no firma (alta de claves locales): eso solo genera aviso.
        #expect(AccionFirmableBrida.nombresContrato.isSubset(of: Set(remoto.acciones.keys)))
        #expect(throws: Never.self) { try AlmacenApp.validarContrato(remoto) }
        #expect(remoto.acciones.keys.contains("modelo.cargar"))
        #expect(remoto.acciones.keys.contains("modelo.liberar"))
        #expect(remoto.acciones.keys.contains("modelo.reiniciar"))
        #expect(remoto.maxDesfaseS == 600)
        #expect(remoto.operador != nil)
        #expect(OrdenBackend.firmaRegistrar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend.firmaOperadorRegistrar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend.firmaOperadorRevocar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend.firmaOperadorRegistrar.usaStdinJSON)
        #expect(OrdenBackend.firmaOperadorRevocar.usaStdinJSON)
        #expect(OrdenBackend(argv: ["firma", "operador", "registrar", "--json-stdin"]) == .firmaOperadorRegistrar)
        #expect(OrdenBackend(argv: ["firma", "operador", "revocar", "--json-stdin"]) == .firmaOperadorRevocar)
        #expect(OrdenBackend.firmaPruebasRegistrar.limiteStdin == 4 * 1024)
        #expect(OrdenBackend.firmaPruebasRegistrar.usaStdinJSON)
        #expect(OrdenBackend(argv: ["firma", "pruebas", "registrar", "--json-stdin"]) == .firmaPruebasRegistrar)
    }

    @Test("una clave se reconoce por su clase, no por una etiqueta que puede llegar traducida")
    func claseDeUnaClave() throws {
        func clave(_ etiqueta: String, _ clase: String?, estado: String = "activa") throws -> EstadoClavePublicaFirmaBrida {
            var campos: [String: Any] = ["etiqueta": etiqueta, "huella_clave": "sha256:0", "estado": estado, "registrada_el": "2026-12-01"]
            campos["clase"] = clase
            return try JSONDecoder().decode(EstadoClavePublicaFirmaBrida.self, from: JSONSerialization.data(withJSONObject: campos))
        }
        #expect(try clave("Installed Brida", "principal").esActiva(.principal))
        #expect(try clave("Brida 测试版", "pruebas").esActiva(.pruebas))
        #expect(try !clave("Installed Brida", "principal", estado: "revocada").esActiva(.principal))
        #expect(try clave("Brida instalada", nil).clase == nil)
        #expect(try clave("Brida instalada", "de otra versión").clase == nil)
    }

    @Test("las acciones desconocidas solo generan aviso y las ausentes no bloquean")
    func toleraDiferenciasDeAcciones() throws {
        let datos = try Fixture.datos("firma_estado_backend_real")
        var objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        // Base mínima: exactamente las acciones que esta versión conoce, para que el caso no dependa de
        // cuántas publica el backend el día de la captura.
        var acciones = Dictionary(uniqueKeysWithValues: AccionFirmableBrida.nombresContrato.map { ($0, $0) })
        objeto["acciones"] = acciones
        acciones.removeValue(forKey: "benchmark_multimedia.ejecutar")
        objeto["acciones"] = acciones
        let incompleto = try JSONDecoder().decode(
            RespuestaEstadoFirmaBrida.self, from: JSONSerialization.data(withJSONObject: objeto)
        )
        #expect(try AlmacenApp.validarContrato(incompleto).isEmpty)

        acciones["accion.nueva"] = "acción no conocida por esta versión"
        objeto["acciones"] = acciones
        let inesperada = try JSONDecoder().decode(
            RespuestaEstadoFirmaBrida.self, from: JSONSerialization.data(withJSONObject: objeto)
        )
        #expect(try AlmacenApp.validarContrato(inesperada) == ["accion.nueva"])

        objeto["max_desfase_s"] = 601
        let desfaseIncompatible = try JSONDecoder().decode(
            RespuestaEstadoFirmaBrida.self, from: JSONSerialization.data(withJSONObject: objeto)
        )
        #expect(throws: ErrorFirmaBrida.errorSistema(
            "La firma del servicio local usa una versión, un algoritmo, un desfase o un modo incompatible."
        )) {
            try AlmacenApp.validarContrato(desfaseIncompatible)
        }
    }

    @Test("sin estado aislado legible solo consulta y nunca registra una clave")
    func noRegistraSiEstadoNoDisponible() async throws {
        let ejecutor = EjecutorEstadoFirmaAislado(estadoDisponible: false)
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: ejecutor), lector: LectorLocalDoble(),
            ahora: { Date(timeIntervalSince1970: 0) }, firmador: FirmadorFalsoBrida()
        )

        await almacen.comprobarFirmaBrida()

        let ordenes = await ejecutor.ordenes
        #expect(ordenes == [.firmaEstado])
        if case .error = almacen.estadoFirmaBrida {
            #expect(true)
        } else {
            Issue.record("La lectura fallida del estado aislado no quedó visible.")
        }
    }

    @Test("con estado aislado sin clave registra solo en ese ejecutor local")
    func registraCuandoExisteEstadoAislado() async throws {
        let ejecutor = EjecutorEstadoFirmaAislado(estadoDisponible: true)
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: ejecutor), lector: LectorLocalDoble(),
            ahora: { Date(timeIntervalSince1970: 0) }, firmador: FirmadorFalsoBrida()
        )

        await almacen.comprobarFirmaBrida()

        let ordenes = await ejecutor.ordenes
        #expect(ordenes == [.firmaEstado, .firmaRegistrar])
        #expect(almacen.estadoFirmaBrida == .activa("sha256:prueba"))
    }
}

private actor RegistroOrdenesFirma {
    private var valores: [OrdenBackend] = []

    func agregar(_ orden: OrdenBackend) {
        valores.append(orden)
    }

    func leer() -> [OrdenBackend] {
        return valores
    }
}

private struct EjecutorEstadoFirmaAislado: EjecutorBackend, Sendable {
    let estadoDisponible: Bool
    private let registro = RegistroOrdenesFirma()
    private let estadoSinClave: Data
    private let estadoConClave: Data

    var ordenes: [OrdenBackend] { get async { await registro.leer() } }

    init(estadoDisponible: Bool) {
        self.estadoDisponible = estadoDisponible
        let base = try! Fixture.datos("firma_estado_backend_real")
        var sinClave = try! JSONSerialization.jsonObject(with: base) as! [String: Any]
        // La captura real puede venir de un Mac con clave registrada; el caso «sin clave» se fuerza aquí.
        sinClave["registrada"] = false
        sinClave["huella_clave"] = NSNull()
        sinClave["registrada_el"] = NSNull()
        self.estadoSinClave = try! JSONSerialization.data(withJSONObject: sinClave)
        var objeto = try! JSONSerialization.jsonObject(with: base) as! [String: Any]
        objeto["registrada"] = true
        objeto["huella_clave"] = "sha256:prueba"
        objeto["registrada_el"] = "1970-01-01T00:00:00Z"
        self.estadoConClave = try! JSONSerialization.data(withJSONObject: objeto)
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.agregar(orden)
        switch orden {
        case .firmaEstado where !estadoDisponible:
            return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data())
        case .firmaEstado:
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: estadoSinClave)
        case .firmaRegistrar:
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: estadoConClave)
        default:
            throw RunnerError.ordenDenegada
        }
    }
}

@Suite("Integración real de firma aislada", .serialized, .estadoDePruebaPropio)
@MainActor
struct IntegracionRealFirmaBridaTests {
    // Con el ancla, el backend real con un HOME temporal falla cerrado al registrar o al aceptar una firma (no
    // consulta la Brida instalada fuera de la carpeta de la cuenta). Aquí queda solo lo que no necesita el ancla: el
    // contrato que publica `modelos-control` real. El registro, la revocación del operador y los límites de fecha,
    // nonce y firma se prueban en `test_firmas_ancla.py` (emulador del auxiliar) y en `ServicioAnclaBrida.responder`
    // (FirmaAnclaTests, FirmaAnclaGeneracionTests).
    @Test("modelos-control real publica el contrato de firma dentro de HOME temporal")
    func publicaElContratoDesdeElBackendAislado() async throws {
        let fileManager = FileManager.default
        let (paqueteRuta, binariosRuta) = try #require(
            EntornoRealServidorMotor.paqueteDelGestor(),
            "falta el backend del repo o de la fusión")
        let binario = URL(fileURLWithPath: binariosRuta, isDirectory: true)
            .appendingPathComponent("modelos-control")
        // FUSION_LIB señala otra biblioteca: así este contrato se comprueba contra el backend que se va a
        // promover, sin consultar la instalación.
        let paquete = URL(fileURLWithPath: paqueteRuta, isDirectory: true)
        #expect(fileManager.isExecutableFile(atPath: binario.path))
        #expect(fileManager.fileExists(atPath: paquete.path))

        let raiz = LimpiezaTemporalPruebas.base.appendingPathComponent("firma-real-\(UUID().uuidString)",
                                                                         isDirectory: true)
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let biblioteca = home.appendingPathComponent(".local/lib", isDirectory: true)
        let temporal = raiz.appendingPathComponent("tmp", isDirectory: true)
        let trabajo = raiz.appendingPathComponent("work", isDirectory: true)
        // Antes de crear nada: la copia del paquete lleva uchg y el teardown debe poder borrarla pase lo que pase.
        defer { LimpiezaTemporalPruebas.vaciarOIndicar(raiz, prefijo: "firma-real-") }
        try fileManager.createDirectory(at: biblioteca, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: temporal, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: trabajo, withIntermediateDirectories: true)
        try copiarFuentesPython(paquete, a: biblioteca.appendingPathComponent("gestor_modelos", isDirectory: true))

        let ejecutor = BackendProcessRunner(configuracion: .init(
            binario: binario,
            entornoBase: ["HOME": home.path, "TMPDIR": temporal.path],
            limiteTiempo: .seconds(15),
            limiteBytesSalida: 64 * 1024,
            raizTrabajo: trabajo
        ))
        let estado = try await BackendCliente(ejecutor: ejecutor).estadoFirma()

        #expect(throws: Never.self) { try AlmacenApp.validarContrato(estado) }
        #expect(!estado.registrada)
        #expect(estado.huellaClave == nil)
        #expect(estado.algoritmo == "ecdsa-p256-sha256")
        #expect(estado.maxDesfaseS == 600)
        #expect(estado.acciones["operador.revocar"] != nil)
        #expect(estado.claves?.isEmpty ?? true)
        #expect(estado.operador?.registrada == false)
    }
}

private func copiarFuentesPython(_ origen: URL, a destino: URL) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: destino, withIntermediateDirectories: true)
    let claves: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
    guard let enumerador = fileManager.enumerator(at: origen, includingPropertiesForKeys: Array(claves)) else {
        throw CocoaError(.fileReadNoPermission)
    }
    for case let archivo as URL in enumerador {
        let valores = try archivo.resourceValues(forKeys: claves)
        guard valores.isRegularFile == true, valores.isSymbolicLink != true,
              archivo.pathExtension == "py" else { continue }
        let relativo = String(archivo.path.dropFirst(origen.path.count + 1))
        let copia = destino.appendingPathComponent(relativo)
        try fileManager.createDirectory(at: copia.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.copyItem(at: archivo, to: copia)
    }
}
