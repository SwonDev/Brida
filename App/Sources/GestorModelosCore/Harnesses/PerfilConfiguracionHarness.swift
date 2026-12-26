import Foundation

/// Lo que un perfil necesita saber del modelo. Lo rellenan la app, con su inventario, y la barra, con el catálogo.
public struct ModeloPerfilHarness: Codable, Sendable, Equatable {
    public let idBackend: String
    public let nombre: String
    public let contexto: Int?
    public let vision: Bool

    public init(idBackend: String, nombre: String, contexto: Int?, vision: Bool) {
        self.idBackend = idBackend
        self.nombre = nombre
        self.contexto = contexto
        self.vision = vision
    }

    public init(_ modelo: ModeloSnapshot) {
        self.init(idBackend: modelo.idBackend, nombre: modelo.nombre,
                  contexto: modelo.contexto, vision: modelo.vision)
    }
}

public struct PerfilConfiguracionHarness: Sendable {
    public let archivoRelativo: String
    public let campos: [CampoJSONC]
    public let protocolo: ProtocoloHarness
    public let documentacion: URL
    public let detalle: String?
    public let contenidoArchivo: String?
    public let comandoInicio: String?
    /// Carpeta que Brida crea entera para este harness: ahí guarda también él sus sesiones, y desconectarlo la borra.
    public let carpetaPropia: String?
    public let modelo: ModeloPerfilHarness
    /// Solo en los perfiles que hablan con la API unificada.
    public let api: ApiUnificadaHarness?
    /// La dirección que lleva escrita el perfil; nil si va por la API unificada.
    public internal(set) var endpoint: URL?

    init(
        archivoRelativo: String,
        campos: [CampoJSONC],
        protocolo: ProtocoloHarness,
        documentacion: URL,
        detalle: String? = nil,
        contenidoArchivo: String? = nil,
        comandoInicio: String? = nil,
        carpetaPropia: String? = nil,
        modelo: ModeloPerfilHarness,
        api: ApiUnificadaHarness? = nil
    ) {
        self.archivoRelativo = archivoRelativo
        self.campos = campos
        self.protocolo = protocolo
        self.documentacion = documentacion
        self.detalle = detalle
        self.contenidoArchivo = contenidoArchivo
        self.comandoInicio = comandoInicio
        self.carpetaPropia = carpetaPropia
        self.modelo = modelo
        self.api = api
    }
}

/// API unificada de Brida: la que hablan los harnesses que no usan Chat Completions. Un perfil lleva escritos
/// dónde está la orden que da la credencial y el puerto de la API; si alguno cambia, hay que rehacerlo.
public struct ApiUnificadaHarness: Codable, Sendable, Equatable {
    /// Ruta de `modelos-control`, la orden que viaja dentro de la app.
    public let control: String
    public let puerto: Int

    private static let puertos = 8920...8929

    public init(control: URL, puerto: Int) {
        self.control = control.standardizedFileURL.resolvingSymlinksInPath().path
        self.puerto = puerto
    }

    /// La API tal como está ahora: en el puerto que publicó por última vez en `carpetaEstado` o, si aún no lo ha
    /// hecho, en el que ya usaba la conexión `anterior`.
    public static func vigente(
        control: URL, carpetaEstado: URL, anterior: ApiUnificadaHarness? = nil
    ) throws -> ApiUnificadaHarness {
        let api = ApiUnificadaHarness(control: control, puerto: puertoPublicado(en: carpetaEstado)
            ?? anterior?.puerto ?? puertos.lowerBound)
        guard FileManager.default.isExecutableFile(atPath: api.control) else { throw ErrorApiUnificadaHarness.faltaOrden }
        return api
    }

    public var base: URL { URL(string: "http://127.0.0.1:\(puerto)/v1")! }

    /// Argumentos con los que un perfil pide su credencial. De paso arrancan la API, que se cierra sola cuando
    /// nadie la usa; por eso el perfil la pide cada vez en lugar de guardar un token.
    public var argumentosCredencial: [String] { ["unificada", "credencial", String(puerto)] }

