//
//  CatalogoHarnesses.swift — catálogo declarativo
//

import Foundation
import Synchronization

public enum GrupoHarness: String, CaseIterable, Sendable, Identifiable, Codable {
    case terminal = "Terminal"
    case editor = "Editor"
    case agentes = "Agentes"

    public var id: String { rawValue }
}

public enum ProtocoloHarness: String, Sendable, Equatable, Codable {
    case openAIChatCompletions
    case openAIResponses
    case anthropicMessages
    case noDocumentado
    case requiereVerificacion

    public var etiqueta: String {
        switch self {
        case .openAIChatCompletions: "OpenAI Chat Completions"
        case .openAIResponses: "OpenAI Responses"
        case .anthropicMessages: "Anthropic Messages"
        case .noDocumentado: TextosZona02e.t("harness.protocolo.no-documentado")
        case .requiereVerificacion: TextosZona02e.t("harness.protocolo.por-verificar")
        }
    }
}

public enum GestorInstalacionHarness: Sendable, Equatable, Codable {
    case pnpm(paquete: String, argumentosAdicionales: [String] = [])
    case brew(paquete: String, cask: Bool = false)
    case uv(paquete: String, argumentosAdicionales: [String] = [])
    case extensionEditor(identificador: String, editor: String = "code")
    case guiaOficial

    public var resumen: String {
        switch self {
        case .pnpm: "pnpm"
        case .brew: "Homebrew"
        case .uv: "uv"
        case .extensionEditor: TextosZona02e.t("core.catalogo-harnesses.extension-oficial-editor")
        case .guiaOficial: TextosZona02e.t("core.catalogo-harnesses.guia-oficial")
        }
    }

    /// Argv fijo del catálogo; nunca incluye texto libre ni se ejecuta al detectar.
    public var orden: (ejecutable: String, argumentos: [String]) {
        switch self {
        case let .pnpm(paquete, adicionales):
            ("pnpm", ["add", "--global"] + adicionales + [paquete])
        case let .brew(paquete, cask):
            ("brew", ["install"] + (cask ? ["--cask"] : []) + [paquete])
        case let .uv(paquete, adicionales):
            ("uv", ["tool", "install"] + adicionales + [paquete])
        case let .extensionEditor(identificador, editor):
            (editor, ["--install-extension", identificador])
        case .guiaOficial:
            ("", [])
        }
    }
}

public enum EstadoConexionHarness: Sendable, Equatable, Codable {
    case perfilLocal
    /// Brida ya le pasa sus modelos y mantiene su configuración: no hay perfil que conectar ni deshacer.
    case gestionadoPorBrida
    case noDocumentado(String)
    case necesitaSandbox(String)

    public var esConectable: Bool {
        if case .perfilLocal = self { return true }
        return false
    }

    /// Causa de una incompatibilidad local confirmada.
    public var causaIncompatibilidadLocal: String? {
        switch self {
        case let .noDocumentado(causa), let .necesitaSandbox(causa):
            causa
        case .perfilLocal, .gestionadoPorBrida:
            nil
        }
    }
}

public enum EstadoInvocacionMaquinaHarness: String, Sendable, Equatable, Codable {
    case documentada
    case noApta
    case pendiente

    public var etiqueta: String {
        switch self {
        case .documentada: TextosZona02e.t("core.catalogo-harnesses.otro-programa-puede-manejarlo")
        case .noApta: TextosZona02e.t("core.catalogo-harnesses.solo-maneja-persona")
        case .pendiente: TextosZona02e.t("core.catalogo-harnesses.sin-comprobar-si-otro-programa-puede")
        }
    }
}

/// Capacidades verificables para usar un harness como runtime del Asistente.
/// La disponibilidad documentada no sustituye una sesión real con tool call.
public struct InvocacionMaquinaHarness: Sendable, Equatable, Codable {
    public let estado: EstadoInvocacionMaquinaHarness
    public let modoHeadless: String
    public let salidaEventos: String
    public let mcpExterno: String
    public let conexionLocal: String
    public let cancelacion: String
    public let evidenciaCLI: String
    public let pruebaToolCall: String

