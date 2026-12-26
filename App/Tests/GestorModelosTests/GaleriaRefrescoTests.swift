import Foundation
@testable import GestorModelos
import GestorModelosCore
import Synchronization
import Testing

@Suite("La Galería se actualiza sola", .estadoDePruebaPropio)
struct GaleriaRefrescoTests {
    /// Responde al listado con las generaciones que haya en cada momento, de dos en dos.
    private nonisolated final class Servidor: Sendable {
        private let ids: Mutex<[String]>
        init(_ ids: [String]) { self.ids = Mutex(ids) }

        func poner(_ nuevas: [String]) { ids.withLock { $0 = nuevas } }

        func responder(_ orden: OrdenBackend, _ entrada: Data?) throws -> RespuestaRunner {
            let pedido = try JSONSerialization.jsonObject(with: entrada ?? Data()) as? [String: Any]
            let desde = (pedido?["cursor"] as? String).flatMap(Int.init) ?? 0
            let todas = ids.withLock { $0 }
            let pagina = todas.dropFirst(desde).prefix(2)
            let siguiente = desde + pagina.count
            var cuerpo = try #require(JSONSerialization.jsonObject(
                with: Fixture.datos("generaciones_listar_vacio")) as? [String: Any])
            cuerpo["elementos"] = pagina.map { ["job_id": $0, "tipo": "imagen"] }
            cuerpo["total"] = todas.count
            cuerpo["siguiente_cursor"] = siguiente < todas.count ? String(siguiente) : NSNull()
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try JSONSerialization.data(withJSONObject: cuerpo))
        }
    }

    private nonisolated struct Ejecutor: EjecutorBackend {
        let servidor: Servidor
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            try servidor.responder(orden, jsonStdin)
        }
    }

    @MainActor private static func almacen(_ servidor: Servidor) -> AlmacenGaleria {
        AlmacenGaleria(cliente: BackendCliente(ejecutor: Ejecutor(servidor: servidor)))
    }

    @Test("Una generación nueva aparece sin perder las páginas abiertas, la selección ni la ficha")
    @MainActor func refrescarConservaLoAbierto() async {
        let servidor = Servidor(["aaaaaa01", "aaaaaa02", "aaaaaa03", "aaaaaa04", "aaaaaa05"])
        let almacen = Self.almacen(servidor)
        await almacen.recargar(argumentos: [])
        await almacen.cargarMas()
        almacen.seleccion = ["aaaaaa02", "aaaaaa03"]
        almacen.elegidoId = "aaaaaa03"

        servidor.poner(["bbbbbb01", "aaaaaa01", "aaaaaa02", "aaaaaa03", "aaaaaa04", "aaaaaa05"])
        await almacen.refrescar()

        #expect(almacen.elementos.map(\.jobId) == ["bbbbbb01", "aaaaaa01", "aaaaaa02", "aaaaaa03"])
        #expect(almacen.total == 6)
        #expect(almacen.siguienteCursor == "4")
        #expect(almacen.seleccion == ["aaaaaa02", "aaaaaa03"])
        #expect(almacen.elegidoId == "aaaaaa03")
    }

    @Test("Lo borrado fuera sale de la lista, de la selección y de la ficha")
    @MainActor func refrescarQuitaLoBorrado() async {
        let servidor = Servidor(["aaaaaa01", "aaaaaa02"])
        let almacen = Self.almacen(servidor)
        await almacen.recargar(argumentos: [])
        almacen.seleccion = ["aaaaaa01", "aaaaaa02"]
        almacen.elegidoId = "aaaaaa02"

        servidor.poner(["aaaaaa01"])
        await almacen.refrescar()
        #expect(almacen.elementos.map(\.jobId) == ["aaaaaa01"])
        #expect(almacen.seleccion == ["aaaaaa01"])
        #expect(almacen.elegidoId == nil)

        servidor.poner([])
        await almacen.refrescar()
        #expect(almacen.fase == .vacio)
    }

    @Test("Sin abrir la Galería no hay nada que refrescar")
    @MainActor func refrescarSinAbrir() async {
        let almacen = Self.almacen(Servidor(["aaaaaa01"]))
        await almacen.refrescar()
        #expect(almacen.fase == .inicial)
        #expect(almacen.elementos.isEmpty)
    }

    @Test("Solo cuentan la receta y la carpeta de una generación", arguments: [
        ("/r/imagen/2026-12-23/ab12cd34/receta.json", true),
        ("/r/imagen/2026-12-23/ab12cd34", true),
        ("/r/imagen/2026-12-23/ab12cd34/vista-previa.png", false),
        ("/r/imagen/2026-12-23", false),
        ("/r/entradas/ab12cd34.png", false),
        ("", false),
    ])
    func rutasQueImportan(_ ruta: String, _ importa: Bool) {
        #expect(VigilanteGeneraciones.esDeUnaGeneracion(ruta) == importa)
    }

    @Test("Avisa al terminar una generación y al llevarla a la papelera")
    func avisaDeLosCambios() async throws {
        let raiz = FileManager.default.temporaryDirectory.appending(path: "galeria-\(UUID().uuidString)")
        let trabajo = raiz.appending(path: "imagen/2026-12-23/ab12cd34")
        try FileManager.default.createDirectory(at: trabajo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        // El vigilante ya está dado de alta cuando devuelve el flujo: la receta escrita después no se pierde.
        let avisos = await VigilanteGeneraciones.cambios(en: raiz)
        let recibidos = Mutex(0)
        let escucha = Task.detached {
            for await _ in avisos { recibidos.withLock { $0 += 1 } }
        }
        defer { escucha.cancel() }

        try Data("{}".utf8).write(to: trabajo.appending(path: "receta.json"))
        #expect(await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(30)) {
            recibidos.withLock { $0 >= 1 }
        }, "la receta nueva debe avisar al vigilante")

        try FileManager.default.moveItem(at: trabajo, to: raiz.appending(path: "ab12cd34-fuera"))
        #expect(await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(30)) {
            recibidos.withLock { $0 >= 2 }
        }, "la carpeta movida debe avisar al vigilante")
    }
}
