//
//  MotivoDelServicioTests.swift — lo que el servicio explica al fallar llega entero
//
//  Una orden que falla sale con código 1 y su motivo en la respuesta. Antes se cambiaba por «código de salida 1» o por un
//  error de formato, y la persona no sabía si le faltaba conexión, una cuenta o el propio registro que pedía.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

private struct Falla: EjecutorBackend {
    let salida: String
    var codigo: Int32 = 1

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: codigo, datos: Data(salida.utf8))
    }
}

@Suite("El motivo del servicio llega a la pantalla", .estadoDePruebaPropio)
struct MotivoDelServicioTests {
    private static let registro = #"{"version_contrato":1,"estado":"error","error":{"codigo":"registro","mensaje":"«mcode» no tiene registro"}}"#

    @Test("Una lectura que falla dice por qué")
    func motivo() async {
        let c = BackendCliente(ejecutor: Falla(salida: Self.registro))
        let esperado = ErrorBackend.fallo(codigo: "registro", mensaje: "«mcode» no tiene registro")
        await #expect(throws: esperado) { try await c.motores() }
        await #expect(throws: esperado) { try await c.logsServidorMotor(instancia: "mcode", lineas: 80) }
        await #expect(throws: esperado) { try await c.autopilotoDiagnosticar(objetivo: .init(tipo: "motor", id: "x")) }
        await #expect(throws: esperado) { try await c.colaDescargas() }
    }

    @Test("Sin respuesta que leer queda el código de salida")
    func sinSobre() async {
        let c = BackendCliente(ejecutor: Falla(salida: "", codigo: 9))
        await #expect(throws: ErrorBackend.datosNoValidos("código de salida 9")) { try await c.motores() }
    }

    @Test("El Explorador distingue la cuenta que falta y el límite del proveedor")
    func explorador() async throws {
        func contesta(_ estado: String, _ codigo: String) -> ClienteCatalogo {
            ClienteCatalogo(ejecutor: Falla(salida: """
            {"version_contrato":1,"proveedor":"hf","operacion":"buscar","capturado":"2026-12-26T06:00:00+00:00",
             "red":{"usa":true,"proveedores":["hf"],"peticiones_estimadas":1,"coste_conocido":null},"lee_llavero":true,
             "estado":"\(estado)","items":[],"enums":null,"siguiente_cursor":null,"retry_after_s":30,"error":{"codigo":"\(codigo)","mensaje":"motivo del servicio"}}
            """))
        }
        await #expect(throws: ErrorCatalogo.cuenta(mensaje: "motivo del servicio")) {
            try await contesta("requiere_cuenta", "cuenta").explorar(SolicitudesCatalogo.enums())
        }
        await #expect(throws: ErrorCatalogo.limite(reintentarEn: 30, mensaje: "motivo del servicio")) {
            try await contesta("rate_limit", "limite").explorar(SolicitudesCatalogo.enums())
        }
    }

    @Test("El diagnóstico copiado lleva dónde falló el servicio, y nada más")
    func diagnostico() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let lector = LectorArchivosLocalesSistema(raizEstado: { raiz })
        #expect(lector.erroresInternos().isEmpty)
        // Como lo escribe el servicio, con una fila de otra versión que no se lee.
        try Data("""
        {"version": 1, "errores": [{"orden": "x"},
         {"orden": "limpieza", "tipo": "AttributeError", "archivo": "gestor_modelos/limpieza_motores.py", "linea": 115, "veces": 3,
          "primera": "2026-12-25T01:00:00Z", "ultima": "2026-12-26T04:00:00Z"}]}
        """.utf8).write(to: raiz.appendingPathComponent("errores-internos.json"))
        let texto = DiagnosticoBrida.texto(titulo: "t", causa: "c", detalle: nil, seccion: nil, condicion: nil,
                                           internos: lector.erroresInternos())
        #expect(texto.contains("- limpieza · AttributeError · gestor_modelos/limpieza_motores.py:115 · 3 × · 2026-12-26T04:00:00Z"))
        #expect(!DiagnosticoBrida.texto(titulo: "t", causa: "c", detalle: nil, seccion: nil, condicion: nil).contains("AttributeError"))
    }
}

@Suite("Lo que contesta el servicio cuando no puede", .estadoDePruebaPropio)
struct PresentacionDelMotivoTests {
    /// Contesta un error con su porqué y sale con 1, como hace el servicio.
    private struct NoPuede: EjecutorBackend {
        let salida: String
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(salida.utf8))
        }
    }

    private func falla(_ salida: String, _ pedir: (any EjecutorBackend) async throws -> Void) async -> (any Error)? {
        do { try await pedir(NoPuede(salida: salida)) } catch { return error }
        return nil
    }

    @Test("Una lectura que sale mal cuenta el motivo, no que el servicio no contestó")
    func lecturaConMotivo() async throws {
        let salida = #"{"version_contrato":1,"estado":"error","error":{"codigo":"nvme","mensaje":"Trabajo no está conectado"}}"#
        let error = try #require(await falla(salida) { _ = try await BackendCliente(ejecutor: $0).motores() })
        #expect(error as? ErrorBackend == .fallo(codigo: "nvme", mensaje: "Trabajo no está conectado"))
        #expect(ErrorLegible.causa(error) == "Trabajo no está conectado")
    }

    @Test("Sin motivo, se dice que falló")
    func lecturaSinMotivo() async throws {
        let error = try #require(await falla("Traceback") { _ = try await BackendCliente(ejecutor: $0).motores() })
        #expect(ErrorLegible.causa(error) == ErrorLegible.causaSalida)
    }

    @Test("Buscar en un catálogo que pide cuenta lo dice, aunque la orden salga con error")
    func catalogoConCuenta() async throws {
        let salida = """
        {"version_contrato":1,"proveedor":"hf","operacion":"buscar","capturado":"2026-12-01T10:00:00+00:00","estado":"requiere_cuenta",\
        "red":{"usa":true,"proveedores":["hf"],"peticiones_estimadas":1,"coste_conocido":null},"lee_llavero":true,"items":[],"enums":null,\
        "siguiente_cursor":null,"retry_after_s":null,"error":{"codigo":"cuenta","mensaje":"Hace falta tu cuenta"}}
        """
        let solicitud = try Fixture.decodificar(SolicitudExplorar.self, "entrada_valida")
        let error = try #require(await falla(salida) {
            _ = try await ClienteCatalogo(ejecutor: $0).explorar(solicitud)
        })
        #expect(ErrorLegible.causa(error) == "Hace falta tu cuenta")
    }
}
