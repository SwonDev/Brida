//
//  PoliticaOrigenX.swift — qué páginas pueden cargarse en la vista de X y qué mensajes puede enviar
//
//  Solo el marco principal de una página de X, por HTTPS, puede guardar nada. La vista de X solo
//  carga dominios de X: cualquier otra navegación se corta, y el enlace que pulsa el usuario se
//  abre fuera. Los inicios de sesión de terceros (Google, Apple) no cargan dentro de la vista.
//  La muestra local existe únicamente en el build de pruebas.
//
import Foundation

public enum PoliticaOrigenX {
    /// Dominios de X: su página y sus subdominios. Donde actúa el script de captura.
    public static let hostsDePagina = ["x.com", "twitter.com"]

    /// Inicios de sesión de terceros. La vista no los carga: se cortan y la vista lo explica al usuario.
    public static let hostsLoginTercero = ["accounts.google.com", "appleid.apple.com", "idmsa.apple.com"]

    /// Si la URL es un inicio de sesión de Google o Apple. Solo cuenta por HTTPS.
    public static func esLoginDeTercero(host: String, esquema: String) -> Bool {
        esquema == "https" && esHost(host, en: hostsLoginTercero)
    }

    /// - Parameters:
    ///   - host: host del origen del mensaje (`frameInfo.securityOrigin.host`).
    ///   - esquema: esquema del origen (`frameInfo.securityOrigin.protocol`).
    ///   - marcoPrincipal: si el mensaje viene del marco principal.
    ///   - permiteMuestraLocal: `true` solo en el build de pruebas, con el HTML de muestra.
    public static func aceptaMensaje(host: String, esquema: String, marcoPrincipal: Bool, permiteMuestraLocal: Bool) -> Bool {
        guard marcoPrincipal else { return false }
        if esquema == "https" {
            return esHost(host, en: hostsDePagina)
        }
        return esquema == "file" && permiteMuestraLocal
    }

    /// Si el script de captura debe inyectarse en esta página: solo en X (o en la muestra de pruebas).
    public static func debeInyectarCaptura(host: String, esquema: String, permiteMuestraLocal: Bool) -> Bool {
        if esquema == "https" {
            return esHost(host, en: hostsDePagina)
        }
        return esquema == "file" && permiteMuestraLocal
    }

    /// Si la vista puede cargar esta URL. Cubre enlaces, formularios, scripts y redirecciones de
    /// cualquier marco, porque la decisión se toma en cada navegación y en cada respuesta.
    /// `about:blank` no sale de la máquina.
    public static func permiteNavegacion(host: String, esquema: String, permiteMuestraLocal: Bool) -> Bool {
        switch esquema {
        case "https":
            return esHost(host, en: hostsDePagina)
        case "about":
            return true
        case "file":
            return permiteMuestraLocal
        default:
            return false
        }
    }

    private static func esHost(_ host: String, en dominios: [String]) -> Bool {
        let minusculas = host.lowercased()
        return dominios.contains { minusculas == $0 || minusculas.hasSuffix("." + $0) }
    }
}
