//
//  VisorResultado.swift — ver lo que ha hecho una tarea si es algo que se mira: una página, un documento o una imagen
//
//  Lo ha escrito un programa: se enseña sin red, sin ejecutar nada y sin salir de su copia. Lo que se ejecuta no se abre desde aquí.
//

import GestorModelosCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ResultadoVisible: Identifiable, Equatable, Sendable {
    enum Clase: Sendable {
        case pagina, documento, imagen, texto

        var icono: IconoBrida {
            switch self {
            case .pagina: .explorador
            case .documento: .planificarDescarga
            case .imagen: .galeriaGeneraciones
            case .texto: .modalidadTexto
            }
        }
    }

    /// La copia, de la que no se sale.
    let arbol: String
    let ruta: String
    let clase: Clase
    var id: String { ruta }
    var nombre: String { PresentacionComentario.nombreVisible(RutaRevision.nombre(ruta)) }

    /// Nil si no es algo que se mire, si es un enlace o si se sale de la copia.
    nonisolated init?(arbol: String, ruta: String) {
        guard let tipo = UTType(filenameExtension: (ruta as NSString).pathExtension) else { return nil }
        if tipo.conforms(to: .html) {
            clase = .pagina
        } else if tipo.conforms(to: .pdf) {
            clase = .documento
        } else if tipo.conforms(to: .image) {
            clase = .imagen
        } else if tipo.conforms(to: .plainText), !tipo.conforms(to: .sourceCode), !tipo.conforms(to: .json), !tipo.conforms(to: .xml), !tipo.conforms(to: .yaml) {
            clase = .texto
        } else {
            return nil
        }
        let raiz = URL(fileURLWithPath: arbol, isDirectory: true).resolvingSymlinksInPath().path, url = URL(fileURLWithPath: arbol).appending(path: ruta)
        guard url.resolvingSymlinksInPath().path.hasPrefix(raiz + "/") else { return nil }
        self.arbol = arbol
        self.ruta = ruta
    }

    nonisolated var url: URL { URL(fileURLWithPath: arbol).appending(path: ruta) }
}

extension FichasTareas {
    /// Lo que se puede mirar de lo que ha cambiado: primero las páginas, como mucho ocho.
    func resultados(copia: String, arbol: String) async -> [ResultadoVisible] {
        let archivos = await rutasCambiadas(copia: copia)
        func orden(_ clase: ResultadoVisible.Clase) -> Int {
            switch clase {
            case .pagina: 0
            case .documento: 1
            case .imagen: 2
            case .texto: 3
            }
        }
        return Array(archivos.compactMap { ResultadoVisible(arbol: arbol, ruta: $0) }.sorted { (orden($0.clase), $0.ruta) < (orden($1.clase), $1.ruta) }.prefix(8))
    }
}

struct VisorResultado: View {
    let resultado: ResultadoVisible

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosTareas.t(resultado.clase == .pagina ? "visor.pagina" : "visor.archivo")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                switch resultado.clase {
                case .pagina: PaginaQuieta(resultado: resultado)
                case .documento: DocumentoPDF(url: resultado.url)
                case .imagen: ImagenResultado(url: resultado.url)
                case .texto: TextoResultado(url: resultado.url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .marcoBrida()
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 560, idealWidth: 920, minHeight: 400, idealHeight: 640)
    }
}

