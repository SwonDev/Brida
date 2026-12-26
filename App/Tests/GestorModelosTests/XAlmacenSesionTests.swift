//
//  XAlmacenSesionTests.swift — aislamiento del almacén de X y sesión que no se cierra sola
//
//  La Brida real usa un almacén histórico; las pruebas usan otro por ejecución y cada prueba de
//  comportamiento usa el suyo. Ninguna prueba abre, borra ni marca el almacén de producción.
//

import Foundation
import Testing
import WebKit
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("X · almacén de sesión por instancia", .estadoDePruebaPropio)
struct XAlmacenSesionTests {
    /// Huella SHA-256 del UUID histórico. El UUID no está en las pruebas: solo su huella.
    private static let huellaProduccion =
        "beb80c09701de990bfa6eb807aa98158ab31a5c58b38ebbd7c3b320e69b7834c"

    @Test("El identificador histórico no cambia: su huella sigue siendo la misma")
    func identificadorProduccionConservaHuella() {
        #expect(AlmacenWebX.huellaIdentificadorProduccion == Self.huellaProduccion)
    }

    @Test("Desde pruebas nunca se resuelve el almacén de la Brida real")
    func pruebasNuncaResuelvenProduccion() {
        let primero = AlmacenWebX.identificadorDeEstaInstancia()
        let segundo = AlmacenWebX.identificadorDeEstaInstancia()
        #expect(!AlmacenWebX.esAlmacenDeProduccion(primero))
        #expect(primero == segundo, "la misma ejecución debe compartir un solo almacén de pruebas")
        #expect(ContextoAlmacenX.esProcesoDePrueba())
        #expect(!ContextoAlmacenX.esAppRealInteractiva())
    }

    @Test("Cada ranura tiene su almacén: estable, distinto y fuera del de producción")
    func ranurasTienenAlmacenPropio() {
        let bundles = [AlmacenWebX.prefijoBundlesPruebas]
            + (1...12).map { "\(AlmacenWebX.prefijoBundlesPruebas).\($0)" }
        var vistos: [UUID] = []
        for bundle in bundles {
            let identificador = AlmacenWebX.identificador(paraBundle: bundle)
            #expect(!AlmacenWebX.esAlmacenDeProduccion(identificador), "\(bundle)")
            #expect(identificador == AlmacenWebX.identificador(paraBundle: bundle),
                    "\(bundle) debe conservar su almacén entre arranques")
            #expect(!vistos.contains(identificador), "\(bundle) reutiliza el almacén de otra ranura")
            vistos.append(identificador)
        }
    }

    @Test("Un bundle desconocido falla cerrado: tampoco hereda la sesión real")
    func bundleDesconocidoFallaCerrado() {
        let bundles: [String?] = [nil, "", "otra.app", "dev.swon.brida-pruebas"]
        for bundle in bundles {
            #expect(!AlmacenWebX.esAlmacenDeProduccion(
                AlmacenWebX.identificador(paraBundle: bundle)
            ), "\(bundle ?? "nil")")
        }
    }

    @Test("El bundle de producción tampoco obtiene el histórico por la vía derivada")
    func bundleProduccionFallaCerrado() {
        #expect(!AlmacenWebX.esAlmacenDeProduccion(
            AlmacenWebX.identificador(paraBundle: AlmacenWebX.bundleProduccion)
        ))
    }
}