    /// La misma orden para un harness que la ejecuta con el intérprete de comandos.
    public var ordenCredencial: String {
        let ruta = "'" + control.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return ([ruta] + argumentosCredencial).joined(separator: " ")
    }

    public static func atiende(_ protocolo: ProtocoloHarness) -> Bool {
        switch protocolo {
        case .anthropicMessages, .openAIResponses: true
        case .openAIChatCompletions, .noDocumentado, .requiereVerificacion: false
        }
    }

    /// Fuera de los puertos de la API no se acepta nada: el perfil manda ahí la credencial.
    private static func puertoPublicado(en carpetaEstado: URL) -> Int? {
        let archivo = carpetaEstado.appending(path: "unificada-puerto.json")
        guard FileManager.default.fileExists(atPath: archivo.path) else { return nil }
        do {
            let registro = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: archivo))
            return registro["puerto"].flatMap { puertos.contains($0) ? $0 : nil }
        } catch {
            RegistroHarnesses.anotar("leer el puerto de la API", error)
            return nil
        }
    }
}

public enum ErrorApiUnificadaHarness: Error, Sendable, Equatable, LocalizedError {
    case faltaOrden

    public var errorDescription: String? {
        TextosBrida.texto("harness.error.api.falta-orden",
                          respaldo: "Falta una pieza de Brida que da la credencial. Vuelve a instalar la aplicación.")
    }
}

/// La orden que abre un programa con el perfil que le preparó Brida.
public struct InicioHarness: Sendable, Equatable {
    public let orden: String
    /// Al ejecutarla en un terminal, la persona puede ponerse a escribir.
    public let conversa: Bool
    /// Lo que se añade solo al abrirlo desde Brida, no a la orden que copia la persona.
    var alAbrir = ""

    public var ordenAlAbrir: String { orden + alAbrir }
}

public enum ConstructorPerfilHarness {
    private static let idProveedor = "brida-local"
    private static let raizPropia = ".config/brida/harnesses"

    /// Con qué orden se abre cada programa que lleva un perfil aparte. Su configuración de siempre no cambia: sin esta
    /// orden arranca como antes. Brida solo abre las que dejan a la persona escribiendo; las demás esperan otro programa
    /// (`omp --mode rpc`) o un encargo ya escrito (`openclaw --message`).
    public static let inicios: [String: InicioHarness] = [
        "omp": InicioHarness(orden: "omp --mode rpc --config ~/\(raizPropia)/omp/models.yml", conversa: false),
        "aider": InicioHarness(orden: "aider --config ~/\(raizPropia)/aider.conf.yml", conversa: true),
        "continue": InicioHarness(orden: "cn --config ~/\(raizPropia)/continue.yaml", conversa: true),
        "hermes": InicioHarness(orden: "HERMES_HOME=\"$HOME/\(raizPropia)/hermes\" hermes", conversa: true),
        "openclaw": InicioHarness(orden: "OPENCLAW_STATE_DIR=\"$HOME/\(raizPropia)/openclaw\" openclaw agent --local --agent main"
            + " --message \"…\"", conversa: false),
        "claude-code": InicioHarness(orden: "CLAUDE_CONFIG_DIR=\"$HOME/\(raizPropia)/claude-code/estado\" claude --settings "
            + "\"$HOME/\(raizPropia)/claude-code/ajustes.json\"", conversa: true),
        "codex": InicioHarness(orden: "CODEX_HOME=\"$HOME/\(raizPropia)/codex/estado\" codex --profile brida", conversa: true,
                               // Si la carpeta personal es un repositorio, subiría hasta ella y leería `~/.codex`.
                               alAbrir: " -c 'project_root_markers=[]'"),
    ]

    public static func construir(
        harness: HarnessDefinicion,
        modelo: ModeloSnapshot,
        endpoint: URL,
        api: ApiUnificadaHarness?,
        admiteHerramientas: Bool
    ) -> PerfilConfiguracionHarness? {
        construir(harness: harness, modelo: ModeloPerfilHarness(modelo), endpoint: endpoint, api: api,
                  admiteHerramientas: admiteHerramientas)
    }

