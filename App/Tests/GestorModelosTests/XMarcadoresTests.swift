//
//  XMarcadoresTests.swift — traer los marcadores de X: la página por pasos, lo que se guarda y cuándo se para
//
//  La página real se imita con una muestra local; el recorrido, con una página inventada. Sin red ni cuenta de X.
//

import Foundation
import Testing
import WebKit
@testable import GestorModelos
@testable import GestorModelosCore

@MainActor
private final class PaginaPrueba: PaginaMarcadoresX {
    var vaciada = false
    var fallo: String?
    var entrar = false
    var enOtraCosa = false
    var aperturas = 0
    var pasos: [Data?]
    /// Lo que devuelve cuando se acaban los pasos.
    var despues: Data?
    var alPaso: (() -> Void)?

    init(_ pasos: [Data?] = [], despues: Data? = nil) {
        self.pasos = pasos
        self.despues = despues
    }

    func abrirMarcadores() { aperturas += 1 }
    func paso() async -> Data? {
        await Task.yield()
        alPaso?()
        return pasos.isEmpty ? despues : pasos.removeFirst()
    }
    func pideEntrar() async -> Bool { entrar }
}

private func paso(_ ids: ClosedRange<Int>? = nil, pagina: String = "https://x.com/i/bookmarks", alFinal: Bool = false,
                  cargando: Bool = false, articulos: Int = 3, conPermalink: Int = 3) -> Data {
    let publicaciones = (ids.map(Array.init) ?? []).map { id -> [String: Any] in
        ["url": "https://x.com/prueba/status/\(id)", "usuario": "prueba", "texto": "Publicación \(id)", "medios": [], "enlaces": []]
    }
    let cuerpo: [String: Any] = [
        "version": SelectoresX.version, "paginaOrigen": pagina,
        "diagnostico": ["articulos": articulos, "conPermalink": conPermalink],
        "publicaciones": publicaciones, "alFinal": alFinal, "cargando": cargando,
    ]
    return try! JSONSerialization.data(withJSONObject: cuerpo)
}

@Suite("X · traer los marcadores", .estadoDePruebaPropio)
@MainActor
struct XMarcadoresTests {
    private let archivo: URL
    private let almacen: AlmacenColeccionesX
    private let defaults: UserDefaults

    init() throws {
        let nombre = "x-marcadores-\(UUID().uuidString)"
        archivo = FileManager.default.temporaryDirectory.appendingPathComponent(nombre).appendingPathComponent("g.json")
        almacen = AlmacenColeccionesX(archivo: archivo)
        defaults = DefaultsDePrueba.nuevo()
    }

    // Plazo largo: con la suite entera a la vez, el hilo principal tarda minutos en volver aquí.
    private func traer(_ pagina: PaginaPrueba, plazo: Duration = .seconds(3600)) async -> ImportadorMarcadoresX {
        let importador = ImportadorMarcadoresX(pagina: pagina, almacen: almacen, defaults: defaults,
                                               pausa: .zero, plazo: plazo, esperas: [])
        importador.empezar()
        await importador.tarea?.value
        return importador
    }

    @Test("Llega al final, lo guarda todo con su origen y lo último marcado queda delante")
    func completa() async throws {
        let pagina = PaginaPrueba([nil, paso(1...3), paso(4...5)], despues: paso(alFinal: true))
        let importador = await traer(pagina)

        #expect(importador.estado == .terminado(.completa))
        #expect(importador.cuenta == .init(nuevas: 5))
        #expect(importador.pasadas == 1)
        #expect(pagina.aperturas == 1)
        let guardados = try await almacen.todos()
        #expect(guardados.allSatisfy { $0.procedencia.origen == .marcadorX })
        #expect(guardados.sorted { $0.procedencia.capturadaEn > $1.procedencia.capturadaEn }.map(\.raiz.identificador) == ["1", "2", "3", "4", "5"])
    }

