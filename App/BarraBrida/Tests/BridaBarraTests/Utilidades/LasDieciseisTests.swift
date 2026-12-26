import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// Las utilidades de verdad, juntas: si se entienden, si caben y si se encuentran. Las fotos, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Las dieciséis utilidades, juntas", .estadoCompartidoEnSerie)
@MainActor
struct LasDieciseisTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    /// Una de verdad que nunca se pone en marcha: enseña lo suyo sin leer el portapapeles, los discos ni el sonido de este Mac.
    private final class Quieta: UtilidadBarra {
        let real: any UtilidadBarra
        init(_ real: any UtilidadBarra) { self.real = real }
        var id: IdUtilidadBarra { real.id }
        var descripcion: String { real.descripcion }
        var permiso: PermisoUtilidad? { real.permiso }
        var motivoPermiso: String? { real.motivoPermiso }
        var atajoDeFabrica: AtajoGlobal? { real.atajoDeFabrica }
        var accionesConAtajo: [AccionConAtajo] { real.accionesConAtajo }
        var estado: String { real.estado }
        func arrancar() {}
        func parar() {}
        func mando() -> AnyView? { real.mando() }
        func filaPropia() -> AnyView? { real.filaPropia() }
        func pantalla() -> AnyView { real.pantalla() }
    }

    static func almacen(en carpeta: URL, encendidas: [IdUtilidadBarra] = [], permisos: PermisosFalsos = PermisosFalsos()) -> AlmacenUtilidades {
        let almacen = AlmacenUtilidades(carpeta: carpeta, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, entorno in
            RegistroUtilidades.crear(id, entorno).map(Quieta.init)
        }
        almacen.arrancar()
        encendidas.forEach(almacen.encender)
        almacen.enUtilidades = true
        return almacen
    }

    @Test("La primera vez se pueden elegir varias seguidas: nada se cierra ni cambia de sitio, también si pide un permiso")
    func elegirVarias() {
        let carpeta = CarpetaDePrueba(), permisos = PermisosFalsos()
        permisos.estados[.accesibilidad] = .falta
        let almacen = Self.almacen(en: carpeta.url, permisos: permisos)
        #expect(almacen.pantallaVisible == .elegir)
        almacen.pedirEncender(.monitor)
        #expect(almacen.pantallaVisible == .elegir && almacen.enElegir.isEmpty, "sigue en su grupo, marcada")
        almacen.pedirEncender(.ventanas)
        almacen.contestar(true)
        #expect(almacen.pantallaVisible == .elegir && almacen.senalada == .ventanas && almacen.encendidas.map(\.id) == [.monitor, .ventanas])
        almacen.pedirApagar(.monitor)
        almacen.pedirApagar(.ventanas)
        #expect(almacen.pantallaVisible == .elegir && almacen.encendidas.isEmpty)
        almacen.pedirEncender(.monitor)
        almacen.ir(a: .lista)
        #expect(almacen.pantallaVisible == .lista && almacen.enElPanel.map(\.id) == [.monitor])
    }

    @Test("Al volver a elegir, las encendidas se ordenan entre ellas y las nuevas esperan en su grupo")
    func ordenarAlElegir() {
        let carpeta = CarpetaDePrueba()
        let almacen = Self.almacen(en: carpeta.url, encendidas: [.monitor, .discos, .puertos])
        almacen.ir(a: .elegir)
        almacen.pedirEncender(.limpieza)
        #expect(almacen.enElegir == [.monitor, .discos, .puertos] && almacen.ordenables == almacen.enElegir)
        almacen.mover(.puertos, haciaArriba: true)
        almacen.mover(.discos, haciaArriba: false)
        #expect(almacen.enElegir == [.monitor, .puertos, .discos], "la última que se ve no baja más")
        almacen.pedirApagar(.puertos)
        #expect(almacen.enElegir == [.monitor, .puertos, .discos] && almacen.ordenables == [.monitor, .discos])
        almacen.mover(.discos, haciaArriba: true)
        #expect(almacen.enElegir == [.discos, .puertos, .monitor])
        almacen.ir(a: .elegir)
        #expect(almacen.enElegir == [.discos, .monitor, .limpieza])
    }

    @Test("Desde Brida se llega a cada una sin encender nada: la encendida se abre y la apagada se señala")
    func desdeBrida() {
        let carpeta = CarpetaDePrueba()
        let almacen = Self.almacen(en: carpeta.url, encendidas: [.monitor])
        var abierto = 0
        almacen.alPedirPanel = { abierto += 1 }
        almacen.mostrar(desdeBrida: .monitor)
        #expect(almacen.pantallaVisible == .utilidad(.monitor))
        almacen.mostrar(desdeBrida: .limpieza)
        #expect(almacen.pantallaVisible == .elegir && almacen.senalada == .limpieza && almacen.encendidas.count == 1)
        almacen.mostrar(desdeBrida: nil)
        #expect(almacen.pantallaVisible == .elegir && almacen.senalada == nil && abierto == 3)
        for id in IdUtilidadBarra.allCases { #expect(PeticionUtilidad.leer(["barra", PeticionUtilidad.argumento(id)]) == .some(id)) }
        #expect(PeticionUtilidad.leer(["barra", "--utilidad=borrar-todo"]) == .some(nil) && PeticionUtilidad.leer(["barra"]) == nil)
    }

    @Test("La petición de Brida llega a su barra, y no a otra")
    func aviso() async throws {
        let barra = "app.brida.prueba.\(UUID().uuidString)"
        var recibidas: [IdUtilidadBarra?] = []
        let observador = PeticionUtilidad.recibir(enLaBarra: barra) { recibidas.append($0) }
        defer { DistributedNotificationCenter.default().removeObserver(observador) }
        PeticionUtilidad.enviar(.discos, aLaBarra: barra + ".otra")
        PeticionUtilidad.enviar(.sonido, aLaBarra: barra)
        PeticionUtilidad.enviar(nil, aLaBarra: barra)
        for _ in 0..<100 where recibidas.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(recibidas == [.sonido, nil])
    }

    @Test("Ningún atajo de fábrica se repite, y todas dicen qué hacen y cómo buscarlas en los tres idiomas")
    func sinRepetir() {
        let carpeta = CarpetaDePrueba()
        for seleccion in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            let todas = Self.almacen(en: carpeta.url).disponibles
            #expect(todas.map(\.id) == IdUtilidadBarra.allCases)
            let atajos = todas.flatMap { [$0.atajoDeFabrica] + $0.accionesConAtajo.map(\.deFabrica) }.compactMap { $0?.combinacion }
            #expect(Set(atajos).count == atajos.count && !atajos.isEmpty)
            #expect(Set(todas.map(\.descripcion)).count == todas.count)
            for utilidad in todas {
                #expect(utilidad.descripcion.count <= 60 && !utilidad.descripcion.contains(".descripcion"), "una línea: \(utilidad.descripcion)")
                #expect(utilidad.id.palabras.count >= 2 && !utilidad.id.palabras[0].hasPrefix("utilidades."), "\(utilidad.id)")
            }
        }
    }

    @Test("De lo que se abre dentro se sale con la flecha de la cabecera, un paso cada vez")
    func dentro() async {
        let carpeta = CarpetaDePrueba()
        let ventanas = UtilidadVentanas(EntornoUtilidad(carpeta: carpeta.url, permisos: PermisosFalsos(), acciones: AccionesUtilidades()) { _ in })
        #expect(ventanas.dentro == nil)
        ventanas.enAtajos = true
        ventanas.dentro?.volver()
        #expect(ventanas.dentro == nil && !ventanas.enAtajos)
    }

    @Test("Nadie lee identificadores, números internos ni rutas donde cabe un nombre")
    func nombresLegibles() {
        #expect(HallazgoLimpieza.nombreLegible("com.antigua.Juego") == "Juego" && HallazgoLimpieza.nombreLegible("com.tinyspeck.slackmacgap") == "Slackmacgap")
        #expect(FilaApp.legible("4.40.0,187762") == "4.40.0" && FilaApp.legible("2.1") == "2.1")
        let ahora = Date(timeIntervalSince1970: 1_798_000_000)
        let usos = [0.0, 1, 5].map { VistaDesinstalar.uso(ahora.addingTimeInterval(-$0 * 86_400), ahora: ahora) }
        #expect(usos == ["Abierta hoy", "Abierta ayer", "Abierta hace 5 días"])
        #expect(VistaDesinstalar.uso(nil) == "Sin fecha de uso")
        #expect(carpetaLegible("/tmp/x/Uno/Dos", casa: "/tmp/x") == "Uno › Dos")
    }

    @Test("Fotos de la primera vez y con todas encendidas", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let carpeta = CarpetaDePrueba()
        /// El alto útil de un portátil de 13 pulgadas, que es donde menos cabe.
        func foto(_ nombre: String, _ almacen: AlmacenUtilidades, alto: CGFloat = 830) async throws {
            vm.subpanel = .utilidades
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro, visible: alto,
                    en: salida.appendingPathComponent("todas-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        let primera = Self.almacen(en: carpeta.url)
        try await foto("0-primera-vez", primera)
        try await foto("0-primera-vez-entera", primera, alto: 1_400)
        for id in [IdUtilidadBarra.portapapeles, .ventanas, .limpieza] { primera.pedirEncender(id) }
        try await foto("3-tres-elegidas", primera)
        primera.mostrar(desdeBrida: .avisosMac)
        try await foto("4-buscada-en-brida", primera)
        let todas = Self.almacen(en: carpeta.url, encendidas: IdUtilidadBarra.allCases)
        try await foto("1-lista", todas)
        todas.ir(a: .elegir)
        try await foto("2-elegir", todas)
    }

    @Test("Fotos con cada estilo de Brida", .enabled(if: Self.ruta != nil), arguments: TemaBrida.allCases)
    func estilos(tema: TemaBrida) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: tema))
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        vm.subpanel = .utilidades
        let carpeta = CarpetaDePrueba()
        let almacen = Self.almacen(en: carpeta.url)
        for id in [IdUtilidadBarra.portapapeles, .ventanas, .grabar, .cuentagotas] { almacen.pedirEncender(id) }
        for (nombre, pantalla) in [("elegir", nil), ("lista", .lista), ("grabar", .utilidad(.grabar)), ("ventanas", .utilidad(.ventanas))] as [(String, PantallaUtilidades?)] {
            if let pantalla { almacen.ir(a: pantalla) }
            for oscuro in [false, true] {
                try await CapturasPanelBarraTests().fotografiar(
                    PanelBarra(vm: vm, utilidades: almacen).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                    en: salida.appendingPathComponent("estilo-\(tema.rawValue)-\(nombre)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }
}
