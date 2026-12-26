import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// Limpieza, Desinstalar, Discos y Grabar, con una carpeta personal de mentira. Solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Las pantallas de espacio y grabar", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasEspacioYGrabarTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    private func llenar(_ casa: CasaDePrueba) {
        casa.app("Slack", "com.tinyspeck.slackmacgap")
        casa.app("Google Chrome", "com.google.Chrome")
        casa.app("Figma", "com.figma.Desktop")
        for (ruta, mb) in [("Library/Caches/com.tinyspeck.slackmacgap/a", 18), ("Library/Application Support/Slack/Code Cache/a", 9), ("Library/Caches/com.figma.Desktop/a", 12),
                           ("Library/Caches/Google/Chrome/a", 24), ("Library/Caches/Homebrew/a", 16), (".npm/_cacache/a", 11), ("Library/Logs/Slack/a.log", 3),
                           ("Projects/tienda/node_modules/x/a.js", 14), ("Library/Application Support/Slack/datos", 6),
                           ("Library/Application Support/com.tinyspeck.slackmacgap/a", 4), ("Movies/Vacaciones.mov", 40), ("Trabajo/informe/a", 22)] { casa.archivo(ruta, kb: mb * 1024) }
        casa.archivo("Projects/tienda/package.json", kb: 1)
        try? LimpiezaTests.instalador(casa.casa + "/Downloads/Instalador de Figma.dmg")
        casa.archivo("Library/Containers/com.figma.Desktop/Data/Documents/Cartel.fig", kb: 9000)
        casa.archivo("Library/Preferences/com.antigua.Juego.plist", kb: 4, dias: 80)
        casa.archivo("Library/Caches/com.antigua.Juego/a", kb: 7000, dias: 80)
        _ = casa.plist("Library/LaunchAgents/com.tinyspeck.slackmacgap.plist", ["Label": "x", "Program": casa.apps + "/Slack.app/x"])
    }

    @Test("Todos los estados", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let casa = CasaDePrueba(), carpeta = CarpetaDePrueba(), permisos = PermisosFalsos(), apps = AppsDePrueba(), abiertos = AbiertosFalsos()
        llenar(casa)
        permisos.estados[.discoEntero] = .falta
        let lugares = LugaresDePrueba(casa.lugares)
        let limpieza = UtilidadLimpieza(carpeta: carpeta.url.appendingPathComponent("limpieza"), casa: casa.casa, lugares: { lugares.leer() }, apps: apps, abiertos: abiertos, papelera: casa.papelera,
                                        permisos: permisos) { $0.aceptar() }
        let quitar = UtilidadDesinstalar(casa: casa.casa, lugares: { lugares.leer() }, mac: apps, abiertos: abiertos, papelera: casa.papelera, arranques: DesinstalarTests.ArranquesFalsos(),
                                         permisos: permisos) { $0.aceptar() }
        let mac = DiscosTests.MacFalso()
        mac.discos = [DiscoMac(ruta: "/", nombre: "Macintosh HD", total: 994_000_000_000, libre: 212_000_000_000, expulsable: false, deRed: false),
                      DiscoMac(ruta: "/Volumes/Copias", nombre: "Copias", total: 2_000_000_000_000, libre: 1_340_000_000_000, expulsable: true, deRed: false)]
        let discos = UtilidadDiscos(casa: casa.casa, lugares: { lugares.leer() }, mac: mac, abiertos: abiertos, papelera: casa.papelera, permisos: permisos) { $0.aceptar() }
        let grabador = GrabarTests.GrabadorFalso()
        let grabar = UtilidadGrabar(carpeta: carpeta.url.appendingPathComponent("grabar"), peliculas: URL(fileURLWithPath: carpeta.url.path + "/Movies"), grabador: grabador,
                                    selector: GrabarTests.ZonaFalsa(), aviso: GrabarTests.AvisoFalso(), microfono: { false }, libre: { _ in .max }, cerrarPanel: {})
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, _ in
            switch id {
            case .limpieza: limpieza
            case .desinstalar: quitar
            case .discos: discos
            case .grabar: grabar
            default: nil
            }
        }
        almacen.enUtilidades = true
        for id in [IdUtilidadBarra.grabar, .limpieza, .desinstalar, .discos] { almacen.encender(id) }
        almacen.panel(abierto: true)
        await discos.terminar()
        vm.subpanel = .utilidades
        func foto(_ nombre: String) async throws {
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                    en: salida.appendingPathComponent("utilidades-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        try await foto("30-lista")
        almacen.ir(a: .utilidad(.limpieza))
        try await foto("31-limpieza")
        apps.marcha = ["com.figma.Desktop"]
        limpieza.mirarDescargas()
        await limpieza.terminar()
        limpieza.abiertas = [.caches, .restos, .proyectos]
        try await foto("32-limpieza-lista")
        limpieza.pedirLimpiar()
        await limpieza.terminar()
        limpieza.abiertas = []
        try await foto("33-limpieza-hecha")
        almacen.ir(a: .utilidad(.desinstalar))
        await quitar.terminar()
        try await foto("34-desinstalar")
        quitar.elegir(try #require(quitar.apps.first { $0.nombre == "Slack" }))
        await quitar.terminar()
        apps.marcha = ["com.tinyspeck.slackmacgap"]
        try await foto("35-desinstalar-app")
        permisos.estados[.discoEntero] = .concedido
        quitar.volver()
        quitar.elegir(try #require(quitar.apps.first { $0.nombre == "Figma" }))
        await quitar.terminar()
        try await foto("42-desinstalar-documentos")
        permisos.estados[.discoEntero] = .falta
        almacen.ir(a: .utilidad(.discos))
        await discos.terminar()
        try await foto("36-discos")
        discos.entrar(casa.casa)
        await discos.terminar()
        try await foto("37-discos-carpeta")
        almacen.ir(a: .utilidad(.grabar))
        try await foto("38-grabar")
        grabar.empezar(conZona: false)
        await grabar.terminar()
        try await foto("39-grabando")
        grabar.dejarDeGrabar()
        await grabar.terminar()
        try await foto("40-grabado")
        #expect(limpieza.resultado != nil && grabar.ultima != nil)
    }
}
