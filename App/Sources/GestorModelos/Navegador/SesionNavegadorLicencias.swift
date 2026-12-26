//
//  SesionNavegadorLicencias.swift — perfil WebKit aislado para las cuentas de proveedores.
//

import CryptoKit
import Combine
import AppKit
import Foundation
import GestorModelosCore
import WebKit

enum ProveedorNavegadorLicencias: String, CaseIterable, Identifiable, Equatable {
    case huggingFace = "huggingface"
    case civitai

    var id: String { rawValue }
    var nombre: String { self == .huggingFace ? "Hugging Face" : "Civitai" }

    var hostsPermitidos: Set<String> {
        switch self {
        case .huggingFace:
            ["huggingface.co", "www.huggingface.co", "hf.co", "auth.huggingface.co"]
        case .civitai:
            ["civitai.com", "www.civitai.com", "auth.civitai.com", "accounts.google.com",
             "github.com", "www.github.com", "discord.com", "discordapp.com"]
        }
    }

    static func para(url: URL) -> Self? {
        guard let host = url.host?.lowercased() else { return nil }
        return allCases.first { proveedor in
            switch proveedor {
            case .huggingFace: ["huggingface.co", "www.huggingface.co", "hf.co", "auth.huggingface.co"].contains(host)
            case .civitai: ["civitai.com", "www.civitai.com", "auth.civitai.com"].contains(host)
            }
        }
    }

    func permite(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.user == nil && url.password == nil
            && (url.port.map { $0 == 443 } ?? true)
            && hostsPermitidos.contains(url.host?.lowercased() ?? "")
    }

    func recurso(_ url: URL) -> String? {
        guard permite(url) else { return nil }
        let partes = url.path.split(separator: "/").map(String.init)
        switch self {
        case .huggingFace:
            guard partes.count >= 2 else { return nil }
            return "\(partes[0])/\(partes[1])"
        case .civitai:
            guard partes.count >= 2, partes[0] == "models",
                  partes[1].allSatisfy(\.isNumber) else { return nil }
            return partes[1]
        }
    }
}

/// Destino del aviso de apertura externa: la URL exacta que se abrirá y su
/// descripción para el diálogo.
struct AvisoAperturaExterna: Equatable {
    let url: URL
    let texto: String
}

enum AlmacenPerfilesNavegador {
    /// La semilla de la instancia ya separa app real, pruebas y bundles de ranura.
    /// Se deriva un identificador por proveedor para que WebKit persista dos perfiles distintos.
    static func identificador(proveedor: ProveedorNavegadorLicencias, semilla: UUID) -> UUID {
        let bytes = SHA256.hash(data: Data("brida.navegador.licencias.\(semilla.uuidString).\(proveedor.rawValue)".utf8))
        var uuid = Array(bytes.prefix(16))
        uuid[6] = (uuid[6] & 0x0F) | 0x80
        uuid[8] = (uuid[8] & 0x3F) | 0x80
        return UUID(uuid: (uuid[0], uuid[1], uuid[2], uuid[3], uuid[4], uuid[5], uuid[6], uuid[7],
                           uuid[8], uuid[9], uuid[10], uuid[11], uuid[12], uuid[13], uuid[14], uuid[15]))
    }
}

