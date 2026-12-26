#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaAjustesDescargas.swift — ajustes de descarga de ejemplo SOLO para capturas
//
//  Acompaña a `SemillaCapturaDescargas`: con `--descargas-semilla=real` se muestran
//  ajustes sintéticos; con `backend` se leen los ajustes reales del backend de pruebas,
//  que puede usar el fichero de credenciales aislado; con `confianza` se siembra un espejo
//  sintético sin confianza para abrir su diálogo; con `vacia`, ninguna credencial. La app
//  normal nunca usa esta semilla.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaAjustesDescargas {
    /// Campo de credencial abierto en la captura: solo con la semilla «real» y
    /// `--descargas-credencial=editar`. Nunca sale de la vista ni se envía.
    static func campoCredencialEnEdicion(en argumentos: [String] = CommandLine.arguments) -> CampoAjusteDescarga? {
        guard ArgumentosCaptura.valor("descargas-semilla", en: argumentos) == "real",
              ArgumentosCaptura.valor("descargas-credencial", en: argumentos) == "editar" else { return nil }
        return .proxyHttp
    }

    /// Usuario y clave de muestra para ese campo, para que el `SecureField` muestre texto enmascarado.
    static func credencialDeMuestra(en argumentos: [String] = CommandLine.arguments) -> (usuario: String, clave: String) {
        guard campoCredencialEnEdicion(en: argumentos) != nil else { return ("", "") }
        return ("usuario-de-muestra", "clave-de-muestra")
    }

    /// Ajustes de muestra, o `nil` fuera de capturas con semilla de descargas.
    static func ajustes(en argumentos: [String] = CommandLine.arguments) -> AjustesDescargas? {
        guard let valor = ArgumentosCaptura.valor("descargas-semilla", en: argumentos) else { return nil }
        // La cola sigue siendo sintética, pero la pantalla de ajustes debe comprobar el
        // sobre y la presencia de la credencial de la copia aislada del backend.
        guard valor != "backend" else { return nil }
        let espejoDePrueba = valor == "confianza"
        return AjustesDescargas(
            hfEndpoint: espejoDePrueba ? "https://mirror.example.org" : "https://huggingface.co",
            espejoConfiable: false,
            proxyHttp: "http://proxy.example:8080",
            proxyHttps: "https://proxy-seguro.example:8443",
            limiteMiBs: 64,
            repararModelosSolo: true,
            // `desconocida`: el Llavero no se pudo consultar (nil), para la captura del aviso.
            proxyHttpCredencial: valor == "desconocida" ? nil : valor == "real",
            proxyHttpsCredencial: false)
    }
}
#endif
