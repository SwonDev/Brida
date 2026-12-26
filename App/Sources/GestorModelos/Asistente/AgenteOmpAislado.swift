//
//  AgenteOmpAislado.swift — carpeta del agente omp aislado de la sesión del Asistente.
//
//  Espejo de `preparar_agente` de brida_mcp/sesion_omp.py: escribe solo el servidor MCP de
//  Brida y un único proveedor de modelo (el servidor local de Brida). El agente no
//  hereda proveedores, claves ni servidores MCP del perfil global de omp.
//

import Foundation
import GestorModelosCore
import OSLog

nonisolated struct ServidorMCPBrida: Equatable, Sendable {
    let python: String
    let carpetaPaquete: String
    let entorno: [String: String]

    /// El servidor verifica las decisiones con la clave pública que la app le pasa al lanzarlo (fallo cerrado).
    func conClavePublica(hex: String) -> ServidorMCPBrida {
        ServidorMCPBrida(python: python, carpetaPaquete: carpetaPaquete,
                         entorno: entorno.merging([VariableClavePublicaMCP.nombre: hex]) { _, nueva in nueva })
    }

    /// Herramientas de la persona para esta sesión. Con lista, fija
    /// BRIDA_HERRAMIENTAS_PERSONA a los nombres unidos por comas (lista vacía = sin
    /// herramientas). `nil` quita la variable: catálogo completo, sesión sin persona.
    func conHerramientasPersona(_ herramientas: [String]?) -> ServidorMCPBrida {
        guard let herramientas else {
            return ServidorMCPBrida(python: python, carpetaPaquete: carpetaPaquete,
                                    entorno: entorno.filter { $0.key != VariableHerramientasPersonaMCP.nombre })
        }
        return ServidorMCPBrida(python: python, carpetaPaquete: carpetaPaquete,
                                entorno: entorno.merging(
                                    [VariableHerramientasPersonaMCP.nombre: herramientas.joined(separator: ",")]) { _, nueva in nueva })
    }
}

nonisolated enum VariableClavePublicaMCP {
    /// Debe coincidir con `VARIABLE_CLAVE_PUBLICA` de brida_mcp/__main__.py.
    static let nombre = "BRIDA_CLAVE_PUBLICA_APP"
}

nonisolated enum VariableHerramientasPersonaMCP {
    /// Debe coincidir con `VARIABLE_HERRAMIENTAS_PERSONA` de brida_mcp/servidor.py.
    static let nombre = "BRIDA_HERRAMIENTAS_PERSONA"
}

/// Lo que ya ha entrado en la conversación y cambia lo que las herramientas pueden hacer sin preguntar. Es un archivo vacío que
/// lee `brida_mcp/marcas.py`, y así vale también con la sesión ya abierta.
nonisolated enum MarcaSesionAsistente: String, CaseIterable, Sendable {
    static let variable = "BRIDA_MARCAS_SESION"
    /// Texto que no han escrito ni la persona ni Brida: desde ahí, cada cambio espera su permiso.
    case deFuera = "texto-de-fuera"
    /// Algo de la persona: desde ahí, lo que manda texto a Internet lo enseña antes.
    case privado = "algo-privado"
    /// Lo de este turno se ha oído, no escrito: lo que no tiene vuelta fácil se enseña antes de hacerlo. Es la única que se quita.
    case vivaVoz = "de-viva-voz"

    static func carpeta(en sesion: URL) -> URL { sesion.appendingPathComponent("marcas", isDirectory: true) }

    private func archivo(en sesion: URL) -> URL { Self.carpeta(en: sesion).appendingPathComponent(rawValue) }

    func puesta(en sesion: URL) -> Bool { FileManager.default.fileExists(atPath: archivo(en: sesion).path) }

    func poner(en sesion: URL) throws {
        guard !puesta(en: sesion) else { return }
        try Data().write(to: archivo(en: sesion))
    }

    func quitar(en sesion: URL) throws {
        guard puesta(en: sesion) else { return }
        try FileManager.default.removeItem(at: archivo(en: sesion))
    }
}

