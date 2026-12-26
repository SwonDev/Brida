// portabilidad: fixture sintético — hogares temporales con ejecutables y modelos inventados
import Foundation
@testable import GestorModelosCore
import Testing

@Suite("Conexión de harnesses: perfiles, deshacer y conexión automática", .estadoDePruebaPropio)
struct ConectorHarnessesTests {
    private static let raiz = ".config/brida/harnesses"

    // MARK: Perfiles

    @Test("Claude Code recibe un perfil aparte que pide la credencial y vacía las claves heredadas")
    func perfilClaudeCode() throws {
        let perfil = try perfil("claude-code")
        #expect(perfil.archivoRelativo == "\(Self.raiz)/claude-code/ajustes.json")
        #expect(perfil.carpetaPropia == "\(Self.raiz)/claude-code")
        #expect(perfil.comandoInicio == "CLAUDE_CONFIG_DIR=\"$HOME/\(Self.raiz)/claude-code/estado\" claude --settings \"$HOME/\(Self.raiz)/claude-code/ajustes.json\"")
        let contenido = try #require(perfil.contenidoArchivo)
        let ajustes = try #require(JSONSerialization.jsonObject(with: Data(contenido.utf8)) as? [String: Any])
        #expect(Set(ajustes.keys) == ["apiKeyHelper", "env"])
        #expect(ajustes["apiKeyHelper"] as? String == "'/Apps/Brida.app/modelos-control' unificada credencial 8920")
        let entorno = try #require(ajustes["env"] as? [String: String])
        #expect(entorno["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:8920")
        #expect(entorno["ANTHROPIC_API_KEY"] == "" && entorno["ANTHROPIC_AUTH_TOKEN"] == "")
        #expect(entorno["ANTHROPIC_MODEL"] == "modelo-a" && entorno["CLAUDE_CODE_SUBAGENT_MODEL"] == "modelo-a")
        #expect(entorno["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "40000" && entorno["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "20000")
    }

