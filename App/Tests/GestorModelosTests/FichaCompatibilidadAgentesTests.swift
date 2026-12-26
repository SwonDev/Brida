import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Fichas de compatibilidad y detección de Hermes Agent y OpenClaw", .estadoDePruebaPropio)
struct FichaCompatibilidadAgentesTests {
    @Test("Hermes Agent y OpenClaw existen en el catálogo con ficha de compatibilidad completa")
    func fichasCompletasEnCatalogo() throws {
        let hermes = try #require(CatalogoHarnesses.buscar(id: "hermes"))
        let openclaw = try #require(CatalogoHarnesses.buscar(id: "openclaw"))

        #expect(hermes.grupo == .agentes)
        #expect(openclaw.grupo == .agentes)
        #expect(hermes.aplicaciones.contains("Hermes.app"))
        #expect(openclaw.aplicaciones.contains("OpenClaw.app"))

        for harness in [hermes, openclaw] {
            let ficha = try #require(harness.fichaCompatibilidad, "Falta fichaCompatibilidad en \(harness.id)")
            #expect(!ficha.fuentesOficiales.isEmpty)
            #expect(!ficha.protocolo.isEmpty)
            #expect(!ficha.capacidades.isEmpty)
            #expect(!ficha.modeloPermisos.isEmpty)
            #expect(!ficha.metodoConexionLocal.isEmpty)
            #expect(!ficha.estadoEvidencia.isEmpty)
        }

        #expect(hermes.fichaCompatibilidad?.fuentesOficiales.contains { $0.contains("NousResearch/hermes-agent") } == true)
        #expect(openclaw.fichaCompatibilidad?.fuentesOficiales.contains { $0.contains("openclaw/openclaw") } == true)
    }

    @Test("Hermes y OpenClaw se conectan con carpeta propia y siguen fuera del Asistente")
    func conexionConCarpetaPropia() throws {
        let modelo = ModeloPerfilHarness(idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini", contexto: 32_768, vision: false)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let casos = [("hermes", "config.yaml", "HERMES_HOME"), ("openclaw", "openclaw.json", "OPENCLAW_STATE_DIR")]
        for (id, archivo, variable) in casos {
            let harness = try #require(CatalogoHarnesses.buscar(id: id))
            #expect(harness.conexion == .perfilLocal)
            #expect(harness.invocacionMaquina.estado == .documentada)
            let perfil = try #require(ConstructorPerfilHarness.construir(
                harness: harness, modelo: modelo, endpoint: endpoint, api: nil, admiteHerramientas: true))
            #expect(perfil.carpetaPropia == ".config/brida/harnesses/\(id)")
            #expect(perfil.archivoRelativo == ".config/brida/harnesses/\(id)/\(archivo)")
            #expect(perfil.comandoInicio?.hasPrefix("\(variable)=\"$HOME/.config/brida/harnesses/\(id)\"") == true)
            #expect(perfil.contenidoArchivo?.contains("http://127.0.0.1:8792/v1") == true)
        }