@Suite("X · puerta de borrado del almacén", .estadoDePruebaPropio)
struct XProteccionAlmacenTests {
    @Test("Borrar el almacén clasificado como producción desde pruebas se rechaza y se registra")
    func borradoDeProduccionSeRechaza() async {
        let objetivo = UUID()
        let espia = EspiaOperacionesAlmacen()
        let registro = RegistroRechazos()
        let puerta = PuertaBorradoAlmacenX(
            identificador: objetivo,
            clasificador: ClasificadorProduccionDoble(objetivo: objetivo),
            operaciones: espia,
            registrar: { registro.anotar($0) }
        )

        await #expect(throws: BorradoAlmacenRechazado.self) { try await puerta.retirar() }
        await #expect(throws: BorradoAlmacenRechazado.self) { try await puerta.vaciar() }

        #expect(espia.cookiesConsultadas.isEmpty)
        #expect(espia.cookiesBorradas.isEmpty)
        #expect(espia.datosVaciados.isEmpty)
        #expect(espia.almacenesRetirados.isEmpty)
        #expect(registro.mensajes.count == 2)
        #expect(registro.mensajes.allSatisfy { $0.contains("rechazado") })
    }
}

extension XWebKitAlmacenReal {
    @Suite("X · almacén WebKit aislado y sesión persistente", .serialized, .estadoDePruebaPropio)
    @MainActor
    struct XAlmacenWebKitTests {
        private static func pistaTemporal() -> PistaSesionX {
            PistaSesionX(
                archivo: FileManager.default.temporaryDirectory
                    .appendingPathComponent("brida-x01-\(UUID().uuidString)", isDirectory: true)
                    .appendingPathComponent("sesion-iniciada", isDirectory: false)
            )
        }

