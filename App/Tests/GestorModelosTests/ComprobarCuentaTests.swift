//
//  ComprobarCuentaTests.swift — Comprobar una cuenta guardada sin reemplazarla
//
//  La orden `cuenta comprobar` no envía clave por stdin ni por argv: el backend usa la guardada.
//  Estas pruebas fijan que el cliente la pide sin cuerpo, decodifica cada estado cerrado y que
//  ninguna respuesta lleva un valor de clave.
//
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Ejecutor doble: registra cada orden y su stdin, y devuelve siempre la misma respuesta.
final class EjecutorComprobarDoble: EjecutorBackend, @unchecked Sendable {
    private(set) var ordenes: [OrdenBackend] = []
    private(set) var stdins: [Data?] = []
    let datos: Data

    init(datos: Data) {
        self.datos = datos
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        stdins.append(jsonStdin)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Construye un ComprobacionCuenta desde la forma JSON del backend (los campos `@Requerido` no tienen init directo).
private func comprobacion(_ estado: String, usuario: String?, alcance: String?, comprobado: String = "2026-11-30 16:00:00") throws -> ComprobacionCuenta {
    let usuarioJSON = usuario.map { "\"\($0)\"" } ?? "null"
    let alcanceJSON = alcance.map { "\"\($0)\"" } ?? "null"
    let json = "{\"estado\":\"\(estado)\",\"usuario\":\(usuarioJSON),\"alcance\":\(alcanceJSON),\"comprobado\":\"\(comprobado)\"}"
    return try JSONDecoder().decode(ComprobacionCuenta.self, from: Data(json.utf8))
}

@Suite("Comprobar cuenta", .estadoDePruebaPropio)
struct ComprobarCuentaTests {
    @Test("Comprobar pide la cuenta guardada sin stdin y decodifica la identidad")
    func comprobarPideSinClave() async throws {
        let ejecutor = EjecutorComprobarDoble(datos: try Fixture.datos("cuenta_comprobar_valida"))
        let cliente = BackendCliente(ejecutor: ejecutor)

        let respuesta = try await cliente.comprobarCuenta(proveedor: .hf)

        #expect(ejecutor.ordenes == [.cuentaComprobar(.hf)])
        #expect(ejecutor.stdins == [nil])
        #expect(respuesta.comprobacion?.estado == .valida)
        #expect(respuesta.comprobacion?.usuario == "usuario-prueba")
        #expect(respuesta.comprobacion?.alcance == "read")
        #expect(respuesta.vinculada)
    }

    @Test("Caducada o inválida no desvincula: la cuenta sigue vinculada en la respuesta")
    func caducadaNoDesvincula() async throws {
        let ejecutor = EjecutorComprobarDoble(datos: try Fixture.datos("cuenta_comprobar_caducada"))
        let cliente = BackendCliente(ejecutor: ejecutor)

        let respuesta = try await cliente.comprobarCuenta(proveedor: .civitai)

        #expect(ejecutor.ordenes == [.cuentaComprobar(.civitai)])
        #expect(respuesta.comprobacion?.estado == .caducadaOInvalida)
        #expect(respuesta.comprobacion?.usuario == nil)
        #expect(respuesta.vinculada)
        #expect(respuesta.error == .ninguno)
    }

    @Test("Sin red se informa como estado propio y sin error de contrato")
    func sinRedEsEstadoPropio() async throws {
        let ejecutor = EjecutorComprobarDoble(datos: try Fixture.datos("cuenta_comprobar_sin_red"))
        let cliente = BackendCliente(ejecutor: ejecutor)

        let respuesta = try await cliente.comprobarCuenta(proveedor: .hf)

        #expect(respuesta.comprobacion?.estado == .sinRed)
        #expect(respuesta.red?.usa == true)
        #expect(respuesta.error == .ninguno)
    }

    @Test("Los argumentos de comprobar son la forma exacta de la tabla")
    func argvExacto() {
        #expect(OrdenBackend.cuentaComprobar(.hf).argumentos == ["cuenta", "comprobar", "hf", "--json"])
        #expect(OrdenBackend.cuentaComprobar(.civitai).argumentos == ["cuenta", "comprobar", "civitai", "--json"])
        #expect(OrdenBackend(argv: ["cuenta", "comprobar", "hf", "--json"]) == .cuentaComprobar(.hf))
        #expect(OrdenBackend(argv: ["cuenta", "comprobar", "hf", "--json-stdin"]) == nil)
        #expect(OrdenBackend(argv: ["cuenta", "comprobar", "otro", "--json"]) == nil)
    }

    @Test("Comprobar declara un plazo de 20 s: el backend corta antes (8 s por intento)")
    func plazoDeComprobar() {
        #expect(OrdenBackend.cuentaComprobar(.hf).tiempoMaximo == .seconds(20))
        #expect(OrdenBackend.cuentaComprobar(.civitai).tiempoMaximo == .seconds(20))
    }
}

@Suite("Almacén y texto de Comprobar", .estadoDePruebaPropio)
@MainActor
struct ComprobarAlmacenTests {
    @Test("Comprobar guarda el resultado y no cambia la cuenta vinculada")
    func almacenGuardaResultado() async throws {
        let ejecutor = EjecutorComprobarDoble(datos: try Fixture.datos("cuenta_comprobar_valida"))
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: ejecutor),
            ahora: { ahoraFixtureGlobal }
        )

        await almacen.comprobarCuenta(proveedor: .hf)

        #expect(ejecutor.ordenes == [.cuentaComprobar(.hf)])
        #expect(almacen.comprobandoCuenta == nil)
        #expect(almacen.comprobacionesCuenta[.hf]?.esError == false)
        #expect(almacen.comprobacionesCuenta[.hf]?.resumen.contains("usuario-prueba") == true)
        #expect(almacen.mensajeAccion == nil)
    }

