//
//  RecomendadosTablaTests — tabla de Recomendados en render
//
//  Hospeda la vista real de Recomendados en una ventana fuera de pantalla, con la caché
//  de fixture de RecomendadosTests. La vista lee la caché de la carpeta del usuario, así
//  que la prueba inyecta su lector. Comprueba que el encabezado comparte borde con sus
//  celdas (±1 pt) a 900, 1100, 1440 y 1920 pt.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tabla de Recomendados en render", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecomendadosTablaTests {
    private static func hospedar<V: View>(_ vista: V, ancho: CGFloat) -> NSWindow {
        let ventana = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: 900)
        ventana.contentView = host
        ventana.orderBack(nil)
        return ventana
    }

    @Test("El encabezado de Recomendados comparte borde con sus celdas a 900, 1100, 1440 y 1920 pt",
          arguments: [900.0, 1100.0, 1440.0, 1920.0])
    func tablaRecomendadosAlineada(ancho: CGFloat) async throws {
        // La vista abre en la modalidad guardada: la prueba fija la lista en unas
        // preferencias en memoria que la vista recibe por su inicializador.
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set(ModoVistaBrida.lista.rawValue, forKey: PreferenciaVista.claveModo("recomendados"))

        let cache = try RecomendadosDoble.cache()
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal }
        )
        let estado = EstadoSecciones(defaults: defaults)
        estado.seccion = try #require(Seccion.todasPorId["recomendados"])
        let sonda = SondaTablaBrida()
        let descargas = AlmacenDescargas(cliente: almacen.clienteDescargas, firmador: almacen.firmador)
        let raiz = RaizConEntorno(
            almacen: almacen, primeraEjecucion: EstadoPrimeraEjecucion(), descargas: descargas,
            estado: estado, preferencias: PreferenciasApp(defaults: defaults), panel: PanelGlobal(),
            favoritos: AlmacenFavoritos(directorio: nil), comparador: ComparadorModelosAlmacen(defaults: DefaultsDePrueba.nuevo()),
            gestorFichas: GestorVentanasFicha(), explorador: AlmacenExplorador(),
            superposiciones: SuperposicionesBrida(), idioma: IdiomaApp(almacen: PreferenciasIdiomaEnMemoria())
        ) {
            VistaRecomendados(lector: LectorRecomendadosDoble(valor: cache, fallo: nil), senales: nil, defaults: defaults)
        }
        .environment(\.sondaTablaBrida, sonda)

        let ventana = Self.hospedar(raiz, ancho: ancho)
        defer { ventana.close() }
        let contenido = try #require(ventana.contentView)
        await TablasSeccionesTests.asentar(contenido, sonda: sonda)

        TablasSeccionesTests.comprobarBordes(sonda, tabla: "recomendados", etiqueta: "recomendados", ancho: ancho)
    }
}
