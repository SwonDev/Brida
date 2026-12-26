//
//  DescargasTests.swift — descargas con dobles del ejecutor
//
//  NUNCA se ejecuta una descarga ni un plan real: el ejecutor es un doble que
//  devuelve las fixtures de `descargas` y `plan ejecutar`. Se comprueba la
//  huella, la cancelación segura, la propagación desconocida y que reanudar no
//  ejecuta `plan ejecutar`.
//

import Foundation
import GestorModelosCore
import GestorModelos
import Testing

actor RegistroDescargas {
    private(set) var ordenes: [OrdenBackend] = []
    private(set) var stdins: [Data?] = []
    func registrar(_ orden: OrdenBackend, stdin: Data? = nil) {
        ordenes.append(orden)
        stdins.append(stdin)
    }
    func entradas() -> [Data?] { stdins }
    func instantanea() -> [OrdenBackend] { ordenes }
}

struct EjecutorDescargas: EjecutorBackend, Sendable {
    let registro: RegistroDescargas
    let responder: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.registrar(orden, stdin: jsonStdin)
        return try responder(orden).get()
    }
}

@Suite("Cola, plan y ejecución", .serialized, .estadoDePruebaPropio)
struct DescargasTests {
    private static func almacen(
        registro: RegistroDescargas,
        responder: @escaping @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>
    ) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: responder)))
    }

    nonisolated private static func respuesta(_ orden: OrdenBackend, por defecto: String) -> Result<RespuestaRunner, RunnerError> {
        switch orden {
        case .descargas: return respuestaFixture(orden, "cola_exito")
        case .planEjecutar, .ejecutarPlan, .trabajoEstado, .trabajoCancelar:
            return respuestaFixture(orden, "ejecucion_exito")
        case .planificar: return respuestaFixture(orden, "plan_exito")
        default: return respuestaFixture(orden, defecto)
        }
    }

    @Test("La orden de la cola entra en la allowlist como lectura sin sobre")
    func allowlistCola() {
        let orden = OrdenBackend(argv: ["descargas"])
        #expect(orden == .descargas)
        #expect(orden?.argumentos == ["descargas"])
        #expect(orden?.usaContratoComun == false)
        #expect(orden?.usaStdinJSON == false)
        #expect(OrdenBackend(argv: ["descargar-modelo", "x"]) == nil)
    }

    @Test("Lee la cola de `descargas` con archivos, transferencia y hash por archivo")
    func leeColaB5() async throws {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro: registro) { Self.respuesta($0, por: "cola_exito") }
        await store.cargarCola()
        #expect(store.cola.count == 2)
        #expect(store.faseCola == .listo)
        #expect(store.cola.first?.archivos.count == 2)
        #expect(store.cola.first?.archivos.first?.transferencia == .rangos)
        #expect(store.cola.first?.archivos.last?.transferencia == .xet)
        #expect(store.cola.last?.archivos.first?.transferencia == .civitaiRange)
        #expect(store.cola.first?.archivos.last?.sha256Verificado == true)
        let ordenes = await registro.instantanea()
        #expect(ordenes == [.descargas])
    }

    @Test("Cola vacía y error tienen estado visible, sin datos inventados")
    func colaVaciaYError() async throws {
        let registro = RegistroDescargas()
        let vacio = Self.almacen(registro: registro) { _ in
            .success(RespuestaRunner(orden: .descargas, codigoSalida: 0, datos: Data("[]".utf8)))
        }
        await vacio.cargarCola()
        #expect(vacio.faseCola == .vacio)

        let fallo = Self.almacen(registro: registro) { _ in .failure(.codigoSalida(1)) }
        await fallo.cargarCola()
        #expect(fallo.faseCola == .error("El servicio de Brida ha fallado antes de contestar (código 1)."))
    }

    @Test("Con el disco de la cola desconectado se ve la causa, no una cola vacía")
    func colaConElDiscoDesconectado() async throws {
        let causa = "El disco Datos no está conectado."
        let cuerpo = #"{"estado": "error", "error": {"codigo": "volumen", "mensaje": "\#(causa)"}}"#
        let store = Self.almacen(registro: RegistroDescargas()) { _ in
            .success(RespuestaRunner(orden: .descargas, codigoSalida: 0, datos: Data(cuerpo.utf8)))
        }
        await store.cargarCola()
        #expect(store.faseCola == .error(causa))
    }
}
