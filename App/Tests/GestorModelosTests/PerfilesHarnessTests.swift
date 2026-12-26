import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Perfiles OpenAI compatibles", .estadoDePruebaPropio)
struct PerfilesHarnessTests {
    @Test("Pi, Gentle AI, Gentle Shell y los harnesses compatibles tienen perfil propio")
    func perfilesPorHarness() throws {
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let ids: Set<String> = ["pi-puro", "omp", "gentle-ai", "gentle-shell", "opencode", "aider", "continue", "goose", "qwen-code", "crush", "kilo", "zed", "cline"]

        for harness in CatalogoHarnesses.todos where ids.contains(harness.id) {
            let perfil = try #require(ConstructorPerfilHarness.construir(
                harness: harness, modelo: modelo, endpoint: endpoint, api: nil, admiteHerramientas: true
            ))
            #expect(perfil.protocolo == .openAIChatCompletions)
            #expect(!perfil.campos.isEmpty || perfil.contenidoArchivo != nil)
        }
    }

    @Test("OMP carga el perfil local desde un overlay independiente y reversible")
    func perfilOMPEnOverlayAislado() throws {
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:18888/v1"))
        let harness = try #require(CatalogoHarnesses.buscar(id: "omp"))
        let perfil = try #require(ConstructorPerfilHarness.construir(
            harness: harness, modelo: modelo, endpoint: endpoint, api: nil, admiteHerramientas: true
        ))

        #expect(perfil.archivoRelativo == ".config/brida/harnesses/omp/models.yml")
        #expect(perfil.comandoInicio == "omp --mode rpc --config ~/.config/brida/harnesses/omp/models.yml")
        #expect(perfil.contenidoArchivo?.contains("api: openai-completions") == true)
        #expect(perfil.contenidoArchivo?.contains("auth: none") == true)
        #expect(perfil.contenidoArchivo?.contains("baseUrl: \"http://127.0.0.1:18888/v1\"") == true)
        #expect(perfil.contenidoArchivo?.contains("supportsTools: true") == true)
        #expect(perfil.contenidoArchivo?.contains("apiKey:") == false)
        #expect(perfil.campos.isEmpty)
    }

    @Test("Aider y Continue usan perfiles Brida separados de la configuración del usuario")
    func perfilesIndependientes() throws {
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let casos: [(String, String, String)] = [
            ("aider", ".config/brida/harnesses/aider.conf.yml", "aider --config ~/.config/brida/harnesses/aider.conf.yml"),
            ("continue", ".config/brida/harnesses/continue.yaml", "cn --config ~/.config/brida/harnesses/continue.yaml"),
        ]

        for (id, ruta, comando) in casos {
            let harness = try #require(CatalogoHarnesses.buscar(id: id))
            let perfil = try #require(ConstructorPerfilHarness.construir(
                harness: harness, modelo: modelo,
                endpoint: endpoint, api: nil, admiteHerramientas: true
            ))
            #expect(perfil.archivoRelativo == ruta)
            #expect(perfil.comandoInicio == comando)
            #expect(perfil.contenidoArchivo?.contains("OsaurusAI/Inkling-2-Mini-F16") == true)
            #expect(perfil.contenidoArchivo?.contains("http://127.0.0.1:8792/v1") == true)
            #expect(perfil.contenidoArchivo?.contains("tool_use") == (id == "continue"))
        }
    }

    @Test("Cline escribe su proveedor oficial y restaura el archivo anterior exacto")
    func perfilClineReversible() throws {
        let temporal = try HogarPerfilesTemporal()
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let harness = try #require(CatalogoHarnesses.buscar(id: "cline"))
        let perfil = try #require(ConstructorPerfilHarness.construir(
            harness: harness, modelo: modelo, endpoint: endpoint, api: nil, admiteHerramientas: true
        ))
        let ruta = ".cline/data/settings/providers.json"
        #expect(perfil.archivoRelativo == ruta)
        #expect(perfil.campos.map(\.ruta).contains(["providers", "openai-compatible"]))
        #expect(!perfil.campos.map(\.ruta).contains(["lastUsedProvider"]))
        #expect(perfil.detalle?.contains("almacén local compartido") == true)

        let archivo = temporal.home.appending(path: ruta)
        try FileManager.default.createDirectory(
            at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let original = """
        {
          "version": 1,
          "lastUsedProvider": "anthropic",
          "providers": {"anthropic": {"settings": {"provider": "anthropic"}}}
        }
        """
        try original.write(to: archivo, atomically: true, encoding: .utf8)

        let plan = try temporal.almacen.preparar(
            harnessID: harness.id, archivoRelativo: perfil.archivoRelativo, campos: perfil.campos
        )
        #expect(plan.lineasDiff.contains { $0.contains("openai-compatible") })
        _ = try temporal.almacen.aplicar(plan)

        let conectado = try String(contentsOf: archivo, encoding: .utf8)
        #expect(conectado.contains("http://127.0.0.1:8792/v1"))
        #expect(conectado.contains("OsaurusAI/Inkling-2-Mini-F16"))
        #expect(conectado.contains("\"anthropic\""))
        #expect(conectado.contains("\"lastUsedProvider\": \"anthropic\""))

        _ = try temporal.almacen.deshacer(harnessID: harness.id)
        #expect(try String(contentsOf: archivo, encoding: .utf8) == original)
    }

    @Test("Pi puro, Gentle Shell y Gentle AI tienen proveedores separados sobre Pi")
    func gentleYPiNoSeConfunden() throws {
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let piHarness = try #require(CatalogoHarnesses.buscar(id: "pi-puro"))
        let gentleShellHarness = try #require(CatalogoHarnesses.buscar(id: "gentle-shell"))
        let gentleAIHarness = try #require(CatalogoHarnesses.buscar(id: "gentle-ai"))
        let pi = try #require(ConstructorPerfilHarness.construir(
            harness: piHarness, modelo: modelo,
            endpoint: endpoint, api: nil, admiteHerramientas: false
        ))
        let gentleShell = try #require(ConstructorPerfilHarness.construir(
            harness: gentleShellHarness, modelo: modelo,
            endpoint: endpoint, api: nil, admiteHerramientas: false
        ))
        let gentleAI = try #require(ConstructorPerfilHarness.construir(
            harness: gentleAIHarness, modelo: modelo,
            endpoint: endpoint, api: nil, admiteHerramientas: false
        ))

        #expect(pi.archivoRelativo == ".pi/agent/models.json")
        #expect(gentleShell.archivoRelativo == ".gentle-shell/agent/models.json")
        #expect(gentleAI.archivoRelativo == ".pi/agent/models.json")
        #expect(pi.campos.first?.ruta == ["providers", "brida-local"])
        #expect(gentleShell.campos.first?.ruta == ["providers", "brida-gentle-shell"])
        #expect(gentleAI.campos.first?.ruta == ["providers", "brida-gentle-ai"])
        #expect(gentleAI.detalle?.contains("Pi que Gentle AI gestiona") == true)
        #expect(gentleAI.detalle?.contains("no se incrusta como proceso") == true)
        #expect(gentleAIHarness.protocolo == .openAIChatCompletions)
    }

    @Test("Pi puro y Gentle AI comparten el archivo sin pisarse y cada perfil se revierte")
    func perfilesPiCoexistenYSeRevierten() throws {
        let temporal = try HogarPerfilesTemporal()
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))

        for id in ["pi-puro", "gentle-ai"] {
            let harness = try #require(CatalogoHarnesses.buscar(id: id))
            let perfil = try #require(ConstructorPerfilHarness.construir(
                harness: harness, modelo: modelo, endpoint: endpoint, api: nil, admiteHerramientas: false
            ))
            let plan = try temporal.almacen.preparar(
                harnessID: id, archivoRelativo: perfil.archivoRelativo, campos: perfil.campos
            )
            _ = try temporal.almacen.aplicar(plan)
        }

        let archivo = temporal.home.appending(path: ".pi/agent/models.json")
        var contenido = try String(contentsOf: archivo, encoding: .utf8)
        #expect(contenido.contains("brida-local"))
        #expect(contenido.contains("brida-gentle-ai"))

        _ = try temporal.almacen.deshacer(harnessID: "pi-puro")
        contenido = try String(contentsOf: archivo, encoding: .utf8)
        #expect(!contenido.contains("brida-local"))
        #expect(contenido.contains("brida-gentle-ai"))

        _ = try temporal.almacen.deshacer(harnessID: "gentle-ai")
        contenido = try String(contentsOf: archivo, encoding: .utf8)
        #expect(!contenido.contains("brida-gentle-ai"))
        #expect(!contenido.contains("brida-local"))
    }

    @Test("Qwen usa el protocol mapping OpenAI documentado y Goose un custom provider local")
    func rutasOficialesQwenYGoose() throws {
        let modelo = modelo(contexto: 32_768)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))
        let qwenHarness = try #require(CatalogoHarnesses.buscar(id: "qwen-code"))
        let gooseHarness = try #require(CatalogoHarnesses.buscar(id: "goose"))
        let qwen = try #require(ConstructorPerfilHarness.construir(
            harness: qwenHarness, modelo: modelo,
            endpoint: endpoint, api: nil, admiteHerramientas: true
        ))
        let goose = try #require(ConstructorPerfilHarness.construir(
            harness: gooseHarness, modelo: modelo,
            endpoint: endpoint, api: nil, admiteHerramientas: true
        ))

        #expect(qwen.archivoRelativo == ".qwen/settings.json")
        #expect(qwen.campos.contains { $0.ruta == ["modelProviders", "bridaLocal"] })
        #expect(qwen.campos.contains { $0.ruta == ["providerProtocol", "bridaLocal"] })
        #expect(goose.archivoRelativo == ".config/goose/custom_providers/brida-local.json")
        #expect(goose.campos.map(\.ruta).contains(["base_url"]))
        #expect(goose.campos.map(\.ruta).contains(["requires_auth"]))
    }

    @Test("Crush, Kilo y Zed no inventan una ventana de contexto desconocida")
    func perfilesConContextoDesconocido() throws {
        let modelo = modelo(contexto: nil)
        let endpoint = try #require(URL(string: "http://127.0.0.1:8792/v1"))

        for id in ["crush", "kilo", "zed"] {
            let perfil = ConstructorPerfilHarness.construir(
                harness: try #require(CatalogoHarnesses.buscar(id: id)), modelo: modelo,
                endpoint: endpoint, api: nil, admiteHerramientas: false
            )
            #expect(perfil == nil)
        }
    }

    private func modelo(contexto: Int?) -> ModeloSnapshot {
        ModeloSnapshot(
            idBackend: "OsaurusAI/Inkling-2-Mini-F16", nombre: "Inkling 2 Mini",
            motor: "mlx", servidorPropio: false, activo: true, trabajando: false,
            ramGib: 12, usuarios: [], contexto: contexto, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["mlx"], motorElegido: "mlx", tokS: nil
        )
    }
}

private final class HogarPerfilesTemporal {
    let home: URL
    let almacen: ConfiguracionReversibleJSONC

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(
            path: "o10-perfiles-pi-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        let appSupport = home.appending(path: "Library/Application Support/Brida", directoryHint: .isDirectory)
        almacen = ConfiguracionReversibleJSONC(
            directorioUsuario: home,
            directorioRespaldo: appSupport.appending(path: "Backups", directoryHint: .isDirectory),
            archivoEstado: appSupport.appending(path: "configuraciones.json")
        )
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }
}
