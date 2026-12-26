import Foundation
import GestorModelosCore
import Testing

@Suite("Catálogo de harnesses", .estadoDePruebaPropio)
struct CatalogoHarnessesTests {
    @Test("Los harnesses mantienen identidad única y grupo visible")
    func identidadesUnicas() {
        let ids = CatalogoHarnesses.todos.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(CatalogoHarnesses.en(grupo: .terminal).contains { $0.id == "pi-puro" })
        #expect(CatalogoHarnesses.en(grupo: .editor).contains { $0.id == "cline" })
        #expect(CatalogoHarnesses.en(grupo: .agentes).contains { $0.id == "gentle-ai" })
    }

    @Test("Cada harness declara evidencia de invocación máquina sin simular un TUI")
    func invocacionMaquinaEnTodoElCatalogo() {
        #expect(CatalogoHarnesses.todos.count == 21)
        #expect(CatalogoHarnesses.todos.allSatisfy {
            !$0.invocacionMaquina.modoHeadless.isEmpty &&
            !$0.invocacionMaquina.evidenciaCLI.isEmpty &&
            !$0.invocacionMaquina.pruebaToolCall.isEmpty
        })
        #expect(CatalogoHarnesses.buscar(id: "opencode")?.invocacionMaquina.estado == .documentada)
        #expect(CatalogoHarnesses.buscar(id: "qwen-code")?.invocacionMaquina.estado == .documentada)
        #expect(CatalogoHarnesses.buscar(id: "gentle-shell")?.invocacionMaquina.estado == .documentada)
        #expect(CatalogoHarnesses.buscar(id: "omp")?.invocacionMaquina.modoHeadless == "omp --mode rpc")
        #expect(CatalogoHarnesses.buscar(id: "omp")?.invocacionMaquina.estado == .documentada)
        #expect(CatalogoHarnesses.buscar(id: "hermes")?.invocacionMaquina.estado == .documentada)
        // La ruta que muestra el catálogo es la que escribe PerfilConfiguracionHarness (.config/brida/harnesses/omp/models.yml).
        #expect(CatalogoHarnesses.buscar(id: "omp")?.invocacionMaquina.conexionLocal.contains("~/.config/brida/harnesses/omp/models.yml") == true)
        #expect(CatalogoHarnesses.buscar(id: "gentle-ai")?.invocacionMaquina.estado == .noApta)
        #expect(CatalogoHarnesses.buscar(id: "claude-code")?.invocacionMaquina.conexionLocal.contains("Anthropic Messages") == true)
        #expect(CatalogoHarnesses.buscar(id: "codex")?.invocacionMaquina.conexionLocal.contains("Responses") == true)
        #expect(CatalogoHarnesses.todos.allSatisfy { !$0.invocacionMaquina.pruebaToolCall.contains("OMP --mode rpc") })
    }

    @Test("El catálogo exportado publica su contrato en snake case")
    func exportaInvocacionMaquinaParaT19() throws {
        let datos = try CatalogoHarnesses.exportarJSON()
        let elementos = try #require(JSONSerialization.jsonObject(with: datos) as? [[String: Any]])
        let omp = try #require(elementos.first { $0["id"] as? String == "omp" })
        let invocacion = try #require(omp["invocacion_maquina"] as? [String: Any])

        #expect(invocacion["modo_headless"] as? String == "omp --mode rpc")
        #expect(omp["invocacionMaquina"] == nil)
    }

    @Test("Cada instalación usa un gestor permitido y argv cerrado")
    func instalacionSinNpm() {
        let ordenes = CatalogoHarnesses.todos.map { $0.instalacion.orden }
            .filter { !$0.ejecutable.isEmpty }
        #expect(!ordenes.isEmpty)
        #expect(ordenes.allSatisfy { ["pnpm", "brew", "uv", "code"].contains($0.ejecutable) })
        #expect(ordenes.allSatisfy { !$0.argumentos.contains("npm") })
        #expect(CatalogoHarnesses.buscar(id: "aider")?.instalacion.orden.argumentos ==
                ["tool", "install", "aider-chat"])
    }

    @Test("Gemini CLI no se muestra como conectado a un endpoint que no documenta")
    func geminiNoPrometeEndpoint() {
        let gemini = CatalogoHarnesses.buscar(id: "gemini-cli")
        #expect(gemini?.protocolo == .noDocumentado)
        #expect(gemini?.conexion.esConectable == false)
        #expect(gemini?.conexion.causaIncompatibilidadLocal != nil)
        #expect(CatalogoHarnesses.buscar(id: "codex")?.conexion.causaIncompatibilidadLocal == nil)
        #expect(CatalogoHarnesses.buscar(id: "roo-code")?.conexion.causaIncompatibilidadLocal != nil)
        #expect(CatalogoHarnesses.buscar(id: "omp")?.conexion.causaIncompatibilidadLocal == nil)
    }

    @Test("Codex y Claude declaran protocolos distintos y explícitos")
    func protocolosEspecificos() {
        #expect(CatalogoHarnesses.buscar(id: "codex")?.protocolo == .openAIResponses)
        #expect(CatalogoHarnesses.buscar(id: "claude-code")?.protocolo == .anthropicMessages)
    }

    @Test("Solo los escritores reversibles verificados aparecen conectables")
    func perfilesVerificados() {
        let conectables = CatalogoHarnesses.todos
            .filter { $0.conexion.esConectable }
            .map(\.id)
            .sorted()
        #expect(conectables == ["aider", "claude-code", "cline", "codex", "continue", "crush", "gentle-ai", "gentle-shell", "goose", "hermes", "kilo", "omp", "openclaw", "opencode", "pi-puro", "qwen-code", "zed"])
    }

    @Test("MiniMax Code se detecta, lo configura Brida y OMP sigue delante")
    func miniMaxCode() throws {
        let mcode = try #require(CatalogoHarnesses.buscar(id: "mcode"))
        #expect(mcode.nombre == "MiniMax Code")
        #expect(mcode.conexion == .gestionadoPorBrida)
        #expect(!mcode.conexion.esConectable)
        #expect(mcode.instalacion.orden.argumentos.last == "@minimax-ai/code")
        // La orden `mcode` de Brida actualiza al arrancar: para leer la versión se usa el programa de pnpm.
        #expect(mcode.ejecutablesRelativosAlHogar == ["Library/pnpm/bin/mcode"])
        let terminal = CatalogoHarnesses.en(grupo: .terminal).map(\.id)
        let puestoOMP = try #require(terminal.firstIndex(of: "omp"))
        let puestoMcode = try #require(terminal.firstIndex(of: "mcode"))
        #expect(puestoOMP < puestoMcode)
    }

    @Test("Cada harness que no se puede conectar explica por qué")
    func noConectablesConMotivo() {
        for harness in CatalogoHarnesses.todos where !harness.conexion.esConectable && harness.id != "mcode" {
            #expect(harness.conexion.causaIncompatibilidadLocal?.isEmpty == false, "\(harness.id)")
        }
    }

    @Test("Las extensiones del editor tienen el identificador oficial que instala y detecta Brida")
    func extensionesDetectables() {
        #expect(CatalogoHarnesses.buscar(id: "cline")?.candidatosExtension == ["saoudrizwan.claude-dev"])
        #expect(CatalogoHarnesses.buscar(id: "roo-code")?.candidatosExtension == ["RooVeterinaryInc.roo-cline"])
        #expect(CatalogoHarnesses.buscar(id: "kilo")?.candidatosExtension == ["kilocode.kilo-code"])
    }

    @Test("Gentle AI ofrece su fórmula Homebrew oficial")
    func gentleAIInstaladorOficial() {
        let orden = CatalogoHarnesses.buscar(id: "gentle-ai")?.instalacion.orden
        #expect(orden?.ejecutable == "brew")
        #expect(orden?.argumentos == ["install", "gentleman-programming/tap/gentle-ai"])
        #expect(CatalogoHarnesses.buscar(id: "gentle-ai")?.documentacion.absoluteString ==
                "https://github.com/Gentleman-Programming/gentle-ai")
    }

    @Test("Gentle Shell usa el paquete pnpm oficial y permite únicamente su script nativo")
    func gentleShellInstaladorOficial() {
        let orden = CatalogoHarnesses.buscar(id: "gentle-shell")?.instalacion.orden
        #expect(orden?.ejecutable == "pnpm")
        #expect(orden?.argumentos == ["add", "--global", "--allow-build=gentle-pi", "gentle-pi"])
    }

    @Test("Pi puro usa el paquete oficial actual con scripts de ciclo de vida desactivados")
    func piPuroInstaladorOficial() {
        let orden = CatalogoHarnesses.buscar(id: "pi-puro")?.instalacion.orden
        #expect(orden?.ejecutable == "pnpm")
        #expect(orden?.argumentos == ["add", "--global", "--ignore-scripts", "@earendil-works/pi-coding-agent"])
    }

    @Test("Roo Code documenta OpenAI-compatible y no ejecuta una instalación obsoleta")
    func rooGuiaManual() {
        let roo = CatalogoHarnesses.buscar(id: "roo-code")
        #expect(roo?.instalacion == .guiaOficial)
        #expect(roo?.instalacion.orden.ejecutable == "")
        #expect(roo?.documentacion.absoluteString.contains(
            "Roo-Code-Docs/blob/main/docs/providers/openai-compatible.md"
        ) == true)
    }

    @Test("Claude Code usa el cask oficial de Homebrew en macOS")
    func claudeCodeInstaladorOficial() {
        let orden = CatalogoHarnesses.buscar(id: "claude-code")?.instalacion.orden
        #expect(orden?.ejecutable == "brew")
        #expect(orden?.argumentos == ["install", "--cask", "claude-code"])
    }

    @Test("Codex y Claude Code se conectan por la API unificada; Gemini no admite un servidor propio")
    func protocolosDeLaAPIUnificada() {
        #expect(CatalogoHarnesses.buscar(id: "codex")?.conexion.esConectable == true)
        #expect(CatalogoHarnesses.buscar(id: "claude-code")?.conexion.esConectable == true)
        #expect(ApiUnificadaHarness.atiende(.openAIResponses) && ApiUnificadaHarness.atiende(.anthropicMessages))
        #expect(!ApiUnificadaHarness.atiende(.openAIChatCompletions))
        #expect(CatalogoHarnesses.buscar(id: "gemini-cli")?.conexion.esConectable == false)
    }

    @Test("El endpoint sale del puerto `motores` de la instancia que sirve el modelo")
    func endpointDinamicoPorModelo() throws {
        let modelo = ModeloSnapshot(
            idBackend: "OsaurusAI/Inkling-2-Mini-F16", nombre: "Inkling 2 Mini",
            motor: "mlx", servidorPropio: false, activo: true, trabajando: false,
            ramGib: 12, usuarios: [], contexto: 32768, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["mlx"], motorElegido: "mlx", tokS: nil
        )
        let inactiva = try JSONDecoder().decode(InstanciaHarness.self, from: Data(#"{"id":"mcode","backend":"8791","puerto":8790,"pid":null,"pid_archivo":null,"socket":null,"log":null,"estado":"inactivo","modelo":"Inkling 2 Mini","trabajando":false,"slots_activos":null,"conexiones":null,"registro_mtime":null,"ultima_actividad":null,"ultimo_modelo":null,"actividad_fuente":null}"#.utf8))
        let activa = try JSONDecoder().decode(InstanciaHarness.self, from: Data(#"{"id":"omp","backend":"8793","puerto":9321,"pid":null,"pid_archivo":null,"socket":null,"log":null,"estado":"activo","modelo":"inkling-2-mini","trabajando":false,"slots_activos":null,"conexiones":null,"registro_mtime":null,"ultima_actividad":null,"ultimo_modelo":null,"actividad_fuente":null}"#.utf8))

        #expect(ResolverEndpointHarness.endpoint(modelo: modelo, instancias: [inactiva, activa])?.absoluteString == "http://127.0.0.1:9321/v1")
        #expect(ResolverEndpointHarness.endpoint(modelo: modelo, instancias: [inactiva]) == nil)
    }
}
