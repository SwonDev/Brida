import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// Ventanas, Cerrar con la última y Sonido, con datos de ejemplo. Solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Las pantallas de ventanas y sonido", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasVentanasYSonidoTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    @Test("Todos los estados", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let carpeta = CarpetaDePrueba(), permisos = PermisosFalsos()
        let mac = VentanasTests.MacFalso()
        mac.ventanas[7] = VentanasTests.VentanaFalsa("a", CGRect(x: 0, y: 30, width: 500, height: 400))
        let ventanas = UtilidadVentanas(ventanas: mac, acciones: AccionesUtilidades(appDelante: { 7 }), conVoiceOver: { false }, avisar: {})
        let apps = CerrarUltimaTests.AppsFalsas()
        apps.todas = [("com.apple.Preview", "Vista Previa"), ("com.apple.TextEdit", "TextEdit"), ("com.apple.Safari", "Safari"), ("com.apple.Notes", "Notas")]
            .enumerated().map { AppEnMarcha(pid: pid_t($0.offset + 1), id: $0.element.0, nombre: $0.element.1) }
        let ultima = UtilidadCerrarUltima(carpeta: carpeta.url.appendingPathComponent("u"), vigia: CerrarUltimaTests.VigiaFalso(), apps: apps, permisos: permisos)
        let sonidoMac = SonidoTests.MacFalso()
        sonidoMac.salidas = [.init(id: "altavoces", nombre: "Altavoces integrados"), .init(id: "cascos", nombre: "AirPods Pro")]
        sonidoMac.entradas = [.init(id: "m1", nombre: "AirPods Pro"), .init(id: "m2", nombre: "Cámara")]
        sonidoMac.entrada = "m1"
        sonidoMac.sonoras = [("com.apple.Music", "Música", "Music"), ("com.apple.podcasts", "Podcasts", "Podcasts"), ("com.apple.TV", "TV", "TV")]
            .enumerated().map { AppSonora(id: $0.element.0, nombre: $0.element.1, ruta: "/System/Applications/\($0.element.2).app", procesos: [.init(id: UInt32($0.offset + 1))], suena: true) }
        let sonido = UtilidadSonido(carpeta: carpeta.url.appendingPathComponent("s"), mac: sonidoMac, permisos: permisos, preguntar: { $0.aceptar() }, paciencia: .milliseconds(10))
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, _ in
            switch id {
            case .ventanas: ventanas
            case .cerrarUltima: ultima
            case .sonido: sonido
            default: nil
            }
        }
        almacen.enUtilidades = true
        for id in [IdUtilidadBarra.sonido, .ventanas, .cerrarUltima] { almacen.encender(id) }
        almacen.panel(abierto: true)
        vm.subpanel = .utilidades
        func foto(_ nombre: String) async throws {
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                    en: salida.appendingPathComponent("utilidades-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        ultima.elegir("com.apple.Preview", true)
        ultima.elegir("com.apple.TextEdit", true)
        try await foto("20-lista")
        almacen.ir(a: .utilidad(.ventanas))
        try await foto("21-ventanas")
        ventanas.enAtajos = true
        almacen.elegirAtajo(ClaveAtajo(.ventanas, "derecha"))
        try await foto("22-ventanas-atajos")
        almacen.ir(a: .utilidad(.cerrarUltima))
        try await foto("23-cerrar-ultima")
        almacen.ir(a: .utilidad(.sonido))
        try await foto("24-sonido")
        sonido.ponerVolumen(0.35, a: sonidoMac.sonoras[0])
        sonido.ponerVolumen(1.3, a: sonidoMac.sonoras[1])
        sonido.ponerVolumen(0.6, a: sonidoMac.sonoras[2])
        sonidoMac.mezclas[1].avisar(.alMando)
        sonidoMac.mezclas[2].avisar(.fallo)
        sonidoMac.volumen = nil
        try await Task.sleep(for: .milliseconds(60))
        sonidoMac.alCambiar?()
        try await foto("25-sonido-avisos")
        #expect(sonido.sinOir == ["com.apple.Music"] && sonido.fases["com.apple.TV"] == .fallo)
    }
}
