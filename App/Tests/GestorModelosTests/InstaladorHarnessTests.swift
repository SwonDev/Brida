import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Instaladores en HOME aislado", .estadoDePruebaPropio)
struct InstaladorHarnessTests {
    @Test("La búsqueda respeta el orden de rutas priorizadas")
    func rutaHomeTienePrioridadSobrePATH() throws {
        let temporal = try DirectorioTemporalInstalador()
        let homeDePrueba = temporal.home.appending(path: "home", directoryHint: .isDirectory)
        let localBin = homeDePrueba.appending(path: ".local/bin", directoryHint: .isDirectory)
        let pathInyectado = temporal.home.appending(path: "path-inyectado", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pathInyectado, withIntermediateDirectories: true)
        let preferido = localBin.appending(path: "brew")
        let secundario = pathInyectado.appending(path: "brew")
        for url in [preferido, secundario] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }

        #expect(InstaladorHarness.buscar("brew", hogar: homeDePrueba, path: pathInyectado.path,
                                         limitarAlPathInyectado: true) == preferido)
    }

    @Test("El instalador recibe el HOME de prueba y conserva salida acotada")
    func usaHomeDePruebaYArgvFijo() async throws {
        let temporal = try DirectorioTemporalInstalador()
        let ejecutable = try temporal.crearEjecutable("brew", contenido: """
        #!/bin/sh
        printf '%s\\n' "$@" > "$HOME/argumentos.txt"
        printf '%s' "$HOME" > "$HOME/home.txt"
        printf 'instalación simulada\\n'
        """)
        let homeDePrueba = temporal.home.appending(path: "home", directoryHint: .isDirectory)
        let tmpDePrueba = homeDePrueba.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: homeDePrueba, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDePrueba, withIntermediateDirectories: true)

        let resultado = try await InstaladorHarness.instalar(
            harnessBrew,
            hogar: homeDePrueba,
            rutasPATH: ejecutable.deletingLastPathComponent().path,
            temporaryDirectory: tmpDePrueba,
            pnpmHome: nil,
            tiempoMaximo: 2
        )

        #expect(resultado.correcto)
        #expect(!resultado.agotado)
        #expect(resultado.salida.contains("instalación simulada"))
        #expect(try String(contentsOf: homeDePrueba.appending(path: "home.txt"), encoding: .utf8) == homeDePrueba.path)
        #expect(try String(contentsOf: homeDePrueba.appending(path: "argumentos.txt"), encoding: .utf8) == "install\npaquete-prueba\n")
    }

    @Test("El límite de tiempo detiene el proceso sin escapar del HOME de prueba")
    func detieneProcesoLento() async throws {
        let temporal = try DirectorioTemporalInstalador()
        let ejecutable = try temporal.crearEjecutable("brew", contenido: "#!/bin/sh\nexec /bin/sleep 10\n")
        let homeDePrueba = temporal.home.appending(path: "home", directoryHint: .isDirectory)
        let tmpDePrueba = homeDePrueba.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: homeDePrueba, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDePrueba, withIntermediateDirectories: true)

        let resultado = try await InstaladorHarness.instalar(
            harnessBrew,
            hogar: homeDePrueba,
            rutasPATH: ejecutable.deletingLastPathComponent().path,
            temporaryDirectory: tmpDePrueba,
            pnpmHome: nil,
            tiempoMaximo: 0.15
        )

        #expect(!resultado.correcto)
        #expect(resultado.agotado)
        #expect(resultado.resumenVisible.contains("excedió el límite"))
    }

    @Test("Un fallo devuelve diagnóstico y código de salida")
    func devuelveErrorDelInstalador() async throws {
        let temporal = try DirectorioTemporalInstalador()
        let ejecutable = try temporal.crearEjecutable("brew", contenido: "#!/bin/sh\nprintf 'fallo simulado\\n' >&2\nexit 7\n")
        let homeDePrueba = temporal.home.appending(path: "home", directoryHint: .isDirectory)
        let tmpDePrueba = homeDePrueba.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: homeDePrueba, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDePrueba, withIntermediateDirectories: true)

        let resultado = try await InstaladorHarness.instalar(
            harnessBrew,
            hogar: homeDePrueba,
            rutasPATH: ejecutable.deletingLastPathComponent().path,
            temporaryDirectory: tmpDePrueba,
            pnpmHome: nil,
            tiempoMaximo: 2
        )

        #expect(!resultado.correcto)
        #expect(resultado.codigoSalida == 7)
        #expect(resultado.error.contains("fallo simulado"))
    }

    @Test("Los métodos de instalación del catálogo ejecutan solo su argv oficial simulado en HOME temporal")
    func catalogoCompletoSinSalirDelHomeTemporal() async throws {
        let temporal = try DirectorioTemporalInstalador()
        let homeDePrueba = temporal.home.appending(path: "home", directoryHint: .isDirectory)
        let tmpDePrueba = homeDePrueba.appending(path: "tmp", directoryHint: .isDirectory)
        let binDePrueba = temporal.home.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: homeDePrueba, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpDePrueba, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binDePrueba, withIntermediateDirectories: true)

        for comando in ["pnpm", "brew", "uv", "code", "zed"] {
            let ejecutable = binDePrueba.appending(path: comando)
            try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HOME/argv.txt\"\nprintf '%s' \"$HOME\" > \"$HOME/home.txt\"\n".utf8)
                .write(to: ejecutable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ejecutable.path)
        }

        #expect(CatalogoHarnesses.todos.count == 21)
        let guiasManuales = CatalogoHarnesses.todos.filter { $0.instalacion.orden.ejecutable.isEmpty }
        #expect(guiasManuales.map(\.id) == ["omp", "openclaw", "roo-code"])
        let instalables = CatalogoHarnesses.todos.filter { !$0.instalacion.orden.ejecutable.isEmpty }
        #expect(instalables.count == 18)
        for harness in instalables {
            let orden = harness.instalacion.orden
            #expect(!orden.ejecutable.isEmpty)
            let resultado = try await InstaladorHarness.instalar(
                harness,
                hogar: homeDePrueba,
                rutasPATH: binDePrueba.path,
                temporaryDirectory: tmpDePrueba,
                pnpmHome: homeDePrueba.appending(path: "pnpm").path,
                tiempoMaximo: 2
            )

            #expect(resultado.correcto, "\(harness.id): \(resultado.resumenVisible)")
            #expect(try String(contentsOf: homeDePrueba.appending(path: "home.txt"), encoding: .utf8) == homeDePrueba.path)
            let argumentos = try String(contentsOf: homeDePrueba.appending(path: "argv.txt"), encoding: .utf8)
                .split(whereSeparator: \.isNewline).map(String.init)
            #expect(argumentos == orden.argumentos, "\(harness.id) debe mantener el argv oficial declarado")
        }
    }
}

private let harnessBrew = HarnessDefinicion(
    id: "instalador-prueba", nombre: "Instalador de prueba", grupo: .terminal,
    ejecutables: ["harness-prueba"], protocolo: .openAIChatCompletions,
    conexion: .noDocumentado("Fixture de instalador"),
    invocacionMaquina: .init(
        estado: .pendiente, modoHeadless: "Fixture de instalador; no representa un harness real",
        salidaEventos: "No aplicable al fixture", mcpExterno: "No aplicable al fixture",
        conexionLocal: "No aplicable al fixture", cancelacion: "No aplicable al fixture",
        evidenciaCLI: "Fixture sintético de prueba."),
    instalacion: .brew(paquete: "paquete-prueba"),
    documentacion: "https://example.invalid/harness"
)

private final class DirectorioTemporalInstalador {
    let home: URL
    private let bin: URL

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "o10-instalador-\(UUID().uuidString)", directoryHint: .isDirectory)
        bin = home.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    func crearEjecutable(_ nombre: String, contenido: String) throws -> URL {
        let url = bin.appending(path: nombre)
        try Data(contenido.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    deinit { try? FileManager.default.removeItem(at: home) }
}
