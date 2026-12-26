import Foundation
import ServiceManagement
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// macOS de mentira: registrar algo en el de verdad cambiaría la sesión de quien pasa las pruebas.
@MainActor
private final class MacFalso: ElementoInicio {
    var estado = SMAppService.Status.notRegistered
    var error: (any Error)?
    /// Cómo queda al registrarlo.
    var alRegistrar = SMAppService.Status.enabled
    /// Si abre la barra al registrarlo, como hace con una firma que le vale.
    var abre = true
    var dejaDarDeBaja = true
    var viva = false
    private(set) var registros = 0

    func registrar() throws {
        registros += 1
        if let error { throw error }
        estado = alRegistrar
        if abre, estado == .enabled { viva = true }
    }

    func darDeBaja() throws {
        guard dejaDarDeBaja else { throw CocoaError(.fileWriteNoPermission) }
        estado = .notRegistered
    }
}

@Suite("La barra al iniciar sesión", .estadoDePruebaPropio)
@MainActor
struct InicioBarraTests {
    private let base: URL
    private let mac = MacFalso()
    private let preferencias: UserDefaults
    private static let rechazo = NSError(domain: "SMAppServiceErrorDomain", code: 3)

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "inicio-barra-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: base.appending(path: "Aplicaciones/Brida.app"), withIntermediateDirectories: true)
        preferencias = DefaultsDePrueba.nuevo()
    }

    private func inicio(version: String = "1", app: String = "Aplicaciones/Brida.app",
                        agente: SMAppService.Status = .enabled) -> InicioBarra {
        let donde = base.appending(path: app)
        return InicioBarra(
            elemento: mac,
            agente: AgenteBarra(carpeta: base.appending(path: "LaunchAgents"), ejecutable: donde.appending(path: "Contents/MacOS/BridaBarra")),
            app: donde, preferencias: preferencias, version: version,
            carpetasDeAplicaciones: [base.appending(path: "Aplicaciones")],
            estadoAgente: { _ in agente }, barraViva: { [mac] in mac.viva }, esperar: { _ in })
    }

    @Test("Si macOS lo acepta y abre la barra, no hace falta nada más")
    func aceptado() async {
        #expect(inicio().situacion != .activo)
        #expect(await inicio().poner() == .activo)
        #expect(inicio().situacion == .activo && !inicio().agente.puesto)
        #expect(await inicio().poner() == .activo)
        #expect(mac.registros == 1)
    }

    @Test("Si macOS rechaza la firma, la abre un agente que launchd puede cargar")
    func rechazado() async throws {
        mac.error = Self.rechazo
        let agente = inicio().agente
        #expect(await inicio().poner() == .activo)
        let plist = try #require(NSDictionary(contentsOf: agente.archivo))
        #expect(plist["Label"] as? String == AgenteBarra.etiqueta && plist["RunAtLoad"] as? Bool == true)
        #expect(plist["ProgramArguments"] as? [String] == [agente.ejecutable.path])
        #expect(plist["KeepAlive"] == nil, "quien cierra la barra no la quiere de vuelta")
        #expect(AgenteBarra.etiqueta != IdentidadBrida.ayudante, "macOS usa ese nombre para el elemento de inicio")

        // Abrir Brida otra vez no insiste ni reescribe: macOS avisa a la persona cada vez que cambia.
        let antes = try FileManager.default.attributesOfItem(atPath: agente.archivo.path)[.systemFileNumber] as? Int
        #expect(await inicio().poner() == .activo)
        #expect(mac.registros == 1)
        #expect(try FileManager.default.attributesOfItem(atPath: agente.archivo.path)[.systemFileNumber] as? Int == antes)
    }

    @Test("Aceptarlo sin abrir la barra cuenta como un rechazo")
    func aceptadoEnFalso() async {
        mac.abre = false
        #expect(await inicio().poner() == .activo)
        #expect(mac.estado == .notRegistered && inicio().agente.puesto)

        // Con la barra ya abierta no se puede saber: se cree a macOS.
        let otra = MacFalso()
        otra.abre = false
        otra.viva = true
        let nuevo = InicioBarra(elemento: otra, agente: inicio().agente, app: inicio().app, preferencias: preferencias, version: "2",
                                carpetasDeAplicaciones: inicio().carpetasDeAplicaciones, barraViva: { otra.viva }, esperar: { _ in })
        #expect(await nuevo.poner() == .activo)
        #expect(otra.estado == .enabled && !nuevo.agente.puesto)
    }

    @Test("Una versión que macOS sí acepta retira el agente: nunca quedan las dos")
    func unaSolaVia() async {
        mac.error = Self.rechazo
        _ = await inicio().poner()
        #expect(inicio().agente.puesto)
        mac.error = nil
        #expect(await inicio(version: "2").poner() == .activo)
        #expect(mac.estado == .enabled && !inicio().agente.puesto)
    }

    @Test("Lo que se apaga en Ajustes del Sistema no se rodea por otra vía")
    func bloqueado() async {
        mac.estado = .requiresApproval
        #expect(await inicio().poner() == .bloqueado)
        #expect(mac.registros == 0 && !inicio().agente.puesto && inicio().situacion == .bloqueado)

        mac.estado = .notRegistered
        mac.error = Self.rechazo
        #expect(await inicio(agente: .requiresApproval).poner() == .bloqueado, "tampoco si apagó el agente")
    }

    @Test("Apagarlo quita las dos vías y se recuerda; encenderlo lo vuelve a poner")
    func apagar() async {
        mac.error = Self.rechazo
        _ = await inicio().poner()
        #expect(inicio().quitar())
        #expect(inicio().situacion == .apagado && !inicio().agente.puesto)
        #expect(await inicio().poner() == .apagado, "abrir Brida no lo vuelve a encender")
        inicio().querer()
        #expect(await inicio().poner() == .activo)
        #expect(inicio().agente.puesto)
    }

    @Test("Al desinstalar no queda ninguna vía, y quien la instala otra vez la tiene")
    func desinstalar() async {
        mac.error = Self.rechazo
        _ = await inicio().poner()
        #expect(inicio().quitar(recordar: false))
        #expect(!inicio().agente.puesto && inicio().querido)

        mac.estado = .enabled
        mac.dejaDarDeBaja = false
        #expect(!inicio().quitar(recordar: false), "si macOS no lo suelta, se dice")
    }

    @Test("Desde una imagen de disco o Descargas no se registra una ruta que no existirá", arguments: [
        ("AppTranslocation/ABC/d/Brida.app", 0), ("Descargas/Brida.app", 1),
    ])
    func ubicacion(app: String, registros: Int) async {
        mac.error = Self.rechazo
        #expect(await inicio(app: app).poner() == .ubicacion)
        #expect(mac.registros == registros && !inicio().agente.puesto && inicio(app: app).situacion == .ubicacion)
    }

    @Test("Un agente que vuelve de una copia de seguridad con cuarentena no vale, y se rehace")
    func cuarentena() async throws {
        mac.error = Self.rechazo
        _ = await inicio().poner()
        let archivo = inicio().agente.archivo
        let marca = Array("0083;00000000;Safari;".utf8)
        try #require(setxattr(archivo.path, "com.apple.quarantine", marca, marca.count, 0, 0) == 0)
        #expect(Cuarentena.tiene(archivo) && inicio().situacion != .activo, "launchd no lo cargaría")
        #expect(await inicio().poner() == .activo)
        #expect(!Cuarentena.tiene(archivo))
        #expect(throws: Never.self) { try Cuarentena.quitar(archivo) }
    }

    @Test("Si no se puede escribir, no se da por hecho")
    func sinPermiso() async throws {
        mac.error = Self.rechazo
        try Data().write(to: base.appending(path: "LaunchAgents"))
        guard case .fallo = await inicio().poner() else { Issue.record("debía fallar"); return }
        #expect(inicio().situacion != .activo)
    }

    @Test("El interruptor de las tareas no aparece encendido si no van a arrancar", arguments: [
        ("ubicacion", #""Muévela""#, "null"), ("error", "null", #"{"codigo":"launchd","mensaje":"no pudo"}"#),
    ])
    func tareasSinArrancar(estado: String, detalle: String, error: String) async {
        let json = #"{"version_contrato":1,"estado":"\#(estado)","activas":true,"error":\#(error),"detalle":\#(detalle),"tareas":[]}"#
        let almacen = AlmacenTareasSegundoPlano(cliente: BackendCliente(ejecutor: EjecutorDoble {
            .success(RespuestaRunner(orden: $0, codigoSalida: 0, datos: Data(json.utf8)))
        }), mirarHistorial: { false })
        await almacen.cargar()
        #expect(!almacen.activas)
    }
}

