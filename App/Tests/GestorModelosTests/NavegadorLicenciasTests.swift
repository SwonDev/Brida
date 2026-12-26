import Combine
import Foundation
import GestorModelosCore
import WebKit
import Testing
import Network
@testable import GestorModelos

@MainActor
private final class ServidorRedireccionNavegador {
    private let listener: NWListener
    private let cola = DispatchQueue(label: "pruebas.servidor-redireccion-navegador")
    private var listo: CheckedContinuation<URL, Error>?
    /// Conexiones que se sostienen sin responder: la vista sigue cargando hasta que algo la detiene.
    private var sostenidas: [NWConnection] = []

    init() throws {
        let parametros = NWParameters.tcp
        parametros.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parametros, on: .any)
    }

    func iniciar() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listo = continuation
            let retenerConexion: @MainActor @Sendable (NWConnection) -> Void = { [weak self] conexion in
                self?.sostenidas.append(conexion)
            }
            listener.newConnectionHandler = { [weak self, retenerConexion] conexion in
                conexion.start(queue: self?.cola ?? .global())
                conexion.receive(minimumIncompleteLength: 1, maximumLength: 4096) { datos, _, _, _ in
                    let solicitud = String(decoding: datos ?? Data(), as: UTF8.self)
                    let ruta = solicitud.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                    let respuesta: Data
                    switch ruta {
                    case "/redirect":
                        respuesta = Data("HTTP/1.1 302 Found\r\nLocation: https://evil.example/redirected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    case "/sin-respuesta":
                        // Sostener la conexión sin responder: el cargador solo termina cuando se detiene.
                        Task { @MainActor in retenerConexion(conexion) }
                        return
                    case "/popup":
                        let html = "<script>window.open('https://evil.example/popup')</script>"
                        respuesta = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)".utf8)
                    case "/cookies":
                        let html = "<script>setInterval(()=>{document.cookie='sid=viva'},50)</script>"
                        respuesta = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)".utf8)
                    case "/archivo":
                        respuesta = Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-brida-prueba\r\nContent-Disposition: attachment; filename=prueba.bin\r\nContent-Length: 4\r\nConnection: close\r\n\r\nDATA".utf8)
                    case let ruta where ruta.hasPrefix("/historial"):
                        let html = "<html><body>Página local</body></html>"
                        respuesta = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)".utf8)
                    default:
                        let html = "<script>location.href='https://evil.example/navegacion'</script>"
                        respuesta = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)".utf8)
                    }
                    conexion.send(content: respuesta, completion: .contentProcessed { _ in conexion.cancel() })
                }
            }
            listener.stateUpdateHandler = { [weak self] estado in
                guard case .ready = estado, let port = self?.listener.port else { return }
                Task { @MainActor [weak self] in
                    self?.listo?.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/")!)
                    self?.listo = nil
                }
            }
            listener.start(queue: cola)
        }
    }

    func cerrar() {
        listener.cancel()
        for conexion in sostenidas { conexion.cancel() }
        sostenidas = []
    }
}

/// Doble de las órdenes de listas: devuelve dos listas activas sin backend ni red.
private struct EjecutorListasFalso: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let filas = #"{"version_contrato":1,"estado":"ok","listas":[{"id":"easylist","nombre":"EasyList","estado":"activa","version":"1","reglas":2}]}"#
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(filas.utf8))
    }
}

