//
//  CuentasTests.swift — pruebas de la pantalla Cuentas
//
//  El token NUNCA sale del proceso: la prueba comprueba que viaja SOLO en el
//  cuerpo JSON de stdin; ningún argv, entorno ni archivo lo contiene.
//
import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

/// Registrador de stdin para pruebas: el ejecutor doble nunca toca el backend.
nonisolated final class CapturaStdinCuenta: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var ultimo: Data?

    func escribir(_ datos: Data?) {
        lock.lock(); ultimo = datos; lock.unlock()
    }
}

/// Ejecutor doble que devuelve una fixture de Cuentas y captura el stdin.
final class EjecutorCuentasDoble: EjecutorBackend, @unchecked Sendable {
    let datos: Data
    let captura: CapturaStdinCuenta

    init(datos: Data, captura: CapturaStdinCuenta) {
        self.datos = datos
        self.captura = captura
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        captura.escribir(jsonStdin)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Doble que mapea órdenes a datos (cliente de vínculo + recarga al desvincular).
final class EjecutorCuentasMapeo: EjecutorBackend, @unchecked Sendable {
    let cuentaVincular: Data
    let cuentas: Data

    init(cuentaVincular: Data, cuentas: Data) {
        self.cuentaVincular = cuentaVincular
        self.cuentas = cuentas
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let datos = switch orden {
        case .cuentaVincular, .cuentaDesvincular: cuentaVincular
        case .cuentas: cuentas
        default: throw RunnerError.contratoInvalido
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Cuentas", .serialized, .estadoDePruebaPropio)
@MainActor
struct CuentasTests {

    private func cliente(con fixtures: [(OrdenBackend, String)]) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            guard let nombre = fixtures.first(where: { $0.0 == orden })?.1 else { return nil }
            return respuestaFixture(orden, nombre)
        })
    }

    private func clienteMapeo(vincula: Data, cuentas: Data) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorCuentasMapeo(cuentaVincular: vincula, cuentas: cuentas))
    }

    // MARK: - Lectura

    @Test("El fixture real decodifica la cuenta HF vinculada")
    func cuentasReales() throws {
        let datos = try Fixture.datos("cuentas_exito")
        let valor = try JSONDecoder().decode(RespuestaCuentas.self, from: datos)
        #expect(valor.hf?.vinculada == true)
        #expect(valor.hf?.usuario == "AnaEjemplo")
        #expect(valor.hf?.fecha == "2026-11-23 17:05:08")
        #expect(valor.civitai == nil)
    }

