import Foundation
import Testing
@testable import GestorModelos

/// El progreso llega desde la tarea de utilidad; se guarda con cerrojo.
nonisolated private final class RecolectorProgreso: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var guardados: [ExportacionLoteGaleria.Progreso] = []

    func añadir(_ progreso: ExportacionLoteGaleria.Progreso) {
        cerrojo.lock()
        guardados.append(progreso)
        cerrojo.unlock()
    }

    var valores: [ExportacionLoteGaleria.Progreso] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return guardados
    }
}

@Suite("Galería: exportación en lote", .estadoDePruebaPropio)
struct ExportacionLoteGaleriaTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Veinte archivos se copian íntegros y el origen no cambia")
    func veinteArchivosIntegros() async throws {
        let origenes = try carpetaTemporal()
        let destino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: origenes)
            try? FileManager.default.removeItem(at: destino)
        }
        var fuentes: [ExportacionLoteGaleria.Fuente] = []
        for n in 1...20 {
            let url = origenes.appendingPathComponent("gen-\(n).png")
            try Data("contenido \(n)".utf8).write(to: url)
            fuentes.append(.init(origen: url, nombre: "gen-\(n).png"))
        }
        let resultado = try await ExportacionLoteGaleria.exportar(fuentes, a: destino)
        #expect(resultado.copiados.count == 20)
        #expect(resultado.fallidos.isEmpty)
        for n in 1...20 {
            let copia = try Data(contentsOf: destino.appendingPathComponent("gen-\(n).png"))
            #expect(copia == Data("contenido \(n)".utf8))
            #expect(FileManager.default.fileExists(atPath: origenes.appendingPathComponent("gen-\(n).png").path))
        }
    }

    @Test("Exportar dos veces al mismo sitio añade sufijo y no pisa")
    func sinSobrescribir() async throws {
        let origen = try carpetaTemporal()
        let destino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: origen)
            try? FileManager.default.removeItem(at: destino)
        }
        let url = origen.appendingPathComponent("foto.jpg")
        try Data("primera".utf8).write(to: url)
        let fuentes = [ExportacionLoteGaleria.Fuente(origen: url, nombre: "foto.jpg")]
        _ = try await ExportacionLoteGaleria.exportar(fuentes, a: destino)
        try Data("segunda".utf8).write(to: url)
        let resultado = try await ExportacionLoteGaleria.exportar(fuentes, a: destino)
        #expect(resultado.copiados.last?.lastPathComponent == "foto-2.jpg")
        #expect(try Data(contentsOf: destino.appendingPathComponent("foto.jpg")) == Data("primera".utf8))
        #expect(try Data(contentsOf: destino.appendingPathComponent("foto-2.jpg")) == Data("segunda".utf8))
    }

    @Test("El progreso empieza en cero, avanza y termina en el total")
    func progresoDelLote() async throws {
        let origenes = try carpetaTemporal()
        let destino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: origenes)
            try? FileManager.default.removeItem(at: destino)
        }
        var fuentes: [ExportacionLoteGaleria.Fuente] = []
        for n in 1...3 {
            let url = origenes.appendingPathComponent("gen-\(n).png")
            try Data(repeating: UInt8(n), count: 256 * 1024).write(to: url)
            fuentes.append(.init(origen: url, nombre: "gen-\(n).png"))
        }
        let recolector = RecolectorProgreso()
        let resultado = try await ExportacionLoteGaleria.exportar(fuentes, a: destino) {
            recolector.añadir($0)
        }
        #expect(resultado.copiados.count == 3)
        let progresos = recolector.valores
        #expect(progresos.first?.archivosCompletados == 0)
        #expect(progresos.first?.archivosTotales == 3)
        #expect(progresos.first?.bytesTotales == Int64(3 * 256 * 1024))
        #expect(progresos.contains { $0.archivosCompletados == 1 })
        #expect(progresos.last?.archivosCompletados == 3)
        #expect(progresos.last?.fraccion == 1)
    }

    @Test("Un archivo que falta no detiene el lote")
    func fallaUnoSinParar() async throws {
        let origen = try carpetaTemporal()
        let destino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: origen)
            try? FileManager.default.removeItem(at: destino)
        }
        let bueno = origen.appendingPathComponent("bueno.png")
        try Data("ok".utf8).write(to: bueno)
        let fuentes = [
            ExportacionLoteGaleria.Fuente(origen: origen.appendingPathComponent("no-existe.png"), nombre: "no-existe.png"),
            ExportacionLoteGaleria.Fuente(origen: bueno, nombre: "bueno.png"),
        ]
        let resultado = try await ExportacionLoteGaleria.exportar(fuentes, a: destino)
        #expect(resultado.fallidos == ["no-existe.png"])
        #expect(resultado.copiados.map(\.lastPathComponent) == ["bueno.png"])
    }

    @Test("Cancelar durante el lote elimina el temporal y nunca deja un archivo parcial visible")
    func cancelarLimpiaTemporales() async throws {
        let origenes = try carpetaTemporal()
        let destino = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: origenes)
            try? FileManager.default.removeItem(at: destino)
        }
        let origen = origenes.appendingPathComponent("grande.bin")
        try Data(repeating: 0xA5, count: 32 * 1024 * 1024).write(to: origen)
        let tarea = Task {
            try await ExportacionLoteGaleria.exportar(
                [.init(origen: origen, nombre: "grande.bin")], a: destino)
        }
        tarea.cancel()
        let resultado = try await tarea.value
        #expect(resultado.cancelada)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destino.path).isEmpty)
    }

    @Test("El nombre del archivo identifica su generación sin permitir rutas")
    func identificaGeneracion() {
        #expect(ExportacionLoteGaleria.nombre(para: "job-42", archivo: "salida.png") == "job-42-salida.png")
        #expect(ExportacionLoteGaleria.nombre(para: "../../", archivo: "../salida.png") == "generacion-salida.png")
    }
}

@Suite("Galería: todas las salidas de una generación", .estadoDePruebaPropio)
struct ExportacionFuentesTests {
    @Test("Una generación con varias salidas exporta todas, con su jobId y sin repetir rutas")
    func variasSalidas() {
        let fuentes = ExportacionLoteGaleria.fuentes(
            jobId: "job-9", rutas: ["/x/salida.png", "/x/salida_00001_.png", "/x/salida.png"])
        #expect(fuentes.map(\.nombre) == ["job-9-salida.png", "job-9-salida_00001_.png"])
        #expect(fuentes.map(\.origen.lastPathComponent) == ["salida.png", "salida_00001_.png"])
    }

    @Test("Sin rutas no hay fuentes y el jobId no puede escapar del nombre")
    func sinRutas() {
        #expect(ExportacionLoteGaleria.fuentes(jobId: "job-9", rutas: []).isEmpty)
        let fuentes = ExportacionLoteGaleria.fuentes(jobId: "../../", rutas: ["/x/foto.png"])
        #expect(fuentes.map(\.nombre) == ["generacion-foto.png"])
    }
}
