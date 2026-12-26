import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Repositorio de cola en memoria que cuenta las escrituras.
private nonisolated final class RepositorioColaContador: RepositorioColaEstudioProtocolo, @unchecked Sendable {
    private let candado = NSLock()
    private let inicial: ColaEstudio
    private var escrituras = 0

    init(_ inicial: ColaEstudio) { self.inicial = inicial }

    var guardados: Int { candado.withLock { escrituras } }

    func cargar() -> ResultadoCargaCola { ResultadoCargaCola(cola: inicial, aviso: nil) }

    func guardar(_ cola: ColaEstudio) throws { candado.withLock { escrituras += 1 } }
}

@Suite("Estudio — escenarios de captura", .estadoDePruebaPropio)
struct EscenariosCapturaTests {
    @MainActor
    @Test("«cola-cargando» deja la cola sin leer, vacía y sin escribir en disco")
    func colaCargando() async throws {
        var cola = ColaEstudio.vacia(suspendida: true)
        try cola.encolar(.imagen(.nuevo()), lote: 2)
        let repositorio = RepositorioColaContador(cola)
        let almacen = AlmacenEstudio(
            cliente: BackendCliente(ejecutor: EjecutorCancelacionEstudio()),
            raizGaleria: FileManager.default.temporaryDirectory
                .appendingPathComponent("estudio-captura-\(UUID().uuidString)", isDirectory: true),
            estilos: AlmacenEstilosEstudio(soloMemoria: true),
            glosarioPrompt: AlmacenGlosarioPrompt(soloMemoria: true),
            repositorioColaEstudio: repositorio)
        almacen.cargarColaEstudio()
        #expect(almacen.colaEstudioCargada)
        #expect(almacen.colaEstudio.elementos.count == 2)

        await almacen.prepararCaptura("cola-cargando")

        #expect(!almacen.colaEstudioCargada)
        #expect(almacen.colaEstudio.elementos.isEmpty)
        #expect(repositorio.guardados == 0)
    }
}
