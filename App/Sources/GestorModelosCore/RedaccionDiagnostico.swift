//
//  RedaccionDiagnostico.swift — un diagnóstico copiado no lleva rutas, cuentas ni claves de nadie
//

import Foundation

public enum RedaccionDiagnostico {
    /// Sustituye rutas del usuario, nombre de cuenta y credenciales por marcas.
    public static func redactar(
        _ entrada: String, usuario: String = NSUserName(), carpetaPersonal: String = NSHomeDirectory()
    ) -> String {
        var texto = entrada
        // Credenciales primero: pueden ir dentro de una ruta o de una URL.
        for (patron, plantilla) in patronesDeClaves {
            texto = patron.stringByReplacingMatches(
                in: texto, range: NSRange(texto.startIndex..., in: texto), withTemplate: plantilla)
        }
        // Rutas del usuario: la carpeta real y cualquier /Users/<cuenta>.
        if carpetaPersonal.count > 1 {
            texto = texto.replacingOccurrences(of: carpetaPersonal, with: "~")
        }
        for (patron, plantilla) in patronesDeRutas {
            texto = patron.stringByReplacingMatches(
                in: texto, range: NSRange(texto.startIndex..., in: texto), withTemplate: plantilla)
        }
        if usuario.count >= 3, let patron = try? NSRegularExpression(
            pattern: "\\b\(NSRegularExpression.escapedPattern(for: usuario))\\b", options: .caseInsensitive) {
            texto = patron.stringByReplacingMatches(
                in: texto, range: NSRange(texto.startIndex..., in: texto), withTemplate: TextosZona02e.t("diagnostico.oculto.usuario"))
        }
        return texto
    }

    private static func compilar(_ pares: [(String, String)], opciones: NSRegularExpression.Options = [])
        -> [(NSRegularExpression, String)] {
        pares.compactMap { patron, plantilla in
            (try? NSRegularExpression(pattern: patron, options: opciones)).map { ($0, plantilla) }
        }
    }

    private static var patronesDeClaves: [(NSRegularExpression, String)] {
        compilar([
            // Cabeceras: «Bearer abc…», «Basic abc…».
            ("\\b(bearer|basic)\\s+[A-Za-z0-9._~+/=\\-]{8,}", TextosZona02e.t("diagnostico.oculto.cabecera")),
            // Prefijos conocidos: Hugging Face, OpenAI/Anthropic, GitHub, Slack, AWS.
            ("\\b(?:hf|sk|pk|rk)[_-][A-Za-z0-9_\\-]{16,}", TextosZona02e.t("diagnostico.oculto.clave")),
            ("\\bgh[pousr]_[A-Za-z0-9]{20,}|\\bgithub_pat_[A-Za-z0-9_]{20,}|\\bxox[abprs]-[A-Za-z0-9-]{10,}|\\bAKIA[0-9A-Z]{16}\\b",
             TextosZona02e.t("diagnostico.oculto.clave")),
            // JWT.
            ("\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}", TextosZona02e.t("diagnostico.oculto.clave")),
            // «token=…», «"api_key": "…"», «password: …».
            ("\\b(api[_-]?key|access[_-]?token|auth[_-]?token|token|secret|password|passwd|clave|contraseña|authorization|cookie|session)([\"']?\\s*[=:]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,;&\"']+)",
             "$1$2" + TextosZona02e.t("diagnostico.oculto.valor")),
            // Cadenas largas opacas: hexadecimales y alfanuméricas con cifras y letras.
            ("\\b[A-Fa-f0-9]{32,}\\b", TextosZona02e.t("diagnostico.oculto.clave")),
            ("\\b(?=[A-Za-z0-9]*\\d)(?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{32,}\\b", TextosZona02e.t("diagnostico.oculto.clave")),
        ], opciones: [.caseInsensitive])
    }

    private static let patronesDeRutas = compilar([
        ("/Users/[^/\\s\"'<>)\\]]+", "~"),
        ("/home/[^/\\s\"'<>)\\]]+", "~"),
    ])
}