        private static func cookieDeSesion() throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [
                .domain: "x.com", .path: "/", .name: "auth_token", .value: "prueba-local",
                .expires: Date.now.addingTimeInterval(86_400),
            ]))
        }

        private static func cookies(en almacen: WKWebsiteDataStore) async -> [HTTPCookie] {
            await almacen.httpCookieStore.allCookies()
        }

        private static func sembrar(_ cookie: HTTPCookie, en almacen: WKWebsiteDataStore) async {
            await almacen.httpCookieStore.setCookie(cookie)
        }

        @Test("La suite usa un almacén no persistente de pruebas y nunca el de producción")
        func laSuiteNoUsaProduccion() {
            let activo = AlmacenWebX.identificadorDeEstaInstancia()
            let almacen = WKWebsiteDataStore.nonPersistent()
            #expect(!AlmacenWebX.esAlmacenDeProduccion(activo))
            #expect(activo == AlmacenWebX.identificadorDeEstaInstancia())
            let vista = SesionWebX(identificador: activo, almacenWebKit: almacen)
            #expect(vista.web.configuration.websiteDataStore === almacen)
            #expect(!vista.web.configuration.websiteDataStore.isPersistent)
            #expect(vista.web.configuration.websiteDataStore.identifier == nil)
        }

        @Test("Dos almacenes WebKit no persistentes no comparten cookies")
        func almacenesNoCompartenCookies() async throws {
            let primero = WKWebsiteDataStore.nonPersistent()
            let segundo = WKWebsiteDataStore.nonPersistent()
            let cookie = try #require(HTTPCookie(properties: [
                .domain: "x.com", .path: "/", .name: "brida-x01-\(UUID().uuidString)", .value: "1",
                .expires: Date.now.addingTimeInterval(3_600),
            ]))

            let aislada = await Self.sembrarYComprobar(cookie, en: primero, buscandoEn: segundo)
            #expect(aislada)
        }

        private static func sembrarYComprobar(
            _ cookie: HTTPCookie, en primero: WKWebsiteDataStore, buscandoEn segundo: WKWebsiteDataStore
        ) async -> Bool {
            await primero.httpCookieStore.setCookie(cookie)
            let propias = await primero.httpCookieStore.allCookies()
            let ajenas = await segundo.httpCookieStore.allCookies()
            await primero.httpCookieStore.deleteCookie(cookie)
            return propias.contains { $0.name == cookie.name }
                && !ajenas.contains { $0.name == cookie.name }
        }

        @Test("La cookie de sesión sobrevive a cerrar la sección y a una instancia nueva")
        func laCookieSobreviveAlReinicio() async throws {
            let almacen = WKWebsiteDataStore.nonPersistent()
            let identificador = UUID()
            let pista = Self.pistaTemporal()
            let cookie = try Self.cookieDeSesion()

            let sesion = SesionWebX(identificador: identificador, pista: pista, almacenWebKit: almacen)
            await Self.sembrar(cookie, en: almacen)
            try await PruebasWebX.esperarAsync {
                await Self.cookies(en: almacen).contains { $0.name == cookie.name }
            }
            try await PruebasWebX.cargar(
                sesion.web,
                html: try PruebasWebX.fixture("x-inicio-sin-sesion"),
                base: "https://x.com/home"
            )
            // Con la cookie válida, una página con botón de acceso no anuncia caducidad.
            try await PruebasWebX.esperar { pista.estabaIniciada() }
            #expect(!sesion.sesionInvalidada)

            sesion.reposar()
            let reabierta = SesionWebX(identificador: identificador, pista: pista, almacenWebKit: almacen)
            try await PruebasWebX.esperarAsync {
                await Self.cookies(en: almacen).contains { $0.name == cookie.name }
            }
            #expect(!reabierta.sesionInvalidada)
            #expect(reabierta.web.configuration.websiteDataStore === almacen)
        }

        @Test("Si X invalida la sesión, avisa y «Volver a entrar» pide la página de acceso")
        func avisoDeReentradaEnUnClic() async throws {
            let pista = Self.pistaTemporal()
            pista.marcarIniciada()
            let sesion = SesionWebX(identificador: UUID(), pista: pista, almacenWebKit: .nonPersistent())
            try await PruebasWebX.cargar(
                sesion.web,
                html: try PruebasWebX.fixture("x-inicio-sin-sesion"),
                base: "https://x.com/home"
            )
            try await PruebasWebX.esperar { sesion.sesionInvalidada }

            let espia = EspiaReentradaPrueba()
            sesion.web.navigationDelegate = espia
            sesion.volverAEntrar()

            try await PruebasWebX.esperar {
                espia.urls.contains { $0.absoluteString == "https://x.com/i/flow/login" }
            }
            #expect(!sesion.sesionInvalidada)
        }

        @Test("Una cookie de sesión caducada no se toma por una sesión válida")
        func cookieCaducadaNoCuenta() async throws {
            let almacen = WKWebsiteDataStore.nonPersistent()
            let pista = Self.pistaTemporal()
            pista.marcarIniciada()
            let sesion = SesionWebX(identificador: UUID(), pista: pista, almacenWebKit: almacen)

            if let caducada = HTTPCookie(properties: [
                .domain: "x.com", .path: "/", .name: "auth_token", .value: "caducada",
                .expires: Date.now.addingTimeInterval(-60),
            ]) {
                await Self.sembrar(caducada, en: almacen)
            }
            try await PruebasWebX.cargar(
                sesion.web,
                html: try PruebasWebX.fixture("x-inicio-sin-sesion"),
                base: "https://x.com/home"
            )
            try await PruebasWebX.esperar { sesion.sesionInvalidada }

            #expect(sesion.sesionInvalidada)
        }

        @Test("Un usuario que nunca entró no ve un aviso de sesión caducada")
        func primeraVezSinAviso() async throws {
            let pista = Self.pistaTemporal()
            let sesion = SesionWebX(identificador: UUID(), pista: pista, almacenWebKit: .nonPersistent())
            try await PruebasWebX.cargar(
                sesion.web,
                html: try PruebasWebX.fixture("x-inicio-sin-sesion"),
                base: "https://x.com/home"
            )
            let programada = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(10)) {
                sesion.comprobacionSesion != nil
            }
            #expect(programada, "la primera comprobación debe quedar programada")
            let comprobacion = try #require(sesion.comprobacionSesion)
            await comprobacion.value

            #expect(!pista.estabaIniciada())
            #expect(!sesion.sesionInvalidada)
        }

        @Test("Cerrar sesión desde Brida olvida la pista y deja el almacén vacío")
        func cerrarSesionOlvidaLaPista() async throws {
            let almacen = WKWebsiteDataStore.nonPersistent()
            let pista = Self.pistaTemporal()
            pista.marcarIniciada()
            let cookie = try Self.cookieDeSesion()
            await Self.sembrar(cookie, en: almacen)

            let sesion = SesionWebX(identificador: UUID(), pista: pista, almacenWebKit: almacen)
            await sesion.cerrarSesion()

            #expect(sesion.errorCarga == nil, "\(sesion.errorCarga ?? "")")
            #expect(!pista.estabaIniciada())
            #expect(!sesion.sesionInvalidada)
            let restantes = await Self.cookies(en: almacen)
            #expect(!restantes.contains { $0.name == cookie.name })
        }

        @Test("Cerrar sesión sobre un almacén clasificado como producción no toca WebKit")
        func cerrarSesionDeProduccionSeRechaza() async {
            let objetivo = UUID()
            let espia = EspiaOperacionesAlmacen()
            let registro = RegistroRechazos()
            let sesion = SesionWebX(
                identificador: objetivo,
                pista: Self.pistaTemporal(),
                proteccion: { identificador in
                    PuertaBorradoAlmacenX(
                        identificador: identificador,
                        clasificador: ClasificadorProduccionDoble(objetivo: objetivo),
                        operaciones: espia,
                        registrar: { registro.anotar($0) }
                    )
                },
                almacenWebKit: .nonPersistent()
            )

            await sesion.cerrarSesion()

            #expect(sesion.errorCarga?.contains("rechazado") == true,
                    "\(sesion.errorCarga ?? "sin error")")
            #expect(espia.cookiesConsultadas.isEmpty)
            #expect(espia.datosVaciados.isEmpty)
            #expect(espia.almacenesRetirados.isEmpty)
            #expect(registro.mensajes.count == 1)
        }
    }
}

