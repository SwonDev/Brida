//
//  brida-navegador.swift — abre la página de resultados de DuckDuckGo en un WebKit de verdad y devuelve su HTML
//
//  DuckDuckGo no atiende a los programas que piden la página sin navegador. Aquí la carga el de macOS, con su
//  identificación de siempre, sin cookies, sin guardar nada y sin ejecutar el código de la página. Si aun así pide
//  demostrar que pregunta una persona, se devuelve tal cual y quien lo llama pasa a otro buscador: no se intenta pasar.
//
//  Entrada: {"consulta": "…", "plazo_s": 7} por la entrada estándar, para que la consulta no se vea en la lista de procesos.
//  Salida: {"estado": 200, "html": "…"}. Sin página, nada y código 1.
//

import AppKit
import WebKit

private struct Entrada: Decodable {
    let consulta: String
    let plazo_s: Double
}

private struct Salida: Encodable {
    let estado: Int
    let html: String
}

private let servidor = "html.duckduckgo.com"

@MainActor
private final class Navegador: NSObject, WKNavigationDelegate {
    private let vista: WKWebView
    private var estado = 0

    override init() {
        let ajustes = WKWebViewConfiguration()
        ajustes.websiteDataStore = .nonPersistent()
        ajustes.defaultWebpagePreferences.allowsContentJavaScript = false
        ajustes.mediaTypesRequiringUserActionForPlayback = .all
        vista = WKWebView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 800), configuration: ajustes)
        super.init()
        vista.navigationDelegate = self
    }

    func abrir(_ consulta: String, plazo: Double) {
        var partes = URLComponents()
        partes.scheme = "https"
        partes.host = servidor
        partes.path = "/html/"
        // `URLComponents` deja el «+» como está, y ahí significa un espacio.
        var admitidos = CharacterSet.alphanumerics
        admitidos.insert(charactersIn: "-._~")
        guard let texto = consulta.addingPercentEncoding(withAllowedCharacters: admitidos) else { exit(1) }
        partes.percentEncodedQuery = "q=\(texto)"
        guard let url = partes.url else { exit(1) }
        vista.load(URLRequest(url: url, timeoutInterval: plazo))
    }

    /// Solo la página pedida: ni otra dirección ni un marco de otro sitio.
    func webView(_ webView: WKWebView, decidePolicyFor accion: WKNavigationAction) async -> WKNavigationActionPolicy {
        accion.request.url?.host() == servidor && accion.request.url?.scheme == "https" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor respuesta: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if respuesta.isForMainFrame { estado = (respuesta.response as? HTTPURLResponse)?.statusCode ?? 0 }
        return respuesta.canShowMIMEType ? .allow : .cancel
    }

    /// En cuanto está el texto: los iconos y las imágenes no se esperan.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        Task {
            while (try? await webView.evaluateJavaScript("document.readyState")) as? String == "loading" {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let html = try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String,
                  let datos = try? JSONEncoder().encode(Salida(estado: estado, html: html)) else { exit(1) }
            FileHandle.standardOutput.write(datos)
            exit(0)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { exit(1) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { exit(1) }
}

guard let entrada = try? JSONDecoder().decode(Entrada.self, from: FileHandle.standardInput.readDataToEndOfFile()),
      !entrada.consulta.isEmpty, (1...30).contains(entrada.plazo_s) else { exit(2) }

// Sin icono en el Dock ni ventana: nadie lo ve y no quita el foco a nada.
NSApplication.shared.setActivationPolicy(.prohibited)
private let navegador = Navegador()
navegador.abrir(entrada.consulta, plazo: entrada.plazo_s)
DispatchQueue.main.asyncAfter(deadline: .now() + entrada.plazo_s) { exit(1) }
NSApplication.shared.run()