    @Test("Codex recibe un perfil aparte que usa Responses y pide la credencial con una orden")
    func perfilCodex() throws {
        let perfil = try perfil("codex")
        #expect(perfil.archivoRelativo == "\(Self.raiz)/codex/estado/brida.config.toml")
        #expect(perfil.comandoInicio == "CODEX_HOME=\"$HOME/\(Self.raiz)/codex/estado\" codex --profile brida")
        #expect(perfil.contenidoArchivo == """
        model = "modelo-a"
        model_provider = "brida"
        model_context_window = 40000

        [model_providers.brida]
        name = "Brida"
        base_url = "http://127.0.0.1:8920/v1"
        wire_api = "responses"

        [model_providers.brida.auth]
        command = "/Apps/Brida.app/modelos-control"
        args = ["unificada", "credencial", "8920"]
        timeout_ms = 20000

        """)
    }

    @Test("Hermes no publica sus órdenes en la carpeta de programas de la persona")
    func perfilHermes() throws {
        #expect(try perfil("hermes").contenidoArchivo?.hasSuffix("\ncli:\n  expose_on_path: false\n") == true)
    }

    // MARK: Deshacer

    @Test("Deshacer borra la carpeta propia aunque el harness haya guardado sesiones, y nada más")
    func deshacerCarpetaPropia() throws {
        let casa = try CasaHarnesses()
        for id in ["claude-code", "codex", "hermes", "openclaw"] {
            let antes = try casa.archivos()
            let perfil = try perfil(id)
            try casa.almacen.aplicar(casa.almacen.preparar(harnessID: id, perfil: perfil), automatica: false)
            #expect(try casa.almacen.carpetaPropia(de: id) == "\(Self.raiz)/\(id)")
            try casa.escribir("\(Self.raiz)/\(id)/estado/sesiones/una.jsonl", "conversación")
            try casa.almacen.deshacer(harnessID: id)
            #expect(try casa.archivos() == antes, "\(id) deja rastro")
            #expect(!casa.existe("\(Self.raiz)/\(id)"))
        }
    }

    @Test("Una carpeta que ya tenía contenido no se usa ni se borra")
    func carpetaAjena() throws {
        let casa = try CasaHarnesses()
        try casa.escribir("\(Self.raiz)/codex/notas.txt", "mías")
        #expect(throws: ErrorConfiguracionArchivoPerfil.self) {
            try casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex"))
        }
        #expect(try casa.leer("\(Self.raiz)/codex/notas.txt") == "mías")
    }

    @Test("Un perfil escrito antes de que existieran las carpetas propias se lee y se deshace")
    func registroSinCarpetaPropia() throws {
        let casa = try CasaHarnesses()
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "aider", perfil: perfil("aider")), automatica: false)
        let registro = "Library/Application Support/Brida/Harnesses/perfiles-independientes.json"
        #expect(try !casa.leer(registro).contains("carpetaPropia"))
        #expect(try casa.almacen.carpetaPropia(de: "aider") == nil)
        try casa.almacen.deshacer(harnessID: "aider")
        #expect(!casa.existe("\(Self.raiz)/aider.conf.yml"))
    }

    @Test("Se deshace aunque queden carpetas protegidas, sin salir de la carpeta propia")
    func deshacerConCarpetasProtegidas() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["openclaw"])
        #expect(casa.conector.revisar().conectados.count == 1)
        let protegida = "\(Self.raiz)/openclaw/workspace/mod/paquete"
        try casa.escribir("\(protegida)/leeme.txt", "x")
        try casa.escribir("Documentos/mio.txt", "mío")
        try casa.escribir("Documentos/sub/otro.txt", "mío")
        let ajena = casa.hogar.appending(path: "Documentos")
        try FileManager.default.createSymbolicLink(at: casa.hogar.appending(path: "\(protegida)/enlace"), withDestinationURL: ajena)
        for carpeta in ["Documentos/sub", "Documentos"] { try casa.permisos(0o500, carpeta) }
        try casa.permisos(0o555, protegida)
        try casa.almacen.deshacer(harnessID: "openclaw")
        #expect(try FileManager.default.contentsOfDirectory(atPath: casa.hogar.appending(path: Self.raiz).path).isEmpty)
        #expect(try casa.leer("Documentos/mio.txt") == "mío")
        for carpeta in [ajena, ajena.appending(path: "sub")] {
            #expect(try FileManager.default.attributesOfItem(atPath: carpeta.path)[.posixPermissions] as? Int == 0o500)
        }
        for carpeta in ["Documentos", "Documentos/sub"] { try casa.permisos(0o700, carpeta) }
        #expect(casa.conector.revisar() == RevisionHarnesses())
    }

    @Test("La siguiente pasada termina de borrar una desconexión a medias, y solo eso")
    func limpiaRetiradas() throws {
        let casa = try CasaHarnesses(modelos: [])
        try casa.escribir("\(Self.raiz)/.retirada-\(UUID().uuidString)/workspace/una.txt", "x")
        try casa.escribir("\(Self.raiz)/.retirada-notas/mia.txt", "mía")
        _ = casa.conector.revisar()
        #expect(try FileManager.default.contentsOfDirectory(atPath: casa.hogar.appending(path: Self.raiz).path) == [".retirada-notas"])
    }

    @Test("Si no se puede apuntar la decisión, no se borra nada")
    func decisionesIlegibles() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        _ = casa.conector.revisar()
        try casa.escribir("Library/Application Support/Brida/Harnesses/decisiones.json", "{roto")
        #expect(throws: (any Error).self) { try casa.almacen.deshacer(harnessID: "codex") }
        #expect(casa.existe("\(Self.raiz)/codex/estado/brida.config.toml"))
        #expect(try casa.almacen.estaConectado("codex"))
    }

    @Test("Si deshacer falla, la conexión sigue apuntada como estaba")
    func deshacerFallido() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["aider"])
        _ = casa.conector.revisar()
        let antes = try casa.almacen.decisiones()
        try casa.escribir("\(Self.raiz)/aider.conf.yml", "model: el-mío\n")
        #expect(throws: ErrorConfiguracionArchivoPerfil.perfilModificado) { try casa.almacen.deshacer(harnessID: "aider") }
        #expect(try casa.almacen.decisiones() == antes)
    }

    @Test("Una carpeta que se llena entre preparar y aplicar no se adopta")
    func carpetaLlenaAlAplicar() throws {
        let casa = try CasaHarnesses()
        let plan = try casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex"))
        try casa.escribir("\(Self.raiz)/codex/notas.txt", "mías")
        #expect(throws: ErrorConfiguracionArchivoPerfil.cambioConcurrente) { try casa.almacen.aplicar(plan, automatica: false) }
        #expect(try casa.leer("\(Self.raiz)/codex/notas.txt") == "mías")
        #expect(try !casa.almacen.estaConectado("codex"))
    }

    @Test("Mientras otro proceso escribe, no se escribe")
    func cerrojoEntreProcesos() throws {
        let casa = try CasaHarnesses()
        let plan = try casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex"))
        let cerrojo = "Library/Application Support/Brida/Harnesses/.cerrojo"
        try casa.escribir(cerrojo, "")
        let otro = open(casa.hogar.appending(path: cerrojo).path, O_RDWR)
        defer { close(otro) }
        #expect(flock(otro, LOCK_EX) == 0)
        #expect(throws: ErrorAlmacenPerfilesHarness.ocupado) { try casa.almacen.aplicar(plan, automatica: false) }
        #expect(!casa.existe("\(Self.raiz)/codex"))
        flock(otro, LOCK_UN)
        try casa.almacen.aplicar(plan, automatica: false)
    }

    // MARK: Lo que añade el harness a su perfil

    /// Lo que cada programa deja en su perfil después de usarlo.
    nonisolated static let ajustesDelHarness: [(id: String, archivo: String, reescribe: @Sendable (String) -> String, suyo: [String])] = [
        ("codex", "codex/estado/brida.config.toml", {
            $0 + "\n[tui]\nscreen_reader_detection_done = true\n\n[projects.\"/proyecto = [uno]\"]\ntrust_level = \"trusted\"\n"
        }, ["[tui]\nscreen_reader_detection_done = true", "[projects.\"/proyecto = [uno]\"]\ntrust_level = \"trusted\""]),
        ("hermes", "hermes/config.yaml", { _ in
            """
            _config_version: 14
            cli:
              expose_on_path: false
              theme: oscuro
            model:
              api_key: local
              base_url: http://127.0.0.1:8790/v1
              context_length: 40000
              default: modelo-a
              provider: custom
              aliases:
                default: otro
            terminal:
              default: zsh

            """
        }, ["_config_version: 14", "  theme: oscuro", "  aliases:\n    default: otro", "terminal:\n  default: zsh"]),
        ("openclaw", "openclaw/openclaw.json", {
            $0.replacingOccurrences(of: "\"agents\" : {", with: "\"meta\": {\"lastTouchedVersion\": \"9\"},\n  \"agents\" : {")
        }, ["\"meta\": {\"lastTouchedVersion\": \"9\"}"]),
    ]

    @Test("Con ajustes guardados por el propio harness se cambia de modelo sin perderlos y se deshace",
          arguments: ajustesDelHarness.indices)
    func conservaAjustesDelHarness(indice: Int) throws {
        let caso = Self.ajustesDelHarness[indice]
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: [caso.id])
        #expect(casa.conector.revisar().conectados.count == 1)
        let ruta = "\(Self.raiz)/\(caso.archivo)"
        let usado = caso.reescribe(try casa.leer(ruta))
        #expect(caso.suyo.allSatisfy(usado.contains))
        try casa.escribir(ruta, usado)
        #expect(casa.conector.revisar() == RevisionHarnesses(), "Usar el harness no es motivo para rehacer su perfil")

        try casa.escribirCatalogo(["modelo-b"])
        #expect(casa.conector.revisar().conectados.count == 1)
        #expect(casa.conector.revisar().avisos.isEmpty)
        let automatico = try casa.leer(ruta)
        #expect(automatico.contains("modelo-b") && !automatico.contains("modelo-a"))

        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: caso.id, perfil: perfil(caso.id, modelo: "modelo-c")), automatica: false)
        let elegido = try casa.leer(ruta)
        #expect(elegido.contains("modelo-c") && !elegido.contains("modelo-b"))
        #expect(caso.suyo.allSatisfy(elegido.contains), "\(elegido)")
        if caso.id == "openclaw" { #expect((try? JSONSerialization.jsonObject(with: Data(elegido.utf8))) != nil) }

        // El harness vuelve a guardar su archivo antes de que la persona desconecte.
        try casa.escribir(ruta, elegido + "\n")
        try casa.almacen.deshacer(harnessID: caso.id)
        #expect(!casa.existe("\(Self.raiz)/\(caso.id)"))
    }

    @Test("Un perfil borrado a mano se puede rehacer y se puede deshacer")
    func perfilBorrado() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        _ = casa.conector.revisar()
        let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
        try FileManager.default.removeItem(at: casa.hogar.appending(path: ruta))
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex")), automatica: false)
        #expect(casa.existe(ruta))
        try FileManager.default.removeItem(at: casa.hogar.appending(path: "\(Self.raiz)/codex"))
        try casa.almacen.deshacer(harnessID: "codex")
        #expect(try !casa.almacen.estaConectado("codex"))
    }

    @Test("Al cambiar a mano, un valor de varias líneas se sustituye entero")
    func valorDeVariasLineas() throws {
        let casa = try CasaHarnesses()
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex")), automatica: false)
        let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
        let editado = try casa.leer(ruta).replacingOccurrences(
            of: "args = [\"unificada\", \"credencial\", \"8920\"]", with: "args = [\n  \"unificada\", # mío\n  \"otra = cosa\",\n]")
        #expect(editado.contains("otra = cosa"))
        try casa.escribir(ruta, editado)
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "codex", perfil: perfil("codex")), automatica: false)
        #expect(try casa.leer(ruta) == perfil("codex").contenidoArchivo)
    }

    // MARK: Dónde está la API

    @Test("La orden de la credencial funciona aunque la ruta de Brida lleve espacios y comillas")
    func ordenCredencial() throws {
        let casa = try CasaHarnesses()
        try casa.instalar("Mis apps/La d'Ana/modelos-control", guion: "#!/bin/sh\necho \"$1 $2 $3\"\n")
        let api = ApiUnificadaHarness(control: casa.hogar.appending(path: "Mis apps/La d'Ana/modelos-control"), puerto: 8923)
        let proceso = Process()
        let salida = Pipe()
        proceso.executableURL = URL(filePath: "/bin/sh")
        proceso.arguments = ["-c", api.ordenCredencial]
        proceso.standardOutput = salida
        try proceso.run()
        let texto = String(decoding: salida.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(texto == "unificada credencial 8923\n")
    }

    @Test("Sin una orden que dé la credencial no se conecta lo que la necesita, y se explica")
    func sinOrdenDeCredencial() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["claude", "codex", "aider"])
        try casa.permisos(0o644, CasaHarnesses.control)
        let revision = casa.conector.revisar()
        #expect(revision.conectados.map(\.harness) == ["Aider"])
        #expect(Set(revision.avisos.map(\.id)) == ["error:claude-code", "error:codex"])
        #expect(revision.avisos.allSatisfy { $0.texto.contains(ErrorApiUnificadaHarness.faltaOrden.localizedDescription) })
        #expect(!casa.existe("\(Self.raiz)/codex"))
        try casa.permisos(0o755, CasaHarnesses.control)
        #expect(casa.conector.revisar().conectados.count == 2)
    }

    @Test("Si Brida cambia de sitio, el perfil apunta al nuevo y conserva el modelo que eligió la persona")
    func bridaCambiaDeSitio() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["claude", "codex"])
        for id in ["claude-code", "codex"] {
            let elegido = try perfil(id, modelo: "modelo-que-ya-no-está", api: casa.api)
            try casa.almacen.aplicar(casa.almacen.preparar(harnessID: id, perfil: elegido), automatica: false)
        }
        #expect(casa.conector.revisar() == RevisionHarnesses())
        try casa.instalar("Otra/Brida.app/modelos-control")
        let trasMoverla = casa.conector(control: "Otra/Brida.app/modelos-control")
        #expect(trasMoverla.revisar() == RevisionHarnesses(), "Arreglar la ruta no es una conexión nueva")
        for ruta in ["claude-code/ajustes.json", "codex/estado/brida.config.toml"] {
            let escrito = try casa.leer("\(Self.raiz)/\(ruta)")
            #expect(escrito.contains("/Otra/Brida.app/modelos-control") && !escrito.contains(CasaHarnesses.control))
            #expect(escrito.contains("modelo-que-ya-no-está"))
        }
        #expect(try casa.almacen.decisiones().conexiones.values.allSatisfy { !$0.automatica })
    }

    @Test("El perfil lleva el puerto en el que está la API y se rehace solo cuando cambia")
    func puertoReal() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["claude", "codex"])
        try casa.publicarPuerto(8921)
        #expect(casa.conector.revisar().conectados.count == 2)
        let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
        #expect(try casa.leer(ruta).contains("127.0.0.1:8921/v1") && casa.leer(ruta).contains("\"8921\""))
        // Codex guarda el modelo que se elige dentro de él: cambiar el puerto no lo toca.
        try casa.escribir(ruta, casa.leer(ruta).replacingOccurrences(of: "model = \"modelo-a\"", with: "model = \"otro\""))

        try casa.publicarPuerto(8924)
        #expect(casa.conector.revisar() == RevisionHarnesses())
        let codex = try casa.leer(ruta)
        #expect(codex.contains("127.0.0.1:8924/v1") && codex.contains("\"8924\"") && !codex.contains("8921"))
        #expect(codex.contains("model = \"otro\""))
        let claude = try casa.leer("\(Self.raiz)/claude-code/ajustes.json")
        #expect(claude.contains("http://127.0.0.1:8924\"") && claude.contains("credencial 8924") && !claude.contains("8921"))
        let escrito = try casa.fecha(ruta)
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(try casa.fecha(ruta) == escrito)
    }

    @Test("Un puerto que no es de la API no llega al perfil")
    func puertoAjeno() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        try casa.publicarPuerto(8080)
        _ = casa.conector.revisar()
        #expect(try casa.leer("\(Self.raiz)/codex/estado/brida.config.toml").contains("127.0.0.1:8920/v1"))
    }

    @Test("Si el gestor se muda, los programas conectados lo siguen y al desconectarlos vuelve su configuración intacta")
    func gestorMudado() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["crush", "opencode", "hermes"])
        let ruta = ".config/opencode/opencode.json"
        let original = "{\n  // lo mío\n  \"theme\": \"mío\",\n  \"provider\": { \"otro\": { \"options\": { \"baseURL\": \"http://127.0.0.1:8790/v1\" } } }\n}\n"
        try casa.escribir(ruta, original)
        let antes = try casa.archivos()
        #expect(casa.conector.revisar().conectados.count == 3)
        let conectado = try casa.leer(ruta)
        #expect(conectado.contains("http://127.0.0.1:8790/v1"))
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(try casa.leer(ruta) == conectado)

        // Se va, vuelve al de fábrica y se va otra vez: se desconecta mientras está fuera.
        for puerto in [8930, 8790, 8931] {
            try casa.mudarGestor(ServidorGestor.comun, a: puerto)
            #expect(casa.conector.revisar() == RevisionHarnesses())
            for harness in ["crush", "opencode", "hermes"] {
                let archivo = try #require(try casa.almacen.archivo(de: harness))
                #expect(try casa.leer(archivo).contains("http://127.0.0.1:\(puerto)/v1"), "\(harness)")
            }
        }
        // Lo que la persona tenía escrito con el puerto de siempre es suyo y no se toca.
        #expect(try casa.leer(ruta).contains("\"otro\": { \"options\": { \"baseURL\": \"http://127.0.0.1:8790/v1\" } }"))
        #expect(try casa.almacen.decisiones().conexiones.values.allSatisfy { $0.automatica })

        for harness in ["crush", "opencode", "hermes"] { try casa.almacen.deshacer(harnessID: harness) }
        #expect(try casa.leer(ruta) == original)
        #expect(try casa.archivos().subtracting([".config/modelos-locales/instancias.json"]) == antes)
    }

    @Test("Una conexión de antes, que no guardaba su servidor, también lo sigue; la que la persona cambió, no")
    func gestorMudadoSinServidorGuardado() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["crush", "opencode"])
        #expect(casa.conector.revisar().conectados.count == 2)
        try casa.olvidarServidores()
        let ajeno = try #require(try casa.almacen.archivo(de: "crush"))
        try casa.escribir(ajeno, casa.leer(ajeno).replacingOccurrences(of: "127.0.0.1:8790", with: "127.0.0.1:1234"))
        try casa.mudarGestor(ServidorGestor.comun, a: 8930)
        _ = casa.conector.revisar()
        let opencode = try #require(try casa.almacen.archivo(de: "opencode"))
        #expect(try casa.leer(opencode).contains("127.0.0.1:8930/v1"))
        #expect(try casa.leer(ajeno).contains("127.0.0.1:1234") && !casa.leer(ajeno).contains("8930"))
    }

    @Test("La conexión a otro gestor sigue a ese gestor y no al común")
    func otroGestorMudado() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["opencode"])
        let perfil = try perfil("opencode", endpoint: "http://127.0.0.1:8792/v1")
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "opencode", perfil: perfil), automatica: false)
        let archivo = try #require(try casa.almacen.archivo(de: "opencode"))
        try casa.mudarGestor(ServidorGestor.comun, a: 8930)
        _ = casa.conector.revisar()
        #expect(try casa.leer(archivo).contains("127.0.0.1:8792/v1"))
        try casa.mudarGestor("omp", a: 8932)
        _ = casa.conector.revisar()
        #expect(try casa.leer(archivo).contains("127.0.0.1:8932/v1"))
    }

    // MARK: Claves en un archivo de la persona

    @Test("Un cambio de modelo que choca con algo de la persona deja la conexión como estaba")
    func cambioConConflicto() throws {
        let casa = try CasaHarnesses()
        let ruta = ".config/zed/settings.json"
        try casa.escribir(ruta, #"{"language_models": {"openai_compatible": {"brida-local": {"api_url": "http://127.0.0.1:8790/v1"}}}}"#)
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed")), automatica: false)
        let conectado = try casa.leer(ruta)
        #expect(throws: ErrorFusionJSONC.self) {
            try casa.almacen.aplicar(
                casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed", modelo: "modelo-b", endpoint: "http://127.0.0.1:8795/v1")),
                automatica: false)
        }
        #expect(try casa.leer(ruta) == conectado)
        #expect(try casa.almacen.decisiones().conexiones["zed"]?.modelo.idBackend == "modelo-a")
        try casa.almacen.deshacer(harnessID: "zed")
        #expect(try !casa.leer(ruta).contains("modelo-a"))
    }

    @Test("Lo que la persona añade después de conectar sigue ahí tras cambiar de modelo y deshacer",
          arguments: [nil, "{\n  // mío\n  \"theme\": \"One\"\n}\n"])
    func edicionPosteriorSeConserva(original: String?) throws {
        let casa = try CasaHarnesses()
        let ruta = ".config/zed/settings.json"
        if let original { try casa.escribir(ruta, original) }
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed")), automatica: false)
        let conectado = try casa.leer(ruta)
        try casa.escribir(ruta, "{\n  \"vim_mode\": true," + conectado.dropFirst())
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed", modelo: "modelo-b")), automatica: false)
        #expect(try casa.leer(ruta).contains("modelo-b") && !casa.leer(ruta).contains("modelo-a"))
        #expect(throws: ErrorConfiguracionReversible.noHayCambios) {
            try casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed", modelo: "modelo-b"))
        }
        #expect(try casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed", modelo: "modelo-c")).lineasDiff.contains {
            $0.hasPrefix("+") && $0.contains("name: \"modelo-c\"") && $0.contains("max_tokens: 40000")
        })
        try casa.almacen.deshacer(harnessID: "zed")
        let final = try casa.leer(ruta)
        #expect(final.contains("\"vim_mode\": true") && !final.contains("modelo-b") && !final.contains("brida-local"))
        if original != nil { #expect(final.contains("// mío") && final.contains("One")) }
    }

    @Test("Cambiar de modelo y deshacer sin haber editado nada devuelve el archivo original",
          arguments: [nil, "{ \"theme\": \"One\" }"])
    func cambiarYDeshacer(original: String?) throws {
        let casa = try CasaHarnesses()
        let ruta = ".config/zed/settings.json"
        if let original { try casa.escribir(ruta, original) }
        for modelo in ["modelo-a", "modelo-b", "modelo-c"] {
            try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "zed", perfil: perfil("zed", modelo: modelo)), automatica: false)
        }
        let copias = casa.hogar.appending(path: "Library/Application Support/Brida/Harnesses/Backups/zed")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: copias.path).count) ?? 0 == (original == nil ? 0 : 1))
        try casa.almacen.deshacer(harnessID: "zed")
        #expect((try? casa.leer(ruta)) == original)
    }

    @Test("Un comentario al final de un valor entrecomillado no hace que la clave de Brida esté modificada")
    func comentarioAlFinalEnYAML() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["hermes"])
        let ruta = "\(Self.raiz)/hermes/config.yaml"
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes")), automatica: false)
        let conectado = try casa.leer(ruta)
        try casa.escribir(ruta, conectado.replacingOccurrences(
            of: "default: \"modelo-a\"", with: "default: \"modelo-a\"  # mío"))
        let plan = try casa.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes", modelo: "modelo-b"),
                                             respetandoEdiciones: true)
        #expect(plan.lineasDiff.contains { $0.hasPrefix("+") && $0.contains("modelo-b") })
        try casa.almacen.aplicar(plan, automatica: false)
        #expect(try casa.leer(ruta).contains("modelo-b"))
    }

    @Test("Al cambiar de modelo se conserva el comentario que sigue al valor en YAML y TOML")
    func comentarioAlCambiarModelo() throws {
        let yamlConComillas = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["hermes"])
        let rutaYaml = "\(Self.raiz)/hermes/config.yaml"
        try yamlConComillas.almacen.aplicar(yamlConComillas.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes")), automatica: false)
        let baseYaml = try yamlConComillas.leer(rutaYaml)
        try yamlConComillas.escribir(rutaYaml, baseYaml.replacingOccurrences(
            of: "default: \"modelo-a\"", with: "default: \"modelo-a\"  # mío"))
        try yamlConComillas.almacen.aplicar(
            yamlConComillas.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes", modelo: "modelo-b"),
                                            respetandoEdiciones: true), automatica: false)
        #expect(try yamlConComillas.leer(rutaYaml).contains("default: \"modelo-b\"  # mío"))

        let yamlSinComillas = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["hermes"])
        try yamlSinComillas.almacen.aplicar(yamlSinComillas.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes")), automatica: false)
        let baseSinComillas = try yamlSinComillas.leer(rutaYaml)
        try yamlSinComillas.escribir(rutaYaml, baseSinComillas.replacingOccurrences(
            of: "default: \"modelo-a\"", with: "default: modelo-a  # mío"))
        try yamlSinComillas.almacen.aplicar(
            yamlSinComillas.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes", modelo: "modelo-b"),
                                            respetandoEdiciones: true), automatica: false)
        #expect(try yamlSinComillas.leer(rutaYaml).contains("default: \"modelo-b\"  # mío"))

        let conAlmohadilla = try CasaHarnesses(modelos: ["modelo-a#1"], instalados: ["hermes"])
        try conAlmohadilla.almacen.aplicar(
            conAlmohadilla.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes", modelo: "modelo-a#1")), automatica: false)
        try conAlmohadilla.escribir(rutaYaml, conAlmohadilla.leer(rutaYaml).replacingOccurrences(
            of: "default: \"modelo-a#1\"", with: "default: modelo-a#1  # mío"))
        try conAlmohadilla.almacen.aplicar(
            conAlmohadilla.almacen.preparar(harnessID: "hermes", perfil: perfil("hermes", modelo: "modelo-b"),
                                            respetandoEdiciones: true), automatica: false)
        #expect(try conAlmohadilla.leer(rutaYaml).contains("default: \"modelo-b\"  # mío"))

        let toml = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        let rutaToml = "\(Self.raiz)/codex/estado/brida.config.toml"
        try toml.almacen.aplicar(toml.almacen.preparar(harnessID: "codex", perfil: perfil("codex")), automatica: false)
        let baseToml = try toml.leer(rutaToml)
        try toml.escribir(rutaToml, baseToml.replacingOccurrences(of: "model = \"modelo-a\"", with: "model = \"modelo-a\"  # mío"))
        try toml.almacen.aplicar(
            toml.almacen.preparar(harnessID: "codex", perfil: perfil("codex", modelo: "modelo-b"),
                                 respetandoEdiciones: true), automatica: false)
        #expect(try toml.leer(rutaToml).contains("model = \"modelo-b\"  # mío"))
    }

    // MARK: Conexión automática

    @Test("Un harness recién instalado queda conectado con el modelo recomendado, una sola vez")
    func conectaSolo() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["claude", "codex"])
        try casa.escribir(".omp/agent/config.yml", "modelRoles:\n  default: local-mcode/modelo-b\n")
        let primera = casa.conector.revisar()
        #expect(Set(primera.conectados.map(\.harness)) == ["Claude Code", "Codex"])
        #expect(primera.avisos.isEmpty)
        #expect(try casa.leer("\(Self.raiz)/codex/estado/brida.config.toml").contains("model = \"modelo-b\""))
        #expect(try casa.almacen.decisiones().conexiones["codex"] .map { "\($0.modelo.idBackend) \($0.automatica)" } == "modelo-b true")
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(!casa.existe(".claude") && !casa.existe(".codex"))
    }

    @Test("Manda el modelo que la persona usa en OMP; sin él, el más capaz de los instalados, como en el resto de Brida")
    func modeloRecomendado() throws {
        let casa = try CasaHarnesses(modelos: [], instalados: ["claude"])
        try casa.escribirCatalogo(["modelo-a", "modelo-b", "modelo-c"], pesos: ["modelo-a": 8, "modelo-b": 20.5])
        #expect(casa.conector.revisar().conectados == [.init(harness: "Claude Code", modelo: "Modelo Modelo B")])
        // Lo eligió Brida, así que la persona lo puede cambiar o deshacer como cualquier otra conexión.
        #expect(try casa.almacen.decisiones().conexiones["claude-code"]?.automatica == true)

        try casa.almacen.deshacer(harnessID: "claude-code")
        try casa.escribirCatalogo(["modelo-b", "modelo-a"])
        #expect(try casa.conector.preparar(.conectar, harness: "claude-code").modelo?.idBackend == "modelo-a", "a igual peso, por id")
    }

    @Test("El modelo de OMP manda aunque haya otro mayor")
    func modeloDeOMP() throws {
        let casa = try CasaHarnesses(modelos: [], instalados: ["claude"])
        try casa.escribirCatalogo(["modelo-a", "modelo-b"], pesos: ["modelo-a": 40, "modelo-b": 8])
        try casa.escribir(".omp/agent/config.yml", "modelRoles:\n  default: local-mcode/modelo-b:high\n  smol: otro/x\n")
        #expect(casa.conector.revisar().conectados == [.init(harness: "Claude Code", modelo: "Modelo Modelo B")])
    }

    @Test("Con un solo modelo no hay nada que decidir, y sin modelos no se hace nada")
    func unSoloModelo() throws {
        let casa = try CasaHarnesses(modelos: [], instalados: ["codex"])
        #expect(casa.conector.revisar() == RevisionHarnesses())
        try casa.escribirCatalogo(["modelo-a"])
        #expect(casa.conector.revisar().conectados.count == 1)
    }

    @Test("Lo que la persona desconecta no se vuelve a conectar solo")
    func respetaDesconexion() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        _ = casa.conector.revisar()
        try casa.almacen.deshacer(harnessID: "codex")
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(!casa.existe("\(Self.raiz)/codex"))
    }

    @Test("Una configuración ajena se conserva byte a byte, y el aviso se puede descartar")
    func configuracionAjena() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["crush"])
        let ruta = ".config/crush/crush.json"
        let mia = "{\"providers\": {\"brida-local\": {\"name\": \"lo mío\"}}}"
        try casa.escribir(ruta, mia)
        let revision = casa.conector.revisar()
        #expect(revision.conectados.isEmpty)
        #expect(revision.avisos.map(\.id) == ["ajena:crush"])
        #expect(try casa.leer(ruta) == mia)
        try casa.conector.descartar("ajena:crush")
        #expect(casa.conector.revisar().avisos.isEmpty)
    }

    @Test("Un perfil automático editado a mano no se rehace aunque su modelo desaparezca")
    func perfilEditado() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        _ = casa.conector.revisar()
        let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
        try casa.escribir(ruta, "model = \"el-mío\"\n")
        try casa.escribirCatalogo(["modelo-b"])
        #expect(casa.conector.revisar().avisos.map(\.id) == ["ajena:codex"])
        #expect(try casa.leer(ruta) == "model = \"el-mío\"\n")
    }

    @Test("Si desaparece el modelo, se rehace lo automático y se respeta lo que eligió la persona")
    func rehaceSoloLoAutomatico() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex", "aider"])
        try casa.almacen.aplicar(casa.almacen.preparar(harnessID: "aider", perfil: perfil("aider")), automatica: false)
        #expect(casa.conector.revisar().conectados.map(\.harness) == ["Codex"])
        let conversacion = "\(Self.raiz)/codex/estado/sessions/una.jsonl"
        try casa.escribir(conversacion, "{}\n")
        try casa.escribirCatalogo(["modelo-b"])
        #expect(casa.conector.revisar().conectados == [.init(harness: "Codex", modelo: "Modelo Modelo B")])
        #expect(casa.existe(conversacion), "Cambiar de modelo no puede llevarse las conversaciones")
        #expect(try casa.leer("\(Self.raiz)/codex/estado/brida.config.toml").contains("modelo-b"))
        #expect(try casa.leer("\(Self.raiz)/aider.conf.yml").contains("modelo-a"))
        try casa.almacen.deshacer(harnessID: "codex")
        #expect(!casa.existe("\(Self.raiz)/codex"))
    }

    @Test("Elegir otro modelo en un harness ya conectado cambia el perfil y conserva las conversaciones")
    func cambiaDeModeloAMano() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex", "opencode"])
        #expect(casa.conector.revisar().conectados.count == 2)
        let conversacion = "\(Self.raiz)/codex/estado/sessions/una.jsonl"
        try casa.escribir(conversacion, "{}\n")
        try casa.escribirCatalogo(["modelo-b", "modelo-c"])
        // El que tenían ya no está y nadie lo había elegido: Brida pasa al mejor de los que quedan.
        #expect(casa.conector.revisar().conectados.map(\.modelo) == ["Modelo Modelo B", "Modelo Modelo B"])

        for (id, archivo) in [("codex", "\(Self.raiz)/codex/estado/brida.config.toml"),
                              ("opencode", ".config/opencode/opencode.json")] {
            let plan = try casa.almacen.preparar(harnessID: id, perfil: perfil(id, modelo: "modelo-c"))
            #expect(plan.lineasDiff.contains { $0.hasPrefix("-") && $0.contains("modelo-b") }, "\(id)")
            #expect(plan.lineasDiff.contains { $0.hasPrefix("+") && $0.contains("modelo-c") }, "\(id)")
            try casa.almacen.aplicar(plan, automatica: false)
            let escrito = try casa.leer(archivo)
            #expect(escrito.contains("modelo-c") && !escrito.contains("modelo-b"), "\(id)")
        }
        #expect(casa.existe(conversacion))
        #expect(casa.conector.revisar() == RevisionHarnesses(), "Lo que elige la persona ya no se toca ni se avisa")

        try casa.almacen.deshacer(harnessID: "codex")
        try casa.almacen.deshacer(harnessID: "opencode")
        #expect(try !casa.almacen.estaConectado("opencode"))
        #expect(!casa.existe("\(Self.raiz)/codex"))
    }

    @Test("Elegir en Brida el modelo que ya tiene el harness deja apuntado que lo eligió la persona",
          arguments: ["codex", "opencode"])
    func elegirElQueYaTiene(id: String) throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: [id])
        #expect(casa.conector.revisar().conectados.count == 1)
        var elegido = "modelo-a"
        if id == "codex" {
            elegido = "modelo-b"
            let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
            try casa.escribir(ruta, casa.leer(ruta).replacingOccurrences(of: "modelo-a", with: elegido))
        }
        let nuevo = try perfil(id, modelo: elegido, nombre: "Modelo \(elegido)", api: casa.api)
        let plan = try casa.almacen.preparar(harnessID: id, perfil: nuevo)
        #expect(plan.lineasDiff.count == 1 && plan.lineasDiff.allSatisfy { !$0.hasPrefix("+") && !$0.hasPrefix("-") })
        try casa.almacen.aplicar(plan, automatica: false)
        let conexion = try #require(casa.almacen.decisiones().conexiones[id])
        #expect(conexion.modelo.idBackend == elegido && !conexion.automatica)
        #expect(throws: (any Error).self, "Repetirlo ya no tiene nada que guardar") {
            try casa.almacen.preparar(harnessID: id, perfil: nuevo)
        }

        try casa.escribirCatalogo(["modelo-c"])
        #expect(casa.conector.revisar() == RevisionHarnesses(), "Lo que elige la persona ni se rehace ni se avisa")
        let cambio = try casa.almacen.preparar(harnessID: id, perfil: perfil(id, modelo: "modelo-c", api: casa.api),
                                               respetandoEdiciones: true)
        #expect(cambio.lineasDiff.contains { $0.hasPrefix("+") && $0.contains("modelo-c") })
    }

    @Test("Si no se puede leer lo que decidió la persona, no se conecta nada y se dice")
    func avisaDecisionesIlegibles() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["codex"])
        try casa.escribir("Library/Application Support/Brida/Harnesses/decisiones.json", "{roto")
        #expect(casa.conector.revisar().avisos.map(\.id) == ["decisiones"])
        #expect(!casa.existe(Self.raiz))
    }

    @Test("MiniMax Code, OMP y Gentle Shell los configura el backend: aquí no se tocan")
    func noTocaLosDelBackend() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["omp", "gentle-shell"])
        try casa.instalar("Library/pnpm/bin/mcode")
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(!casa.existe(Self.raiz))
    }

    @Test("OpenCode tiene un solo dueño: lo que conecta Brida se queda y se deshace, y lo del backend no se repite")
    func openCodeUnDueno() throws {
        let ruta = ".config/opencode/opencode.json"
        let delBackend = "{\n  // mío\n  \"provider\": {\"local-herdr\": {\"name\": \"Local\"}},\n}\n"
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["opencode"])
        #expect(casa.conector.revisar().conectados.count == 1)
        let conectado = try casa.leer(ruta)
        try casa.escribir(ruta, String(conectado.dropLast(2)) + ", \"provider\": {\"local-herdr\": {}}}\n")
        #expect(casa.conector.revisar() == RevisionHarnesses())
        #expect(try casa.leer(ruta).contains("brida-local"))
        #expect(try casa.almacen.estaConectado("opencode"))
        try casa.almacen.deshacer(harnessID: "opencode")
        #expect(try !casa.leer(ruta).contains("brida-local"))

        let anterior = try CasaHarnesses(modelos: ["modelo-a"], instalados: ["opencode"])
        try anterior.escribir(ruta, delBackend)
        #expect(anterior.conector.revisar() == RevisionHarnesses())
        #expect(try anterior.leer(ruta) == delBackend)
    }

    @Test("Una app de agente sin su orden de terminal no se conecta; un editor sí")
    func aplicacionesSinOrden() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: [])
        for app in ["Hermes.app", "OpenClaw.app", "Zed.app"] {
            try FileManager.default.createDirectory(at: casa.hogar.appending(path: "Applications/\(app)"), withIntermediateDirectories: true)
        }
        #expect(casa.conector.revisar().conectados.map(\.harness) == ["Zed Agent"])
    }

    @Test("Detectar un harness no lo ejecuta")
    func detectarNoEjecuta() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a"], instalados: [])
        try casa.instalar(".local/bin/codex", guion: "#!/bin/sh\ntouch \"\(casa.hogar.path)/ejecutado\"\n")
        #expect(casa.conector.revisar().conectados.count == 1)
        #expect(!casa.existe("ejecutado"))
    }

    // MARK: Lo que pide la persona

    @Test("Conectar, cambiar de modelo y desconectar usan el perfil de la app y dejan la carpeta como estaba")
    func conexionPedida() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["codex"])
        let antes = try casa.archivos()
        let conectar = try casa.conector.preparar(.conectar, harness: "codex", modelo: "modelo-a")
        #expect(try casa.archivos() == antes, "preparar no escribe")
        #expect(conectar.comandoInicio?.contains("codex --profile brida") == true)
        try casa.conector.aplicar(.conectar, harness: "codex", modelo: "modelo-a", huella: conectar.huella)
        let ruta = "\(Self.raiz)/codex/estado/brida.config.toml"
        #expect(try casa.leer(ruta).contains("model = \"modelo-a\""))

        let cambiar = try casa.conector.preparar(.cambiarModelo, harness: "codex", modelo: "modelo-b")
        #expect(cambiar.modeloAnterior?.idBackend == "modelo-a" && cambiar.huella != conectar.huella)
        try casa.conector.aplicar(.cambiarModelo, harness: "codex", modelo: "modelo-b", huella: cambiar.huella)
        #expect(try casa.leer(ruta).contains("model = \"modelo-b\""))
        let fila = try #require(try casa.conector.conexiones().first)
        #expect(fila.harness == "codex" && fila.modelo?.idBackend == "modelo-b" && !fila.elegidoPorBrida)

        let desconectar = try casa.conector.preparar(.desconectar, harness: "codex")
        #expect(desconectar.carpetaQueSeBorra == "\(Self.raiz)/codex", "hay que avisar de que se borran sus conversaciones")
        try casa.conector.aplicar(.desconectar, harness: "codex", huella: desconectar.huella)
        #expect(try casa.archivos() == antes)
    }

    @Test("Lo que el programa usa por su cuenta se lee de su configuración, y solo cuenta si es un modelo de Brida")
    func configuracionPropia() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["codex", "claude", "hermes"])
        func propio(_ id: String) throws -> String? {
            try casa.conector.conexiones().first { $0.harness == id }?.modeloPropio?.idBackend
        }
        try casa.escribir(".hermes/config.yaml", """
        model:
          default: modelo-b
          provider: custom
          base_url: http://127.0.0.1:8796/v1
          api_key: secreta
        fallback_providers: []

        """)
        try casa.escribir(".codex/config.toml", "model = \"gpt-6-luna\"\n\n[projects.\"/x\"]\ntrust_level = \"trusted\"\n")
        try casa.escribir(".claude/settings.json", "{\"model\": \"opus[1m]\"}")
        #expect(try propio("hermes") == "modelo-b")
        #expect(try propio("codex") == nil && propio("claude-code") == nil)

        try casa.escribir(".hermes/config.yaml", "model:\n  default: modelo-b\n  base_url: https://api.ejemplo.com/v1\n")
        #expect(try propio("hermes") == nil, "el mismo nombre en un servidor de fuera no es el de Brida")
        try casa.escribir(".codex/config.toml", """
        model = "modelo-a"
        model_provider = "casa"
        [model_providers.casa]
        base_url = "http://localhost:8790/v1"

        """)
        try casa.escribir(".claude/settings.json",
                          "{\"env\": {\"ANTHROPIC_BASE_URL\": \"http://127.0.0.1:8920\", \"ANTHROPIC_MODEL\": \"modelo-b\"}}")
        #expect(try propio("codex") == "modelo-a" && propio("claude-code") == "modelo-b")
    }

    @Test("Si el modelo se cambia dentro del programa, se dice el que lleva ahora su perfil", arguments: ["hermes", "codex", "claude-code"])
    func modeloCambiadoEnElPerfil(_ id: String) throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["codex", "claude", "hermes"])
        let vista = try casa.conector.preparar(.conectar, harness: id, modelo: "modelo-a")
        try casa.conector.aplicar(.conectar, harness: id, modelo: "modelo-a", huella: vista.huella)
        func ahora() throws -> EstadoConexionPersona { try #require(try casa.conector.conexiones().first { $0.harness == id }) }
        #expect(try ahora().modelo?.idBackend == "modelo-a")

        let original = try casa.leer(vista.archivo)
        try casa.escribir(vista.archivo, original.replacingOccurrences(of: "modelo-a", with: "modelo-b"))
        #expect(try ahora().modelo?.idBackend == "modelo-b" && !ahora().faltaModelo)
        try casa.escribir(vista.archivo, original.replacingOccurrences(of: "modelo-a", with: "modelo-c"))
        #expect(try ahora().faltaModelo, "un modelo que no está en este Mac no se anuncia como listo")

        // Otro proveedor elegido dentro, o el perfil borrado: ya no es de Brida, y «Usar el modelo elegido» lo rehace.
        for otro in [original.replacingOccurrences(of: "127.0.0.1", with: "api.ejemplo.com"), nil] {
            if let otro { try casa.escribir(vista.archivo, otro) } else {
                try FileManager.default.removeItem(at: casa.almacen.hogar.appending(path: vista.archivo))
            }
            #expect(try ahora().perfilCambiado && ahora().modelo == nil)
            try casa.almacen.aplicar(casa.almacen.preparar(harnessID: id, perfil: perfil(id)), automatica: false)
            #expect(try !ahora().perfilCambiado && ahora().modelo?.idBackend == "modelo-a")
        }
        try FileManager.default.removeItem(at: casa.almacen.hogar.appending(path: vista.archivo))
        try casa.almacen.deshacer(harnessID: id)
        #expect(try !ahora().conectado, "sin su archivo, también se puede quitar")
    }

    @Test("El modelo se llama como en el catálogo de ahora, y si ya no está se dice")
    func nombreDelCatalogoDeAhora() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["codex"])
        let vista = try casa.conector.preparar(.conectar, harness: "codex", modelo: "modelo-a")
        try casa.conector.aplicar(.conectar, harness: "codex", modelo: "modelo-a", huella: vista.huella)
        try casa.escribir(".minimax/modelos-locales.json",
                          "{\"modelos\": {\"modelo-a\": {\"nombre\": \"Nombre nuevo\", \"contexto\": 40000}}}")
        let ahora = try #require(try casa.conector.conexiones().first)
        #expect(ahora.modelo?.nombre == "Nombre nuevo" && !ahora.faltaModelo)
        try casa.escribirCatalogo(["modelo-b"])
        #expect(try casa.conector.conexiones().first?.faltaModelo == true)
    }

    @Test("Si algo cambió desde la aprobación, no se aplica nada")
    func conexionConOtraHuella() throws {
        let casa = try CasaHarnesses(modelos: ["modelo-a", "modelo-b"], instalados: ["codex"])
        let vista = try casa.conector.preparar(.conectar, harness: "codex", modelo: "modelo-a")
        #expect(throws: ErrorConexionHarness.cambioDesdeLaAprobacion) {
            try casa.conector.aplicar(.conectar, harness: "codex", modelo: "modelo-b", huella: vista.huella)
        }
        #expect(try !casa.almacen.estaConectado("codex"))
    }

    @Test("Lo que no se puede hacer se explica: sin instalar, sin conectar, ya conectado, modelo que falta y ajustes a mano")
    func conexionRechazada() throws {
        let casa = try CasaHarnesses(modelos: [], instalados: ["opencode"])
        let conector = casa.conector
        #expect(throws: ErrorConexionHarness.desconocido("inventado")) { try conector.preparar(.conectar, harness: "inventado") }
        #expect(throws: ErrorConexionHarness.sinConectar("OpenCode")) { try conector.preparar(.desconectar, harness: "opencode") }
        #expect(throws: ErrorConexionHarness.sinModelos) { try conector.preparar(.conectar, harness: "opencode") }
        try casa.escribirCatalogo(["modelo-a", "modelo-b"])
        #expect(throws: ErrorConexionHarness.modeloDesconocido("modelo-z")) {
            try conector.preparar(.conectar, harness: "opencode", modelo: "modelo-z")
        }
        #expect(throws: ErrorConexionHarness.self) { try conector.preparar(.conectar, harness: "codex", modelo: "modelo-a") }

        let cambio = try conector.preparar(.conectar, harness: "opencode", modelo: "modelo-a")
        try conector.aplicar(.conectar, harness: "opencode", modelo: "modelo-a", huella: cambio.huella)
        #expect(throws: ErrorConexionHarness.yaConectado(nombre: "OpenCode", modelo: "Modelo Modelo A")) {
            try conector.preparar(.conectar, harness: "opencode", modelo: "modelo-b")
        }
        #expect(throws: ErrorConexionHarness.mismoModelo(nombre: "OpenCode", modelo: "Modelo Modelo A")) {
            try conector.preparar(.cambiarModelo, harness: "opencode", modelo: "modelo-a")
        }
        try casa.escribir(cambio.archivo, casa.leer(cambio.archivo).replacingOccurrences(of: "127.0.0.1", with: "192.0.2.1"))
        #expect(throws: ErrorConexionHarness.editadoPorLaPersona("OpenCode")) {
            try conector.preparar(.cambiarModelo, harness: "opencode", modelo: "modelo-b")
        }
    }

    private func perfil(
        _ id: String, modelo: String = "modelo-a", nombre: String = "Modelo",
        endpoint: String = "http://127.0.0.1:8790/v1",
        api: ApiUnificadaHarness = ApiUnificadaHarness(control: URL(filePath: "/Apps/Brida.app/modelos-control"), puerto: 8920)
    ) throws -> PerfilConfiguracionHarness {
        let harness = try #require(CatalogoHarnesses.buscar(id: id))
        let servidor = try #require(URL(string: endpoint))
        return try #require(ConstructorPerfilHarness.construir(
            harness: harness,
            modelo: ModeloPerfilHarness(idBackend: modelo, nombre: nombre, contexto: 40_000, vision: false),
            endpoint: servidor, api: api, admiteHerramientas: true))
    }
}

/// Carpeta personal inventada: nada de lo que hacen estas pruebas sale de ella.
private final class CasaHarnesses {
    let hogar: URL
    static let control = "Apps/Brida.app/modelos-control"
    let almacen: AlmacenPerfilesHarness
    var conector: ConectorHarnesses { conector(control: Self.control) }
    var api: ApiUnificadaHarness { ApiUnificadaHarness(control: hogar.appending(path: Self.control), puerto: 8920) }
    private let catalogo: URL

    init(modelos: [String] = ["modelo-a"], instalados: [String] = []) throws {
        hogar = FileManager.default.temporaryDirectory
            .appending(path: "casa-harness-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: hogar, withIntermediateDirectories: true)
        catalogo = hogar.appending(path: ".minimax/modelos-locales.json")
        almacen = AlmacenPerfilesHarness(hogar: hogar)
        try escribirCatalogo(modelos)
        try instalar(Self.control)
        for orden in instalados { try instalar(".local/bin/\(orden)") }
    }

    func conector(control: String) -> ConectorHarnesses {
        ConectorHarnesses(almacen: almacen, localizador: LocalizadorHarness(hogar: hogar, entorno: [:]), catalogoModelos: catalogo,
                          control: hogar.appending(path: control), carpetaEstado: hogar.appending(path: "estado"))
    }

    func publicarPuerto(_ puerto: Int) throws { try escribir("estado/unificada-puerto.json", "{\n \"puerto\": \(puerto)\n}\n") }

    func mudarGestor(_ instancia: String, a puerto: Int) throws {
        try escribir(".config/modelos-locales/instancias.json",
                     "{\"\(instancia)\": {\"puerto\": \(puerto), \"backend\": 8791}}")
    }

    /// Deja las conexiones como las guardaba una Brida anterior.
    func olvidarServidores() throws {
        let ruta = "Library/Application Support/Brida/Harnesses/decisiones.json"
        var raiz = try #require(JSONSerialization.jsonObject(with: Data(leer(ruta).utf8)) as? [String: Any])
        var conexiones = try #require(raiz["conexiones"] as? [String: [String: Any]])
        for id in conexiones.keys { conexiones[id]?["servidor"] = nil }
        raiz["conexiones"] = conexiones
        try escribir(ruta, String(decoding: JSONSerialization.data(withJSONObject: raiz), as: UTF8.self))
    }

    func permisos(_ modo: Int, _ relativo: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: modo], ofItemAtPath: hogar.appending(path: relativo).path)
    }

    func fecha(_ relativo: String) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: hogar.appending(path: relativo).path)[.modificationDate] as? Date
    }

    func escribirCatalogo(_ modelos: [String], pesos: [String: Double] = [:]) throws {
        let fichas = Dictionary(uniqueKeysWithValues: modelos.map {
            ($0, ["nombre": "Modelo \($0)", "contexto": 40_000, "pesos_gib": pesos[$0] ?? 0] as [String: Any])
        })
        try escribir(".minimax/modelos-locales.json",
                     String(decoding: JSONSerialization.data(withJSONObject: ["modelos": fichas]), as: UTF8.self))
    }

    func instalar(_ relativo: String, guion: String = "#!/bin/sh\nexit 0\n") throws {
        try escribir(relativo, guion)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hogar.appending(path: relativo).path)
    }

    func escribir(_ relativo: String, _ texto: String) throws {
        let url = hogar.appending(path: relativo)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(texto.utf8).write(to: url)
    }

    func leer(_ relativo: String) throws -> String { try String(contentsOf: hogar.appending(path: relativo), encoding: .utf8) }
    func existe(_ relativo: String) -> Bool { FileManager.default.fileExists(atPath: hogar.appending(path: relativo).path) }

    /// Todos los archivos salvo el registro propio de Brida.
    func archivos() throws -> Set<String> {
        Set(try FileManager.default.subpathsOfDirectory(atPath: hogar.path).filter { relativo in
            var esCarpeta: ObjCBool = false
            return FileManager.default.fileExists(atPath: hogar.appending(path: relativo).path, isDirectory: &esCarpeta)
                && !esCarpeta.boolValue && !relativo.hasPrefix("Library/Application Support/Brida")
        })
    }

    deinit { try? FileManager.default.removeItem(at: hogar) }
}
