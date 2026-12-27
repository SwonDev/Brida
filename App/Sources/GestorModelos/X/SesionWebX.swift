//
//  SesionWebX.swift — navegador de X con almacén de datos propio de Brida
//
//  La sesión de X vive en un almacén de WebKit con identificador propio: no comparte cookies
//  con Safari, con otros navegadores ni con el almacén por omisión de la app. La Brida real usa
//  siempre el mismo identificador, así que sus cookies sobreviven a reinicios, reinstalaciones y
//  actualizaciones. Las pruebas y las ranuras usan otro almacén: nunca pueden borrar la sesión
//  real. Cerrar sesión retira el almacén entero, solo a petición del usuario. Si X invalida la
//  sesión, se avisa con «Volver a entrar» en un clic, sin borrar nada. Brida no lee ni guarda
//  credenciales: el inicio de sesión lo hace la propia página de X. El script de captura corre
//  en un mundo de contenido aislado, invisible para el JavaScript de la página.
//

import AppKit
import GestorModelosCore
import Observation
import WebKit

@MainActor
@Observable
final class SesionWebX: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// Almacén de X de esta instancia, resuelto una sola vez. La Brida real conserva el
    /// identificador histórico; las pruebas y las ranuras usan uno propio. El histórico es
    /// privado: solo esta resolución lo devuelve, y solo en la app real interactiva.
    static let identificadorAlmacen = AlmacenWebX.identificadorDeEstaInstancia()

    static let compartida = SesionWebX()

    /// Apertura de un enlace fuera de Brida. Las pruebas la sustituyen para no abrir el navegador real.
    static var abrirFuera: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// El navegador. Se crea la primera vez que alguien lo pide: hacerlo al abrir la sección, que enseña lo guardado, paraba
    /// la ventana unos 40 ms por un WebKit que no se ve.
    private(set) var web: WKWebView {
        get {
            access(keyPath: \.web)
            if let vista { return vista }
            let nueva = WKWebView(frame: .zero, configuration: Self.configuracion(identificador: identificador, almacenWebKit: almacenWebKitPrueba))
            vista = nueva
            adjuntar(a: nueva)
            return nueva
        }
        set { withMutation(keyPath: \.web) { vista = newValue } }
    }
    @ObservationIgnored private var vista: WKWebView?
    /// Hay navegador: hasta entonces, nada de WebKit (pruebas).
    var estaCreado: Bool { vista != nil }
    private(set) var progreso: Double = 0
    private(set) var cargando = false
    private(set) var puedeAtras = false
    private(set) var puedeAdelante = false
    /// Último fallo de carga, con su causa legible. `nil` si la página cargó.
    private(set) var errorCarga: String?
    /// Fallo del detector del script dentro de la página, para avisar sin datos del usuario.
    private(set) var fallosDetector: Int = 0
    /// Se intentó entrar con Google o Apple, que esta vista no admite. Caduca como un aviso.
    private(set) var intentoLoginTercero = false
    /// X invalidó una sesión que existía: se ofrece volver a entrar, sin borrar el almacén.
    private(set) var sesionInvalidada = false

    /// Cuerpo JSON de una captura validable, entregado en el hilo principal.
    var alRecibirCaptura: ((Data) -> Void)?
    /// La página de X ha dicho que hay sesión.
    @ObservationIgnored var alEntrar: (() -> Void)?

    @ObservationIgnored private let identificador: UUID
    @ObservationIgnored private let pista: PistaSesionX
    /// Puerta de borrado de esta instancia. En producción es la real; las pruebas pueden
    /// inyectar una con doble del clasificador para demostrar el rechazo sin tocar WebKit.
    @ObservationIgnored private let proteccion: (@MainActor (UUID) -> PuertaBorradoAlmacenX)?
    @ObservationIgnored private let almacenWebKitPrueba: WKWebsiteDataStore?
    @ObservationIgnored private var observaciones: [NSKeyValueObservation] = []
    @ObservationIgnored private let duracionAviso: Duration
    @ObservationIgnored private var caducidadDetector: Task<Void, Never>?
    @ObservationIgnored private var caducidadLoginTercero: Task<Void, Never>?
    @ObservationIgnored private(set) var comprobacionSesion: Task<Void, Never>?
    /// El usuario ya pulsó «Volver a entrar»: el aviso no se repite hasta que X acepte la sesión.
    @ObservationIgnored private var reentradaSolicitada = false
    /// Mientras se cierra la sesión la vista es de relevo: no carga ni navega nada.
    @ObservationIgnored private var cerrando = false
    /// La vista está en reposo: se vació al salir del navegador y vuelve a cargar X al entrar.
    @ObservationIgnored private(set) var enReposo = false
    /// Identificadores de lo que ya está en Brida: el botón de esas publicaciones lo dice.
    @ObservationIgnored var guardadas: Set<String> = [] {
        didSet { if guardadas != oldValue { marcarGuardadas() } }
    }

    /// Muestra local de pruebas: solo existe en el build de pruebas. Se pide con `--x-muestra=<html>`
    /// (capturas) o con la variable `BRIDA_X_MUESTRA`. Sin ninguna, la vista abre X.
    private static var muestra: URL? {
        #if BRIDA_PRUEBAS
        let ruta = ArgumentosCaptura.valor("x-muestra")
            ?? ProcessInfo.processInfo.environment["BRIDA_X_MUESTRA"]
        guard let ruta, !ruta.isEmpty else { return nil }
        return URL(fileURLWithPath: ruta)
        #else
        return nil
        #endif
    }

    private static let permiteMuestraLocal: Bool = {
        #if BRIDA_PRUEBAS
        true
        #else
        false
        #endif
    }()

    private static let inicioX = URL(string: "https://x.com/home")!
    /// Página de acceso: «Volver a entrar» lleva aquí en un clic. X redirige solo si no hay sesión.
    private static let inicioSesionX = URL(string: "https://x.com/i/flow/login")!
    private static let marcadoresX = URL(string: "https://x.com/i/bookmarks")!

    /// `duracionAviso`: cuánto tiempo se muestra un fallo del detector antes de retirarse.
    /// `identificador`: almacén de WebKit; por omisión, el de esta instancia. Las pruebas pasan
    /// uno propio para no compartir ni tocar nunca el almacén de la Brida real.
    /// `proteccion`: puerta de borrado; por omisión, la real. Solo las pruebas la sustituyen.
    init(
        duracionAviso: Duration = .seconds(6),
        identificador: UUID = SesionWebX.identificadorAlmacen,
        pista: PistaSesionX = .porOmision(),
        proteccion: (@MainActor (UUID) -> PuertaBorradoAlmacenX)? = nil,
        almacenWebKit: WKWebsiteDataStore? = nil
    ) {
        self.duracionAviso = duracionAviso
        self.identificador = identificador
        self.pista = pista
        self.proteccion = proteccion
        almacenWebKitPrueba = almacenWebKit
        super.init()
    }

    /// Un fallo del script dentro de una página: se cuenta y se retira solo al cabo de `duracionAviso`.
    /// Un fallo nuevo reinicia el plazo.
    func registrarFalloDetector() {
        fallosDetector += 1
        caducidadDetector?.cancel()
        caducidadDetector = Task { [duracionAviso] in
            try? await Task.sleep(for: duracionAviso)
            guard !Task.isCancelled else { return }
            fallosDetector = 0
        }
    }

    /// Un intento de entrar con Google o Apple: la vista lo corta y lo explica un rato, sin dejar el botón muerto.
    func registrarLoginTercero() {
        intentoLoginTercero = true
        caducidadLoginTercero?.cancel()
        caducidadLoginTercero = Task { [duracionAviso] in
            try? await Task.sleep(for: duracionAviso)
            guard !Task.isCancelled else { return }
            intentoLoginTercero = false
        }
    }

    /// Carga la página de inicio (o la muestra local) si el navegador está en reposo o sin página.
    func iniciarSiHaceFalta() {
        guard !cerrando, enReposo || (web.url == nil && !cargando) else { return }
        despertar()
        irAInicio()
    }

    /// Abre solo una URL de compositor creada por Brida; la página nunca publica por sí sola.
    func navegarAlCompositor(_ url: URL) {
        guard url.scheme == "https", url.host == "x.com", url.path == "/intent/post" else { return }
        despertar()
        turno += 1
        web.load(URLRequest(url: url))
    }

    func irAInicio() { abrir(Self.inicioX) }

    /// Los marcadores de la cuenta que tenga la sesión abierta.
    func abrirMarcadores() {
        guard !cerrando else { return }
        despertar()
        errorCarga = nil
        abrir(Self.marcadoresX)
    }

    /// Sale del reposo sin pasar por el inicio de X, que pisaría la página que se va a abrir.
    private func despertar() {
        enReposo = false
        web.setAllMediaPlaybackSuspended(false)
    }

    /// Abre una publicación para leerla. Solo la suya.
    func abrirPublicacion(_ clave: String) {
        guard !cerrando, let limpia = URLCanonicaX.canonica(clave), let url = URL(string: limpia) else { return }
        despertar()
        errorCarga = nil
        abrir(url)
    }

    /// Aumenta cada vez que alguien lleva la página a otro sitio. Quien la usaba lo mira antes de soltarla: si ha cambiado, ya no es suya.
    @ObservationIgnored private(set) var turno = 0

    private func abrir(_ url: URL) {
        turno += 1
        if let muestra = Self.muestra {
            web.loadFileURL(muestra, allowingReadAccessTo: muestra.deletingLastPathComponent())
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// Un clic del aviso de sesión caducada: vuelve a la página de acceso con el mismo almacén.
    /// No borra cookies ni datos; si X sigue aceptando la sesión, el inicio entra directo.
    func volverAEntrar() {
        reentradaSolicitada = true
        sesionInvalidada = false
        comprobacionSesion?.cancel()
        despertar()
        abrir(Self.inicioSesionX)
    }

    /// Al salir del navegador: corta la carga, suspende los medios y vacía la página. Así no queda
    /// red ni audio mientras la sección está cerrada.
    func reposar() {
        guard !enReposo else { return }
        enReposo = true
        comprobacionSesion?.cancel()
        web.stopLoading()
        web.setAllMediaPlaybackSuspended(true)
        web.loadHTMLString("", baseURL: nil)
    }

    /// Dónde sigue la página cuando se sale del navegador a media importación.
    @ObservationIgnored private var ventanaApartada: NSPanel?

    /// WebKit congela una página que no se ve: no la pinta y X no trae más. Se queda en una ventana transparente, con
    /// dos puntos dentro de la pantalla, que no recibe el ratón ni el teclado.
    func apartar() {
        guard !enReposo, !cerrando, ventanaApartada == nil, let vista else { return }
        let marco = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        let panel = NSPanel(contentRect: marco, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.alphaValue = 0
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        vista.removeFromSuperview()
        vista.frame = marco
        vista.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(vista)
        if let pantalla = NSScreen.main?.frame {
            panel.setFrameOrigin(NSPoint(x: pantalla.maxX - 2, y: pantalla.minY))
        }
        panel.orderFrontRegardless()
        ventanaApartada = panel
    }

    /// El navegador vuelve a estar a la vista: su página ya está en él.
    func recuperar() {
        ventanaApartada?.close()
        ventanaApartada = nil
    }

    /// Sigue en su ventana apartada.
    var apartada: Bool { ventanaApartada != nil }

    /// Nadie la está mirando ni hay otra cosa en marcha con ella.
    var libre: Bool { !cerrando && ventanaApartada == nil && vista?.window == nil }

    /// Lo que se hacía con la página apartada acabó. Si nadie la mira, se vacía como al salir del navegador.
    func importacionTerminada() {
        guard ventanaApartada != nil else { return }
        recuperar()
        reposar()
    }

    func recargar() { web.reload() }
    func atras() { web.goBack() }
    func adelante() { web.goForward() }

    /// Retira el almacén de datos de X entero (cookies, sesión y caché) y crea una vista limpia.
    /// WebKit no retira un almacén mientras una vista lo usa: la vista actual se suelta primero y
    /// solo después se borra el almacén. Un fallo se muestra como error de carga, nunca en silencio.
    func cerrarSesion() async {
        cerrando = true
        recuperar()
        comprobacionSesion?.cancel()
        defer { cerrando = false }
        let soltada = soltarVista()
        await Self.esperarLiberacion(soltada)
        let puerta = proteccion?(identificador)
            ?? PuertaBorradoAlmacenX(identificador: identificador, almacenWebKit: almacenWebKitPrueba)
        do {
            try await Self.retirarAlmacen(puerta)
            pista.olvidar()
            sesionInvalidada = false
            reentradaSolicitada = false
            errorCarga = nil
        } catch {
            errorCarga = TextosZona02d.t("x.sesion.cerrar-fallo", "\(error.localizedDescription)")
        }
        web = vistaConAlmacen(identificador: identificador)
        adjuntar(a: web)
        enReposo = false
        progreso = 0
        cargando = false
        puedeAtras = false
        puedeAdelante = false
    }

    /// Corta la vista actual y la sustituye por una de relevo, sin el almacén de X. Devuelve una
    /// referencia débil a la vista soltada, para saber cuándo WebKit ya no la usa.
    private func soltarVista() -> () -> WKWebView? {
        let anterior = web
        anterior.stopLoading()
        anterior.navigationDelegate = nil
        anterior.uiDelegate = nil
        observaciones = []
        web = Self.vistaDeRelevo()
        // El relevo también pasa por la política: durante el cierre no puede cargar nada.
        web.navigationDelegate = self
        web.uiDelegate = self
        return { [weak anterior] in anterior }
    }

    /// Espera a que la vista soltada deje de existir (SwiftUI la quita en su siguiente pasada).
    private static func esperarLiberacion(_ viva: () -> WKWebView?) async {
        var intentos = 0
        while viva() != nil, intentos < 100 {
            intentos += 1
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// WebKit cierra la página soltada en segundo plano y el almacén sigue «en uso» unos instantes
    /// después. Antes de retirarlo se borran sus cookies y datos por la vía viva del almacén: un
    /// proceso de red ya iniciado puede conservar cookies en memoria aunque el almacén se retire del
    /// disco. La instancia del almacén vive solo dentro de cada auxiliar: una instancia viva cuenta
    /// como «en uso» y bloquearía su propia retirada. Después se retira el identificador y se
    /// comprueba que no queda ninguna cookie. Los reintentos son acotados; si no basta, el error llega a pantalla.
    /// Toda la secuencia pasa por `PuertaBorradoAlmacenX`: el almacén de producción solo se toca
    /// en la app real interactiva.
    private static func retirarAlmacen(_ puerta: PuertaBorradoAlmacenX) async throws {
        var intentos = 0
        while true {
            intentos += 1
            try await puerta.vaciar()
            do {
                try await puerta.retirar()
            } catch {
                guard intentos < 50 else { throw error }
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            let restantes = await puerta.cookies()
            if restantes.isEmpty { return }
            guard intentos < 50 else { throw CookiesQueSobreviven(cantidad: restantes.count) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    struct CookiesQueSobreviven: LocalizedError {
        let cantidad: Int
        var errorDescription: String? {
            TextosZona02d.t("x.sesion.cookies-restantes", "\(cantidad)")
        }
    }

    private static func vistaDeRelevo() -> WKWebView {
        let configuracion = WKWebViewConfiguration()
        configuracion.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuracion)
    }

    private func vistaConAlmacen(identificador: UUID) -> WKWebView {
        WKWebView(
            frame: .zero,
            configuration: Self.configuracion(identificador: identificador, almacenWebKit: almacenWebKitPrueba)
        )
    }

    static func configuracion(
        identificador: UUID = SesionWebX.identificadorAlmacen,
        almacenWebKit: WKWebsiteDataStore? = nil
    ) -> WKWebViewConfiguration {
        let configuracion = WKWebViewConfiguration()
        configuracion.websiteDataStore = almacenWebKit ?? WKWebsiteDataStore(forIdentifier: identificador)
        return configuracion
    }

    private func adjuntar(a web: WKWebView) {
        let mundo = WKContentWorld.world(name: SelectoresX.nombreMundo)
        let controlador = web.configuration.userContentController
        let puente = PuenteMensajesX()
        puente.destino = self
        controlador.add(puente, contentWorld: mundo, name: SelectoresX.mensajeCaptura)
        controlador.add(puente, contentWorld: mundo, name: SelectoresX.mensajeError)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        observaciones = [
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.progreso = valor }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.cargando = valor }
            },
            web.observe(\.canGoBack, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.puedeAtras = valor }
            },
            web.observe(\.canGoForward, options: [.new]) { [weak self] _, cambio in
                guard let valor = cambio.newValue else { return }
                Task { @MainActor in self?.puedeAdelante = valor }
            },
        ]
    }

    // MARK: Estado de la sesión

    /// X pinta su interfaz después de `didFinish` y puede redirigir al acceso cuando invalida la
    /// sesión. Se mira unas cuantas veces con plazo acotado: ni una espera fija ni una página que
    /// deje la comprobación viva para siempre. Cada navegación cancela la anterior.
    private func programarComprobacionSesion() {
        comprobacionSesion?.cancel()
        comprobacionSesion = Task { [weak self] in
            for espera in [Duration.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)] {
                try? await Task.sleep(for: espera)
                guard !Task.isCancelled, let self else { return }
                if await self.comprobarSesion() { return }
            }
        }
    }

    /// Contraste de la sesión: las cookies del propio almacén mandan. Si había sesión y la página
    /// de X pide acceso, se avisa. Devuelve `true` cuando el estado ya no puede cambiar solo.
    private func comprobarSesion() async -> Bool {
        guard !cerrando, Self.esPaginaDeX(web.url, permiteMuestraLocal: Self.permiteMuestraLocal) else {
            return true
        }
        if await haySesion() {
            pista.marcarIniciada()
            sesionInvalidada = false
            reentradaSolicitada = false
            alEntrar?()
            return true
        }
        // Sin sesión previa no hay nada caducado que anunciar; tras pulsar «Volver a entrar»
        // tampoco se repite el aviso. El usuario sigue pudiendo entrar desde la propia página.
        guard pista.estabaIniciada(), !reentradaSolicitada else { return true }
        switch await estadoDeSesionEnLaPagina() {
        case "sinSesion":
            sesionInvalidada = true
            return true
        case "conSesion":
            // El DOM aún muestra la cuenta pero la cookie no aparece: se sigue observando un poco.
            return false
        default:
            return false
        }
    }

    /// `auth_token` es la cookie de sesión de X. Una caducada que WebKit aún no purgó no cuenta: X ya no la acepta y la
    /// página pedirá acceso.
    func haySesion() async -> Bool {
        let almacen = almacenWebKitPrueba ?? WKWebsiteDataStore(forIdentifier: identificador)
        let ahora = Date.now
        return await almacen.httpCookieStore.allCookies().contains { cookie in
            cookie.name == "auth_token" && Self.esDominioDeX(cookie.domain) && cookie.expiresDate.map { $0 > ahora } ?? true
        }
    }

    private func estadoDeSesionEnLaPagina() async -> String {
        let mundo = WKContentWorld.world(name: SelectoresX.nombreMundo)
        let valor = try? await web.evaluateJavaScript(
            SelectoresX.scriptEstadoSesion(permiteMuestraLocal: Self.permiteMuestraLocal),
            in: nil,
            contentWorld: mundo
        )
        return valor as? String ?? "desconocido"
    }

    private static func esPaginaDeX(_ url: URL?, permiteMuestraLocal: Bool) -> Bool {
        guard let url else { return false }
        return PoliticaOrigenX.debeInyectarCaptura(
            host: url.host ?? "",
            esquema: url.scheme?.lowercased() ?? "",
            permiteMuestraLocal: permiteMuestraLocal
        )
    }

    /// El dominio de la cookie es de X o de uno de sus subdominios (`x.com`, `.x.com`).
    private static func esDominioDeX(_ dominio: String) -> Bool {
        let limpio = dominio.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return limpio == "x.com" || limpio.hasSuffix(".x.com")
    }

    // MARK: Puente JS → Swift

    /// Mensaje del script, ya en el hilo principal. Solo se acepta desde el marco principal de X.
    func recibirMensaje(_ message: WKScriptMessage) {
        let origen = message.frameInfo.securityOrigin
        guard PoliticaOrigenX.aceptaMensaje(
            host: origen.host,
            esquema: origen.protocol,
            marcoPrincipal: message.frameInfo.isMainFrame,
            permiteMuestraLocal: Self.permiteMuestraLocal
        ) else { return }
        switch message.name {
        case SelectoresX.mensajeCaptura:
            // Se convierte a Data aquí: el cuerpo de WebKit no es Sendable y cruza hacia el modelo.
            if let datos = try? JSONSerialization.data(withJSONObject: message.body) {
                alRecibirCaptura?(datos)
            }
        case SelectoresX.mensajeError:
            registrarFalloDetector()
        default:
            break
        }
    }

    // MARK: Navegación

    nonisolated func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            errorCarga = nil
            comprobacionSesion?.cancel()
        }
    }

    nonisolated func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            errorCarga = nil
            inyectarCaptura(en: web)
            programarComprobacionSesion()
        }
    }

    /// El script de captura entra solo en páginas de X (o en la muestra de pruebas), en el marco
    /// principal y en su mundo aislado. Ninguna otra página recibe el script.
    private func inyectarCaptura(en web: WKWebView) {
        guard let url = web.url,
              PoliticaOrigenX.debeInyectarCaptura(
                  host: url.host ?? "",
                  esquema: url.scheme?.lowercased() ?? "",
                  permiteMuestraLocal: Self.permiteMuestraLocal
              ) else { return }
        let mundo = WKContentWorld.world(name: SelectoresX.nombreMundo)
        Task { @MainActor in
            _ = try? await web.evaluateJavaScript(
                SelectoresX.scriptCaptura(permiteMuestraLocal: Self.permiteMuestraLocal),
                in: nil,
                contentWorld: mundo
            )
            marcarGuardadas()
        }
    }

    private func marcarGuardadas() {
        guard let vista, !guardadas.isEmpty else { return }
        let ids = Array(guardadas)
        Task { @MainActor in
            do {
                _ = try await vista.callAsyncJavaScript(
                    SelectoresX.llamadaMarcar, arguments: ["ids": ids], in: nil,
                    contentWorld: .world(name: SelectoresX.nombreMundo))
            } catch { /* Solo marca en la página lo ya guardado: si la página se fue, no hay nada que marcar. */ }
        }
    }

    nonisolated func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { registrarFallo(error) }
    }

    nonisolated func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { registrarFallo(error) }
    }

    private func registrarFallo(_ error: Error) {
        guard !Self.esCorteDePolitica(error) else { return }
        errorCarga = error.localizedDescription
    }

    /// Una navegación que la política corta no es un fallo de carga: no se muestra como error.
    private static func esCorteDePolitica(_ error: Error) -> Bool {
        let nsError = error as NSError
        let interrumpidaPorPolitica = nsError.domain == "WebKitErrorDomain" && nsError.code == 102
        let cancelada = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        return interrumpidaPorPolitica || cancelada
    }

    /// Decide cada navegación de la vista: enlaces, formularios, scripts y redirecciones de cualquier marco.
    /// Lo que no es de X ni de un inicio de sesión se corta. Solo un enlace pulsado por el usuario
    /// se abre fuera, en el navegador del sistema.
    nonisolated func webView(
        _ web: WKWebView,
        decidePolicyFor accion: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            guard !cerrando else {
                decisionHandler(.cancel)
                return
            }
            let url = accion.request.url
            if let url, Self.permite(url) {
                decisionHandler(.allow)
                return
            }
            // Un iframe de Google (subframe) se corta sin aviso: solo cuenta lo que pide el marco principal.
            if let url, Self.esLoginDeTercero(url) {
                if accion.targetFrame?.isMainFrame ?? true { registrarLoginTercero() }
                decisionHandler(.cancel)
                return
            }
            if let url, accion.navigationType == .linkActivated, Self.esEnlaceSaliente(url) {
                Self.abrirFuera(url)
            }
            decisionHandler(.cancel)
        }
    }

    /// Juzga la URL final de cada respuesta de navegación: así también se cortan las redirecciones.
    nonisolated func webView(
        _ web: WKWebView,
        decidePolicyFor respuesta: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            let permitida = !cerrando && (respuesta.response.url.map(Self.permite) ?? false)
            decisionHandler(permitida ? .allow : .cancel)
        }
    }

    /// `target="_blank"` y `window.open`: las páginas de X se cargan en esta misma vista, sin una
    /// ventana nueva. Cualquier otro dominio se corta; solo se abre fuera si lo pidió el usuario.
    nonisolated func webView(
        _ web: WKWebView,
        createWebViewWith configuracion: WKWebViewConfiguration,
        for accion: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        MainActor.assumeIsolated {
            guard !cerrando, let url = accion.request.url else { return nil }
            if Self.permite(url) {
                web.load(accion.request)
            } else if Self.esLoginDeTercero(url) {
                registrarLoginTercero()
            } else if accion.navigationType == .linkActivated, Self.esEnlaceSaliente(url) {
                Self.abrirFuera(url)
            }
            return nil
        }
    }

    private static func permite(_ url: URL) -> Bool {
        PoliticaOrigenX.permiteNavegacion(
            host: url.host ?? "",
            esquema: url.scheme?.lowercased() ?? "",
            permiteMuestraLocal: permiteMuestraLocal
        )
    }

    private static func esLoginDeTercero(_ url: URL) -> Bool {
        PoliticaOrigenX.esLoginDeTercero(host: url.host ?? "", esquema: url.scheme?.lowercased() ?? "")
    }

    private static func esEnlaceSaliente(_ url: URL) -> Bool {
        guard let esquema = url.scheme?.lowercased(), esquema == "https" || esquema == "http" else { return false }
        return !URLCanonicaX.esHostDeX(url.host ?? "")
    }
}