/// Lo que se quita y lo que se prohíbe a una página para poder enseñarla.
nonisolated enum PaginaLimpia {
    static let esquema = "brida-copia"
    /// Solo lo que sirve la copia, y nada que se ejecute, se incruste o se envíe.
    static let politica = "default-src 'none'; img-src \(esquema): data:; style-src \(esquema): 'unsafe-inline'; font-src \(esquema): data:; media-src \(esquema):; form-action 'none'; base-uri 'none'"

    /// Las que pueden pedir algo a otro sitio sin pasar por la política: un aviso de conexión ya resuelve un nombre. Una etiqueta
    /// empieza siempre por su nombre, así que cambiárselo vale también para las mal escritas.
    private static var peligrosas: Regex<(Substring, Substring)> {
        /<(link|meta|base|script|iframe|frame|object|embed|portal)/.ignoresCase().matchingSemantics(.unicodeScalar)
    }

    /// La página sin esas etiquetas. De las hojas de estilo de la copia se vuelve a escribir la suya, solo con su ruta.
    ///
    /// Se busca carácter a carácter, como lee quien la dibuja: para Swift, una letra que se une a la siguiente se tragaría el «<».
    static func limpiar(_ html: String) -> String {
        let marca: Unicode.Scalar = "\u{E000}"
        var sinMarcas = String.UnicodeScalarView()
        sinMarcas.append(contentsOf: html.unicodeScalars.lazy.filter { $0 != marca })
        var hojas: [String] = []
        let etiquetas = /<link\b[^<>]*>/.ignoresCase().matchingSemantics(.unicodeScalar)
        let esHoja = /\srel\s*=\s*["']?stylesheet["']?[\s\/>]/.ignoresCase().matchingSemantics(.unicodeScalar)
        let deDonde = /\shref\s*=\s*["']?([A-Za-z0-9._~\/%?=\-]+)["']?[\s\/>]/.ignoresCase().matchingSemantics(.unicodeScalar)
        let apartadas = String(sinMarcas).replacing(etiquetas) { hallada in
            let etiqueta = String(hallada.output)
            guard etiqueta.firstMatch(of: esHoja) != nil, let ruta = etiqueta.firstMatch(of: deDonde)?.1, !ruta.hasPrefix("//") else { return etiqueta }
            hojas.append(#"<link rel="stylesheet" href="\#(ruta)">"#)
            return "\(marca)"
        }
        // Cada marca es el sitio de una hoja, en su orden.
        var salida = String.UnicodeScalarView(), siguiente = 0
        for letra in apartadas.replacing(peligrosas, with: { "<x-\($0.1)" }).unicodeScalars {
            if letra == marca {
                salida.append(contentsOf: hojas[siguiente].unicodeScalars)
                siguiente += 1
            } else {
                salida.append(letra)
            }
        }
        return String(salida)
    }
}

/// Una página suelta. Sin JavaScript, sin red y sin seguir enlaces: todo lo que ve se lo da la copia.
private struct PaginaQuieta: NSViewRepresentable {
    let resultado: ResultadoVisible

    func makeCoordinator() -> Guarda { Guarda() }

    func makeNSView(context: Context) -> WKWebView {
        let ajustes = WKWebViewConfiguration()
        ajustes.websiteDataStore = .nonPersistent()
        ajustes.defaultWebpagePreferences.allowsContentJavaScript = false
        ajustes.setURLSchemeHandler(ServidorDeCopia(arbol: resultado.arbol), forURLScheme: PaginaLimpia.esquema)
        let web = WKWebView(frame: .zero, configuration: ajustes)
        web.navigationDelegate = context.coordinator
        var url = URLComponents()
        (url.scheme, url.host, url.path) = (PaginaLimpia.esquema, "copia", "/" + resultado.ruta)
        Task {
            // Además de la política: con la regla puesta, nada que no sea la copia llega a pedirse. Sin ella no se carga.
            guard let reglas = await Self.sinRed(), let url = url.url else { return }
            web.configuration.userContentController.add(reglas)
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}

    static func dismantleNSView(_ web: WKWebView, coordinator: Guarda) { web.stopLoading() }

    private static func sinRed() async -> WKContentRuleList? {
        let reglas = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^brida-copia:"},"action":{"type":"ignore-previous-rules"}}]"#
        do {
            return try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "brida-solo-la-copia", encodedContentRuleList: reglas)
        } catch {
            return nil
        }
    }

    final class Guarda: NSObject, WKNavigationDelegate {
        /// Solo la página que se ha abierto. Un enlace no lleva a ningún sitio.
        func webView(_: WKWebView, decidePolicyFor accion: WKNavigationAction) async -> WKNavigationActionPolicy {
            accion.navigationType == .other && accion.request.url?.scheme == PaginaLimpia.esquema ? .allow : .cancel
        }
    }
}

/// Da a la página los archivos de su copia, y solo esos.
private final class ServidorDeCopia: NSObject, WKURLSchemeHandler {
    private let raiz: URL
    /// Más grande no es algo que se mire en una página.
    private static let tope = 64 << 20

    init(arbol: String) { raiz = URL(fileURLWithPath: arbol, isDirectory: true).resolvingSymlinksInPath() }

    func webView(_: WKWebView, start tarea: any WKURLSchemeTask) {
        guard let url = tarea.request.url, let (datos, tipo) = leer(url.path) else {
            tarea.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let respuesta = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": tipo, "Content-Length": String(datos.count), "Content-Security-Policy": PaginaLimpia.politica, "X-DNS-Prefetch-Control": "off",
            "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
        ])
        guard let respuesta else { return tarea.didFailWithError(URLError(.badServerResponse)) }
        tarea.didReceive(respuesta)
        tarea.didReceive(datos)
        tarea.didFinish()
    }

    func webView(_: WKWebView, stop _: any WKURLSchemeTask) {}

    private func leer(_ ruta: String) -> (Data, String)? {
        let url = raiz.appending(path: ruta).resolvingSymlinksInPath()
        guard url.path.hasPrefix(raiz.path + "/") else { return nil }
        do {
            let datos = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard datos.isRegularFile == true, (datos.fileSize ?? .max) <= Self.tope else { return nil }
            let contenido = try Data(contentsOf: url), tipo = UTType(filenameExtension: url.pathExtension)
            guard tipo?.conforms(to: .html) == true else { return (contenido, tipo?.preferredMIMEType ?? "application/octet-stream") }
            return (Data(PaginaLimpia.limpiar(String(decoding: contenido, as: UTF8.self)).utf8), "text/html; charset=utf-8")
        } catch {
            return nil
        }
    }
}

private struct DocumentoPDF: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let vista = PDFView()
        vista.autoScales = true
        vista.document = PDFDocument(url: url)
        // Un enlace o una orden del documento no abre nada.
        vista.delegate = context.coordinator
        return vista
    }

    func updateNSView(_ vista: PDFView, context: Context) {}
    func makeCoordinator() -> Guarda { Guarda() }

    final class Guarda: NSObject, PDFViewDelegate {
        func pdfViewWillClick(onLink _: PDFView, with _: URL) {}
    }
}