private struct EjecutorListasConCandidata: EjecutorBackend {
    let rutaJSON: URL

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let objeto: [String: Any]
        switch orden {
        case .listasActualizar:
            objeto = ["version_contrato": 1, "estado": "ok", "listas": [
                ["id": "easylist", "nombre": "EasyList", "ruta_webkit": rutaJSON.path,
                 "candidata": ["version": "1"]],
            ]]
        case .listasEstado:
            objeto = ["version_contrato": 1, "estado": "ok", "listas": [
                ["id": "easylist", "nombre": "EasyList", "estado": "activa", "version": "1", "reglas": 2],
            ]]
        default:
            throw NSError(domain: "PruebasNavegador", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Orden inesperada en la prueba de listas"])
        }
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Perfiles del navegador de licencias", .serialized, .estadoDePruebaPropio)
@MainActor
struct NavegadorLicenciasTests {
    @Test("Solo permite HTTPS de los proveedores declarados")
    func soloPermiteHTTPSDeLosProveedoresDeclarados() throws {
        let hf = try #require(ProveedorNavegadorLicencias.para(
            url: URL(string: "https://huggingface.co/modelo/license")!
        ))
        #expect(hf == .huggingFace)
        #expect(hf.permite(URL(string: "https://hf.co/login")!))
        #expect(!hf.permite(URL(string: "http://huggingface.co/modelo")!))
        #expect(!hf.permite(URL(string: "https://huggingface.co.ejemplo.invalid/modelo")!))
        #expect(!hf.permite(URL(string: "https://usuario@huggingface.co/modelo")!))
        #expect(!hf.permite(URL(string: "https://huggingface.co:8443/modelo")!))
        #expect(!hf.permite(URL(string: "https://accounts.google.com/o/oauth2/auth")!))
        #expect(!hf.permite(URL(string: "https://github.com/login/oauth/authorize")!))
        #expect(!hf.permite(URL(string: "https://discord.com/oauth2/authorize")!))
        #expect(!hf.permite(URL(string: "https://discordapp.com/oauth2/authorize")!))
        #expect(ProveedorNavegadorLicencias.para(url: URL(string: "https://accounts.google.com")!) == nil)
        #expect(ProveedorNavegadorLicencias.para(url: URL(string: "https://github.com")!) == nil)
        #expect(ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://civitai.com/models/1")!
        ))
        #expect(!ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://huggingface.co/models/1")!
        ))
        #expect(ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://accounts.google.com/o/oauth2/auth")!
        ))
        #expect(ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://github.com/login/oauth/authorize")!
        ))
        #expect(ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://discord.com/oauth2/authorize")!
        ))
        #expect(!ProveedorNavegadorLicencias.civitai.permite(
            URL(string: "https://malicioso.example/oauth")!
        ))
    }

    @Test("Los perfiles son estables y distintos por proveedor")
    func perfilesSonEstablesYDistintosPorProveedor() {
        let semilla = UUID(uuidString: "5F9A8910-134C-4CC4-BBA3-5D19AB718C4E")!
        let hf = AlmacenPerfilesNavegador.identificador(proveedor: .huggingFace, semilla: semilla)
        let civitai = AlmacenPerfilesNavegador.identificador(proveedor: .civitai, semilla: semilla)
        #expect(hf != civitai)
        #expect(hf == AlmacenPerfilesNavegador.identificador(proveedor: .huggingFace, semilla: semilla))
    }

    @Test("Los enlaces desconocidos se abren fuera sin query ni fragmento")
    func enlaceExternoSeLimpia() throws {
        let url = try #require(URL(string: "https://example.invalid/ruta?token=secreto#secreto"))
        let externo = try #require(SesionNavegadorLicencias.urlExternaSegura(url))
        #expect(externo.absoluteString == "https://example.invalid/ruta")
        #expect(SesionNavegadorLicencias.urlExternaSegura(URL(string: "http://example.invalid")!) == nil)
    }

    @Test("No se abren ventanas emergentes ni permisos del navegador")
    func deniegaVentanasPermisosYDescargasNoRenderizables() {
        #expect(SesionNavegadorLicencias.ventanaEmergente() == nil)
        #expect({ if case .deny = SesionNavegadorLicencias.decisionPermisoMultimedia() { true } else { false } }())
        #expect({ if case .deny = SesionNavegadorLicencias.decisionPermisoUbicacion() { true } else { false } }())
        #expect(!SesionNavegadorLicencias.admiteRespuestaWeb(canShowMIMEType: false))
        #expect(SesionNavegadorLicencias.admiteRespuestaWeb(canShowMIMEType: true))
    }

    @Test("Una redirección HTTP local a un host externo se detiene")
    func redireccionServidorLocalSeDetiene() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        // El cargador debe encenderse mientras el redirect está en vuelo: si el KVO sobre
        // isLoading se anula, cargando nunca sube y esta aserción falla.
        var encendioCargando = false
        let suscripcionCargando = sesion.$cargando
            .sink { valor in if valor { encendioCargando = true } }
        defer { suscripcionCargando.cancel() }
        await confirmation("WebKit recibió y bloqueó el destino del redirect", expectedCount: 1) { confirm in
            let observacion = sesion.web.observe(\.url, options: [.new]) { _, cambio in
                if cambio.newValue??.host == "evil.example" { confirm() }
            }
            withExtendedLifetime(observacion) {
                sesion.navegar(origen.appendingPathComponent("redirect"))
            }
            _ = await esperarNavegador { !sesion.web.isLoading && sesion.error != nil && !sesion.cargando }
        }
        #expect(!sesion.web.isLoading)
        // Sin gesto de la persona no hay diálogo; solo el aviso de error.
        #expect(sesion.avisoExterno == nil)
        // El error visible es el texto en español de la clave, no el de WebKit en inglés.
        #expect(sesion.error?.contains("dominio externo") == true)
        // El cargador se encendió durante la carga real y se apagó por el KVO sobre isLoading.
        #expect(encendioCargando)
        #expect(!sesion.cargando)
    }

    @Test("El redirect real llega a la vista de la sesión y se detiene")
    func redirectRealLlegaALaVistaYSeDetiene() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        // Camino real: el servidor responde 302 hacia un host externo. WebKit entrega el
        // redirect a la vista de la sesión (sesion.web) y el destino externo se detiene en ella.
        sesion.navegar(origen.appendingPathComponent("redirect"))
        await esperarNavegador { sesion.error?.contains("dominio externo") == true && !sesion.cargando }
        // Sin gesto de la persona no hay diálogo; solo el aviso de error.
        #expect(sesion.avisoExterno == nil)
        #expect(sesion.error?.contains("dominio externo") == true)
        // El cargador se apaga por el KVO sobre isLoading que produce stopLoading, sin forzarlo.
        #expect(!sesion.cargando)
    }

    @Test("Cerrar sesión borra documento, cookies e historial y no reviven")
    func cerrarSesionBorraDocumentoCookiesEHistorial() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        componentes.queryItems = [URLQueryItem(name: "p", value: "1")]
        sesion.navegar(componentes.url!)
        await esperarNavegador { sesion.web.url?.query == "p=1" && !sesion.web.isLoading }
        // Segunda navegación: hay historial y «Atrás» podría reabrir la sesión.
        componentes.queryItems = [URLQueryItem(name: "p", value: "2")]
        sesion.navegar(componentes.url!)
        await esperarNavegador { sesion.web.url?.query == "p=2" && !sesion.web.isLoading }
        // Tercera navegación: la página viva reescribe la cookie «sid» cada 50 ms.
        sesion.navegar(origen.appendingPathComponent("cookies"))
        // La cookie la escribe la página cargada: esperar su carga antes de sondear.
        await esperarNavegador { !sesion.web.isLoading && sesion.web.url?.path.hasSuffix("/cookies") == true }
        var cookieViva = false
        _ = await esperarConPlazo(cada: .milliseconds(50)) {
            let cookies = await sesion.web.configuration.websiteDataStore.httpCookieStore.allCookies()
            cookieViva = cookies.contains { $0.name == "sid" }
            return cookieViva
        }
        #expect(cookieViva)

        let cierre = Task { await sesion.cerrarSesion() }
        let blancoCargado = await esperarNavegador { sesion.web.url?.absoluteString == "about:blank" }
        #expect(blancoCargado, "el cierre debe cargar about:blank antes de borrar cookies")
        await cierre.value

        #expect(sesion.web.url == nil)
        #expect(!sesion.puedeVolverAtras)
        #expect(!sesion.puedeAvanzar)
        let cookies = await sesion.web.configuration.websiteDataStore.httpCookieStore.allCookies()
        #expect(!cookies.contains { $0.name == "sid" })
        // La página viva reescribía la cookie cada 50 ms; 500 ms después sigue limpia.
        try await Task.sleep(for: .milliseconds(500))
        let despues = await sesion.web.configuration.websiteDataStore.httpCookieStore.allCookies()
        #expect(!despues.contains { $0.name == "sid" })
        #expect(sesion.web.url == nil)
    }

    @Test("El aviso de listas sobrevive a navegar y la página se abre igual")
    func avisoDeListasFaltantesSobreviveANavegar() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let directorio = try directorioPruebaGestor("listas-aviso")
        defer { try? FileManager.default.removeItem(at: directorio) }
        let datos = try JSONSerialization.data(withJSONObject: [
            ["trigger": ["url-filter": "tracker\\.example"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "ads\\.example"], "action": ["type": "block"]],
        ])
        let listaA = directorio.appendingPathComponent("a.json")
        try datos.write(to: listaA)
        let compilador = CompiladorFalsoListas()
        compilador.fallarSiempre = true
        let listas = ListasBloqueoNavegador(compilador: compilador, activador: ActivadorFalsoListas())
        var pagina = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        pagina.path = "/historial"
        let sesion = SesionNavegadorLicencias(
            url: pagina.url!, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            ejecutor: EjecutorListasConCandidata(rutaJSON: listaA), listasPrueba: listas,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        let primeraPaginaCargada = await esperarNavegador {
            sesion.avisoListas != nil && !sesion.web.isLoading && sesion.web.url?.path == "/historial"
        }
        #expect(primeraPaginaCargada)
        #expect(sesion.avisoListas?.contains("EasyList") == true, "aviso actual: \(sesion.avisoListas ?? "nil")")
        #expect(sesion.avisoListas?.contains("easylist") == false,
                "el aviso no expone el identificador interno")
        #expect(sesion.avisoListas?.contains("bloque fallido") == true,
                "aviso actual: \(sesion.avisoListas ?? "nil")")
        // El fallo de compilación inyectado persiste tras cargar y navegar a otra página válida.
        pagina.queryItems = [URLQueryItem(name: "p", value: "2")]
        sesion.navegar(pagina.url!)
        let segundaPaginaCargada = await esperarNavegador { !sesion.web.isLoading && sesion.web.url?.query == "p=2" }
        #expect(segundaPaginaCargada)
        #expect(sesion.avisoListas?.contains("EasyList") == true)
        #expect(sesion.avisoListas?.contains("easylist") == false)
        #expect(sesion.avisoListas?.contains("bloque fallido") == true)
    }

    @Test("El delegado cancela navegación externa y respuestas no renderizables")
    func delegadoRechazaNavegacionYRespuesta() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" },
            permitirPopupsDePrueba: true
        )

        // Sin gesto de la persona solo hay aviso; el diálogo lo abre el enlace
        // pulsado o la dirección escrita a mano.
        sesion.web.load(URLRequest(url: URL(string: "https://evil.example/navegacion")!))
        await esperarNavegador { sesion.error?.contains("dominio externo") == true }
        #expect(sesion.error?.contains("dominio externo") == true)

        // La navegación rechazada debe asentarse antes del segundo destino.
        await esperarNavegador { !sesion.web.isLoading }
        sesion.navegar(origen.appendingPathComponent("archivo"))
        let errorDescarga = TextosBrida.texto(
            "licencia.navegacion.descargaBloqueada",
            respaldo: "El navegador no descarga archivos desde la página de licencia."
        )
        await esperarNavegador { sesion.error == errorDescarga }
        #expect(sesion.error == errorDescarga)
        #expect(sesion.avisoExterno == nil)
    }

    @Test("Una respuesta externa bloqueada sin gesto deja aviso y no abre el diálogo")
    func respuestaExternaBloqueadaNoAbreDialogo() {
        let sesion = SesionNavegadorLicencias(
            url: URL(string: "https://huggingface.co/models")!, proveedor: .huggingFace,
            almacenPrueba: WKWebsiteDataStore.nonPersistent(), arrancarCarga: false
        )
        let destino = URL(string: "https://evil.example/archivo")!

        let politica = sesion.decidirRespuesta(url: destino, puedeMostrarMIME: true)

        #expect(politica == .cancel)
        #expect(sesion.error == TextosBrida.texto(
            "licencia.navegacion.respuestaBloqueada",
            respaldo: "Se bloqueó la respuesta de un dominio externo o una conexión no segura."
        ))
        #expect(sesion.avisoExterno == nil)
    }

    @Test("El diálogo externo abre el primer destino mostrado sin sustituirlo")
    func dialogoExternoAbreElPrimerDestinoMostrado() throws {
        var abiertas: [URL] = []
        let captura = CapturaAvisoAperturaExterna()
        let sesion = SesionNavegadorLicencias(
            url: URL(string: "https://huggingface.co/models")!, proveedor: .huggingFace,
            almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false, abrirURLExterno: { abiertas.append($0) }
        )
        // Ninguna sesión de prueba toca el almacén persistente del HOME real.
        #expect(!sesion.almacenWebEsPersistente)
        sesion.navegar(URL(string: "https://evil.example/a?token=secreto#frag")!)
        captura.actualizar(sesion.avisoExterno)
        #expect(sesion.avisoExterno?.texto == "evil.example\n/a")
        sesion.navegar(URL(string: "https://evil2.example/b")!)
        captura.actualizar(sesion.avisoExterno)
        #expect(sesion.avisoExterno?.texto == "evil.example\n/a")
        #expect(captura.aviso?.url == URL(string: "https://evil.example/a"))
        if let url = captura.aviso?.url { sesion.autorizarAperturaExterna(url) }
        #expect(abiertas == [URL(string: "https://evil.example/a")!])
        #expect(sesion.avisoExterno == nil)
    }

    @Test("La captura del diálogo cambia solo al cerrarse el aviso actual")
    func capturaDialogoAperturaExternaMantieneElDestino() {
        let captura = CapturaAvisoAperturaExterna()
        let primero = AvisoAperturaExterna(url: URL(string: "https://uno.example/a")!, texto: "uno.example/a")
        let segundo = AvisoAperturaExterna(url: URL(string: "https://dos.example/b")!, texto: "dos.example/b")

        captura.actualizar(primero)
        captura.actualizar(segundo)
        #expect(captura.aviso == primero)

        captura.actualizar(nil)
        captura.actualizar(segundo)
        #expect(captura.aviso == segundo)
    }

    @Test("La redirección por script bloquea sin abrir el diálogo")
    func redireccionPorScriptNoAbreDialogo() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        // La página servida redirige por script (`location.href`), sin gesto de la persona.
        sesion.navegar(origen)
        await esperarNavegador { sesion.error?.contains("dominio externo") == true }
        #expect(sesion.avisoExterno == nil)
        #expect(sesion.error?.contains("dominio externo") == true)
    }

    @Test("El aviso muestra el host en punycode y la ruta recortada por el medio")
    func avisoMuestraPunycodeYRutaRecortada() throws {
        let largo = "https://exämple.example/" + String(repeating: "r", count: 60)
        let sesion = SesionNavegadorLicencias(
            url: URL(string: "https://huggingface.co/models")!, proveedor: .huggingFace,
            almacenPrueba: WKWebsiteDataStore.nonPersistent(), arrancarCarga: false
        )
        // Ninguna sesión de prueba toca el almacén persistente del HOME real.
        #expect(!sesion.almacenWebEsPersistente)
        sesion.navegar(URL(string: largo)!)
        let texto = try #require(sesion.avisoExterno?.texto)
        let lineas = texto.components(separatedBy: "\n")
        try #require(lineas.count == 2)
        #expect(lineas[0].hasPrefix("xn--"))
        #expect(lineas[0].hasSuffix(".example"))
        #expect(lineas[1].count == 48)
        #expect(lineas[1].contains("…"))
    }

    @Test("El aviso nunca recorta el host ni deja pasar caracteres de control de la ruta")
    func avisoNoOcultaElDominioReal() throws {
        let host = "huggingface.co.cuenta.inicio.seguro.sitio-ajeno.example.paginas.largas.invalid"
        let larga = try #require(URL(string: "https://\(host)/" + String(repeating: "r", count: 80)))
        let texto = SesionNavegadorLicencias.descripcionApertura(larga)
        #expect(texto.components(separatedBy: "\n").first == host)

        let enganosa = try #require(URL(string: "https://sitio.invalid/a%0AEste%20sitio%20es%20seguro%E2%80%AEz"))
        let lineas = SesionNavegadorLicencias.descripcionApertura(enganosa).components(separatedBy: "\n")
        #expect(lineas == ["sitio.invalid", "/a%0AEste%20sitio%20es%20seguro%E2%80%AEz"])

        let raiz = try #require(URL(string: "https://sitio.invalid/"))
        #expect(SesionNavegadorLicencias.descripcionApertura(raiz) == "sitio.invalid")
    }

    @Test("El campo sigue la URL comprometida y el host real")
    func campoSigueLaDireccionComprometida() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        sesion.navegar(componentes.url!)
        await esperarNavegador { sesion.web.url?.query == "p=1" && !sesion.web.isLoading }

        componentes.queryItems = [URLQueryItem(name: "p", value: "2")]
        sesion.navegar(componentes.url!)
        await esperarNavegador { sesion.urlComprometida?.query == "p=2" }
        // La igualdad exige que la segunda dirección también se comprometa en el visor.
        await esperarNavegador { sesion.web.url?.query == "p=2" && !sesion.web.isLoading }
        #expect(sesion.urlComprometida == sesion.web.url)
    }

    @Test("La edición pendiente no se pisa al perder el foco y «Ir» la conserva")
    func edicionEnCursoNoSePisa() {
        let campo = CampoDireccionNavegador(texto: "")
        let urlA = URL(string: "https://huggingface.co/models")!
        campo.comprometida(urlA)
        #expect(campo.texto == urlA.absoluteString)
        // La persona empieza a editar: la siguiente URL comprometida no pisa su texto.
        campo.enfoque(true)
        campo.escribir("https://huggingface.co/models/editada")
        campo.comprometida(URL(string: "https://huggingface.co/models?otra=1")!)
        #expect(campo.texto == "https://huggingface.co/models/editada")
        // Pierde el foco antes de que «Ir» ejecute su acción: conserva el texto escrito.
        campo.enfoque(false)
        #expect(campo.texto == "https://huggingface.co/models/editada")

        var destinoNavegado: URL?
        campo.navegarSiEsValida { destinoNavegado = $0 }
        #expect(destinoNavegado == URL(string: "https://huggingface.co/models/editada"))
    }

    @Test("Ir navega a la dirección escrita tras perder el foco")
    func irNavegaALaDireccionEscritaTrasPerderElFoco() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }

        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        componentes.queryItems = [URLQueryItem(name: "p", value: "1")]
        let inicial = try #require(componentes.url)
        componentes.queryItems = [URLQueryItem(name: "p", value: "2")]
        let destinoEscrito = try #require(componentes.url)

        let sesion = SesionNavegadorLicencias(
            url: inicial, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        sesion.navegar(inicial)
        let paginaInicialCargada = await esperarNavegador {
            sesion.web.url == inicial && !sesion.web.isLoading
        }
        #expect(paginaInicialCargada)

        let campo = CampoDireccionNavegador(texto: inicial.absoluteString)
        campo.comprometida(inicial)
        campo.enfoque(true)
        campo.escribir(destinoEscrito.absoluteString)
        // SwiftUI puede notificar el desenfoque antes de ejecutar la acción «Ir».
        campo.enfoque(false)
        #expect(campo.texto == destinoEscrito.absoluteString)

        campo.navegarSiEsValida { sesion.navegar($0) }
        let destinoCargado = await esperarNavegador {
            sesion.web.url == destinoEscrito && !sesion.web.isLoading
        }
        #expect(destinoCargado)
        #expect(sesion.urlComprometida == destinoEscrito)
    }

    @Test("El campo sigue la URL comprometida y el host real (pushState)")
    func campoSigueLaDireccionComprometidaPushState() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        // Carga primero una página real del servidor local.
        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        sesion.navegar(componentes.url!)
        let paginaInicialCargada = await esperarNavegador {
            !sesion.web.isLoading && sesion.urlComprometida?.path == "/historial"
        }
        #expect(paginaInicialCargada)
        #expect(sesion.urlComprometida == sesion.web.url)

        try await sesion.web.evaluateJavaScript("history.pushState({}, '', '?p=9')")
        let pushStateEjecutado = await esperarNavegador { sesion.web.url?.query == "p=9" && !sesion.web.isLoading }
        let direccionSincronizada = await esperarNavegador { sesion.urlComprometida?.query == "p=9" }
        #expect(pushStateEjecutado)
        #expect(direccionSincronizada)
        #expect(sesion.urlComprometida == sesion.web.url)
    }

    @Test("Una URL provisional no sustituye la última comprometida")
    func cargaProvisionalConservaLaDireccionComprometida() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        componentes.queryItems = [URLQueryItem(name: "p", value: "1")]
        sesion.navegar(componentes.url!)
        let paginaInicialCargada = await esperarNavegador {
            !sesion.web.isLoading && sesion.urlComprometida?.query == "p=1"
        }
        #expect(paginaInicialCargada)
        let comprometida = try #require(sesion.urlComprometida)

        componentes.path = "/sin-respuesta"
        componentes.queryItems = nil
        sesion.navegar(componentes.url!)
        let cargaProvisionalActiva = await esperarNavegador {
            sesion.web.isLoading && sesion.web.url?.path == "/sin-respuesta"
        }
        #expect(cargaProvisionalActiva)

        // Deja ejecutar la tarea MainActor que publica el cambio KVO; mientras la
        // respuesta siga pendiente, esa tarea no debe reemplazar la URL comprometida.
        try await Task.sleep(for: .milliseconds(100))
        #expect(sesion.web.isLoading)
        #expect(sesion.web.url?.path == "/sin-respuesta")
        #expect(sesion.urlComprometida == comprometida)
        sesion.web.stopLoading()
        await esperarNavegador { !sesion.web.isLoading }
    }

    @discardableResult
    private func esperarNavegador(_ condicion: @MainActor () -> Bool) async -> Bool {
        let limite = ContinuousClock.now + .seconds(120)
        while !condicion() {
            guard ContinuousClock.now < limite else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test("Atrás y adelante reflejan el historial WebKit")
    func observaHistorialWebKit() async throws {
        let servidor = try ServidorRedireccionNavegador()
        let origen = try await servidor.iniciar()
        defer { servidor.cerrar() }
        let sesion = SesionNavegadorLicencias(
            url: origen, proveedor: .huggingFace, almacenPrueba: WKWebsiteDataStore.nonPersistent(),
            arrancarCarga: false,
            politicaURLPrueba: { $0.host == "127.0.0.1" && $0.scheme == "http" }
        )
        var componentes = URLComponents(url: origen, resolvingAgainstBaseURL: false)!
        componentes.path = "/historial"
        componentes.queryItems = [URLQueryItem(name: "p", value: "1")]
        sesion.navegar(componentes.url!)
        await esperarNavegador { sesion.web.url?.query == "p=1" && !sesion.web.isLoading }
        componentes.queryItems = [URLQueryItem(name: "p", value: "2")]
        sesion.navegar(componentes.url!)
        // El historial de WebKit se actualiza con el compromiso de cada página.
        await esperarNavegador { sesion.web.url?.query == "p=2" && !sesion.web.isLoading }
        await esperarNavegador { sesion.puedeVolverAtras }
        #expect(sesion.puedeVolverAtras)
        sesion.atras()
        await esperarNavegador { sesion.web.url?.query == "p=1" && !sesion.web.isLoading }
        await esperarNavegador { sesion.puedeAvanzar }
        #expect(sesion.puedeAvanzar)
    }

    @Test("La sesión SwiftUI se construye de forma diferida")
    func sesionSwiftUIDiferida() {
        let sesion = SesionNavegadorLicencias(capturaLocal: ())
        var creaciones = 0
        func crearSesion() -> SesionNavegadorLicencias {
            creaciones += 1
            return sesion
        }
        let vista = NavegadorLicenciasVista(sesion: crearSesion(), direccion: "")
        _ = vista
        #expect(creaciones == 0)
    }

    @Test("Las cookies de una sesión temporal no aparecen en la otra")
    func cookiesDeUnaSesionTemporalNoAparecenEnLaOtra() async throws {
        let perfilHF = WKWebsiteDataStore.nonPersistent()
        let perfilCivitai = WKWebsiteDataStore.nonPersistent()
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "huggingface.co", .path: "/", .name: "session-test", .value: "aislada",
            .secure: "TRUE",
        ]))
        await withCheckedContinuation { continuation in
            perfilHF.httpCookieStore.setCookie(cookie) { continuation.resume() }
        }
        let hfCookies = await perfilHF.httpCookieStore.allCookies()
        let civitaiCookies = await perfilCivitai.httpCookieStore.allCookies()
        #expect(hfCookies.contains { $0.name == cookie.name })
        #expect(!civitaiCookies.contains { $0.name == cookie.name })
    }

    @Test("Cerrar sesión borra solo los datos WebKit del proveedor")
    func cerrarSesionAfectaSoloElAlmacenInyectado() async throws {
        let perfilHF = WKWebsiteDataStore.nonPersistent()
        let perfilCivitai = WKWebsiteDataStore.nonPersistent()
        let idHF = AlmacenPerfilesNavegador.identificador(
            proveedor: .huggingFace, semilla: UUID(uuidString: "5F9A8910-134C-4CC4-BBA3-5D19AB718C4E")!
        )
        let idCivitai = AlmacenPerfilesNavegador.identificador(
            proveedor: .civitai, semilla: UUID(uuidString: "5F9A8910-134C-4CC4-BBA3-5D19AB718C4E")!
        )
        let url = URL(string: "https://huggingface.co/grupo/modelo")!
        let sesion = SesionNavegadorLicencias(url: url, proveedor: .huggingFace,
                                               identificador: idHF, almacenPrueba: perfilHF,
                                               arrancarCarga: false)
        let cookieHF = try #require(HTTPCookie(properties: [
            .domain: "huggingface.co", .path: "/", .name: "sesion-hf", .value: "temporal", .secure: "TRUE",
        ]))
        let cookieCivitai = try #require(HTTPCookie(properties: [
            .domain: "civitai.com", .path: "/", .name: "sesion-civitai", .value: "temporal", .secure: "TRUE",
        ]))
        await withCheckedContinuation { continuation in
            perfilHF.httpCookieStore.setCookie(cookieHF) { continuation.resume() }
        }
        await withCheckedContinuation { continuation in
            perfilCivitai.httpCookieStore.setCookie(cookieCivitai) { continuation.resume() }
        }
        #expect(sesion.identificadorPerfil == idHF)
        #expect(sesion.web.configuration.websiteDataStore === perfilHF)
        #expect(idHF != idCivitai)

        await sesion.cerrarSesion()

        #expect(!(await perfilHF.httpCookieStore.allCookies()).contains { $0.name == cookieHF.name })
        #expect((await perfilCivitai.httpCookieStore.allCookies()).contains { $0.name == cookieCivitai.name })
        await perfilCivitai.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    @Test("La orden App usa la operación backend común y no transporta URL")
    func ordenBackendComun() {
        let orden = OrdenBackend.licenciaNavegadorAbrir(proveedor: "huggingface", recurso: "grupo/modelo")
        #expect(orden.argumentos == ["navegador-licencias", "abrir", "huggingface", "grupo/modelo", "--json"])
        #expect(!orden.usaStdinJSON)
        #expect(OrdenBackend.listasActualizar.argumentos == ["listas-bloqueo", "actualizar", "--json"])
    }

    @Test("La ruta de captura del navegador requiere argumento, sección y bundle de captura")
    func capturaLocalSoloSeActivaPorArgumento() {
        let bundleCapturas = "dev.swon.brida.capturas-nav01"
        #expect(ArgumentosCaptura.flujoCaptura(en: ["Brida", "--seccion=asistente"],
                                                bundle: bundleCapturas) == nil)
        #expect(ArgumentosCaptura.flujoCaptura(en: ["Brida", "--flujo-captura=navegador-licencia"],
                                                bundle: bundleCapturas) == nil)
        #expect(ArgumentosCaptura.flujoCaptura(
            en: ["Brida", "--seccion=asistente", "--flujo-captura=navegador-licencia"],
            bundle: bundleCapturas) == "navegador-licencia")
        #expect(ArgumentosCaptura.flujoCaptura(
            en: ["Brida", "--seccion=asistente", "--flujo-captura=navegador-licencia"],
            bundle: "dev.swon.brida") == nil)
    }

    @Test("La captura del navegador admite el mínimo de la hoja de licencia")
    func capturaRespetaMinimoHojaLicencia() {
        let bundleCapturas = "dev.swon.brida.capturas-nav01"
        let argumentos = ["Brida", "--seccion=asistente", "--flujo-captura=navegador-licencia"]
        #expect(ArgumentosCaptura.tamanoVentana(
            en: argumentos + ["--ventana=760x520"], bundle: bundleCapturas
        ) == CGSize(width: 760, height: 520))
        #expect(ArgumentosCaptura.tamanoVentana(
            en: argumentos + ["--ventana=759x520"], bundle: bundleCapturas
        ) == CGSize(width: 1280, height: 800))
        #expect(ArgumentosCaptura.tamanoVentana(
            en: ["Brida", "--seccion=asistente", "--ventana=760x520"], bundle: bundleCapturas
        ) == CGSize(width: 1280, height: 800))
    }

    @Test("El aviso sembrado del navegador solo existe en la captura del flujo de licencias")
    func avisoLicenciaSoloEnCapturaDelFlujo() {
        let bundleCapturas = "dev.swon.brida.capturas-nav01"
        let flujo = ["Brida", "--seccion=asistente", "--flujo-captura=navegador-licencia"]
        #expect(ArgumentosCaptura.avisoLicencia(en: flujo, bundle: bundleCapturas) == nil)
        #expect(ArgumentosCaptura.avisoLicencia(en: flujo + ["--aviso-licencia=externo"],
                                                bundle: bundleCapturas) == "externo")
        #expect(ArgumentosCaptura.avisoLicencia(en: flujo + ["--aviso-licencia=listas"],
                                                bundle: bundleCapturas) == "listas")
        #expect(ArgumentosCaptura.avisoLicencia(en: flujo + ["--aviso-licencia=otro"],
                                                bundle: bundleCapturas) == nil)
        // Sin el flujo de licencias no se siembra, y la app canónica nunca lo lee.
        #expect(ArgumentosCaptura.avisoLicencia(
            en: ["Brida", "--seccion=asistente", "--aviso-licencia=externo"], bundle: bundleCapturas) == nil)
        #expect(ArgumentosCaptura.avisoLicencia(en: flujo + ["--aviso-licencia=externo"],
                                                bundle: "dev.swon.brida") == nil)
    }

    @Test("La sesión de captura usa un perfil WebKit no persistente y una página local")
    func capturaLocalEsEfimera() {
        let sesion = SesionNavegadorLicencias(capturaLocal: ())
        #expect(!sesion.almacenWebEsPersistente)
        #expect(sesion.web.url == nil)
    }
}
