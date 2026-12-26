//
//  ControlMacTests.swift — la sesión en la que el Asistente maneja otra app: se ve, se para y no se queda colgada
//
//  El contrato se decodifica de una captura real del backend con un driver simulado (`mac_control_backend.json`).
//  El supervisor es un proceso inofensivo de la propia prueba y la carpeta de estado, una temporal.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated final class ClienteControlMacDoble: ClienteControlMac, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var _ordenes: [String] = []
    private let respuesta: EstadoControlMac
    private let alCerrar: @Sendable () throws -> Void

    init(_ respuesta: EstadoControlMac = EstadoControlMac(estado: .listo), alCerrar: @escaping @Sendable () throws -> Void = {}) {
        self.respuesta = respuesta
        self.alCerrar = alCerrar
    }

    var ordenes: [String] { cerrojo.withLock { _ordenes } }
    private func anotar(_ orden: String) { cerrojo.withLock { _ordenes.append(orden) } }

    func estadoControlMac() async throws -> EstadoControlMac { anotar("estado"); return respuesta }
    func instalarControlMac() async throws -> EstadoControlMac { anotar("instalar"); return respuesta }
    func cerrarControlMac() async throws { anotar("cerrar"); try alCerrar() }
}

/// Una carpeta de estado temporal y un proceso que hace de supervisor. Vive hasta que la prueba lo termina:
/// `cat` espera en su entrada, así que no caduca mientras la prueba aguarda su turno.
nonisolated final class SupervisorDePrueba: Sendable {
    let carpeta: URL
    let proceso = Process()
    private let vida = Pipe()

    init() throws {
        carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("control-mac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        proceso.executableURL = URL(fileURLWithPath: "/bin/cat")
        proceso.standardInput = vida
        try proceso.run()
    }

    private var archivo: URL { carpeta.appendingPathComponent(ArchivoSesionControlMac.nombre) }

    func abrirSesion(accion: String = "null", inicio: UInt64? = nil, en otra: URL? = nil) throws {
        let marca = inicio ?? ArchivoSesionControlMac.Supervisor.marcaDeInicio(proceso.processIdentifier) ?? 0
        let texto = """
        {"supervisor": {"pid": \(proceso.processIdentifier), "inicio": \(marca)}, "app": {"bundle_id": "com.ejemplo.correo", "nombre": "Correo"},
         "desde": "2026-01-01T10:20:00Z", "accion": \(accion)}
        """
        try Data(texto.utf8).write(to: otra?.appendingPathComponent(archivo.lastPathComponent) ?? archivo, options: .atomic)
    }

    func retirarSesion() throws { try FileManager.default.removeItem(at: archivo) }

    func limpiar() {
        if proceso.isRunning { proceso.terminate() }
        try? FileManager.default.removeItem(at: carpeta)
    }
}

@Suite(.estadoDePruebaPropio)
@MainActor
struct ControlMacTests {
    private func hasta(_ condicion: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condicion() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condicion()
    }

    private func captura<T: Decodable>(_ clave: String, como: T.Type) throws -> T {
        let objeto = try #require(JSONSerialization.jsonObject(with: Fixture.datos("mac_control_backend")) as? [String: Any])
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: try #require(objeto[clave])))
    }

    // MARK: - Contrato

    @Test("la respuesta real del backend y el archivo de la sesión dicen lo mismo")
    func contratoReal() throws {
        let trabajando = try captura("trabajando", como: EstadoControlMac.self)
        let archivo = try captura("archivo", como: ArchivoSesionControlMac.self)
        #expect(trabajando.estado == .trabajando && trabajando.error == nil)
        #expect(trabajando.sesion == archivo.sesion)
        #expect(archivo.sesion.app.nombre == "Correo")
        #expect(archivo.sesion.accion == AccionControlMac(tipo: .pulsar, nombre: "Siguiente"))
        #expect(archivo.supervisor.pid > 1 && archivo.supervisor.inicio > 0)
        #expect(try captura("sin_sesion", como: EstadoControlMac.self).sesion == nil)
    }

    @Test("una situación o una acción que esta versión no conoce no rompe la lectura")
    func valoresNuevos() throws {
        let datos = Data(#"""
        {"estado": "en_pausa", "sesion": {"app": {"bundle_id": "a.b", "nombre": "A"}, "desde": "x",
         "accion": {"tipo": "arrastrar", "nombre": "B"}}}
        """#.utf8)
        let estado = try JSONDecoder().decode(EstadoControlMac.self, from: datos)
        #expect(estado.estado == .rota)
        #expect(estado.sesion?.accion?.tipo == .desconocida)
    }

    // MARK: - Vigilar

    @Test("el aviso aparece al abrirse la sesión, dice qué hace y se va al cerrarse")
    func apareceYDesaparece() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let almacen = AlmacenControlMac(cliente: ClienteControlMacDoble(), permisos: PermisosFalsos(), carpeta: supervisor.carpeta)
        let indicador = IndicadorControlMac(almacen: almacen)
        indicador.activar()
        #expect(!indicador.visible)

        try supervisor.abrirSesion()
        #expect(await hasta { indicador.visible })
        #expect(almacen.sesion?.app.nombre == "Correo")

        try supervisor.abrirSesion(accion: #"{"tipo": "escribir", "nombre": "Asunto"}"#)
        #expect(await hasta { almacen.sesion?.accion?.nombre == "Asunto" })
        #expect(indicador.visible)

        try supervisor.retirarSesion()
        #expect(await hasta { !indicador.visible })
        #expect(almacen.sesion == nil)
    }

    @Test("si el supervisor muere sin limpiar, el aviso se va y se pide al backend que retire lo que quede")
    func supervisorMuerto() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let cliente = ClienteControlMacDoble()
        let almacen = AlmacenControlMac(cliente: cliente, permisos: PermisosFalsos(), carpeta: supervisor.carpeta)
        try supervisor.abrirSesion()
        almacen.vigilar()
        #expect(almacen.sesion != nil)
        supervisor.proceso.terminate()
        #expect(await hasta { almacen.sesion == nil && cliente.ordenes == ["estado"] })
    }

    @Test("si la carpeta de estado falta o desaparece, la vigilancia se recupera sola")
    func carpetaQueFalta() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let archivos = FileManager.default
        let padre = supervisor.carpeta.appendingPathComponent("disco")
        try Data().write(to: padre)   // un archivo en su sitio impide crear la carpeta
        let almacen = AlmacenControlMac(cliente: ClienteControlMacDoble(), permisos: PermisosFalsos(),
                                        carpeta: padre.appendingPathComponent("estado"), reintento: .milliseconds(20))
        almacen.vigilar()
        try archivos.removeItem(at: padre)
        #expect(await hasta { archivos.fileExists(atPath: padre.appendingPathComponent("estado").path) })
        try supervisor.abrirSesion(en: padre.appendingPathComponent("estado"))
        #expect(await hasta { almacen.sesion != nil })
        try archivos.removeItem(at: padre)
        #expect(await hasta { almacen.sesion == nil && archivos.fileExists(atPath: padre.appendingPathComponent("estado").path) })
        try supervisor.abrirSesion(en: padre.appendingPathComponent("estado"))
        #expect(await hasta { almacen.sesion != nil })
    }

    // MARK: - Parar

    @Test("«Parar» cierra la sesión por el backend")
    func parar() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let cliente = ClienteControlMacDoble(alCerrar: { try supervisor.retirarSesion() })
        let almacen = AlmacenControlMac(cliente: cliente, permisos: PermisosFalsos(), carpeta: supervisor.carpeta)
        await almacen.parar()
        #expect(cliente.ordenes.isEmpty, "sin sesión no hay nada que parar")
        try supervisor.abrirSesion()
        await almacen.parar()   // aunque la pantalla todavía no se haya enterado de que se abrió
        #expect(cliente.ordenes == ["cerrar"])
        #expect(almacen.sesion == nil && almacen.error == nil && almacen.operacion == nil)
    }

    @Test("si el backend no responde, «Parar» termina el supervisor igualmente")
    func pararSinBackend() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let cliente = ClienteControlMacDoble(alCerrar: { throw ErrorBackend.datosNoValidos("sin respuesta") })
        let almacen = AlmacenControlMac(cliente: cliente, permisos: PermisosFalsos(), carpeta: supervisor.carpeta)
        try supervisor.abrirSesion()
        almacen.vigilar()
        await almacen.parar()
        #expect(await hasta { !supervisor.proceso.isRunning && almacen.sesion == nil })
        #expect(almacen.error != nil)
    }

    @Test("un archivo rancio cuyo PID ya es de otro proceso ni enseña el aviso ni para a nadie")
    func pidReutilizado() async throws {
        let supervisor = try SupervisorDePrueba()
        defer { supervisor.limpiar() }
        let cliente = ClienteControlMacDoble(alCerrar: { throw ErrorBackend.datosNoValidos("sin respuesta") })
        let almacen = AlmacenControlMac(cliente: cliente, permisos: PermisosFalsos(), carpeta: supervisor.carpeta)
        try supervisor.abrirSesion(inicio: 1)
        almacen.vigilar()
        #expect(almacen.sesion == nil)
        await almacen.parar()
        #expect(supervisor.proceso.isRunning)
        #expect(await hasta { cliente.ordenes == ["estado"] }, "el backend retira lo que quedó")
    }

    // MARK: - Permisos y textos

    @Test("revisar no pide permisos; solo los pide el botón de la persona")
    func permisosGuiados() async {
        let permisos = PermisosFalsos()
        permisos.respuesta = [.accesibilidad: .concedido, .grabacion: .noSolicitado]
        let cliente = ClienteControlMacDoble(EstadoControlMac(estado: .sinPermisos))
        let almacen = AlmacenControlMac(cliente: cliente, permisos: permisos)
        await almacen.revisar()
        #expect(permisos.pedidos.isEmpty)
        #expect(almacen.situacion == .sinPermisos)
        #expect(almacen.permisos == [.accesibilidad: .concedido, .grabacion: .noSolicitado])
        await almacen.pedirPermiso(.grabacion)
        #expect(permisos.pedidos == [.grabacion])
        #expect(almacen.permisos[.grabacion] == .concedido)
    }

    @Test("cada situación y cada acción tienen su texto en los tres idiomas")
    func textos() throws {
        for situacion: EstadoControlMac.Situacion in [.sinInstalar, .sinPermisos, .listo, .trabajando, .rota] {
            let presentacion = try #require(PresentacionControlMac.situacion(situacion))
            #expect(!presentacion.texto.hasPrefix("control-mac.") && !presentacion.insignia.hasPrefix("control-mac."))
        }
        #expect(PresentacionControlMac.situacion(nil) == nil)
        for tipo: AccionControlMac.Tipo in [.pulsar, .escribir, .elegir, .tecla, .desplazar, .desconocida] {
            for nombre in ["", "Asunto"] {
                let texto = PresentacionControlMac.accion(AccionControlMac(tipo: tipo, nombre: nombre))
                #expect(!texto.hasPrefix("control-mac."))
                #expect(texto.contains("Asunto") == (!nombre.isEmpty && tipo != .desconocida))
            }
        }
    }
}
