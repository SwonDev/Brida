import Foundation
import GestorModelosCore
import Testing

/// Prioridad de almacenes, borrado del render y validación del volcado.
@Suite("Prioridad de almacenes, borrado del render y volcado seguro", .estadoDePruebaPropio)
struct AlmacenRenderPrioridadTests {
    private static let explicito = AlmacenBrida.prefijoDeRanuras + "/explicito-s100"
    private static let pruebas = "dev.swon.brida.pruebas.2"

    @Test("--almacen válido gana a render y a bundle de pruebas")
    func explicitoGanaATodo() {
        let base = AlmacenBrida.base(
            argumentos: ["GestorModelos", "--almacen=\(Self.explicito)", "--render-sin-pantalla=/tmp/x.png"],
            entorno: ProcessInfo.processInfo.environment, identificadorBundle: Self.pruebas
        )
        #expect(base.path == Self.explicito)
    }

    @Test("Con --almacen y render, el borrado del render nunca apunta al almacén")
    func borradoNoTocaElAlmacenExplicito() {
        let argumentos = ["GestorModelos", "--almacen=\(Self.explicito)", "--render-sin-pantalla=/tmp/x.png"]
        let base = AlmacenBrida.base(
            argumentos: argumentos, entorno: ProcessInfo.processInfo.environment,
            identificadorBundle: Self.pruebas)
        let borrado = AlmacenBrida.rutaTemporalDeRender(proceso: ProcessInfo.processInfo.processIdentifier)
        #expect(borrado.path != base.path)
        #expect(!borrado.path.hasPrefix(Self.explicito))
    }

    @Test("Bundle de pruebas con render: el borrado no toca el temporal compartido del bundle")
    func borradoNoTocaElTemporalCompartidoDePruebas() {
        let compartido = AlmacenBrida.base(
            argumentos: ["GestorModelos"], entorno: [:], identificadorBundle: Self.pruebas
        )
        let borrado = AlmacenBrida.rutaTemporalDeRender(proceso: ProcessInfo.processInfo.processIdentifier)
        #expect(borrado.path != compartido.path)
        #expect(borrado.lastPathComponent.hasPrefix("Brida-render-"))
    }

    @Test("Render sin --almacen usa solo su temporal por PID, no el de pruebas")
    func renderUsaSuTemporal() {
        let base = AlmacenBrida.base(
            argumentos: ["GestorModelos", "--render-sin-pantalla=/tmp/x.png"],
            entorno: [:], identificadorBundle: Self.pruebas
        )
        #expect(base == AlmacenBrida.rutaTemporalDeRender(proceso: ProcessInfo.processInfo.processIdentifier))
    }

    @Test("Destino del volcado: solo rutas absolutas dentro del temporal, sin ..", arguments: [
        ("relativa/volcado.json", false),
        ("/etc/volcado.json", false),
        ("/tmp/../etc/volcado.json", false),
        ("/", false),
        ("\(FileManager.default.temporaryDirectory.path)/s100-volcado.json", true),
    ] as [(String, Bool)])
    func destinoDelVolcado(_ caso: (String, Bool)) {
        #expect((VolcadoInventario.destinoValido(caso.0) != nil) == caso.1)
    }

    @Test("TMPDIR y BRIDA_TMP del entorno cuentan como temporales permitidos")
    func raicesDelEntorno() {
        let raices = VolcadoInventario.raicesTemporales(entorno: ["TMPDIR": "/Volumes/x/tmp/", "BRIDA_TMP": "/Volumes/y/tmp"])
        let paths = raices.map(\.path)
        #expect(paths.contains("/Volumes/x/tmp"))
        #expect(paths.contains("/Volumes/y/tmp"))
        #expect(VolcadoInventario.destinoValido("/Volumes/x/tmp/s100.json", raices: raices) != nil)
        #expect(VolcadoInventario.destinoValido("/Volumes/z/s100.json", raices: raices) == nil)
    }

    @Test("Escribir un volcado en un directorio inexistente lanza error (no sale con código 0)")
    func escrituraFallidaLanza() throws {
        let fuera = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-existe-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("volcado.json")
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/inventario/inventario-real.json")
        let volcado = try JSONDecoder().decode(VolcadoInventario.self, from: Data(contentsOf: url))
        #expect(throws: (any Error).self) {
            try VolcadoInventario.escribir(volcado, en: fuera)
        }
    }
}