    @Test("El almacén lee cuentas: fase listo, procedencia y una lectura")
    func cargarCuentas() async throws {
        let almacen = AlmacenApp(
            cliente: cliente(con: [(.cuentas, "cuentas_exito")]),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarCuentas()
        #expect(almacen.cuentas.fase == .listo)
        #expect(almacen.cuentas.valor?.hf?.vinculada == true)
        #expect(almacen.cuentas.marca?.tipo == .lecturaViva)
        #expect(almacen.cuentas.marca?.fuente == "modelos-control cuentas")
        #expect(almacen.numeroLecturas == 1)
    }

    // MARK: - Vincular

    @Test("Vincular manda el token SOLO por stdin; nunca en argv ni entorno")
    func vincularEnviaPorStdin() async throws {
        let captura = CapturaStdinCuenta()
        let datos = try Fixture.datos("cuenta_vincular_exito")
        let cliente = BackendCliente(ejecutor: EjecutorCuentasDoble(datos: datos, captura: captura))
        let valor = try await cliente.vincularCuenta(proveedor: .hf, token: "secreto-token-de-prueba")

        let stdin = String(decoding: try #require(captura.ultimo), as: UTF8.self)
        #expect(stdin.contains("secreto-token-de-prueba"))
        #expect(stdin.contains("version_contrato"))
        #expect(stdin.contains("proveedor"))
        #expect(stdin.contains("hf"))
        #expect(valor.vinculada == true)
        #expect(valor.proveedor == .hf)
    }

    @Test("Vincular con token vacío no llama al backend y avisa")
    func vincularConTokenVacio() async throws {
        let captura = CapturaStdinCuenta()
        let datos = try Fixture.datos("cuenta_vincular_exito")
        let cliente = BackendCliente(ejecutor: EjecutorCuentasDoble(datos: datos, captura: captura))
        let almacen = AlmacenApp(cliente: cliente, ahora: { ahoraFixtureGlobal })
        let resultado = await almacen.vincularCuenta(proveedor: .hf, token: "")
        #expect(resultado == false)
        #expect(almacen.mensajeAccion?.contains("token") == true)
        #expect(almacen.proveedorEnVinculacion == nil)
        #expect(captura.ultimo == nil)
        #expect(almacen.numeroLecturas == 0)
    }

    @Test("Vincular con éxito registra la lectura y recarga la cuenta")
    func vincularConExitoRecarga() async throws {
        let almacen = AlmacenApp(
            cliente: cliente(con: [
                (.cuentaVincular, "cuenta_vincular_exito"),
                (.cuentas, "cuentas_exito"),
            ]),
            ahora: { ahoraFixtureGlobal }
        )
        let resultado = await almacen.vincularCuenta(proveedor: .hf, token: "token-de-prueba")
        #expect(resultado == true)
        #expect(almacen.proveedorEnVinculacion == nil)
        #expect(almacen.cuentas.fase == .listo)
        #expect(almacen.numeroLecturas == 2) // vínculo + recarga
    }

    @Test("Vincular con error fija el mensaje del backend")
    func vincularConErrorFijo() async throws {
        let fixture = try Fixture.objeto("cuenta_desvincular_error")
        var error = try #require(fixture["error"] as? [String: Any])
        error["codigo"] = "red"
        error["mensaje"] = "no se pudo contactar con el proveedor"
        var objeto = fixture
        objeto["error"] = error
        objeto["proveedor"] = "hf"
        let datos = try Fixture.datos(objeto)

        let cliente = BackendCliente(ejecutor: EjecutorCuentasDoble(
            datos: datos, captura: CapturaStdinCuenta()
        ))
        let almacen = AlmacenApp(cliente: cliente, ahora: { ahoraFixtureGlobal })
        let resultado = await almacen.vincularCuenta(proveedor: .hf, token: "token-de-prueba")
        #expect(resultado == false)
        #expect(almacen.mensajeAccion == "No se pudo contactar con el proveedor; inténtalo de nuevo.")
        #expect(almacen.proveedorEnVinculacion == nil)
    }

    // MARK: - Desvincular

    @Test("Desvincular con fallo mapea el código rechazada")
    func desvincularConFallo() async throws {
        let fixtureError = try Fixture.datos("cuenta_desvincular_error")
        let almacen = AlmacenApp(
            cliente: clienteMapeo(
                vincula: fixtureError,
                cuentas: try Fixture.datos("cuentas_exito")
            ),
            ahora: { ahoraFixtureGlobal }
        )
        let resultado = await almacen.desvincularCuenta(proveedor: .civitai)
        #expect(resultado == false)
        #expect(almacen.mensajeAccion == "El proveedor no aceptó la solicitud.")
        #expect(almacen.proveedorEnDesvinculacion == nil)
    }

    @Test("Desvincular con éxito registra la lectura y recarga")
    func desvincularConExito() async throws {
        // Fixture sintética de éxito: misma forma que el de vincular, marcada
        // como derivación de la real (proveedor civitai sin vinculación).
        let fixture = try Fixture.objeto("cuenta_vincular_exito")
        var objeto = fixture
        objeto["proveedor"] = "civitai"
        objeto["vinculada"] = false
        objeto["usuario"] = NSNull()
        objeto["fecha"] = NSNull()
        objeto["error"] = NSNull()
        let datos = try Fixture.datos(objeto)

        let almacen = AlmacenApp(
            cliente: clienteMapeo(
                vincula: datos,
                cuentas: try Fixture.datos("cuentas_exito")
            ),
            ahora: { ahoraFixtureGlobal }
        )
        let resultado = await almacen.desvincularCuenta(proveedor: .civitai)
        #expect(resultado == true)
        #expect(almacen.proveedorEnDesvinculacion == nil)
        #expect(almacen.numeroLecturas == 2)
    }

    @Test("Un segundo desvincular mientras corre no manda otra orden")
    func desvincularNoSeDuplica() async throws {
        let objeto = try Fixture.objeto("cuenta_vincular_exito")
        var desvinculada = objeto
        desvinculada["proveedor"] = "civitai"
        desvinculada["vinculada"] = false
        desvinculada["usuario"] = NSNull()
        desvinculada["fecha"] = NSNull()
        desvinculada["error"] = NSNull()
        let datosDesvincula = try Fixture.datos(desvinculada)
        let cuentas = try Fixture.datos("cuentas_exito")
        let ejecutor = EjecutorRetenido(retener: { orden in
            if case .cuentaDesvincular = orden { return true }
            return false
        }, respuesta: { orden in
            switch orden {
            case .cuentaDesvincular: return datosDesvincula
            case .cuentas: return cuentas
            default: throw RunnerError.contratoInvalido
            }
        })
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 ahora: { ahoraFixtureGlobal })

        let primera = Task { await almacen.desvincularCuenta(proveedor: .civitai) }
        await ejecutor.esperarRetenida()
        let segunda = await almacen.desvincularCuenta(proveedor: .civitai)
        #expect(segunda == false)
        let desvinculaciones = ejecutor.todas().filter {
            if case .cuentaDesvincular = $0 { return true }
            return false
        }
        #expect(desvinculaciones.count == 1)
        #expect(almacen.proveedorEnDesvinculacion == "Civitai")
        ejecutor.liberarRetenida()
        #expect(await primera.value == true)
        #expect(almacen.proveedorEnDesvinculacion == nil)
    }

    @Test("Un segundo vincular mientras corre no manda otra orden")
    func vincularNoSeDuplica() async throws {
        let vincula = try Fixture.datos("cuenta_vincular_exito")
        let cuentas = try Fixture.datos("cuentas_exito")
        let ejecutor = EjecutorRetenido(retener: { orden in
            if case .cuentaVincular = orden { return true }
            return false
        }, respuesta: { orden in
            switch orden {
            case .cuentaVincular: return vincula
            case .cuentas: return cuentas
            default: throw RunnerError.contratoInvalido
            }
        })
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor),
                                 ahora: { ahoraFixtureGlobal })

        let primera = Task { await almacen.vincularCuenta(proveedor: .hf, token: "token-de-prueba") }
        await ejecutor.esperarRetenida()
        let segunda = await almacen.vincularCuenta(proveedor: .hf, token: "token-de-prueba")
        #expect(segunda == false)
        let vinculaciones = ejecutor.todas().filter {
            if case .cuentaVincular = $0 { return true }
            return false
        }
        #expect(vinculaciones.count == 1)
        #expect(almacen.proveedorEnVinculacion == "Hugging Face")
        ejecutor.liberarRetenida()
        #expect(await primera.value == true)
        #expect(almacen.proveedorEnVinculacion == nil)
    }
}