@Suite("El permiso de controlar otras apps según el macOS", .estadoDePruebaPropio)
struct PermisosMacOSTests {
    private static func version(_ mayor: Int, _ menor: Int) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: mayor, minorVersion: menor, patchVersion: 1)
    }

    @Test("macOS 27.3 lo separa del de Accesibilidad", arguments: [(27, 0, false), (27, 2, false), (27, 3, true), (27, 4, true), (28, 0, true)])
    func separados(mayor: Int, menor: Int, esperado: Bool) {
        #expect(PermisosMacOS.separados(Self.version(mayor, menor)) == esperado)
    }

    @Test("Desde 27.3 no se abre un enlace retirado ni el apartado que no es")
    func enlaces() throws {
        for ancla in ["Privacy_Accessibility", "Privacy_AllFiles"] {
            #expect(PermisosMacOS.ajustes(ancla, version: Self.version(27, 2))?.absoluteString.hasSuffix("?\(ancla)") == true)
            #expect(PermisosMacOS.ajustes(ancla, version: Self.version(27, 3))?.absoluteString.contains("Privacy_") == false)
        }
        #expect(PermisosMacOS.ajustes("Privacy_Microphone", version: Self.version(27, 3))?.absoluteString.hasSuffix("?Privacy_Microphone") == true)
    }

    @Test("Los pasos nombran el apartado como lo llama ese macOS")
    func pasos() throws {
        let antes = try #require(PermisoBrida.accesibilidad.pasos(Self.version(27, 2)))
        let ahora = try #require(PermisoBrida.accesibilidad.pasos(Self.version(27, 3)))
        #expect(antes.contains(PermisoBrida.nombreControlar(Self.version(27, 2))) && ahora.contains(PermisoBrida.nombreControlar(Self.version(27, 3))))
        #expect(antes != ahora && ahora.contains("+"))
        #expect(PermisoBrida.microfono.pasos() == nil)
    }
}
