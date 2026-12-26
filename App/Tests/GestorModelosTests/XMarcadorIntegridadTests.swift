//
//  XMarcadorIntegridadTests.swift — integridad del marcador: corte al publicar y copia de seguridad de extremo a extremo
//

import Foundation
import Testing
@testable import GestorModelosCore

private struct CorteSimulado: Error {}

@Suite("X · integridad del marcador", .serialized, .estadoDePruebaPropio)
struct XMarcadorIntegridadTests {
    private static let momento = Date(timeIntervalSince1970: 1_795_000_000)

    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-integridad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func captura(_ ids: [String]) throws -> CapturaX {
        try ValidadorCapturaX.validar([
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/\(ids[0])",
            "diagnostico": ["articulos": ids.count, "conPermalink": ids.count],
            "publicaciones": ids.map { id -> [String: Any] in
                [
                    "url": "https://x.com/usuario/status/\(id)", "usuario": "usuario",
                    "texto": "Publicación \(id)", "medios": [], "enlaces": [],
                ]
            },
        ] as [String: Any]).get()
    }

    private func temporales(en dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".") && $0.hasSuffix(".tmp") }
    }

    @Test("Un corte entre el temporal y el cambio de nombre deja el archivo previo intacto y sin temporales")
    func corteAlPublicarNoDejaRastro() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let previo = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await previo.guardar(captura(["1"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let original = try Data(contentsOf: archivo)
        let conCorte = AlmacenColeccionesX(archivo: archivo, puntoEscritura: { throw CorteSimulado() })
        let nuevo = MarcadorBridaX(etiquetas: ["nuevo"], creado: Self.momento, actualizado: Self.momento)

        await #expect(throws: CorteSimulado.self) {
            try await conCorte.marcar(id, nuevo)
        }

        #expect(try Data(contentsOf: archivo) == original)
        #expect(try temporales(en: dir).isEmpty)
        #expect(try await AlmacenColeccionesX(archivo: archivo).todos().first?.marcador == nil)
    }

    @Test("Copia de seguridad: respaldar, corromper el original y restaurar deja los mismos bytes")
    func copiaYRestauracionIdenticasByteAByte() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1", "2"]), ahora: Self.momento) else {
            Issue.record("El hilo debía guardarse")
            return
        }
        _ = try await almacen.guardar(captura(["9"]), ahora: Self.momento)
        let marcador = MarcadorBridaX(
            etiquetas: ["modelo", "local"], creado: Self.momento, actualizado: Self.momento,
            investigacion: .completa, integracion: .lista
        )
        try await almacen.marcar(id, marcador)
        let original = try Data(contentsOf: archivo)

        // Respaldo: el mismo documento que escribe la exportación.
        var documento = DocumentoBrida(version: DocumentoBrida.versionCompleta, coleccionesX: try await almacen.todos())
        documento.integridad = try ExportadorBrida.calcularIntegridad(de: documento)
        let respaldo = try #require(documento.codificado())

        // Corrupción del original, tal como la vería una instancia nueva al arrancar.
        try Data("archivo dañado".utf8).write(to: archivo)
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await AlmacenColeccionesX(archivo: archivo).todos()
        }

        // Restauración en modo reemplazar: importación, filtro de validez y reemplazo.
        guard case let .success(importado) = ExportadorBrida.importar(respaldo) else {
            Issue.record("El respaldo debía importarse")
            return
        }
        let filtrado = ExportadorBrida.filtrarColeccionesXValidas(importado.coleccionesX ?? [])
        #expect(filtrado.descartados == 0)
        #expect(filtrado.validos.first(where: { $0.id == id })?.marcador == marcador)
        try await AlmacenColeccionesX(archivo: archivo).reemplazarTodos(filtrado.validos)

        #expect(try Data(contentsOf: archivo) == original)
    }
}
