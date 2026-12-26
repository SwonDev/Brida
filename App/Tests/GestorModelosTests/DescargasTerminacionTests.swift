//
//  DescargasTerminacionTests.swift — la cola de descargas tras terminación forzada
//
//  La cola la guarda el backend, no la app: al reabrir, la app vuelve a leerla sin ejecutar
//  nada. En modo seguro la cola se lee, pero reanudar una descarga no llega al backend.
//  Dobles del proceso: EjecutorDescargas responde con la fixture de `descargas` y registra
//  las órdenes.
//

import Foundation
import GestorModelosCore
import GestorModelos
import Testing

@Suite("Cola de descargas tras terminación forzada", .serialized, .estadoDePruebaPropio)
struct DescargasTerminacionTests {
    nonisolated private static func respuesta(_ orden: OrdenBackend) -> Result<RespuestaRunner, RunnerError> {
        switch orden {
        case .descargas:
            return respuestaFixture(orden, "cola_exito")
        case .trabajoReanudar:
            return .success(RespuestaRunner(
                orden: orden, codigoSalida: 0,
                datos: Data(#"{"version_contrato":1,"estado":"ok","error":null}"#.utf8)))
        case .descargaCancelar:
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data()))
        default:
            return .failure(.codigoSalida(1))
        }
    }

    private static func almacen(registro: RegistroDescargas) -> AlmacenDescargas {
        AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: { respuesta($0) })))
    }

    @Test("La cola sobrevive a la terminación y ofrece reanudar o descartar")
    func colaSobrevive() async {
        let registro = RegistroDescargas()
        let antes = Self.almacen(registro: registro)
        await antes.cargarCola()
        let ids = antes.cola.map(\.id)
        #expect(ids.count == 2)

        // Terminación forzada: se descarta la instancia anterior y se abre una nueva.
        let despues = Self.almacen(registro: registro)
        await despues.cargarCola()
        #expect(despues.cola.map(\.id) == ids)
        #expect(despues.faseCola == .listo)
        guard let fila = despues.cola.first else { return }
        await despues.reanudarDescarga(id: fila.id)
        await despues.cancelarEnCola(fila)
        let ordenes = await registro.instantanea()
        #expect(ordenes == [
            .descargas, .descargas, .trabajoReanudar(fila.id), .descargas,
            .descargaCancelar(fila.id), .descargas,
        ])
        #expect(despues.avisoTransferencia == nil)
    }

    @Test("En modo seguro la cola se lee, pero reanudar una descarga no llega al backend")
    func modoSeguroNoReanuda() async {
        let registro = RegistroDescargas()
        let store = Self.almacen(registro: registro)
        await store.cargarCola()
        guard let id = store.cola.first?.id else {
            Issue.record("La fixture de la cola debe traer al menos una descarga")
            return
        }
        store.modoSeguroActivo = true

        await store.reanudarDescarga(id: id)

        #expect(store.avisoTransferencia == ModoSeguro.motivoBloqueo())
        #expect(await registro.instantanea() == [.descargas])
    }
}