    public init(
        estado: EstadoInvocacionMaquinaHarness,
        modoHeadless: String,
        salidaEventos: String,
        mcpExterno: String,
        conexionLocal: String,
        cancelacion: String,
        evidenciaCLI: String,
        pruebaToolCall: String = TextosZona02e.t("harness.invocacion.sin-prueba")
    ) {
        self.estado = estado
        self.modoHeadless = modoHeadless
        self.salidaEventos = salidaEventos
        self.mcpExterno = mcpExterno
        self.conexionLocal = conexionLocal
        self.cancelacion = cancelacion
        self.evidenciaCLI = evidenciaCLI
        self.pruebaToolCall = pruebaToolCall
    }
}

/// Ficha de compatibilidad basada en fuentes oficiales vigentes. Separa
/// documentación oficial de evidencia comprobada en este equipo.
public struct FichaCompatibilidadHarness: Sendable, Equatable, Codable {
    public let fuentesOficiales: [String]
    public let protocolo: String
    public let capacidades: String
    public let modeloPermisos: String
    public let metodoConexionLocal: String
    public let estadoEvidencia: String

    public init(
        fuentesOficiales: [String],
        protocolo: String,
        capacidades: String,
        modeloPermisos: String,
        metodoConexionLocal: String,
        estadoEvidencia: String
    ) {
        self.fuentesOficiales = fuentesOficiales
        self.protocolo = protocolo
        self.capacidades = capacidades
        self.modeloPermisos = modeloPermisos
        self.metodoConexionLocal = metodoConexionLocal
        self.estadoEvidencia = estadoEvidencia
    }
}

public struct HarnessDefinicion: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let nombre: String
    public let grupo: GrupoHarness
    public let ejecutables: [String]
    public let argumentosVersion: [String]
    public let ejecutablesRelativosAlHogar: [String]
    public let aplicaciones: [String]
    public let protocolo: ProtocoloHarness
    public let conexion: EstadoConexionHarness
    public let invocacionMaquina: InvocacionMaquinaHarness
    public let fichaCompatibilidad: FichaCompatibilidadHarness?
    public let instalacion: GestorInstalacionHarness
    public let documentacion: URL
    public let candidatosExtension: [String]

    public init(
        id: String, nombre: String, grupo: GrupoHarness, ejecutables: [String],
        argumentosVersion: [String] = ["--version"], protocolo: ProtocoloHarness,
        conexion: EstadoConexionHarness, invocacionMaquina: InvocacionMaquinaHarness,
        fichaCompatibilidad: FichaCompatibilidadHarness? = nil,
        instalacion: GestorInstalacionHarness,
        documentacion: String, ejecutablesRelativosAlHogar: [String] = [],
        aplicaciones: [String] = [], candidatosExtension: [String] = []
    ) {
        self.id = id
        self.nombre = nombre
        self.grupo = grupo
        self.ejecutables = ejecutables
        self.argumentosVersion = argumentosVersion
        self.ejecutablesRelativosAlHogar = ejecutablesRelativosAlHogar
        self.aplicaciones = aplicaciones
        self.protocolo = protocolo
        self.conexion = conexion
        self.invocacionMaquina = invocacionMaquina
        self.fichaCompatibilidad = fichaCompatibilidad
        self.instalacion = instalacion
        self.documentacion = URL(string: documentacion)!
        self.candidatosExtension = candidatosExtension
    }
}

/// Harnesses que Brida reconoce, con la forma de conexión que documenta cada
/// uno. Los que no se pueden conectar siguen visibles y dicen por qué.
public enum CatalogoHarnesses {
    /// Las fichas llevan texto traducido: se componen una vez por idioma.
    private static let porIdioma = Mutex<[String: [HarnessDefinicion]]>([:])