nonisolated enum AgenteOmpAislado {
    /// Una carpeta distinta por sesión evita que un arranque nuevo de omp reutilice el registro MCP que el proceso
    /// anterior ya había cerrado, y deja borrarla al cerrar sin tocar la siguiente. El nombre dice qué Brida la abrió.
    static func carpetaSesion(base: URL, proceso: Int32 = ProcessInfo.processInfo.processIdentifier, sesion: UUID = UUID()) -> URL {
        base.appendingPathComponent("\(proceso)-\(sesion.uuidString)", isDirectory: true)
    }

    /// La carpeta propia de omp, en lugar de `~/.omp`, junto a las de las sesiones.
    static func carpetaOmp(base: URL) -> URL { base.deletingLastPathComponent().appendingPathComponent("omp", isDirectory: true) }

    /// Borra lo que dejó una Brida que se cerró sin cerrar sus sesiones: guardan la persona y la memoria de la conversación.
    static func barrerAbandonadas(base: URL, viva: (Int32) -> Bool = { kill($0, 0) == 0 }) {
        let gestor = FileManager.default
        for nombre in (try? gestor.contentsOfDirectory(atPath: base.path)) ?? [] {
            if let proceso = nombre.split(separator: "-").first.flatMap({ Int32($0) }), nombre != UUID(uuidString: nombre)?.uuidString,
               viva(proceso) { continue }
            try? gestor.removeItem(at: base.appendingPathComponent(nombre))
        }
        try? gestor.removeItem(at: carpetaOmp(base: base).appendingPathComponent("logs"))
    }

    /// Ventana que se supone cuando el catálogo no dice la del modelo.
    static let contextoPorOmision = 8192
    /// Los niveles que ofrece Brida. «Desactivado» viaja como `none`: sin mandarlo, el modelo piensa lo que quiera.
    static let esfuerzos = ["low", "medium", "high"]
    /// El mismo servidor con dos nombres: por el primero no se dice cuánto pensar y vale lo que traiga el modelo; por el
    /// segundo se manda el nivel que ha elegido la persona.
    static let proveedor = "brida", proveedorConNivel = "brida-nivel"
    private static let nombreInstrucciones = "instrucciones.md"

    /// Escribe `mcp.json`, `models.yml` y, si las hay, las instrucciones de la conversación en `directorio` (0700).
    /// Devuelve el archivo de instrucciones.
    @discardableResult
    static func preparar(en directorio: URL, servidor: ServidorMCPBrida, urlModelo: String, modelos: [ModeloSesionOmp],
                         ajustes: AjustesSesionOmp = AjustesSesionOmp()) throws -> URL? {
        do {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
            let marcas = MarcaSesionAsistente.carpeta(en: directorio)
            try FileManager.default.createDirectory(at: marcas, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Con el servidor compartido, el de Brida colgaría del proceso común del omp de la persona y seguiría vivo tras cerrar.
            // Y omp guarda para más adelante los cambios de herramientas mientras el modelo tenga leída la conversación: el modelo sabría
            // que existen las del área que acaba de abrir, pero no qué datos llevan.
            try escribir(["mcp": ["shared": false], "context": ["applyToolChangesImmediately": true]],
                         en: directorio.appendingPathComponent("config.yml"))
            let mcp: [String: Any] = ["mcpServers": ["brida": [
                "type": "stdio",
                "command": servidor.python,
                "args": ["-B", "-m", "brida_mcp"],
                "cwd": servidor.carpetaPaquete,
                "env": servidor.entorno.merging([MarcaSesionAsistente.variable: marcas.path]) { $1 },
            ]]]
            func entrada(_ modelos: [ModeloSesionOmp], conNivel: Bool) -> [String: Any] {
                ["baseUrl": urlModelo, "api": "openai-completions", "auth": "none",
                 "models": modelos.map { ficha($0, ajustes, conNivel: conNivel) }]
            }
            var proveedores = [proveedor: entrada(modelos, conNivel: false)]
            let razonan = modelos.filter(\.razona)
            if !razonan.isEmpty { proveedores[proveedorConNivel] = entrada(razonan, conNivel: true) }
            try escribir(mcp, en: directorio.appendingPathComponent("mcp.json"))
            try escribir(["providers": proveedores], en: directorio.appendingPathComponent("models.yml"))
            let instrucciones = directorio.appendingPathComponent(nombreInstrucciones)
            guard !ajustes.instrucciones.isEmpty else {
                if FileManager.default.fileExists(atPath: instrucciones.path) { try FileManager.default.removeItem(at: instrucciones) }
                return nil
            }
            try escribir(Data(ajustes.instrucciones.utf8), en: instrucciones)
            return instrucciones
        } catch {
            Logger(subsystem: IdentidadBrida.aplicacion, category: "asistente-omp")
                .error("No se pudo escribir la carpeta de la sesión: \(error.localizedDescription, privacy: .public)")
            throw ErrorSesionHarness.arranqueFallido
        }
    }

    /// Un modelo tal como lo lee omp; espejo de `modelo_omp` de sesion_omp.py.
    private static func ficha(_ modelo: ModeloSesionOmp, _ ajustes: AjustesSesionOmp, conNivel: Bool) -> [String: Any] {
        let ventana = modelo.contexto ?? contextoPorOmision
        var compat: [String: Any] = ["supportsDeveloperRole": false]
        if conNivel {
            compat.merge(["thinkingFormat": "openai", "supportsReasoningEffort": true,
                          "reasoningDisableMode": "none-effort"]) { $1 }
        }
        if let muestreo = ajustes.muestreo { compat["extraBody"] = muestreo.cuerpo }
        var ficha: [String: Any] = [
            "id": modelo.id, "name": modelo.id, "reasoning": conNivel, "input": modelo.vision ? ["text", "image"] : ["text"],
            "contextWindow": ventana, "maxTokens": min(ajustes.maxTokens, ventana / 4),
            "cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0], "compat": compat,
        ]
        if conNivel { ficha["thinking"] = ["mode": "effort", "efforts": esfuerzos] }
        return ficha
    }

    private static func escribir(_ objeto: [String: Any], en archivo: URL) throws {
        try escribir(JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys]), en: archivo)
    }

    private static func escribir(_ datos: Data, en archivo: URL) throws {
        try datos.write(to: archivo, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }
}

/// Lo que omp necesita saber de un modelo del catálogo.
nonisolated struct ModeloSesionOmp: Equatable, Sendable {
    let id: String
    var contexto: Int?
    var vision = false
    /// El catálogo sabe decirle cuánto pensar.
    var razona = false
}

/// Cómo escribe el modelo. Solo viaja si la persona lo ha cambiado: si no, vale lo que el catálogo mide para cada uno.
nonisolated struct MuestreoSesionOmp: Equatable, Sendable {
    let temperatura: Double
    let topP: Double

    var cuerpo: [String: Double] { ["temperature": temperatura, "top_p": topP] }
}

/// Lo que se decide en la conversación y omp solo lee al arrancar.
nonisolated struct AjustesSesionOmp: Equatable, Sendable {
    /// Persona, memoria e instrucciones del chat.
    var instrucciones = ""
    var maxTokens = SolicitudChatVLM.maxTokensPorDefecto
    var muestreo: MuestreoSesionOmp?
}