    /// `endpoint` es el servidor Chat Completions elegido. Claude Code y Codex no lo usan: van siempre por la
    /// API unificada, que es la que habla su protocolo, y sin ella no tienen perfil.
    public static func construir(
        harness: HarnessDefinicion,
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        api: ApiUnificadaHarness?,
        admiteHerramientas: Bool
    ) -> PerfilConfiguracionHarness? {
        var perfil = perfil(harness: harness, modelo: modelo, endpoint: endpoint, api: api,
                            admiteHerramientas: admiteHerramientas)
        if perfil?.api == nil { perfil?.endpoint = endpoint }
        return perfil
    }

    private static func perfil(
        harness: HarnessDefinicion,
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        api: ApiUnificadaHarness?,
        admiteHerramientas: Bool
    ) -> PerfilConfiguracionHarness? {
        guard harness.conexion.esConectable,
              !modelo.idBackend.isEmpty,
              endpoint.host != nil else { return nil }

        switch harness.id {
        case "claude-code":
            return api.map { perfilClaudeCode(modelo: modelo, api: $0, harness: harness) }

        case "codex":
            return api.map { perfilCodex(modelo: modelo, api: $0, harness: harness) }

        case "omp":
            return perfilOMP(modelo: modelo, endpoint: endpoint,
                             admiteHerramientas: admiteHerramientas, harness: harness)

        case "pi-puro":
            return perfilPi(modelo: modelo, endpoint: endpoint,
                            archivo: ".pi/agent/models.json", proveedor: idProveedor,
                            harness: harness)

        case "gentle-shell":
            return perfilPi(modelo: modelo, endpoint: endpoint,
                            archivo: ".gentle-shell/agent/models.json",
                            proveedor: "brida-gentle-shell", harness: harness)

        case "gentle-ai":
            return perfilPi(modelo: modelo, endpoint: endpoint,
                            archivo: ".pi/agent/models.json",
                            proveedor: "brida-gentle-ai", harness: harness,
                            detalle: texto("harness.perfil.gentle-ai"))

        case "cline":
            return perfilCline(modelo: modelo, endpoint: endpoint, harness: harness)

        case "opencode":
            return perfilOpenCode(modelo: modelo, endpoint: endpoint,
                                  admiteHerramientas: admiteHerramientas, harness: harness)

        case "aider":
            return perfilAider(modelo: modelo, endpoint: endpoint, harness: harness)

        case "goose":
            return perfilGoose(modelo: modelo, endpoint: endpoint, harness: harness)

        case "qwen-code":
            return perfilQwen(modelo: modelo, endpoint: endpoint, harness: harness)

        case "crush":
            return perfilCrush(modelo: modelo, endpoint: endpoint, harness: harness)

        case "kilo":
            return perfilKilo(modelo: modelo, endpoint: endpoint,
                              admiteHerramientas: admiteHerramientas, harness: harness)

        case "zed":
            return perfilZed(modelo: modelo, endpoint: endpoint, harness: harness)

        case "continue":
            return perfilContinue(modelo: modelo, endpoint: endpoint,
                                  admiteHerramientas: admiteHerramientas, harness: harness)

        case "hermes":
            return perfilHermes(modelo: modelo, endpoint: endpoint, harness: harness)

        case "openclaw":
            return perfilOpenClaw(modelo: modelo, endpoint: endpoint, harness: harness)

        default:
            return nil
        }
    }