    @Test("Tras una vez completa, la siguiente para al llegar a lo ya traído; si se cortó, vuelve hasta el final")
    func soloLoNuevo() async throws {
        _ = await traer(PaginaPrueba([paso(100...140)], despues: paso(alFinal: true)))

        let siguiente = PaginaPrueba([paso(99...99), paso(100...130), paso(131...140)], despues: paso(alFinal: true))
        let segunda = await traer(siguiente)
        #expect(segunda.estado == .terminado(.completa))
        #expect(segunda.cuenta == .init(nuevas: 1, conocidas: 31))
        #expect(siguiente.pasos.count == 1)

        // Trae uno nuevo y se corta: queda un hueco.
        let cortada = PaginaPrueba([paso(98...98)])
        cortada.alPaso = { [unowned cortada] in if cortada.pasos.isEmpty { cortada.vaciada = true } }
        #expect(await traer(cortada).estado == .terminado(.salio))
        let entera = PaginaPrueba([paso(98...98), paso(100...140), paso(90...90)], despues: paso(alFinal: true))
        #expect(await traer(entera).cuenta.nuevas == 1)
    }

    @Test("Cada final dice lo que ha pasado")
    func finales() async {
        let sinSesion = PaginaPrueba(despues: paso(pagina: "https://x.com/i/flow/login"))
        sinSesion.entrar = true
        #expect(await traer(sinSesion).estado == .terminado(.sinSesion))
        let fuera = paso(pagina: "https://x.com/home")
        #expect(await traer(PaginaPrueba([paso(1...2)], despues: fuera)).estado == .terminado(.salio))
        #expect(await traer(PaginaPrueba(despues: fuera), plazo: .zero).estado == .terminado(.sinRespuesta))
        #expect(await traer(PaginaPrueba(despues: paso(pagina: "https://x.com/i/otra")), plazo: .zero).estado == .terminado(.estructura))
        #expect(await traer(PaginaPrueba(despues: paso(alFinal: true, articulos: 0, conPermalink: 0))).estado == .terminado(.vacia))
        #expect(await traer(PaginaPrueba(despues: paso(alFinal: true, conPermalink: 0))).estado == .terminado(.estructura))
        #expect(await traer(PaginaPrueba([paso(1...2)], despues: paso(cargando: true))).estado == .terminado(.interrumpida))
        #expect(await traer(PaginaPrueba(), plazo: .zero).estado == .terminado(.sinRespuesta))
        let rota = PaginaPrueba()
        rota.fallo = "sin conexión"
        #expect(await traer(rota).estado == .terminado(.fallo("sin conexión")))
    }

    @Test("Espera a que carguen los marcadores aunque la página de antes siga respondiendo, también en Historia")
    func llegaTarde() async {
        let historia = "https://x.com/i/history"
        let pagina = PaginaPrueba(Array(repeating: paso(pagina: "https://x.com/home"), count: 20) + [paso(11...13, pagina: historia)],
                                  despues: paso(pagina: historia, alFinal: true))
        let importador = await traer(pagina)
        #expect(importador.estado == .terminado(.completa))
        #expect(importador.cuenta == .init(nuevas: 3))
    }

    @Test("Reconoce los marcadores donde X los enseña, y no «Me gusta» ni una carpeta suelta", arguments: [
        ("https://x.com/i/bookmarks", true), ("https://x.com/i/bookmarks/all", true),
        ("https://x.com/i/history", true), ("https://x.com/i/history/", true), ("https://x.com/i/history/bookmarks", true),
        ("https://x.com/i/history/likes", false), ("https://x.com/i/history?tab=likes", false),
        ("https://x.com/i/history/articles", false), ("https://x.com/i/bookmarks/1234567890", false),
        ("https://x.com/home", false), ("https://x.com/bookmarks", false), ("https://x.com/i/flow/login", false),
    ])
    func paginaDeMarcadores(_ direccion: String, _ esperado: Bool) throws {
        #expect(ValidadorCapturaX.esPaginaDeMarcadores(try #require(URLComponents(string: direccion))) == esperado)
    }

    @Test("Si X deja de mandar, se descansa y se sigue solo sin contar dos veces lo ya visto")
    func sigueTrasElCorte() async throws {
        let pagina = PaginaPrueba([paso(1...2)] + Array(repeating: paso(cargando: true), count: 6) + [paso(1...2), paso(3...4)], despues: paso(alFinal: true))
        let importador = ImportadorMarcadoresX(pagina: pagina, almacen: almacen, defaults: defaults, pausa: .zero,
                                               plazo: .seconds(3600), esperas: [.milliseconds(1)])
        importador.empezar()
        while importador.enMarcha { try await Task.sleep(for: .milliseconds(5)) }
        #expect(importador.estado == .terminado(.completa))
        #expect(importador.cuenta == .init(nuevas: 4) && pagina.aperturas == 2)
    }

