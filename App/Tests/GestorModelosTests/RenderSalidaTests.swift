import Foundation
import GestorModelosCore
import Testing

/// Código de salida del render, fallo visible al borrar el temporal y canonización de
/// enlaces simbólicos en la validación del volcado.
@Suite("Salida del render, borrado visible y enlaces en el volcado", .estadoDePruebaPropio)
struct RenderSalidaTests {
    @Test("Un volcado fallido sale con 5, aunque el PNG se haya escrito")
    func volcadoFallidoSale5() {
        #expect(RenderSinPantallaSalida.codigo(pngEscrito: true, volcadoFallido: true) == 5)
        #expect(RenderSinPantallaSalida.codigo(pngEscrito: false, volcadoFallido: true) == 5)
    }

    @Test("PNG fallido sale con 4; todo correcto sale con 0")
    func codigosDelPng() {
        #expect(RenderSinPantallaSalida.codigo(pngEscrito: false, volcadoFallido: false) == 4)
        #expect(RenderSinPantallaSalida.codigo(pngEscrito: true, volcadoFallido: false) == 0)
    }

    @Test("Un fallo al borrar el temporal se devuelve como fallo, no se silencia")
    func falloAlBorrarEsVisible() {
        struct ErrorDeBorrado: Error {}
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("no-borrable-\(UUID().uuidString)")
        let ok = RenderSinPantallaSalida.limpiarTemporal(url) { _ in throw ErrorDeBorrado() }
        #expect(ok == false)
    }

    @Test("Un borrado correcto del temporal devuelve éxito y lo elimina")
    func borradoCorrecto() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(RenderSinPantallaSalida.limpiarTemporal(url))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Un enlace simbólico dentro del temporal que apunta fuera no pasa la validación")
    func enlaceFueraNoPasa() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("volcado-raiz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let enlace = raiz.appendingPathComponent("enlace")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: URL(fileURLWithPath: "/usr"))
        #expect(VolcadoInventario.destinoValido("\(enlace.path)/x.json", raices: [raiz]) == nil)
    }

    @Test("Una ruta normal dentro del temporal sigue siendo válida")
    func rutaNormalValida() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("volcado-normal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        #expect(VolcadoInventario.destinoValido("\(raiz.path)/x.json", raices: [raiz]) != nil)
    }
}
