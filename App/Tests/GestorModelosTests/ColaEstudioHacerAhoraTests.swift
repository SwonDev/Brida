// portabilidad: fixture sintético — identificadores inventados para la cola
import Foundation
import Testing
@testable import GestorModelos

@Suite("Cola del Estudio: hacer esta ahora", .estadoDePruebaPropio)
struct ColaEstudioHacerAhoraTests {
    private func colaSuspensa(_ lote: Int) throws -> (ColaEstudio, [UUID]) {
        var cola = ColaEstudio.vacia(suspendida: true)
        var ids: [UUID] = []
        for _ in 0..<lote {
            let antes = Set(cola.elementos.map(\.id))
            try cola.encolar(ColaEstudio.contenidoPrueba, lote: 1)
            let nuevo = try #require(cola.elementos.map(\.id).first { !antes.contains($0) })
            ids.append(nuevo)
        }
        return (cola, ids)
    }

    @Test("Con la cola suspendida, el forzado se despacha y el resto no")
    func forzadoConColaSuspendida() throws {
        var (cola, ids) = try colaSuspensa(3)
        #expect(cola.siguienteADespachar == nil)
        #expect(cola.siguienteADespachar(forzando: nil) == nil)
        #expect(cola.siguienteADespachar(forzando: ids[2])?.id == ids[2])
        try cola.moverAlFrente(ids[2])
        #expect(cola.pendientes.map(\.id) == [ids[2], ids[0], ids[1]])
        cola.reanudar()
        #expect(cola.siguienteADespachar?.id == ids[2])
        #expect(cola.siguienteADespachar(forzando: ids[1])?.id == ids[1])
    }

    @Test("No se force ni se adelanta lo que no está pendiente")
    func noPendiente() throws {
        var (cola, ids) = try colaSuspensa(2)
        try cola.marcar(ids[0], estado: .enviando)
        #expect(cola.siguienteADespachar(forzando: ids[0]) == nil)
        #expect(throws: ErrorColaEstudio.soloPendientesSeReordenan) {
            try cola.moverAlFrente(ids[0])
        }
        #expect(throws: ErrorColaEstudio.elementoNoEncontrado) {
            try cola.moverAlFrente(UUID())
        }
    }
}

extension ColaEstudio {
    static var contenidoPrueba: ContenidoBorrador { .imagen(.nuevo()) }
}