extension SesionWebX: PaginaMarcadoresX {
    var vaciada: Bool { enReposo || cerrando }
    var fallo: String? { errorCarga }
    var enOtraCosa: Bool {
        guard ventanaApartada == nil, !enReposo, web.window?.isVisible == true else { return false }
        let pagina = web.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        return !(pagina.map(ValidadorCapturaX.esPaginaDeMarcadores) ?? false)
    }

    func paso() async -> Data? {
        do {
            let valor = try await web.callAsyncJavaScript(
                SelectoresX.llamadaPaso, arguments: [:], in: nil, contentWorld: .world(name: SelectoresX.nombreMundo))
            return (valor as? String).map { Data($0.utf8) }
        } catch {
            return nil
        }
    }

    /// Lo que se guardaría de esa publicación, con el resto de su hilo si es su propia página. `nil` si no está a la vista.
    func capturar(_ identificador: String) async -> Data? {
        do {
            let valor = try await web.callAsyncJavaScript(
                SelectoresX.llamadaCaptura, arguments: ["id": identificador], in: nil, contentWorld: .world(name: SelectoresX.nombreMundo))
            return (valor as? String).map { Data($0.utf8) }
        } catch {
            return nil
        }
    }

    func abrirLectura(_ peticion: PeticionX) {
        guard !cerrando else { return }
        despertar()
        errorCarga = nil
        abrir(peticion.direccion)
    }

    func perfil() async -> Data? {
        do {
            let valor = try await web.callAsyncJavaScript(
                SelectoresX.llamadaPerfil, arguments: [:], in: nil, contentWorld: .world(name: SelectoresX.nombreMundo))
            return (valor as? String).map { Data($0.utf8) }
        } catch {
            return nil
        }
    }

    func pideEntrar() async -> Bool { await estadoDeSesionEnLaPagina() == "sinSesion" }
}

/// Puente de mensajes del script. WebKit retiene a sus manejadores: si el manejador fuera la sesión,
/// la sesión y su vista formarían un ciclo que nunca se libera y seguiría usando el almacén de X.
/// Por eso el puente solo guarda una referencia débil.
@MainActor
private final class PuenteMensajesX: NSObject, WKScriptMessageHandler {
    weak var destino: SesionWebX?

    nonisolated func userContentController(_ controlador: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { destino?.recibirMensaje(message) }
    }
}
