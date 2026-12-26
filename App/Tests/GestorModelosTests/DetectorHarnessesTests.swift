import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Detección de harnesses", .estadoDePruebaPropio)
struct DetectorHarnessesTests {
    @Test("Detecta versión y ruta del CLI sin leer otros perfiles")
    func detectaVersionDesdeUbicacionDelUsuario() async throws {
        let temporal = try DirectorioTemporalHarness()
        let ejecutable = temporal.home.appending(path: ".local/bin/pi")
        try FileManager.default.createDirectory(at: ejecutable.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s\\n' 'Pi Coding Agent 0.57.0'\n".utf8).write(to: ejecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ejecutable.path)

        let resultado = await DetectorHarnesses.detectar(
            catalogo: [harnessPi],
            entorno: ["PATH": "/usr/bin:/bin", "TMPDIR": temporal.home.path, "LANG": "en_US.UTF-8"],
            hogar: temporal.home
        )

        #expect(resultado.count == 1)
        guard case let .instalado(version, ruta)? = resultado.first?.estado else {
            Issue.record("Pi no se detectó con el ejecutable del hogar de prueba")
            return
        }
        #expect(version == "Pi Coding Agent 0.57.0")
        #expect(ruta == "~/.local/bin/pi")
    }

    @Test("No confunde Pi puro con el enlace de Gentle Shell")
    func separaPiDeGentleShell() async throws {
        let temporal = try DirectorioTemporalHarness()
        let real = temporal.home.appending(path: ".gentle-shell/bin/gentle-shell")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '%s\\n' 'Gentle Shell 1.2.3'\n".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: real.path)
        let pi = temporal.home.appending(path: ".local/bin/pi")
        try FileManager.default.createDirectory(at: pi.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: pi, withDestinationURL: real)

        let resultado = await DetectorHarnesses.detectar(
            catalogo: [harnessPi],
            entorno: ["PATH": "/usr/bin:/bin", "TMPDIR": temporal.home.path, "LANG": "en_US.UTF-8"],
            hogar: temporal.home
        )

        #expect(resultado.first?.estado == .noInstalado)
    }

    private var harnessPi: HarnessDefinicion {
        HarnessDefinicion(
            id: "pi-puro", nombre: "Pi puro", grupo: .terminal, ejecutables: ["pi"],
            protocolo: .openAIChatCompletions, conexion: .perfilLocal,
            invocacionMaquina: .init(
                estado: .documentada,
                modoHeadless: "pi --mode rpc o pi -p",
                salidaEventos: "RPC JSONL o eventos JSON en stdout",
                mcpExterno: "Cliente MCP integrado",
                conexionLocal: "OpenAI Chat Completions con baseUrl local",
                cancelacion: "SIGINT al proceso del agente",
                evidenciaCLI: "Fixture de detección aislada."
            ),
            instalacion: .pnpm(paquete: "@earendil-works/pi-coding-agent",
                               argumentosAdicionales: ["--ignore-scripts"]),
            documentacion: "https://github.com/badlogic/pi-mono"
        )
    }
}

private final class DirectorioTemporalHarness {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "o10-deteccion-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }
}