    private static func perfilOMP(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        admiteHerramientas: Bool,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        let entradas = modelo.vision ? "[\"text\", \"image\"]" : "[\"text\"]"
        var lineas = [
            "providers:",
            "  brida-local:",
            "    api: openai-completions",
            "    auth: none",
            "    baseUrl: \(cadenaEntrecomillada(endpoint.absoluteString))",
            "    models:",
            "      - id: \(cadenaEntrecomillada(modelo.idBackend))",
            "        name: \(cadenaEntrecomillada(modelo.nombre))",
            "        supportsTools: \(admiteHerramientas)",
            "        input: \(entradas)",
        ]
        if let contexto = modelo.contexto, contexto > 0 {
            lineas.append("        contextWindow: \(contexto)")
            lineas.append("        maxTokens: \(min(4096, contexto))")
        }
        return perfilArchivo(
            archivo: ".config/brida/harnesses/omp/models.yml",
            contenido: lineas.joined(separator: "\n") + "\n",
            harness: harness,
            modelo: modelo
        )
    }

    private static func perfilCline(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        let proveedor: [String: ValorJSONC] = [
            "settings": .objeto([
                "provider": .cadena("openai-compatible"),
                "apiKey": .cadena("local"),
                "baseUrl": .cadena(endpoint.absoluteString),
                "model": .cadena(modelo.idBackend),
            ]),
            "tokenSource": .cadena("manual"),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".cline/data/settings/providers.json",
            campos: [
                CampoJSONC(ruta: ["version"], valor: .entero(1)),
                CampoJSONC(ruta: ["providers", "openai-compatible"], valor: .objeto(proveedor)),
            ],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            detalle: texto("harness.perfil.cline"),
            modelo: modelo
        )
    }

    private static func perfilPi(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        archivo: String,
        proveedor: String,
        harness: HarnessDefinicion,
        detalle: String? = nil
    ) -> PerfilConfiguracionHarness {
        var definicion: [String: ValorJSONC] = [
            "id": .cadena(modelo.idBackend),
            "name": .cadena(modelo.nombre),
            "input": .arreglo(modelo.vision
                ? [.cadena("text"), .cadena("image")]
                : [.cadena("text")]),
        ]
        if let contexto = modelo.contexto { definicion["contextWindow"] = .entero(contexto) }
        let configProveedor: [String: ValorJSONC] = [
            "baseUrl": .cadena(endpoint.absoluteString),
            "apiKey": .cadena("local"),
            "api": .cadena("openai-completions"),
            "models": .arreglo([.objeto(definicion)]),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: archivo,
            campos: [CampoJSONC(ruta: ["providers", proveedor], valor: .objeto(configProveedor))],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            detalle: detalle,
            modelo: modelo
        )
    }

