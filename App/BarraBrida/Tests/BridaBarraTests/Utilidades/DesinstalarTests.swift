import Foundation
import Synchronization
import Testing
@testable import BarraBrida

@Suite("Desinstalar: la app y lo que dejó", .estadoDePruebaPropio)
@MainActor
struct DesinstalarTests {
    final class ArranquesFalsos: ArranquesDelMac {
        private let lista = Mutex<[String]>([])
        var parados: [String] { lista.withLock { $0 } }
        func parar(_ plist: String) async { lista.withLock { $0.append((plist as NSString).lastPathComponent) } }
        func volver(_ plist: String) async { lista.withLock { $0.append("vuelve " + (plist as NSString).lastPathComponent) } }
    }

    private let casa = CasaDePrueba(), abiertos = AbiertosFalsos(), permisos = PermisosFalsos(), apps = AppsDePrueba(), arranques = ArranquesFalsos()

    private func nueva() async -> UtilidadDesinstalar {
        permisos.estados[.discoEntero] = .falta
        let lugares = LugaresDePrueba(casa.lugares)
        let utilidad = UtilidadDesinstalar(casa: casa.casa, lugares: { lugares.leer() }, mac: apps, abiertos: abiertos, papelera: casa.papelera, arranques: arranques, permisos: permisos) { $0.aceptar() }
        utilidad.arrancar()
        utilidad.mirar(.fila)
        #expect(lugares.veces == 0, "sin abrirla no lee nada")
        utilidad.mirar(.pantalla)
        await utilidad.terminar()
        return utilidad
    }