    @Test("Al seguir, no le quita la página a quien está usando el navegador")
    func noQuitaLaPagina() async throws {
        let pagina = PaginaPrueba([paso(1...2)] + Array(repeating: paso(cargando: true), count: 6) + [paso(3...4)], despues: paso(alFinal: true))
        pagina.enOtraCosa = true
        let importador = ImportadorMarcadoresX(pagina: pagina, almacen: almacen, defaults: defaults, pausa: .zero,
                                               plazo: .seconds(3600), esperas: [.milliseconds(1)])
        importador.empezar()
        while true { if case .esperando = importador.estado { break }; try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(pagina.aperturas == 1 && importador.enMarcha)
        pagina.enOtraCosa = false
        while importador.enMarcha { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pagina.aperturas == 2 && importador.cuenta.nuevas == 4)
    }

    @Test("Lo nuevo se trae solo después de la primera vez entera, cada seis horas, con el navegador libre y si no se ha apagado")
    func automatico() async throws {
        let pagina = PaginaPrueba([paso(1...2)], despues: paso(alFinal: true))
        let importador = ImportadorMarcadoresX(pagina: pagina, almacen: almacen, defaults: defaults, pausa: .zero, plazo: .seconds(3600), esperas: [])
        var libre = true, apartadas = 0
        let sincronizador = SincronizadorMarcadoresX(importador: importador, defaults: defaults, libre: { libre }, apartar: { apartadas += 1 })
        #expect(!sincronizador.mirar(), "nadie los ha traído todavía")
        importador.empezar()
        await importador.tarea?.value
        #expect(sincronizador.estrenado && !sincronizador.mirar(), "el aviso de que ha ido bien no frena lo siguiente")
        let luego = Date.now.addingTimeInterval(SincronizadorMarcadoresX.cada + 60)
        libre = false
        #expect(!sincronizador.mirar(ahora: luego))
        libre = true
        sincronizador.activo = false
        #expect(!sincronizador.mirar(ahora: luego))
        sincronizador.activo = true
        pagina.pasos = [paso(1...2)]
        #expect(sincronizador.mirar(ahora: luego) && apartadas == 1)
        await importador.tarea?.value
        #expect(importador.estado == .inactivo, "si va bien, no pide atención")
    }

    @Test("Parar corta en el acto, conserva lo guardado y deja empezar otra vez")
    func parar() async throws {
        let pagina = PaginaPrueba([paso(1...2)], despues: paso(3...4))
        let importador = ImportadorMarcadoresX(pagina: pagina, almacen: almacen, defaults: defaults, pausa: .zero,
                                               plazo: .seconds(3600))
        pagina.alPaso = { if pagina.pasos.isEmpty { importador.parar() } }
        importador.empezar()
        await importador.tarea?.value

        #expect(importador.estado == .terminado(.parada))
        #expect(try await almacen.todos().count == 2)
        importador.descartar()
        #expect(importador.estado == .inactivo)
    }

    @Test("Un enlace copiado se guarda una vez; un texto sin enlaces de X no guarda nada")
    func enlaceCopiado() async throws {
        let modelo = ModeloX(almacen: almacen, duracionAviso: .seconds(3600))
        await modelo.guardarEnlaces(de: "nada https://example.com/a/status/1")
        #expect(modelo.elementos.isEmpty)

        await modelo.guardarEnlaces(de: "mira https://x.com/prueba/status/77?s=20\nhttps://twitter.com/prueba/status/77")
        #expect(modelo.aviso == .guardado)
        #expect(modelo.elementos.map(\.procedencia.origen) == [.enlaceCopiado])
        #expect(ModeloX.enlaces(modelo.filtrados) == ["https://x.com/prueba/status/77"])
        #expect(modelo.identificadores == ["77"])
    }

    @Test("Con marcadores de X el archivo es de la versión 6 y se vuelve a leer")
    func versionSeis() async throws {
        _ = await traer(PaginaPrueba([paso(1...1)], despues: paso(alFinal: true)))
        let datos = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])
        #expect(datos["version"] as? Int == 6)
        #expect(try await AlmacenColeccionesX(archivo: archivo).todos().count == 1)
    }

    @Test("La fecha que falta sale del identificador; los antiguos no la llevan")
    func fechaDelIdentificador() {
        // El primer tuit de la documentación de X sobre identificadores:.000Z.
        #expect(ValidadorCapturaX.fechaDe(identificador: "1275828087666679809").map { Int($0.timeIntervalSince1970) } == 1_593_016_094)
        #expect(ValidadorCapturaX.fechaDe(identificador: "20") == nil)
        #expect(ValidadorCapturaX.fechaDe(identificador: "9999999999999999999") == nil)
    }

    @Test("La lectura de cada final tiene título en los tres idiomas")
    func textos() {
        let finales: [ImportadorMarcadoresX.Final] = [.completa, .parada, .interrumpida, .salio, .sinSesion, .vacia,
                                                      .estructura, .sinRespuesta, .fallo("causa")]
        for final in finales {
            let lectura = VistaImportacionX.lectura(final)
            #expect(!lectura.titulo.hasPrefix("x."))
            #expect(lectura.ayuda?.hasPrefix("x.") != true)
        }
    }
}

