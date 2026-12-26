import BarraBrida
import Foundation
import GestorModelosCore
import Testing

@Suite("La barra pone al día Brida con la app cerrada", .estadoDePruebaPropio)
struct ActualizacionDesdeBarraTests {
    private func app(_ guion: String, en carpeta: URL, nombre: String = "Brida.app") throws -> URL {
        let app = carpeta.appendingPathComponent(nombre, isDirectory: true)
        let ejecutable = app.appendingPathComponent("Contents/MacOS/Brida")
        try FileManager.default.createDirectory(at: ejecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n\(guion)\n".utf8).write(to: ejecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        return app
    }

    private func conCarpeta(_ prueba: (URL) async throws -> Void) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("barra-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try await prueba(carpeta)
    }

    @Test("Solo se releva cuando la app dice que ha instalado una versión", arguments: ["instalada", "al-dia", "espera:trabajo", "fallo"])
    func ponerAlDia(respuesta: String) async throws {
        try await conCarpeta { carpeta in
            let app = try app(#"[ "$*" = --actualizar-sola ] && echo "\#(respuesta)""#, en: carpeta)
            #expect(await ActualizacionDesdeBarra(app: app, raiz: carpeta).ponerAlDia() == (respuesta == "instalada"))
        }
    }

    @Test("Una versión nueva que se cierra sin haber funcionado se deshace con el ejecutable de la anterior")
    func volver() async throws {
        try await conCarpeta { carpeta in
            let testigo = carpeta.appendingPathComponent("orden")
            let nueva = try app("exit 1", en: carpeta)
            let anterior = try app("echo \"$*\" > '\(testigo.path)'", en: carpeta, nombre: ".Brida.app.tmp-\(UUID().uuidString)")
            let barra = ActualizacionDesdeBarra(app: nueva, raiz: carpeta)
            #expect(barra.volverSiNoSeAbrio(7) == nil, "Sin nada por estrenar no hay nada que deshacer")

            var diario = DiarioActualizacion(
                destino: DiarioActualizacion.clave(nueva), temporal: anterior.lastPathComponent,
                inodoAnterior: try #require(DiarioActualizacion.inodo(anterior)),
                inodoNueva: try #require(DiarioActualizacion.inodo(nueva)), huellaNueva: "x",
                versionAnterior: "0.1.0", versionNueva: "0.1.1")
            let ruta = DiarioActualizacion.ruta(de: nueva, en: carpeta)
            try JSONEncoder().encode(diario).write(to: ruta)
            #expect(barra.volverSiNoSeAbrio(7) == nil, "La que se ha cerrado es la anterior")
            diario.aperturas = 1
            diario.pid = 7
            try JSONEncoder().encode(diario).write(to: ruta)
            #expect(barra.volverSiNoSeAbrio(8) == nil)
            try #require(barra.volverSiNoSeAbrio(7)).waitUntilExit()
            #expect(try String(contentsOf: testigo, encoding: .utf8) == "--relevo-actualizacion \(nueva.path) volver 7\n")
        }
    }
}
