//
//  RaizModelos.swift — la regla única de la raíz de modelos y cachés
//

import Foundation

/// Contrato de la raíz de modelos, compartido con el backend (`almacenamiento_config.raiz_modelos`).
///
/// La MISMA regla en los dos lados: lo que la app escribe como `nvme` en `raices.json` es exactamente lo que
/// deriva el backend. Con el troncal en el volumen de sistema la raíz de modelos vive en la carpeta personal
/// (`<casa>/Brida/AI`), nunca en la raíz del sistema (`/AI`), que es de solo lectura.
///
/// La prueba de contrato (`AlmacenamientoContratoRaizTests` en la app y `test_almacenamiento_config` en el
/// backend) compara lo que deriva cada lado para el troncal en el disco interno, en el volumen de datos del
/// equipo y en otro volumen.
public enum RaizModelos {
    /// Carpeta propia de Brida dentro de la carpeta personal cuando el volumen es el de sistema.
    public static let carpetaEnSistema = "Brida"
    /// Subcarpeta de modelos y cachés dentro del volumen (o de la carpeta propia).
    public static let subcarpeta = "AI"
    /// Subcarpeta de los datos propios de Brida.
    public static let subcarpetaDatos = "Datos"

    /// Ruta que nunca se puede crear ni escribir: se usa cuando la raíz derivada colgaría del volumen de sistema.
    public static let inerte = URL(fileURLWithPath: "/dev/null/Brida-raiz-no-escribible", isDirectory: true)

    /// Normaliza como `URL.standardizedFileURL` (sin resolver enlaces): quita `.`, `..` y la barra final.
    /// Una ruta relativa se devuelve tal cual: no es la raíz de un volumen y nunca se resuelve contra la carpeta
    /// actual (el backend la rechaza igual).
    static func normalizar(_ ruta: String) -> String {
        guard ruta.hasPrefix("/") else { return ruta }
        return URL(fileURLWithPath: ruta).standardizedFileURL.path
    }

    /// `true` si la ruta es `/` o cuelga directamente de `/`: ahí no se escribe nunca.
    public static func cuelgaDeLaRaizDelSistema(_ ruta: String) -> Bool {
        let normalizada = normalizar(ruta)
        return normalizada == "/" || (normalizada as NSString).deletingLastPathComponent == "/"
    }

    /// Por qué una carpeta no vale como biblioteca.
    public enum Rechazo: String, Sendable {
        case rutaNoValida = "ruta_invalida"
        case discoInternoProtegido = "disco_interno_protegido"
    }

    /// Por qué `ruta` no vale como biblioteca, o `nil` si vale. Es la única regla de la app: la usan la puesta en marcha,
    /// Ajustes y la detección. El backend tiene la suya gemela (`rutas.rechazo_de_biblioteca`), y las dos pasan los casos
    /// de `bibliotecas.json`. Vale cualquier carpeta de cualquier disco, pero no la raíz del disco ni una que cuelgue de
    /// la del sistema. Solo mira el texto: un montaje de red que no responde no puede colgarla.
    public static func rechazo(biblioteca ruta: String, protegido: Bool = false) -> Rechazo? {
        guard ruta.hasPrefix("/"), !ruta.split(separator: "/").contains("..") else { return .rutaNoValida }
        let normalizada = normalizar(ruta)
        guard !cuelgaDeLaRaizDelSistema(normalizada),
              (normalizada as NSString).deletingLastPathComponent != "/Volumes" else { return .rutaNoValida }
        return protegido && esDeEsteMac(normalizada) ? .discoInternoProtegido : nil
    }

    /// Lo que no cuelga de `/Volumes` está en el disco del Mac.
    public static func esDeEsteMac(_ ruta: String) -> Bool { !normalizar(ruta).hasPrefix("/Volumes/") }

    /// Carpeta del volumen donde Brida puede escribir. El volumen de sistema («/») no admite escrituras en su
    /// raíz: usa la carpeta personal, que está en el mismo disco. `nil` si la raíz del volumen o la carpeta
    /// personal cuelgan directamente de `/`.
    public static func raizEscribible(raizVolumen: String, carpetaPersonal: URL) -> URL? {
        let raiz = normalizar(raizVolumen)
        guard raiz.hasPrefix("/") else { return nil }
        if raiz == "/" {
            let casa = carpetaPersonal.standardizedFileURL.path
            guard casa.hasPrefix("/"), !cuelgaDeLaRaizDelSistema(casa) else { return nil }
            return URL(fileURLWithPath: casa, isDirectory: true)
        }
        guard !cuelgaDeLaRaizDelSistema(raiz) else { return nil }
        return URL(fileURLWithPath: raiz, isDirectory: true)
    }

    /// Raíz de modelos y cachés (`nvme` en `raices.json`): `<volumen>/AI`, y `<casa>/Brida/AI` cuando el
    /// volumen es el de sistema.
    public static func modelos(raizVolumen: String, carpetaPersonal: URL) -> URL? {
        guard let base = raizEscribible(raizVolumen: raizVolumen, carpetaPersonal: carpetaPersonal) else { return nil }
        let esSistema = normalizar(raizVolumen) == "/"
        let destino = (esSistema ? base.appendingPathComponent(carpetaEnSistema, isDirectory: true) : base)
            .appendingPathComponent(subcarpeta, isDirectory: true)
        return cuelgaDeLaRaizDelSistema(destino.path) ? nil : destino
    }

    /// Datos propios de Brida en el volumen: `<carpeta escribible>/Brida/Datos`.
    public static func datos(raizVolumen: String, carpetaPersonal: URL) -> URL? {
        guard let base = raizEscribible(raizVolumen: raizVolumen, carpetaPersonal: carpetaPersonal) else { return nil }
        let destino = base.appendingPathComponent(carpetaEnSistema, isDirectory: true)
            .appendingPathComponent(subcarpetaDatos, isDirectory: true)
        return cuelgaDeLaRaizDelSistema(destino.path) ? nil : destino
    }
}