private struct ImagenResultado: View {
    let url: URL
    @State private var imagen: ImagenReducida?
    @State private var leida = false

    var body: some View {
        Group {
            if let imagen {
                Image(decorative: imagen.imagen, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: CGFloat(imagen.ancho), maxHeight: CGFloat(imagen.alto))
            } else if leida {
                Text(TextosTareas.t("visor.no-se-abre")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Estilo.fondoVisorNeutro)
        .task {
            imagen = await ImagenReducida.leer(url.path, lado: 2_400)
            leida = true
        }
    }
}

private struct TextoResultado: View {
    let url: URL
    @State private var texto = ""

    /// Lo que se lee de una vez: más pararía la ventana al medirlo.
    private nonisolated static let tope = 200_000

    var body: some View {
        ScrollView(.vertical) {
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis).frame(maxWidth: 640, alignment: .leading).seleccionBrida()
                .padding(Estilo.espacioTarjeta).frame(maxWidth: .infinity, alignment: .leading)
        }
        .barrasBrida()
        .background(Estilo.superficie)
        .task { texto = await Self.leer(url) ?? TextosTareas.t("visor.no-se-abre") }
    }

    @concurrent
    private nonisolated static func leer(_ url: URL) async -> String? {
        do {
            let archivo = try FileHandle(forReadingFrom: url)
            return String(decoding: try archivo.read(upToCount: tope) ?? Data(), as: UTF8.self)
        } catch {
            return nil
        }
    }
}