@MainActor
final class SesionNavegadorLicencias: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var web: WKWebView
    @Published private(set) var progreso = 0.0
    @Published private(set) var cargando = false
    @Published private(set) var puedeVolverAtras = false
    @Published private(set) var puedeAvanzar = false
    @Published private(set) var error: String?

    let proveedor: ProveedorNavegadorLicencias
    let identificadorPerfil: UUID
    private let almacen: WKWebsiteDataStore
    private let ejecutor: any EjecutorBackend
    private let politicaURLPrueba: ((URL) -> Bool)?
    private let permiteURL: (URL) -> Bool
    private let listas: ListasBloqueoNavegador
    private let esCapturaLocal: Bool
    private var observaciones: [NSKeyValueObservation] = []
    private var limpiandoSesion = false
    private var esperandoDestinoRedireccion = false
    private var provisionalActiva = false
    /// Último destino comprometido: la barra de dirección lo enseña y no lo pisa una
    /// carga provisional.
    @Published private(set) var urlComprometida: URL?
    /// Aviso visible de una lista que no se pudo aplicar; lo limpia solo el
    /// reintento de la próxima apertura, no `navegar`.
    @Published private(set) var avisoListas: String?
    private var listasAplicadas: [(id: String, version: String, reglas: Int)] = []
    private var nombresListas: [String: String] = [:]
    private let abrirURLExterno: (URL) -> Void
    @Published private(set) var avisoExterno: AvisoAperturaExterna?

    init(url: URL, proveedor: ProveedorNavegadorLicencias,
         identificador: UUID? = nil, almacenPrueba: WKWebsiteDataStore? = nil,
         ejecutor: any EjecutorBackend = BackendProcessRunner(),
         listasPrueba: ListasBloqueoNavegador? = nil, arrancarCarga: Bool = true,
         politicaURLPrueba: ((URL) -> Bool)? = nil, permitirPopupsDePrueba: Bool = false,
         abrirURLExterno: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.proveedor = proveedor
        self.ejecutor = ejecutor
        self.politicaURLPrueba = politicaURLPrueba
        self.abrirURLExterno = abrirURLExterno
        permiteURL = politicaURLPrueba ?? proveedor.permite
        esCapturaLocal = false
        let semilla = AlmacenWebX.identificadorDeEstaInstancia()
        identificadorPerfil = identificador ?? AlmacenPerfilesNavegador.identificador(
            proveedor: proveedor, semilla: semilla
        )
        almacen = almacenPrueba ?? WKWebsiteDataStore(forIdentifier: identificadorPerfil)
        web = Self.crearWeb(almacen: almacen, permitirPopups: permitirPopupsDePrueba)
        let storeURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Brida/Navegador/Reglas", isDirectory: true)
        listas = listasPrueba ?? ListasBloqueoNavegador(
            compilador: CompiladorWebKitListas(url: storeURL),
            activador: ActivadorBackendListas(ejecutor: ejecutor)
        )
        super.init()
        enlazar(web)
        if arrancarCarga { Task { await cargarListasYDespuesNavegar(url) } }
    }

    /// Sesión de captura: ejecutor local, reglas WebKit dobles y perfil efímero. No acepta URL.
    /// Solo la construye `RenderSinPantalla` cuando `--flujo-captura=navegador-licencia` está activo.
    init(capturaLocal: Void = ()) {
        proveedor = .huggingFace
        esCapturaLocal = true
        politicaURLPrueba = nil
        permiteURL = proveedor.permite
        abrirURLExterno = { NSWorkspace.shared.open($0) }
        identificadorPerfil = UUID()
        almacen = WKWebsiteDataStore.nonPersistent()
        ejecutor = EjecutorNavegadorCaptura()
        listas = ListasBloqueoNavegador(
            compilador: CompiladorNavegadorCaptura(), activador: ActivadorNavegadorCaptura()
        )
        web = Self.crearWeb(almacen: almacen)
        super.init()
        enlazar(web)
        Task { await cargarCapturaLocal() }
    }

    var almacenWebEsPersistente: Bool { almacen.isPersistent }

    func navegar(_ url: URL) {
        guard permiteURL(url) else {
            sembrarAviso(url)
            return
        }
        error = nil
        // El cambio KVO de `url` puede llegar antes que didStartProvisionalNavigation.
        // Marca la transición antes de pedir la carga para que la tarea MainActor no
        // publique el destino provisional como última dirección comprometida.
        provisionalActiva = true
        web.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30))
    }

    /// Siembra el aviso de apertura externa una sola vez: con un diálogo pendiente,
    /// otro destino no lo sustituye. Sin URL segura solo queda un mensaje claro.
    private func sembrarAviso(_ destino: URL) {
        guard avisoExterno == nil else { return }
        guard let segura = Self.urlExternaSegura(destino) else {
            error = TextosBrida.texto("licencia.apertura.noSegura",
                                      respaldo: "No se puede abrir fuera de Brida un enlace sin una conexión HTTPS segura.")
            return
        }
        avisoExterno = AvisoAperturaExterna(url: segura, texto: Self.descripcionApertura(segura))
    }

    func autorizarAperturaExterna(_ url: URL) {
        abrirURLExterno(url)
        avisoExterno = nil
    }

    func cancelarAperturaExterna() { avisoExterno = nil }

    /// Solo en capturas: siembra el aviso de listas sin conectar ninguna (AppEntry).
    func sembrarAvisoListasCaptura() {
        avisoListas = TextosBrida.texto(
            "licencia.listas.avisoFaltante",
            respaldo: "No se pudo aplicar la lista %@; la privacidad queda incompleta hasta reintentarla en la próxima apertura.",
            causa: "EasyList")
    }

    /// Describe el destino del aviso: el host siempre entero y en su propia línea (punycode si
    /// no es ASCII), para que el dominio real nunca quede oculto; debajo, la ruta, recortada por
    /// el medio si es larga. Ambos van codificados: un salto de línea o un carácter que invierta
    /// el texto no puede imitar otra frase del diálogo.
    static func descripcionApertura(_ url: URL) -> String {
        let componentes = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = componentes?.encodedHost ?? ""
        let ruta = componentes?.percentEncodedPath ?? ""
        guard !ruta.isEmpty, ruta != "/" else { return host }
        guard ruta.count > 48 else { return host + "\n" + ruta }
        return host + "\n" + ruta.prefix(24) + "…" + ruta.suffix(23)
    }

    func atras() { web.goBack() }
    func adelante() { web.goForward() }
    func recargar() { web.reload() }

    /// Borra solo la sesión web de este proveedor; no toca la credencial del descargador.
    /// La página se cierra primero y el dato se borra después de que termine, para que
    /// un documento vivo no reescriba cookies. WebKit no expone limpiar el historial,
    /// así que el `WKWebView` se recrea sobre el mismo almacén, con las listas
    /// reaplicadas: «Atrás» no reabre la sesión.
    func cerrarSesion() async {
        web.stopLoading()
        limpiandoSesion = true
        web.loadHTMLString("", baseURL: nil)
        let limite = Date.now.addingTimeInterval(3)
        // Sondeo cancelable con plazo: la pausa está en la lista blanca de
        // TryJustificadoS106; el límite acota la espera aunque falle.
        while web.isLoading && Date.now < limite {
            try? await Task.sleep(for: .milliseconds(50))
        }
        limpiandoSesion = false
        await almacen.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        let nueva = Self.crearWeb(almacen: almacen)
        observaciones = []
        web = nueva
        enlazar(nueva)
        puedeVolverAtras = false
        puedeAvanzar = false
        urlComprometida = nil
        // Las listas se reaplican al webview nuevo y su aviso sigue el mismo
        // contrato que en navegar: faltantes con nombre, fallo con aviso claro.
        do {
            let resultado = try await listas.aplicarActivas(listasAplicadas,
                                                            en: nueva.configuration.userContentController)
            avisoListas = Self.avisoDeAplicacion(resultado, nombresPorID: nombresListas)
        } catch {
            avisoListas = TextosBrida.texto("licencia.listas.bloqueFaltante",
                                            respaldo: "No se pudieron aplicar las listas de bloqueo.")
        }
        error = nil
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                             decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            // loadHTMLString crea una navegación about:blank dentro de la ruta
            // local autorizada. No se permite ningún destino de red en captura.
            if esCapturaLocal, action.request.url == nil || action.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            // La página en blanco de cerrarSesion se admite solo durante la limpieza
            // y una vez: la marca se consume aquí y en el marco principal.
            if limpiandoSesion, action.request.url?.absoluteString == "about:blank",
               action.targetFrame?.isMainFrame == true {
                limpiandoSesion = false
                provisionalActiva = true
                decisionHandler(.allow)
                return
            }
            guard let url = action.request.url,
                  (url.scheme?.lowercased() == "https" || politicaURLPrueba != nil) else {
                decisionHandler(.cancel)
                error = TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.001")
                return
            }
            if action.targetFrame == nil {
                guard permiteURL(url) else {
                    sembrarAviso(url)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.cancel)
                provisionalActiva = true
                webView.load(action.request)
                return
            }
            if action.targetFrame?.isMainFrame == false {
                guard permiteURL(url) else {
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.allow)
                return
            }
            guard permiteURL(url) else {
                decisionHandler(.cancel)
                // Sin gesto de la persona solo hay aviso; el diálogo lo abre el
                // enlace pulsado o la dirección escrita a mano.
                if action.navigationType == .linkActivated {
                    sembrarAviso(url)
                } else {
                    error = TextosBrida.texto("licencia.navegacion.destinoBloqueado",
                                               respaldo: "Se detuvo la navegación a un dominio externo o a una conexión no segura.")
                }
                return
            }
            if action.targetFrame?.isMainFrame == true {
                // La decisión de navegación precede al cambio KVO de `url`.
                provisionalActiva = true
            }
            decisionHandler(.allow)
        }
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                             decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        MainActor.assumeIsolated {
            decisionHandler(decidirRespuesta(url: response.response.url,
                                              puedeMostrarMIME: response.canShowMIMEType))
        }
    }

    /// Política compartida con el delegado para que la respuesta bloqueada deje un error
    /// visible sin sembrar el diálogo reservado a una acción explícita de la persona.
    func decidirRespuesta(url: URL?, puedeMostrarMIME: Bool) -> WKNavigationResponsePolicy {
        if esCapturaLocal, url == nil || url?.absoluteString == "about:blank" { return .allow }
        guard let url, permiteURL(url) else {
            error = TextosBrida.texto(
                "licencia.navegacion.respuestaBloqueada",
                respaldo: "Se bloqueó la respuesta de un dominio externo o una conexión no segura."
            )
            return .cancel
        }
        guard Self.admiteRespuestaWeb(canShowMIMEType: puedeMostrarMIME) else {
            error = TextosBrida.texto(
                "licencia.navegacion.descargaBloqueada",
                respaldo: "El navegador no descarga archivos desde la página de licencia."
            )
            return .cancel
        }
        return .allow
    }

    nonisolated func webView(_ webView: WKWebView,
                             didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            esperandoDestinoRedireccion = true
            if let destino = webView.url, !permiteURL(destino) {
                bloquearRedireccion(destino, en: webView)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        MainActor.assumeIsolated { provisionalActiva = true }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        Self.ventanaEmergente()
    }

    /// Una licencia no crea ventanas auxiliares; el inicio OAuth continúa en el mismo WKWebView.
    static func ventanaEmergente() -> WKWebView? { nil }
    static func decisionPermisoMultimedia() -> WKPermissionDecision { .deny }
    static func decisionPermisoUbicacion() -> WKPermissionDecision { .deny }
    static func admiteRespuestaWeb(canShowMIMEType: Bool) -> Bool { canShowMIMEType }

    nonisolated func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                             initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                             decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        MainActor.assumeIsolated { decisionHandler(Self.decisionPermisoMultimedia()) }
    }

    nonisolated func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                             initiatedByFrame frame: WKFrameInfo,
                             decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        MainActor.assumeIsolated { decisionHandler(Self.decisionPermisoUbicacion()) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if self.error == nil { self.error = error.localizedDescription }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if self.error == nil { self.error = error.localizedDescription }
        provisionalActiva = false
    }

    /// La barra de dirección y el host visible siguen el último destino comprometido,
    /// no el de una carga provisional.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        urlComprometida = webView.url
        provisionalActiva = false
    }

    private func bloquearRedireccion(_ destino: URL, en webView: WKWebView) {
        esperandoDestinoRedireccion = false
        provisionalActiva = false
        webView.stopLoading()
        error = TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.004")
    }

    private static func crearWeb(almacen: WKWebsiteDataStore, permitirPopups: Bool = false) -> WKWebView {
        let configuracion = WKWebViewConfiguration()
        configuracion.websiteDataStore = almacen
        configuracion.preferences.javaScriptCanOpenWindowsAutomatically = permitirPopups
        return WKWebView(frame: .zero, configuration: configuracion)
    }

    private func enlazar(_ vista: WKWebView) {
        vista.navigationDelegate = self
        vista.uiDelegate = self
        vista.allowsBackForwardNavigationGestures = true
        observaciones = [
            vista.observe(\.estimatedProgress, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.progreso = valor }
            },
            vista.observe(\.isLoading, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.cargando = valor }
            },
            vista.observe(\.canGoBack, options: [.new, .initial]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.puedeVolverAtras = valor }
            },
            vista.observe(\.canGoForward, options: [.new, .initial]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.puedeAvanzar = valor }
            },
            vista.observe(\.url, options: [.new]) { [weak self] web, cambio in
                guard let destino = cambio.newValue ?? nil else { return }
                Task { @MainActor in
                    guard let self else { return }
                    if self.esperandoDestinoRedireccion {
                        if self.permiteURL(destino) {
                            self.esperandoDestinoRedireccion = false
                        } else {
                            self.bloquearRedireccion(destino, en: web)
                        }
                    }
                    guard !self.provisionalActiva,
                          let anterior = self.urlComprometida,
                          let actual = web.url,
                          Self.mismoOrigen(anterior, actual) else { return }
                    self.urlComprometida = actual
                }
            },
        ]
    }

    private func cargarListasYDespuesNavegar(_ url: URL) async {
        do {
            let actualizacion = try await ejecutor.ejecutar(.listasActualizar, jsonStdin: nil)
            guard let objetoActualizacion = try JSONSerialization.jsonObject(with: actualizacion.datos) as? [String: Any],
                  let candidatas = objetoActualizacion["listas"] as? [[String: Any]] else {
                throw ErrorBackend.datosNoValidos(TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.005"))
            }
            var erroresDeActivacion: [String] = []
            var nombresPorID: [String: String] = [:]
            for fila in candidatas {
                guard let id = fila["id"] as? String,
                      let ruta = fila["ruta_webkit"] as? String,
                      let candidata = fila["candidata"] as? [String: Any],
                      let version = candidata["version"] as? String else { continue }
                nombresPorID[id] = fila["nombre"] as? String
                let resultado = await listas.actualizarLista(id: id, rutaJSON: URL(fileURLWithPath: ruta),
                                                              version: version)
                if let causa = resultado.ultimoError {
                    let nombre = Self.nombreVisibleLista(id, nombresPorID: nombresPorID)
                    erroresDeActivacion.append(TextosBrida.texto(
                        "licencia.listas.activarFallo",
                        respaldo: "No se pudo activar la lista: %@",
                        causa: "\(nombre): \(Self.motivoVisible(causa, nombresPorID: nombresPorID))"))
                }
            }
            let respuesta = try await ejecutor.ejecutar(.listasEstado, jsonStdin: nil)
            guard respuesta.codigoSalida == 0,
                  let objeto = try JSONSerialization.jsonObject(with: respuesta.datos) as? [String: Any],
                  let filas = objeto["listas"] as? [[String: Any]] else {
                throw ErrorBackend.datosNoValidos(TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.006"))
            }
            for fila in filas {
                guard let id = fila["id"] as? String else { continue }
                nombresPorID[id] = fila["nombre"] as? String ?? nombresPorID[id]
            }
            let activas = filas.compactMap { fila -> (id: String, version: String, reglas: Int)? in
                guard fila["estado"] as? String == "activa",
                      let id = fila["id"] as? String,
                      let version = fila["version"] as? String,
                      let reglas = fila["reglas"] as? Int else { return nil }
                return (id, version, reglas)
            }
            let resultado = try await listas.aplicarActivas(activas, en: web.configuration.userContentController)
            listasAplicadas = activas
            self.nombresListas = nombresPorID
            avisoListas = Self.avisoDeAplicacion(resultado, avisosPrevios: erroresDeActivacion,
                                                 nombresPorID: nombresPorID)
        } catch {
            avisoListas = TextosBrida.texto("licencia.listas.bloqueFaltante",
                                            respaldo: "No se pudieron aplicar las listas de bloqueo.")
        }
        navegar(url)
    }

    private static func avisoDeAplicacion(_ resultado: ResultadoAplicacionListasBloqueo,
                                          avisosPrevios: [String] = [],
                                          nombresPorID: [String: String] = [:]) -> String? {
        var avisos = avisosPrevios
        if !resultado.bloquesFaltantes.isEmpty {
            let nombres = resultado.bloquesFaltantes
                .map { nombreVisibleLista($0, nombresPorID: nombresPorID) }
                .joined(separator: ", ")
            avisos.append(TextosBrida.texto(
                "licencia.listas.avisoFaltante",
                respaldo: "No se pudo aplicar la lista %@; la privacidad queda incompleta hasta reintentarla en la próxima apertura.",
                causa: nombres))
        }
        avisos += resultado.fallosCarga.map { fallo in
            let nombre = nombreVisibleLista(fallo.id, nombresPorID: nombresPorID)
            return TextosBrida.texto("licencia.listas.activarFallo",
                                     respaldo: "No se pudo activar la lista: %@",
                                     causa: "\(nombre): \(motivoVisible(fallo.motivo, nombresPorID: nombresPorID))")
        }
        return avisos.isEmpty ? nil : avisos.joined(separator: "\n")
    }

    private static func nombreVisibleLista(_ id: String, nombresPorID: [String: String]) -> String {
        if let nombre = nombresPorID[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !nombre.isEmpty {
            return nombre
        }
        return TextosBrida.texto("licencia.listas.nombreDesconocido", respaldo: "desconocida")
    }

    private static func motivoVisible(_ motivo: String, nombresPorID: [String: String]) -> String {
        nombresPorID.reduce(motivo) { texto, fila in
            guard !fila.key.isEmpty else { return texto }
            let nombre = fila.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nombre.isEmpty else { return texto }
            return texto.replacingOccurrences(of: fila.key, with: nombre, options: [.caseInsensitive])
        }
    }

    private static func mismoOrigen(_ lhs: URL, _ rhs: URL) -> Bool {
        guard lhs.scheme?.lowercased() == rhs.scheme?.lowercased(),
              lhs.host?.lowercased() == rhs.host?.lowercased() else { return false }
        return puertoEfectivo(lhs) == puertoEfectivo(rhs)
    }

    private static func puertoEfectivo(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    private func cargarCapturaLocal() async {
        do {
            let respuesta = try await ejecutor.ejecutar(.listasEstado, jsonStdin: nil)
            guard respuesta.codigoSalida == 0,
                  let objeto = try JSONSerialization.jsonObject(with: respuesta.datos) as? [String: Any],
                  objeto["estado"] as? String == "ok",
                  (objeto["listas"] as? [Any])?.isEmpty == true else {
                throw ErrorBackend.datosNoValidos(TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.011"))
            }
        } catch {
            self.error = TextosBrida.texto("licencia.captura.prepararFallo",
                                           respaldo: "No se pudo preparar la vista local de la licencia: %@",
                                           causa: error.localizedDescription)
        }
        web.loadHTMLString(Self.paginaCapturaLocal(), baseURL: nil)
    }

    private static func paginaCapturaLocal() -> String {
        let idioma = IdiomaApp.localeActiva.identifier
        let vista = TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.008")
        let titulo = TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.009")
        let detalle = TextosZona02b.texto("zona02b.navegadorsesionnavegadorlicencia.010")
        return """
        <!doctype html><html lang="\(idioma)"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          :root { color-scheme: light dark; font: 16px -apple-system, sans-serif; }
          body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText; }
          main { max-width: 38.75rem; padding: 3rem; border-left: 2px solid color-mix(in srgb, CanvasText 30%, Canvas); }
          p { line-height: 1.6; color: color-mix(in srgb, CanvasText 72%, Canvas); }
          small { font: 12px ui-monospace, monospace; letter-spacing: .08em; text-transform: uppercase; }
        </style>
        <main><small>\(vista)</small><h1>\(titulo)</h1>
        <p>\(detalle)</p></main>
        </html>
        """
    }

    static func urlExternaSegura(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil,
              url.password == nil, (url.port == nil || url.port == 443) else { return nil }
        var componentes = URLComponents(url: url, resolvingAgainstBaseURL: false)
        componentes?.query = nil
        componentes?.fragment = nil
        return componentes?.url
    }
}

/// Doble sin red para la ruta de captura: estado vacío, versionado y sin URLs.
private struct EjecutorNavegadorCaptura: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let datos = Data(#"{"version_contrato":1,"estado":"ok","listas":[]}"#.utf8)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

/// Doble local del almacén de reglas; nunca se compila, descarga ni persiste una lista en captura.
private struct CompiladorNavegadorCaptura: CompiladorListasBloqueo {
    func compilarBloque(identificador: String, reglasJSON: String) async throws {}
    func eliminarBloque(identificador: String) async throws {}
    func identificadoresDisponibles() async throws -> [String] { [] }
    func cargarBloque(identificador: String) async throws -> WKContentRuleList? { nil }
}

private struct ActivadorNavegadorCaptura: ActivadorListasBloqueo {
    func activar(lista: String, version: String, compilada: String) async throws {}
}