    private static func perfilOpenCode(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        admiteHerramientas: Bool,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        let capacidades: [String: ValorJSONC] = [
            "tools": .booleano(admiteHerramientas),
            "input": .arreglo(modelo.vision
                ? [.cadena("text"), .cadena("image")]
                : [.cadena("text")]),
            "output": .arreglo([.cadena("text")]),
        ]
        var limite: [String: ValorJSONC] = [:]
        if let contexto = modelo.contexto { limite["context"] = .entero(contexto) }
        let modeloConfigurado: [String: ValorJSONC] = [
            "name": .cadena(modelo.nombre),
            "modelID": .cadena(modelo.idBackend),
            "capabilities": .objeto(capacidades),
            "limit": .objeto(limite),
        ]
        let proveedor: [String: ValorJSONC] = [
            "name": .cadena(texto("harness.perfil.proveedor")),
            "package": .cadena("@opencode/ai/providers/openai-compatible"),
            "settings": .objeto(["baseURL": .cadena(endpoint.absoluteString)]),
            "models": .objeto([modelo.idBackend: .objeto(modeloConfigurado)]),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".config/opencode/opencode.json",
            campos: [CampoJSONC(ruta: ["providers", idProveedor], valor: .objeto(proveedor))],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilAider(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        let ruta = ".config/brida/harnesses/aider.conf.yml"
        let contenido = [
            "model: \(cadenaEntrecomillada("openai/\(modelo.idBackend)"))",
            "openai-api-base: \(cadenaEntrecomillada(endpoint.absoluteString))",
            "openai-api-key: \"local\"",
            "",
        ].joined(separator: "\n")
        return perfilArchivo(
            archivo: ruta,
            contenido: contenido,
            harness: harness,
            modelo: modelo
        )
    }

    private static func perfilGoose(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var definicion: [String: ValorJSONC] = ["name": .cadena(modelo.idBackend)]
        if let contexto = modelo.contexto { definicion["context_limit"] = .entero(contexto) }
        let provider: [String: ValorJSONC] = [
            "name": .cadena(idProveedor),
            "engine": .cadena("openai"),
            "display_name": .cadena(texto("harness.perfil.proveedor")),
            "description": .cadena(texto("harness.perfil.proveedor-descripcion")),
            "base_url": .cadena(endpoint.appending(path: "chat/completions").absoluteString),
            "models": .arreglo([.objeto(definicion)]),
            "supports_streaming": .booleano(true),
            "requires_auth": .booleano(false),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".config/goose/custom_providers/\(idProveedor).json",
            campos: provider.keys.sorted().map {
                CampoJSONC(ruta: [$0], valor: provider[$0]!)
            },
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilQwen(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var route: [String: ValorJSONC] = [
            "id": .cadena(modelo.idBackend),
            "name": .cadena(modelo.nombre),
            "baseUrl": .cadena(endpoint.absoluteString),
            "wireApi": .cadena("chat-completions"),
        ]
        if modelo.vision {
            route["generationConfig"] = .objeto([
                "modalities": .arreglo([.cadena("text"), .cadena("image")]),
            ])
        }
        let provider = "bridaLocal"
        return PerfilConfiguracionHarness(
            archivoRelativo: ".qwen/settings.json",
            campos: [
                CampoJSONC(ruta: ["modelProviders", provider], valor: .arreglo([.objeto(route)])),
                CampoJSONC(ruta: ["providerProtocol", provider], valor: .cadena("openai")),
            ],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilCrush(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness? {
        guard let contexto = modelo.contexto, contexto > 0 else { return nil }
        let proveedor: [String: ValorJSONC] = [
            "id": .cadena(idProveedor),
            "name": .cadena(texto("harness.perfil.proveedor")),
            "type": .cadena("completions"),
            "base_url": .cadena(endpoint.absoluteString),
            "models": .arreglo([.objeto([
                "id": .cadena(modelo.idBackend),
                "name": .cadena(modelo.nombre),
                "pricing": .objeto(["input": .numero(0), "output": .numero(0)]),
                "context_window": .entero(contexto),
                "default_max_tokens": .entero(min(4096, contexto)),
                "reasoning": .objeto(["thinking": .cadena("disabled")]),
                "capabilities": .objeto([
                    "vision": .booleano(modelo.vision),
                    "audio": .booleano(false),
                ]),
            ])]),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".config/crush/crush.json",
            campos: [CampoJSONC(ruta: ["providers", idProveedor], valor: .objeto(proveedor))],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilKilo(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        admiteHerramientas: Bool,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness? {
        guard let contexto = modelo.contexto, contexto > 0 else { return nil }
        let provider = "openai-compatible"
        let model: [String: ValorJSONC] = [
            "name": .cadena(modelo.nombre),
            "tool_call": .booleano(admiteHerramientas),
            "limit": .objeto([
                "context": .entero(contexto),
                "output": .entero(min(4096, contexto)),
            ]),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".config/kilo/kilo.jsonc",
            campos: [
                CampoJSONC(ruta: ["provider", provider, "options", "baseURL"],
                           valor: .cadena(endpoint.absoluteString)),
                CampoJSONC(ruta: ["provider", provider, "models", modelo.idBackend],
                           valor: .objeto(model)),
            ],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilZed(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness? {
        guard let contexto = modelo.contexto, contexto > 0 else { return nil }
        let model: [String: ValorJSONC] = [
            "name": .cadena(modelo.idBackend),
            "display_name": .cadena(modelo.nombre),
            "max_tokens": .entero(contexto),
        ]
        return PerfilConfiguracionHarness(
            archivoRelativo: ".config/zed/settings.json",
            campos: [
                CampoJSONC(ruta: ["language_models", "openai_compatible", idProveedor, "api_url"],
                           valor: .cadena(endpoint.absoluteString)),
                CampoJSONC(ruta: ["language_models", "openai_compatible", idProveedor, "available_models"],
                           valor: .arreglo([.objeto(model)])),
            ],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            modelo: modelo
        )
    }

    private static func perfilContinue(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        admiteHerramientas: Bool,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var lineas = [
            "name: \(cadenaEntrecomillada(TextosZona02e.t("core.perfil-configuracion-harness.brida-modelo-local")))",
            "version: 0.0.1",
            "schema: v1",
            "models:",
            "  - name: \(cadenaEntrecomillada(modelo.nombre))",
            "    provider: openai",
            "    model: \(cadenaEntrecomillada(modelo.idBackend))",
            "    apiBase: \(cadenaEntrecomillada(endpoint.absoluteString))",
            "    apiKey: \"local\"",
            "    roles:",
            "      - chat",
            "      - edit",
            "      - apply",
        ]
        if admiteHerramientas {
            lineas += ["    capabilities:", "      - tool_use"]
        }
        let ruta = ".config/brida/harnesses/continue.yaml"
        return perfilArchivo(
            archivo: ruta,
            contenido: lineas.joined(separator: "\n") + "\n",
            harness: harness,
            modelo: modelo
        )
    }

    private static func perfilHermes(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var lineas = [
            "model:",
            "  provider: custom",
            "  default: \(cadenaEntrecomillada(modelo.idBackend))",
            "  base_url: \(cadenaEntrecomillada(endpoint.absoluteString))",
            "  api_key: \"local\"",
        ]
        if let contexto = modelo.contexto, contexto > 0 { lineas.append("  context_length: \(contexto)") }
        // Sin esto, Hermes publica sus órdenes en ~/.local/bin la primera vez que arranca con una carpeta nueva.
        lineas += ["", "cli:", "  expose_on_path: false"]
        let carpeta = "\(raizPropia)/hermes"
        return perfilArchivo(
            archivo: "\(carpeta)/config.yaml",
            contenido: lineas.joined(separator: "\n") + "\n",
            harness: harness,
            detalle: texto("harness.perfil.hermes"),
            carpetaPropia: carpeta,
            modelo: modelo
        )
    }

    private static func perfilOpenClaw(
        modelo: ModeloPerfilHarness,
        endpoint: URL,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var definicion: [String: Any] = [
            "id": modelo.idBackend,
            "name": modelo.nombre,
            "reasoning": false,
            "input": modelo.vision ? ["text", "image"] : ["text"],
            "cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0],
        ]
        if let contexto = modelo.contexto, contexto > 0 {
            definicion["contextWindow"] = contexto
            definicion["maxTokens"] = topeSalida(contexto)
        }
        let carpeta = "\(raizPropia)/openclaw"
        return perfilArchivo(
            archivo: "\(carpeta)/openclaw.json",
            contenido: json([
                "agents": ["defaults": ["model": ["primary": "\(idProveedor)/\(modelo.idBackend)"],
                                        "workspace": "~/\(carpeta)/workspace"]],
                "models": ["mode": "merge", "providers": [idProveedor: [
                    "baseUrl": endpoint.absoluteString,
                    "apiKey": "local",
                    "api": "openai-completions",
                    "models": [definicion],
                ]]],
            ]),
            harness: harness,
            detalle: texto("harness.perfil.openclaw"),
            carpetaPropia: carpeta,
            modelo: modelo
        )
    }

    /// Claude Code con su propia carpeta de estado: ni la sesión ni los ajustes de la persona intervienen.
    /// Las claves heredadas del entorno se vacían para que nunca viajen a la API local.
    private static func perfilClaudeCode(
        modelo: ModeloPerfilHarness,
        api: ApiUnificadaHarness,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        let raiz = api.base.deletingLastPathComponent().absoluteString
        var entorno = [
            "ANTHROPIC_API_KEY": "",
            "ANTHROPIC_AUTH_TOKEN": "",
            "ANTHROPIC_BASE_URL": raiz.hasSuffix("/") ? String(raiz.dropLast()) : raiz,
            "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
            "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "CLAUDE_CODE_USE_BEDROCK": "0",
            "CLAUDE_CODE_USE_FOUNDRY": "0",
            "CLAUDE_CODE_USE_VERTEX": "0",
        ]
        for variable in ["ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
                         "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL",
                         "CLAUDE_CODE_SUBAGENT_MODEL"] {
            entorno[variable] = modelo.idBackend
        }
        if let contexto = modelo.contexto, contexto > 0 {
            entorno["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] = String(contexto)
            entorno["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = String(topeSalida(contexto))
        }
        let carpeta = "\(raizPropia)/claude-code"
        return perfilArchivo(
            archivo: "\(carpeta)/ajustes.json",
            contenido: json(["apiKeyHelper": api.ordenCredencial, "env": entorno]),
            harness: harness,
            detalle: texto("harness.perfil.claude-code"),
            carpetaPropia: carpeta,
            modelo: modelo,
            api: api
        )
    }

    private static func perfilCodex(
        modelo: ModeloPerfilHarness,
        api: ApiUnificadaHarness,
        harness: HarnessDefinicion
    ) -> PerfilConfiguracionHarness {
        var lineas = [
            "model = \(cadenaEntrecomillada(modelo.idBackend))",
            "model_provider = \"brida\"",
        ]
        if let contexto = modelo.contexto, contexto > 0 { lineas.append("model_context_window = \(contexto)") }
        lineas += [
            "",
            "[model_providers.brida]",
            "name = \"Brida\"",
            "base_url = \(cadenaEntrecomillada(api.base.absoluteString))",
            "wire_api = \"responses\"",
            "",
            "[model_providers.brida.auth]",
            "command = \(cadenaEntrecomillada(api.control))",
            "args = [\(api.argumentosCredencial.map(cadenaEntrecomillada).joined(separator: ", "))]",
            "timeout_ms = 20000",
        ]
        let carpeta = "\(raizPropia)/codex"
        return perfilArchivo(
            archivo: "\(carpeta)/estado/brida.config.toml",
            contenido: lineas.joined(separator: "\n") + "\n",
            harness: harness,
            detalle: texto("harness.perfil.codex"),
            carpetaPropia: carpeta,
            modelo: modelo,
            api: api
        )
    }

    /// Tope de respuesta: 32K, o la mitad de la ventana si es más pequeña.
    private static func topeSalida(_ contexto: Int) -> Int { min(32_768, contexto / 2) }

    private static func perfilArchivo(
        archivo: String,
        contenido: String,
        harness: HarnessDefinicion,
        detalle: String? = nil,
        carpetaPropia: String? = nil,
        modelo: ModeloPerfilHarness,
        api: ApiUnificadaHarness? = nil
    ) -> PerfilConfiguracionHarness {
        PerfilConfiguracionHarness(
            archivoRelativo: archivo,
            campos: [],
            protocolo: harness.protocolo,
            documentacion: harness.documentacion,
            detalle: detalle,
            contenidoArchivo: contenido,
            comandoInicio: inicios[harness.id]?.orden,
            carpetaPropia: carpetaPropia,
            modelo: modelo,
            api: api
        )
    }

    private static func texto(_ clave: String) -> String { TextosBrida.texto(clave, respaldo: clave) }

    private static func json(_ objeto: [String: Any]) -> String {
        guard let datos = try? JSONSerialization.data(
            withJSONObject: objeto, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return "{}\n" }
        return String(decoding: datos, as: UTF8.self) + "\n"
    }

    /// Cadena entre comillas dobles, válida igual en YAML, JSON y TOML.
    static func cadenaEntrecomillada(_ valor: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let datos = try? encoder.encode(valor),
              let serializado = String(data: datos, encoding: .utf8) else { return "\"\"" }
        return serializado
    }
}