    public static var todos: [HarnessDefinicion] {
        let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)
        return porIdioma.withLock { fichas in
            if let compuestas = fichas[idioma] { return compuestas }
            let nuevas = componer()
            fichas[idioma] = nuevas
            return nuevas
        }
    }

    private static func texto(_ clave: String) -> String {
        TextosBrida.texto("harness.ficha.\(clave)", respaldo: clave)
    }

    private static func componer() -> [HarnessDefinicion] { [
        .init(id: "pi-puro", nombre: TextosZona02e.t("core.catalogo-harnesses.pi-puro"), grupo: .terminal,
              ejecutables: ["pi"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "pi --mode rpc o pi -p",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.rpc-o-eventos-streaming-por-stdout"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.cliente-mcp-integrado-pi-mcp-administra"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-openai-chat-completions-con-baseurl"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .pnpm(paquete: "@earendil-works/pi-coding-agent",
                                 argumentosAdicionales: ["--ignore-scripts"]),
              documentacion: "https://github.com/badlogic/pi-mono/tree/main/packages/coding-agent/docs"),
        .init(id: "omp", nombre: "OMP", grupo: .terminal,
              ejecutables: ["omp"], argumentosVersion: ["--version"],
              protocolo: .openAIChatCompletions, conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "omp --mode rpc",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.eventos-texto-uno-por-linea-por"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.servidores-mcp-configurables-omp"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-openai-chat-completions-personalizado-config"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.omp-19-2-1-instalado-help"),
                  pruebaToolCall: TextosZona02e.t("core.catalogo-harnesses.brida-valida-llamada-herramienta-endpoint-local")),
              instalacion: .guiaOficial,
              documentacion: "https://github.com/can1357/oh-my-pi/tree/main/packages/coding-agent",
              // El que ya tiene la persona, antes que el que mantiene Tern: el mismo orden que `programa_omp.py`.
              ejecutablesRelativosAlHogar: [".local/bin/omp", ".bun/bin/omp",
                                            "Library/Application Support/Tern/omp/bin/omp"]),
        .init(id: "mcode", nombre: "MiniMax Code", grupo: .terminal,
              ejecutables: ["mcode"], protocolo: .openAIChatCompletions,
              conexion: .gestionadoPorBrida,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "mcode exec <prompt>",
                  salidaEventos: "--output-format stream-json",
                  mcpExterno: texto("mcode.mcp"),
                  conexionLocal: texto("mcode.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("mcode.evidencia"),
                  pruebaToolCall: texto("mcode.prueba")),
              instalacion: .pnpm(paquete: "@minimax-ai/code",
                                 argumentosAdicionales: ["--allow-build=@minimax-ai/code",
                                                         "--allow-build=better-sqlite3"]),
              documentacion: "https://www.npmjs.com/package/@minimax-ai/code",
              // El programa, no la orden `mcode` de Brida: esa se actualiza al arrancar y detectar no debe tocar nada.
              ejecutablesRelativosAlHogar: ["Library/pnpm/bin/mcode"]),
        .init(id: "opencode", nombre: "OpenCode", grupo: .terminal,
              ejecutables: ["opencode"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "opencode run --format json",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.eventos-streaming-por-stdout"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.servidores-mcp-locales-remotos-configuracion"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-openai-compatible-chat-completions-coincide"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.opencode-2-4-2-help-opencode")),
              instalacion: .pnpm(paquete: "@opencode/cli", argumentosAdicionales: ["--allow-build=@opencode/cli"]),
              documentacion: "https://opencode.ai/docs/providers/"),
        .init(id: "aider", nombre: "Aider", grupo: .terminal,
              ejecutables: ["aider"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.aider-message-ejecuta-tarea-termina"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.texto-con-stream-no-documenta-canal"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.no-ofrece-cliente-mcp-externo-nativo"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.api-openai-compatible-documentada"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .uv(paquete: "aider-chat"),
              documentacion: "https://aider.chat/docs/llms/openai-compat.html"),
        .init(id: "goose", nombre: "Goose", grupo: .terminal,
              ejecutables: ["goose"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.goose-run-t-instruccion"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.output-format-stream-json-emite-eventos"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.extensiones-mcp-locales-o-streamable-http"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-personalizado-openai-compatible"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .brew(paquete: "block-goose-cli"),
              documentacion: "https://goose-docs.ai/docs/getting-started/installation/"),
        .init(id: "crush", nombre: "Crush", grupo: .terminal,
              ejecutables: ["crush"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .pendiente, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.crush-run-existe-documentacion-ejecucion"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.formato-eventos-streaming-pendiente-verificar-con"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.servidores-mcp-documentados-crushrc"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedores-openai-compatible-anthropic-compatible-documentados"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente-falta-validar-cierre"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .brew(paquete: "charmbracelet/tap/crush"),
              documentacion: "https://github.com/charmbracelet/crush"),
        .init(id: "qwen-code", nombre: "Qwen Code", grupo: .terminal,
              ejecutables: ["qwen"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "qwen -p <prompt>",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.output-format-stream-json-con-mensajes"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.mcp-config-acepta-configuracion-linea-o"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.auth-type-openai-openai-base-url"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.qwen-code-0-28-7-help")),
              instalacion: .pnpm(paquete: "@qwen-code/qwen-code"),
              documentacion: "https://github.com/QwenLM/qwen-code"),
        .init(id: "gemini-cli", nombre: "Gemini CLI", grupo: .terminal,
              ejecutables: ["gemini"], protocolo: .noDocumentado,
              conexion: .noDocumentado(TextosZona02e.t("harness.gemini.causa")),
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: "gemini -p <prompt>",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.output-format-stream-json-documentado"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.configuracion-mcpservers-documentada"),
                  conexionLocal: texto("gemini-cli.conexion"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .pnpm(paquete: "@google/gemini-cli"),
              documentacion: "https://github.com/google-gemini/gemini-cli/blob/main/docs/cli/model-routing.md"),
        .init(id: "codex", nombre: "Codex", grupo: .terminal,
              ejecutables: ["codex"], protocolo: .openAIResponses,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "codex exec <prompt>",
                  salidaEventos: "codex exec --json",
                  mcpExterno: "codex mcp",
                  conexionLocal: texto("codex.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("codex.evidencia"),
                  pruebaToolCall: texto("prueba-streaming")),
              instalacion: .pnpm(paquete: "@openai/codex"),
              documentacion: "https://developers.openai.com/codex/config-reference"),
        .init(id: "claude-code", nombre: "Claude Code", grupo: .terminal,
              ejecutables: ["claude"], protocolo: .anthropicMessages,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "claude -p <prompt>",
                  salidaEventos: "--output-format stream-json",
                  mcpExterno: "--mcp-config",
                  conexionLocal: texto("claude-code.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("claude-code.evidencia"),
                  pruebaToolCall: texto("prueba-streaming")),
              instalacion: .brew(paquete: "claude-code", cask: true),
              documentacion: "https://code.claude.com/docs/en/llm-gateway"),
        .init(id: "openhands", nombre: "OpenHands Agent Canvas", grupo: .agentes,
              ejecutables: ["agent-canvas", "openhands"], protocolo: .openAIChatCompletions,
              conexion: .necesitaSandbox(TextosZona02e.t("core.catalogo-harnesses.agent-canvas-configura-llm-servicio-activo")),
              invocacionMaquina: .init(
                  estado: .pendiente, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.pagina-oficial-describe-cli-headless-falta"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.formato-incremental-eventos-tool-call-no"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.mcp-documenta-para-runtime-agentes-falta"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-local-documentado-requiere-sandbox-openhands"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.pendiente-verificar-como-termina-runtime-aislado"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .pnpm(paquete: "@openhands/agent-canvas"),
              documentacion: "https://docs.openhands.dev/openhands/usage/settings/llm-settings"),
        .init(id: "hermes", nombre: "Hermes Agent", grupo: .agentes,
              ejecutables: ["hermes"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "hermes chat -q <prompt>",
                  salidaEventos: "--format stream-json",
                  mcpExterno: texto("hermes.mcp"),
                  conexionLocal: texto("hermes.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("hermes.evidencia"),
                  pruebaToolCall: texto("prueba-agente")),
              fichaCompatibilidad: .init(
                  fuentesOficiales: [
                      "https://hermes-agent.nousresearch.com/docs/integrations/providers",
                      "https://github.com/NousResearch/hermes-agent",
                  ],
                  protocolo: "OpenAI Chat Completions",
                  capacidades: texto("hermes.capacidades"),
                  modeloPermisos: texto("hermes.permisos"),
                  metodoConexionLocal: texto("hermes.metodo"),
                  estadoEvidencia: texto("hermes.evidencia")
              ),
              instalacion: .uv(paquete: "hermes-agent"),
              documentacion: "https://hermes-agent.nousresearch.com/docs/",
              aplicaciones: ["Hermes.app"]),
        .init(id: "openclaw", nombre: "OpenClaw", grupo: .agentes,
              ejecutables: ["openclaw"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "openclaw agent --local --message <prompt>",
                  salidaEventos: "openclaw agent --json",
                  mcpExterno: "openclaw mcp",
                  conexionLocal: texto("openclaw.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("openclaw.evidencia"),
                  pruebaToolCall: texto("prueba-agente")),
              fichaCompatibilidad: .init(
                  fuentesOficiales: [
                      "https://docs.openclaw.ai/gateway/local-models",
                      "https://docs.openclaw.ai/help/environment",
                      "https://github.com/openclaw/openclaw",
                  ],
                  protocolo: "OpenAI Chat Completions",
                  capacidades: texto("openclaw.capacidades"),
                  modeloPermisos: texto("openclaw.permisos"),
                  metodoConexionLocal: texto("openclaw.metodo"),
                  estadoEvidencia: texto("openclaw.evidencia")
              ),
              instalacion: .guiaOficial,
              documentacion: "https://docs.openclaw.ai",
              aplicaciones: ["OpenClaw.app"]),
        .init(id: "gentle-shell", nombre: "Gentle Shell", grupo: .agentes,
              ejecutables: ["gentle-shell"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "gentle-shell -- --mode rpc (Pi) o gentle-shell -- -p <prompt>",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.rpc-con-salida-eventos-agente"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.gentle-shell-mcp-add-list-sobre"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.pi-usa-openai-chat-completions-baseurl"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.gentle-shell-5-1-0-pi")),
              instalacion: .pnpm(paquete: "gentle-pi", argumentosAdicionales: ["--allow-build=gentle-pi"]),
              documentacion: "https://github.com/Gentleman-Programming/gentle-shell"),
        .init(id: "gentle-ai", nombre: "Gentle AI", grupo: .agentes,
              ejecutables: ["gentle-ai"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: TextosZona02e.t("harness.gentle-ai.modo"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.no-documentada-para-conversacion-agente"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.no-ofrece-sesion-runtime-consuma-mcp"),
                  conexionLocal: TextosZona02e.t("harness.gentle-ai.conexion"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.no-aplica-sesion-agente-propia"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.gentle-ai-5-1-0-help")),
              instalacion: .brew(paquete: "gentleman-programming/tap/gentle-ai"),
              documentacion: "https://github.com/Gentleman-Programming/gentle-ai"),
        .init(id: "continue", nombre: "Continue", grupo: .editor,
              ejecutables: ["cn"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: "cn -p <prompt>",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.format-json-entrega-salida-estructurada-no"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.mcp-o-configuracion-mcpservers-disponible-modo"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedores-openai-compatible-base-url-local"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .pnpm(paquete: "@continuedev/cli"),
              documentacion: "https://docs.continue.dev/cli/quickstart",
              candidatosExtension: ["Continue.continue"]),
        .init(id: "cline", nombre: "Cline", grupo: .editor,
              ejecutables: ["cline"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: "cline <prompt> o cline --json <prompt>",
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.json-transmite-eventos-agente-streaming"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.comandos-cline-mcp-para-servidores-locales"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.proveedor-compatible-con-openai-configurable-por"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.timeout-o-sigint-salida-cancelacion-documentada"),
                  evidenciaCLI: TextosZona02e.t("core.catalogo-harnesses.documentacion-oficial-actual-cli-auth-configuracion")),
              instalacion: .pnpm(paquete: "cline"),
              documentacion: "https://github.com/cline/cline/blob/main/apps/cli/README.md",
              candidatosExtension: ["saoudrizwan.claude-dev"]),
        .init(id: "roo-code", nombre: "Roo Code", grupo: .editor,
              ejecutables: ["roo"], protocolo: .openAIChatCompletions,
              conexion: .noDocumentado(texto("roo-code.causa")),
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: "roo --print",
                  salidaEventos: "--output-format stream-json",
                  mcpExterno: texto("roo-code.mcp"),
                  conexionLocal: texto("roo-code.conexion"),
                  cancelacion: texto("cancelacion"),
                  evidenciaCLI: texto("roo-code.evidencia")),
              instalacion: .guiaOficial,
              documentacion: "https://github.com/RooCodeInc/Roo-Code-Docs/blob/main/docs/providers/openai-compatible.md",
              candidatosExtension: ["RooVeterinaryInc.roo-cline"]),
        .init(id: "kilo", nombre: "Kilo Code", grupo: .editor,
              ejecutables: ["kilo"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .documentada, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.kilo-run-mensaje-format-json"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.format-json-entrega-salida-estructurada"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.kilo-mcp-configuracion-mcp-archivo-configuracion"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.admite-modelos-personalizados-proveedores-openai-compatible"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.sigint-proceso-agente"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .pnpm(paquete: "@kilocode/cli"),
              documentacion: "https://github.com/Kilo-Org/kilocode/blob/main/packages/kilo-docs/pages/code-with-ai/platforms/cli-reference.md",
              candidatosExtension: ["kilocode.kilo-code"]),
        .init(id: "zed", nombre: "Zed Agent", grupo: .editor,
              ejecutables: ["zed"], protocolo: .openAIChatCompletions,
              conexion: .perfilLocal,
              invocacionMaquina: .init(
                  estado: .noApta, modoHeadless: TextosZona02e.t("core.catalogo-harnesses.documentacion-ofrece-agente-dentro-editor-no"),
                  salidaEventos: TextosZona02e.t("core.catalogo-harnesses.no-documenta-salida-incremental-estructurada-para"),
                  mcpExterno: TextosZona02e.t("core.catalogo-harnesses.mcp-disponible-agente-integrado-editor"),
                  conexionLocal: TextosZona02e.t("core.catalogo-harnesses.modelos-locales-proveedores-compatibles-documentados"),
                  cancelacion: TextosZona02e.t("core.catalogo-harnesses.no-hay-proceso-agente-headless-brida"),
                  evidenciaCLI: texto("documentacion-revisada")),
              instalacion: .brew(paquete: "zed", cask: true),
              documentacion: "https://zed.dev/docs/ai/use-a-local-model",
              aplicaciones: ["Zed.app"]),
    ] }

    public static func buscar(id: String) -> HarnessDefinicion? {
        todos.first { $0.id == id }
    }

    /// Serialización estable compartida con los recomendados, con claves en
    /// snake case.
    public static func exportarJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(todos)
    }

    public static func en(grupo: GrupoHarness) -> [HarnessDefinicion] {
        todos.filter { $0.grupo == grupo }
    }
}