    @Test("Un fallo de transporte queda como resultado de error sin texto crudo")
    func fallaSinTextoCrudo() async throws {
        final class Caida: EjecutorBackend, @unchecked Sendable {
            func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
                throw ErrorBackend.fallo(codigo: "red", mensaje: "clave hf_secreto123 filtrada")
            }
        }
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: Caida()),
            ahora: { ahoraFixtureGlobal }
        )

        await almacen.comprobarCuenta(proveedor: .civitai)

        let resultado = try #require(almacen.comprobacionesCuenta[.civitai])
        #expect(resultado.esError)
        #expect(!resultado.resumen.contains("hf_secreto123"))
    }

    @Test("Cada estado tiene un texto claro y ninguno muestra la clave")
    func textosDeEstado() throws {
        let clave = "hf_" + String(repeating: "Q", count: 34)
        let fecha = "2026-11-30 16:00:00"
        let estados = ["valida", "caducada_o_invalida", "sin_red", "sin_clave", "error_servicio"]
        for estado in estados {
            let entrada = try comprobacion(estado, usuario: "usuario-prueba", alcance: "read", comprobado: fecha)
            let texto = ResultadoComprobacionCuenta.comprobada(entrada).resumen
            #expect(!texto.isEmpty)
            #expect(!texto.contains(clave))
        }
        let valida = try comprobacion("valida", usuario: "usuario-prueba", alcance: "read", comprobado: fecha)
        let sinRed = try comprobacion("sin_red", usuario: nil, alcance: nil, comprobado: fecha)
        #expect(ResultadoComprobacionCuenta.comprobada(valida).esError == false)
        #expect(ResultadoComprobacionCuenta.comprobada(sinRed).esError)
    }
}

/// Ejecutor doble de cuentas: cada orden devuelve su fixture. `cuenta comprobar` puede retenerse
/// hasta que el test lo libere, para simular una comprobación en vuelo.
final class EjecutorCuentasComprobarDoble: EjecutorBackend, @unchecked Sendable {
    private let retener: Bool
    private let llegadaComprobar = AsyncStream<Void>.makeStream()
    private let liberarComprobar = AsyncStream<Void>.makeStream()

    init(retenerComprobar: Bool = false) {
        retener = retenerComprobar
    }

    /// Espera a que una comprobación retenida haya llegado al ejecutor.
    func esperarComprobacion() async {
        for await _ in llegadaComprobar.stream { return }
    }

    /// Deja terminar la comprobación retenida.
    func liberarComprobacion() {
        liberarComprobar.continuation.yield(())
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let fixture: String
        switch orden {
        case .cuentaComprobar:
            if retener {
                llegadaComprobar.continuation.yield(())
                for await _ in liberarComprobar.stream { break }
            }
            fixture = "cuenta_comprobar_valida"
        case .cuentaVincular, .cuentaDesvincular:
            fixture = "cuenta_vincular_exito"
        case .cuentas:
            fixture = "cuentas_exito"
        default:
            throw ErrorBackend.datosNoValidos("orden inesperada \(orden)")
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(fixture))
    }
}

@Suite("El resultado pertenece a la clave comprobada", .estadoDePruebaPropio)
@MainActor
struct ResultadoDeClaveTests {
    private let claveNueva = "hf_" + String(repeating: "Q", count: 34)

    @Test("Vincular una cuenta retira el resultado anterior de Comprobar")
    func vincularRetiraElResultado() async throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorCuentasComprobarDoble()), ahora: { ahoraFixtureGlobal })
        await almacen.comprobarCuenta(proveedor: .hf)
        #expect(almacen.comprobacionesCuenta[.hf] != nil)

        let vinculada = await almacen.vincularCuenta(proveedor: .hf, token: claveNueva)

        #expect(vinculada)
        #expect(almacen.comprobacionesCuenta[.hf] == nil)
    }

    @Test("Cambiar la cuenta retira el resultado anterior de Comprobar")
    func cambiarRetiraElResultado() async throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorCuentasComprobarDoble()), ahora: { ahoraFixtureGlobal })
        await almacen.comprobarCuenta(proveedor: .hf)
        #expect(almacen.comprobacionesCuenta[.hf] != nil)

        let cambiada = await almacen.cambiarCuenta(proveedor: .hf, token: claveNueva)

        #expect(cambiada)
        #expect(almacen.comprobacionesCuenta[.hf] == nil)
    }

    @Test("Desvincular retira el resultado anterior de Comprobar")
    func desvincularRetiraElResultado() async throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorCuentasComprobarDoble()), ahora: { ahoraFixtureGlobal })
        await almacen.comprobarCuenta(proveedor: .hf)
        #expect(almacen.comprobacionesCuenta[.hf] != nil)

        _ = await almacen.desvincularCuenta(proveedor: .hf)

        #expect(almacen.comprobacionesCuenta[.hf] == nil)
    }

    @Test("Una comprobación en vuelo no reescribe el resultado tras cambiar la clave")
    func comprobacionEnVueloSeDescarta() async throws {
        let ejecutor = EjecutorCuentasComprobarDoble(retenerComprobar: true)
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: ejecutor), ahora: { ahoraFixtureGlobal })

        let comprobacion = Task { await almacen.comprobarCuenta(proveedor: .hf) }
        await ejecutor.esperarComprobacion()
        let cambiada = await almacen.cambiarCuenta(proveedor: .hf, token: claveNueva)
        ejecutor.liberarComprobacion()
        await comprobacion.value

        #expect(cambiada)
        #expect(almacen.comprobacionesCuenta[.hf] == nil,
                "el resultado de la clave anterior no debe aparecer al terminar la comprobación en vuelo")
    }
}
