//
//  ArgumentosSesionOmp.swift — argv y entorno de la sesión omp en modo rpc.
//
//  Espejo de brida_mcp/sesion_omp.py: el agente sale aislado (sin extensiones, habilidades,
//  reglas ni herramientas propias) y el entorno es una lista blanca del padre.
//

import Foundation

nonisolated enum ArgumentosSesionOmp {
    static let variablesPermitidas = ["HOME", "LANG", "LC_ALL", "TMPDIR", "USER"]
    static let rutaSistema = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// Al arrancar, omp pide los catálogos de unos treinta proveedores de Internet, y ningún ajuste suyo lo apaga. La sesión solo
    /// habla con el servidor de modelos de este Mac: lo demás va a un proxy que no existe. El servidor de Brida no lo hereda.
    static let sinInternet = ["HTTPS_PROXY": "http://127.0.0.1:9", "HTTP_PROXY": "http://127.0.0.1:9",
                              "ALL_PROXY": "http://127.0.0.1:9", "NO_PROXY": "127.0.0.1,localhost,::1"]
    /// Sustituye a las indicaciones de omp: son para programar y ocupan siete veces más en un contexto pequeño.
    static let indicaciones = """
        Eres el Asistente de Brida, la app que gestiona los modelos de IA de este Mac. \
        Responde en el idioma de la persona, breve y claro. Para saber o hacer algo en Brida usa sus herramientas; \
        no inventes datos ni digas que algo está hecho sin verlo en su resultado. \
        Llama a los modelos por su nombre, también en las herramientas. \
        Si hay más de uno que parar, quitar o borrar, pregunta cuál. \
        Haz solo lo que se te pide, y cámbiale de pantalla solo si pide que le enseñes, abras o lleves a algo.
        """

    /// `--tools=` vacío: ninguna herramienta propia. `--no-tools` no sirve: quitaría también el MCP de Brida.
    /// `instrucciones` es el archivo con lo que la persona ha puesto en su conversación: en un argumento lo vería
    /// cualquier programa.
    static func argv(binario: String, carpetaTrabajo: String, modelo: String, instrucciones: String? = nil) -> [String] {
        [
            binario, "--mode", "rpc", "--no-session", "--no-title",
            "--no-extensions", "--no-skills", "--no-rules", "--no-context-files",
            "--no-lsp", "--no-pty", "--tools=",
            "--system-prompt=\(indicaciones)",
        ] + (instrucciones.map { ["--append-system-prompt=\($0)"] } ?? []) + ["--cwd", carpetaTrabajo, "--model", modelo]
    }

    /// `carpetaOmp` hace de `~/.omp`: registros, proceso común y ajustes no se mezclan con los del omp de la persona.
    static func entorno(origen: [String: String], agenteDir: String, carpetaOmp: String, dirBun: String? = nil) -> [String: String] {
        var entorno: [String: String] = [:]
        for clave in variablesPermitidas {
            if let valor = origen[clave] { entorno[clave] = valor }
        }
        entorno["PATH"] = dirBun.map { "\($0):\(rutaSistema)" } ?? rutaSistema
        entorno["PI_CODING_AGENT_DIR"] = agenteDir
        entorno["PI_CONFIG_DIR"] = relativa(carpetaOmp, a: origen["HOME"] ?? NSHomeDirectory())
        entorno.merge(sinInternet) { $1 }
        entorno["DO_NOT_TRACK"] = "1"
        // Auto QA envía informes de herramientas; el asistente no los emite.
        entorno["PI_AUTO_QA"] = "0"
        return entorno
    }

    /// omp cuelga su carpeta de la personal, así que se le da a partir de ella aunque esté en otro disco.
    private static func relativa(_ ruta: String, a base: String) -> String {
        let suya = URL(fileURLWithPath: ruta).standardizedFileURL.pathComponents
        let desde = URL(fileURLWithPath: base).standardizedFileURL.pathComponents
        let comunes = zip(suya, desde).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: desde.count - comunes) + suya.dropFirst(comunes)).joined(separator: "/")
    }
}