        let idsChat = Set(HarnessChat.allCases.map(\.idCatalogo))
        #expect(!idsChat.contains("hermes"))
        #expect(!idsChat.contains("openclaw"))
    }

    @Test("La exportación JSON en snake_case incluye ficha_compatibilidad para Hermes y OpenClaw")
    func exportaFichaCompatibilidadEnSnakeCase() throws {
        let datos = try CatalogoHarnesses.exportarJSON()
        let elementos = try #require(JSONSerialization.jsonObject(with: datos) as? [[String: Any]])

        for id in ["hermes", "openclaw"] {
            let item = try #require(elementos.first { $0["id"] as? String == id })
            let ficha = try #require(item["ficha_compatibilidad"] as? [String: Any])
            #expect((ficha["fuentes_oficiales"] as? [String])?.isEmpty == false)
            #expect((ficha["modelo_permisos"] as? String)?.isEmpty == false)
            #expect((ficha["metodo_conexion_local"] as? String)?.isEmpty == false)
            #expect((ficha["estado_evidencia"] as? String)?.isEmpty == false)
        }
    }

    @Test("Fixture: detecta Hermes CLI con versión sin tocar configuración del usuario")
    func detectaHermesCLIConVersion() async throws {
        let temporal = try HogarFixtureTemporal()
        try temporal.crearEjecutable(relativo: ".local/bin/hermes", script: "#!/bin/sh\nprintf '%s\\n' 'hermes-agent 0.23.5'\n")

        let hermes = try #require(CatalogoHarnesses.buscar(id: "hermes"))
        let resultado = await DetectorHarnesses.detectar(
            catalogo: [hermes],
            entorno: temporal.entornoAislado,
            hogar: temporal.home
        )

        guard case let .instalado(version, ruta)? = resultado.first?.estado else {
            Issue.record("Hermes CLI no se detectó en el hogar de prueba")
            return
        }
        #expect(version == "hermes-agent 0.23.5")
        #expect(ruta == "~/.local/bin/hermes")
    }

    @Test("Fixture: Hermes CLI con entorno roto se detecta sin versión y sin ejecutar reparación")
    func detectaHermesCLISinEntornoComprometido() async throws {
        let temporal = try HogarFixtureTemporal()
        try temporal.crearEjecutable(
            relativo: ".local/bin/hermes",
            script: "#!/bin/sh\nprintf '%s\\n' \"hermes: no dependency environment is committed for this install; run 'hermes pm repair'\" >&2\nexit 1\n"
        )

        let hermes = try #require(CatalogoHarnesses.buscar(id: "hermes"))
        let resultado = await DetectorHarnesses.detectar(
            catalogo: [hermes],
            entorno: temporal.entornoAislado,
            hogar: temporal.home
        )

        #expect(resultado.first?.estado == .sinVersion(ruta: "~/.local/bin/hermes"))
    }

    @Test("Fixture: detecta Hermes.app cuando no hay CLI en PATH")
    func detectaHermesAppPorBundle() async throws {
        let temporal = try HogarFixtureTemporal()
        try temporal.crearAppBundle(
            nombre: "Hermes.app",
            bundleID: "com.nousresearch.hermes",
            version: "0.23.5"
        )

        let hermes = try #require(CatalogoHarnesses.buscar(id: "hermes"))
        let resultado = await DetectorHarnesses.detectar(
            catalogo: [hermes],
            entorno: temporal.entornoAislado,
            hogar: temporal.home
        )

        guard case let .instalado(version, ruta)? = resultado.first?.estado else {
            Issue.record("Hermes.app no se detectó en ~/Applications del hogar de prueba")
            return
        }
        #expect(version == "0.23.5")
        #expect(ruta == "Aplicación instalada")
    }

    @Test("Fixture: detecta OpenClaw CLI con versión y distingue ausencia")
    func detectaOpenClawCLIYAusencia() async throws {
        let openclaw = try #require(CatalogoHarnesses.buscar(id: "openclaw"))

        let vacio = try HogarFixtureTemporal()
        let sinInstalar = await DetectorHarnesses.detectar(
            catalogo: [openclaw],
            entorno: vacio.entornoAislado,
            hogar: vacio.home
        )
        #expect(sinInstalar.first?.estado == .noInstalado)

        let conCLI = try HogarFixtureTemporal()
        try conCLI.crearEjecutable(relativo: ".local/bin/openclaw", script: "#!/bin/sh\nprintf '%s\\n' 'openclaw 2026.11.12'\n")
        let detectado = await DetectorHarnesses.detectar(
            catalogo: [openclaw],
            entorno: conCLI.entornoAislado,
            hogar: conCLI.home
        )
        guard case let .instalado(version, ruta)? = detectado.first?.estado else {
            Issue.record("OpenClaw CLI no se detectó en el hogar de prueba")
            return
        }
        #expect(version == "openclaw 2026.11.12")
        #expect(ruta == "~/.local/bin/openclaw")
    }

    @Test("Fixture: detecta OpenClaw.app por bundle en hogar de prueba")
    func detectaOpenClawAppPorBundle() async throws {
        let temporal = try HogarFixtureTemporal()
        try temporal.crearAppBundle(
            nombre: "OpenClaw.app",
            bundleID: "ai.openclaw.mac",
            version: "2026.11.12"
        )

        let openclaw = try #require(CatalogoHarnesses.buscar(id: "openclaw"))
        let resultado = await DetectorHarnesses.detectar(
            catalogo: [openclaw],
            entorno: temporal.entornoAislado,
            hogar: temporal.home
        )

        guard case let .instalado(version, ruta)? = resultado.first?.estado else {
            Issue.record("OpenClaw.app no se detectó en ~/Applications del hogar de prueba")
            return
        }
        #expect(version == "2026.11.12")
        #expect(ruta == "Aplicación instalada")
    }
}

private final class HogarFixtureTemporal {
    let home: URL

    var entornoAislado: [String: String] {
        [
            "HOME": home.path,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": home.appending(path: "tmp").path,
            "LANG": "en_US.UTF-8",
            "XDG_CONFIG_HOME": home.appending(path: ".config").path,
            "XDG_DATA_HOME": home.appending(path: ".local/share").path,
            "XDG_CACHE_HOME": home.appending(path: ".cache").path,
            "UV_TOOL_DIR": home.appending(path: "uv/tools").path,
            "UV_TOOL_BIN_DIR": home.appending(path: "uv/bin").path,
            "UV_CACHE_DIR": home.appending(path: "uv/cache").path,
            "HERMES_HOME": home.appending(path: ".hermes").path,
            "NO_PROXY": "*",
        ]
    }

    init() throws {
        let nvmeTmp = URL(fileURLWithPath: "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/tmp", isDirectory: true)
        let base = FileManager.default.fileExists(atPath: "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds")
            ? nvmeTmp
            : FileManager.default.temporaryDirectory
        home = base.appending(path: "r3p2a-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "tmp"), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func crearEjecutable(relativo: String, script: String) throws {
        let url = home.appending(path: relativo)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func crearAppBundle(nombre: String, bundleID: String, version: String) throws {
        let contents = home.appending(path: "Applications/\(nombre)/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>\(bundleID)</string>
            <key>CFBundleShortVersionString</key>
            <string>\(version)</string>
        </dict>
        </plist>
        """
        try Data(plist.utf8).write(to: contents.appending(path: "Info.plist"))
    }
}
