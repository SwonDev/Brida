import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Doble del ejecutor: cuenta las consultas de gestión y responde con un sobre fijo.
nonisolated final class EjecutorTamanoFalso: EjecutorBackend, @unchecked Sendable {
    private(set) var llamadas = 0
    private let datos: Data

    init(datos: String) { self.datos = Data(datos.utf8) }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        llamadas += 1
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Inventario: archivos de una fila al pasar el puntero", .estadoDePruebaPropio)
@MainActor
struct ArrastreInventarioTests {
    /// Un modelo sin archivos: el sobre es correcto y la lista llega vacía.
    private static let sinArchivos = """
    {"version_contrato":1,"estado":"ok","operacion":"tamano","error":null,"datos":{\
    "id":"m","bytes_total":0,"bytes_liberables":0,"desglose":{},"archivos_n":0,\
    "unidades":[],"excluidas":[],"archivos":[]}}
    """

    private func registro() -> (RegistroArrastreInventario, EjecutorTamanoFalso, BackendCliente) {
        let ejecutor = EjecutorTamanoFalso(datos: Self.sinArchivos)
        return (RegistroArrastreInventario(), ejecutor, BackendCliente(ejecutor: ejecutor))
    }

    @Test("Un barrido de filas bajo el puntero no consulta al backend")
    func barridoNoConsulta() async {
        // Los 50 eventos se procesan en el mismo turno del actor principal: las tareas
        // quedan canceladas antes de que puedan comenzar su pausa. La pausa breve hace
        // que la prueba falle rápido si la salida deja de cancelar alguna intención.
        let (reg, ejecutor, cliente) = registro()
        var tareas: [Task<Void, Never>] = []
        for n in 0..<50 {
            if let tarea = reg.alCambiarHover("m\(n)", dentro: true, cliente: cliente, espera: .milliseconds(50)) {
                tareas.append(tarea)
            }
            reg.alCambiarHover("m\(n)", dentro: false, cliente: cliente, espera: .milliseconds(50))
        }
        for tarea in tareas { await tarea.value }
        #expect(ejecutor.llamadas == 0)
    }

    @Test("Quedarse sobre una fila la prepara con una sola consulta")
    func quedarsePrepara() async {
        let (reg, ejecutor, cliente) = registro()
        await reg.alCambiarHover("m1", dentro: true, cliente: cliente, espera: .zero)?.value
        #expect(ejecutor.llamadas == 1)
    }

    @Test("Un modelo sin archivos no vuelve a consultarse al volver a pasar por él")
    func sinArchivosNoRepite() async {
        let (reg, ejecutor, cliente) = registro()
        await reg.alCambiarHover("m1", dentro: true, cliente: cliente, espera: .zero)?.value
        await reg.alCambiarHover("m1", dentro: true, cliente: cliente, espera: .zero)?.value
        #expect(ejecutor.llamadas == 1)
        #expect(reg.rutasDe("m1").isEmpty)
    }
}
