import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// La pantalla de Brillo en cada estado. Las fotos, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de Brillo", .estadoCompartidoEnSerie, .serialized)
@MainActor
struct CapturasBrilloTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    @MainActor
    private final class Escena {
        let sistema: BrilloFalso
        let permisos: PermisosFalsos
        let utilidad: UtilidadBrillo
        let almacen: AlmacenUtilidades
        let carpeta = CarpetaDePrueba()

        init(_ pantallas: [PantallaBrillo], permiso: EstadoPermisoUtilidad = .concedido) {
            let sistema = BrilloFalso(pantallas)
            let permisos = PermisosFalsos()
            permisos.estados[.accesibilidad] = permiso
            var creada: UtilidadBrillo?
            self.sistema = sistema
            self.permisos = permisos
            let carpeta = self.carpeta
            almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, entorno in
                guard id == .brillo else { return nil }
                creada = UtilidadBrillo(sistema: sistema, permisos: permisos, preguntar: entorno.preguntar)
                return creada
            }
            utilidad = creada!
            almacen.arrancar()
            almacen.encender(.brillo)
            almacen.enUtilidades = true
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
        func foto(_ nombre: String, _ almacen: AlmacenUtilidades) async throws {
            vm.subpanel = .utilidades
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale),
                    oscuro: oscuro,
                    en: salida.appendingPathComponent("brillo-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        let dos = [BrilloTests.aorus, BrilloTests.studio]

        let lista = Escena(dos)
        lista.almacen.ir(a: .lista)
        try await foto("0-lista", lista.almacen)

        let normal = Escena(dos)
        normal.almacen.ir(a: .utilidad(.brillo))
        try await foto("1-pantallas", normal.almacen)

        let atenuadas = Escena(dos)
        atenuadas.utilidad.atenuarTodas(a: 0.6)
        atenuadas.almacen.ir(a: .utilidad(.brillo))
        try await foto("2-atenuadas", atenuadas.almacen)

        let distintas = Escena(dos)
        distintas.utilidad.atenuar(3, a: 0.45)
        distintas.utilidad.atenuar(5, a: 0.7)
        distintas.utilidad.seleccionar(.pantalla(3))
        distintas.almacen.ir(a: .utilidad(.brillo))
        try await foto("3-distintas", distintas.almacen)

        let sinPermiso = Escena(dos, permiso: .falta)
        sinPermiso.almacen.ir(a: .utilidad(.brillo))
        sinPermiso.utilidad.pedirBrilloReal(.subir)
        try await foto("4-sin-permiso", sinPermiso.almacen)

        let una = Escena([BrilloTests.aorus])
        una.almacen.ir(a: .utilidad(.brillo))
        una.utilidad.pedirBrilloReal(.subir)
        try await foto("5-una-no-apple", una.almacen)

        let falla = Escena(dos)
        falla.sistema.rechaza = [3]
        falla.almacen.ir(a: .utilidad(.brillo))
        falla.utilidad.atenuarTodas(a: 0.5)
        try await foto("8-una-no-deja", falla.almacen)

        let portatil = Escena([BrilloTests.integrada])
        portatil.almacen.ir(a: .utilidad(.brillo))
        portatil.utilidad.atenuarTodas(a: 0.75)
        try await foto("9-portatil", portatil.almacen)

        let atajos = Escena(dos)
        atajos.almacen.ir(a: .utilidad(.brillo))
        atajos.utilidad.enAtajos = true
        try await foto("7-atajos", atajos.almacen)

        let vacia = Escena([])
        vacia.almacen.ir(a: .utilidad(.brillo))
        try await foto("6-sin-pantallas", vacia.almacen)
    }
}