/// Registra la navegación que pide «Volver a entrar» y la cancela: ninguna prueba sale a la red.
@MainActor
final class EspiaReentradaPrueba: NSObject, WKNavigationDelegate {
    private(set) var urls: [URL] = []

    nonisolated func webView(
        _ web: WKWebView,
        decidePolicyFor accion: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            if let url = accion.request.url { urls.append(url) }
            decisionHandler(.cancel)
        }
    }
}

/// Doble del resolvedor: clasifica como producción solo el UUID que le da la prueba. El UUID
/// real nunca aparece en el código de pruebas y WebKit no se toca.
@MainActor
struct ClasificadorProduccionDoble: ClasificadorAlmacenX {
    let objetivo: UUID

    func esProduccion(_ identificador: UUID) -> Bool {
        identificador == objetivo
    }
}

/// Espía de las operaciones destructivas: si la puerta no rechazara, quedaría registrado aquí.
@MainActor
final class EspiaOperacionesAlmacen: OperacionesAlmacenX {
    private(set) var cookiesConsultadas: [UUID] = []
    private(set) var cookiesBorradas: [HTTPCookie] = []
    private(set) var datosVaciados: [UUID] = []
    private(set) var almacenesRetirados: [UUID] = []

    func cookies(de identificador: UUID) async -> [HTTPCookie] {
        cookiesConsultadas.append(identificador)
        return []
    }

    func borrarCookie(_ cookie: HTTPCookie, de identificador: UUID) async {
        cookiesBorradas.append(cookie)
    }

    func vaciarDatos(de identificador: UUID) async {
        datosVaciados.append(identificador)
    }

    func retirarAlmacen(_ identificador: UUID) async throws {
        almacenesRetirados.append(identificador)
    }
}

/// Recolector del registro de rechazos, para comprobar que la puerta deja constancia.
@MainActor
final class RegistroRechazos {
    private(set) var mensajes: [String] = []

    func anotar(_ mensaje: String) {
        mensajes.append(mensaje)
    }
}