extension XWebKitAlmacenReal {
    @Suite("X · marcadores en la página de X", .serialized, .estadoDePruebaPropio)
    @MainActor
    struct XPaginaMarcadoresTests {
        @Test("Lee la maquetación sin marcas, despliega el texto, no mezcla la cita y baja a por más")
        func recorrePagina() async throws {
            let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
            sesion.web.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
            try await PruebasWebX.cargar(sesion.web, html: try PruebasWebX.fixture("x-marcadores-sin-testid"),
                                         base: "https://x.com/i/bookmarks")
            try await PruebasWebX.esperarAsync(30) {
                (try? await sesion.web.evaluateJavaScript("document.querySelectorAll('[data-brida-x]').length") as? Int) == 3
            }

            let primero = try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso))
            #expect(primero.enMarcadores)
            #expect(primero.capturas.map(\.raiz.usuario) == ["una", "dos", "tres"])
            #expect(primero.capturas.map(\.raiz.texto)[0] == "Con cita")
            #expect(primero.capturas[0].raiz.cita?.texto == "Texto de la cita")
            #expect(primero.capturas[1].raiz.texto.hasPrefix("Principio y final"))
            #expect(primero.capturas[1].raiz.enlaces.map(\.url.absoluteString) == ["https://huggingface.co/org-prueba/modelo-prueba"])
            #expect(primero.capturas[2].raiz.medios.map(\.absoluteString) == ["https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg"])
            #expect(primero.capturas.allSatisfy { $0.raiz.fecha != nil })

            let segundo = try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso))
            #expect(segundo.capturas.map(\.raiz.usuario) == ["cuatro"])
            let tercero = try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso))
            #expect(tercero.capturas.isEmpty && tercero.alFinal && !tercero.cargando)
            #expect(try await sesion.web.evaluateJavaScript("window.pulsado === undefined") as? Bool == true, "leer no pulsa nada fuera de la publicación")

            // El botón va con las acciones, no en el reproductor, y dice lo que ya está guardado.
            sesion.guardadas = ["2005000000000000001"]
            try await PruebasWebX.esperarAsync(10) {
                let rotulos = try? await sesion.web.evaluateJavaScript(
                    "Array.from(document.querySelectorAll('[data-engagement-action] ~ [data-brida-x]')).map(b => b.textContent)") as? [String]
                return rotulos?.count == 4 && rotulos?.first == TextosZona02e.t("core.selectores-x.guardada")
            }
        }

        @Test("Fuera de la sección la página sigue viva, se la puede devolver y al acabar se vacía")
        func sigueApartada() async throws {
            let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
            try await PruebasWebX.cargar(sesion.web, html: try PruebasWebX.fixture("x-marcadores-sin-testid"),
                                         base: "https://x.com/i/bookmarks")
            sesion.apartar()
            let panel = try #require(sesion.web.window)
            #expect(panel.ignoresMouseEvents && !panel.canBecomeKey)
            #expect(try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso)).capturas.count == 3)
            #expect(try #require(await sesion.paso().flatMap(ValidadorCapturaX.validarPaso)).capturas.count == 1)

            sesion.importacionTerminada()
            #expect(sesion.vaciada && !panel.isVisible)
        }

        @Test("Al abrir los marcadores con el navegador en reposo no se vuelve al inicio de X")
        func saleDelReposo() {
            let sesion = SesionWebX(identificador: UUID(), almacenWebKit: .nonPersistent())
            sesion.reposar()
            #expect(sesion.vaciada)
            sesion.abrirMarcadores()
            #expect(!sesion.vaciada)
            sesion.iniciarSiHaceFalta()
            #expect(sesion.web.url?.path == "/i/bookmarks")
            sesion.web.stopLoading()
        }
    }
}
