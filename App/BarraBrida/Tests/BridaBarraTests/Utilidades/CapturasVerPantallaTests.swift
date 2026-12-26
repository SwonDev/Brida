import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// Texto de la pantalla y Cuentagotas en cada estado, en claro y oscuro. Las fotos, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de ver la pantalla", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasVerPantallaTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    @MainActor
    private final class Escena {
        let base: CarpetaDePrueba
        let almacen: AlmacenUtilidades
        let permisos: PermisosFalsos
        let salida: SalidaFalsa
        let selector: SelectorFalso
        let capturador: CapturadorFalso
        let muestreador: MuestreadorFalso
        let texto: UtilidadTextoPantalla
        let color: UtilidadCuentagotas

        init(_ encendidas: [IdUtilidadBarra] = [], permiso: EstadoPermisoUtilidad = .concedido) {
            let base = CarpetaDePrueba()
            let permisos = PermisosFalsos()
            permisos.estados[.grabacionPantalla] = permiso
            let salida = SalidaFalsa()
            let selector = SelectorFalso()
            let capturador = CapturadorFalso()
            capturador.imagen = ImagenesDePrueba.texto(["Buenos días, mañana revisamos el pingüino."])
            let muestreador = MuestreadorFalso()
            let texto = UtilidadTextoPantalla(permisos: permisos, salida: salida,
                                              selector: selector, capturador: capturador)
            let color = UtilidadCuentagotas(carpeta: base.url.appendingPathComponent("cuentagotas", isDirectory: true),
                                            muestreador: muestreador, salida: salida)
            let almacen = AlmacenUtilidades(carpeta: base.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, _ in
                switch id {
                case .textoPantalla: texto
                case .cuentagotas: color
                default: nil
                }
            }
            self.base = base
            self.almacen = almacen
            self.permisos = permisos
            self.salida = salida
            self.selector = selector
            self.capturador = capturador
            self.muestreador = muestreador
            self.texto = texto
            self.color = color
            almacen.arrancar()
            for id in encendidas { almacen.encender(id) }
            almacen.enUtilidades = true
        }

        func muestrear(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
            color.empezarMuestreo()
            muestreador.responder(NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
        }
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
        vm.subpanel = .utilidades

        func foto(_ nombre: String, _ escena: Escena) async throws {
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: escena.almacen).environment(idioma).environment(\.locale, idioma.locale),
                    oscuro: oscuro,
                    en: salida.appendingPathComponent("ver-pantalla-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }

        let permiso = Escena(permiso: .falta)
        permiso.almacen.pedirEncender(.textoPantalla)
        try await foto("0-permiso", permiso)

        let apagadas = Escena()
        try await foto("1-elegir", apagadas)

        let lista = Escena([.textoPantalla, .cuentagotas])
        try await foto("2-lista", lista)

        let textoLista = Escena([.textoPantalla])
        textoLista.almacen.ir(a: .utilidad(.textoPantalla))
        try await foto("3-texto-lista", textoLista)

        let textoCopiado = Escena([.textoPantalla])
        textoCopiado.almacen.ir(a: .utilidad(.textoPantalla))
        textoCopiado.texto.empezarSeleccion()
        textoCopiado.selector.responder(CGRect(x: 100, y: 120, width: 500, height: 160))
        await textoCopiado.texto.terminarPendiente()
        try await foto("4-texto-copiado", textoCopiado)

        let sinPermiso = Escena([.textoPantalla], permiso: .falta)
        sinPermiso.almacen.ir(a: .utilidad(.textoPantalla))
        sinPermiso.texto.empezarSeleccion()
        try await foto("5-texto-sin-permiso", sinPermiso)

        let colorVacio = Escena([.cuentagotas])
        colorVacio.almacen.ir(a: .utilidad(.cuentagotas))
        try await foto("6-color-vacio", colorVacio)

        let colorLleno = Escena([.cuentagotas])
        colorLleno.almacen.ir(a: .utilidad(.cuentagotas))
        let colores: [(UInt8, UInt8, UInt8)] = [(0x80, 0x80, 0x80), (0x12, 0x34, 0x56), (0xFF, 0x00, 0x00), (0xF2, 0xB8, 0x4B), (0x7F, 0xD8, 0xD0), (0x0B, 0x6E, 0x77)]
        for (r, g, b) in colores { colorLleno.muestrear(r, g, b) }
        colorLleno.color.elegirFormato(.oklch)
        colorLleno.color.copiarActual()
        try await foto("7-color", colorLleno)

        let colorP3 = Escena([.cuentagotas])
        colorP3.almacen.ir(a: .utilidad(.cuentagotas))
        colorP3.color.empezarMuestreo()
        colorP3.muestreador.responder(NSColor(displayP3Red: 1, green: 0.3, blue: 0, alpha: 1))
        try await foto("8-color-p3", colorP3)
    }
}