    private func elegir(_ nombre: String, _ utilidad: UtilidadDesinstalar) async throws {
        utilidad.elegir(try #require(utilidad.apps.first { $0.nombre == nombre }))
        await utilidad.terminar()
    }

    @Test("Ni las de Apple ni Brida salen en la lista, y sin mirarla no se guarda nada")
    func lista() async {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.app("Safari", "com.apple.Safari")
        casa.app("Brida", "dev.brida.app")
        let utilidad = await nueva()
        #expect(utilidad.apps.map(\.nombre) == ["Notas"])
        #expect((utilidad.tamanos.values.first?.bytes ?? 0) > 3_000_000)
        utilidad.busqueda = "NOTAS"
        #expect(utilidad.visibles.count == 1)
        utilidad.mirar(.nadie)
        #expect(utilidad.apps.isEmpty && utilidad.tamanos.isEmpty)
    }

    @Test("Suyo es lo que lleva su identificador; lo que solo se llama igual sale sin marcar")
    func restos() async throws {
        let app = casa.app("Notas", "com.ejemplo.Notas", extensiones: ["com.ejemplo.Notas.Widget", "org.sparkle-project.Downloader"])
        let suyos = ["Caches/com.ejemplo.Notas", "Preferences/com.ejemplo.Notas.plist", "Preferences/ByHost/com.ejemplo.Notas.ABC.plist", "HTTPStorages/com.ejemplo.Notas.binarycookies",
                     "Saved Application State/com.ejemplo.Notas.savedState", "Application Support/com.ejemplo.Notas.Widget", "Application Support/Notas"]
        for ruta in suyos + ["Caches/com.ejemplo.NotasPro", "Caches/org.sparkle-project.Downloader", "Preferences/Notas.plist"] { casa.archivo("Library/" + ruta, kb: 8) }
        _ = casa.plist("Library/LaunchAgents/ayudante.plist", ["Label": "x", "Program": app + "/Contents/MacOS/ayudante"])
        let utilidad = await nueva()
        try await elegir("Notas", utilidad)
        let porNombre = utilidad.restos.filter { $0.duda == .nombre }.map { rutaCorta($0.pieza.ruta, casa: casa.casa) }
        #expect(Set(utilidad.restos.map { rutaCorta($0.pieza.ruta, casa: casa.casa) }) == Set((suyos + ["LaunchAgents/ayudante.plist"]).map { "~/Library/" + $0 }))
        #expect(porNombre == ["~/Library/Application Support/Notas"] && utilidad.marcados.count == suyos.count)
    }

    @Test("Lo que también usa otra app instalada no sale")
    func compartido() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.app("Notas 2", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a", kb: 8)
        let utilidad = await nueva()
        try await elegir("Notas", utilidad)
        #expect(utilidad.restos.isEmpty)
    }

    @Test("Primero la app y después lo suyo, parando antes sus arranques")
    func quitar() async throws {
        let app = casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a", kb: 8)
        casa.archivo("Library/Application Support/Notas/a", kb: 8)
        _ = casa.plist("Library/LaunchAgents/com.ejemplo.Notas.plist", ["Label": "com.ejemplo.Notas", "Program": app + "/x"])
        let utilidad = await nueva()
        try await elegir("Notas", utilidad)
        utilidad.pedirQuitar()
        await utilidad.terminar()
        #expect(casa.papelera.movidas.first == app && casa.papelera.movidas.count == 3 && arranques.parados == ["com.ejemplo.Notas.plist"])
        #expect(casa.hay("Library/Application Support/Notas/a"), "lo que no se marcó se queda")
        guard case let .hecho(nombre, _, quedadas, _) = utilidad.fin else { Issue.record("no acabó"); return }
        #expect(nombre == "Notas" && quedadas.isEmpty && utilidad.apps.isEmpty && utilidad.fase == .lista)
    }

    @Test("Si la app no se puede mover o está abierta, lo suyo no se toca")
    func noSePuede() async throws {
        let app = casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a", kb: 8)
        _ = casa.plist("Library/LaunchAgents/com.ejemplo.Notas.plist", ["Label": "com.ejemplo.Notas", "Program": app + "/x"])
        let utilidad = await nueva()
        try await elegir("Notas", utilidad)
        apps.marcha = ["com.ejemplo.Notas"]
        utilidad.pedirQuitar()
        #expect(utilidad.fin == .noSePudo(app: "Notas", ruta: app, veto: .appAbierta))
        utilidad.cerrar(try #require(utilidad.elegida))
        #expect(apps.cerradas == ["com.ejemplo.Notas"])
        apps.marcha = []
        casa.papelera.rechazar(app)
        utilidad.pedirQuitar()
        await utilidad.terminar()
        #expect(utilidad.fin == .noSePudo(app: "Notas", ruta: app, veto: .noSePudo) && casa.papelera.movidas.isEmpty)
        #expect(arranques.parados.isEmpty, "si la app se queda, su arranque sigue")
        #expect(casa.hay(app) && casa.hay("Library/Caches/com.ejemplo.Notas/a"))
    }

    @Test("Un identificador corto no abarca lo del fabricante, y un grupo es suyo solo si lleva su equipo")
    func sinAbarcar() {
        let corta = AppInstalada(id: "com.ejemplo", nombre: "Corta", ruta: "/x", propias: ["com.ejemplo.corta.ayuda"])
        #expect(corta.esSuyo("com.ejemplo") && !corta.esSuyo("com.ejemplo.Notas") && corta.esSuyo("com.ejemplo.corta.ayuda.cache"))
        #expect(corta.puedeUsar("com.ejemplo.Notas"), "para no tocar lo suyo, ante la duda sí")
        #expect(!AppInstalada(id: "com", nombre: "Mala", ruta: "/x").esSuyo("com.ejemplo.Notas"))
        #expect(BuscadorRestosApp.suyos(["ABC123.datos", "XYZ789.ajeno", "group.com.ajeno"], de: "ABC123") == ["ABC123.datos"])
        #expect(BuscadorRestosApp.gruposPropios(casa.app("Sin firma", "com.sin.firma")).isEmpty)
    }

    @Test("Si su ayudante la tiene abierta se para; si aun así no se puede quitar, vuelve")
    func ayudante() async throws {
        let app = casa.app("Notas", "com.ejemplo.Notas")
        _ = casa.plist("Library/LaunchAgents/com.ejemplo.Notas.plist", ["Label": "com.ejemplo.Notas", "Program": app + "/x"])
        abiertos.poner([app + "/Contents/MacOS/programa"])
        let utilidad = await nueva()
        try await elegir("Notas", utilidad)
        utilidad.pedirQuitar()
        await utilidad.terminar()
        #expect(utilidad.fin == .noSePudo(app: "Notas", ruta: app, veto: .abierto) && casa.papelera.movidas.isEmpty)
        #expect(arranques.parados == ["com.ejemplo.Notas.plist", "vuelve com.ejemplo.Notas.plist"])
    }

    @Test("Reconoce una app puesta con Homebrew")
    func homebrew() throws {
        let app = casa.app("Notas", "com.ejemplo.Notas"), caskroom = casa.casa + "/Caskroom"
        try FileManager.default.createDirectory(atPath: caskroom + "/notas/2.1", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: caskroom + "/notas/2.1/Notas.app", withDestinationPath: app)
        #expect(HomebrewApps.nombre(de: app, en: caskroom) == "notas" && HomebrewApps.nombre(de: casa.apps + "/Otra.app", en: caskroom) == nil)
    }
}
