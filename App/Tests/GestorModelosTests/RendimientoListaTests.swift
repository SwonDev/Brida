//
//  RendimientoListaTests — la cifra de rendimiento de la lista no se corta, y el
//  recuento de Civitai no dice «0 resultados» antes de buscar.
//
//  La columna de rendimiento mide 112 pt en todos los anchos de ventana (900,
//  1100, 1440 y 1920). Una cifra con unidad larga («98,2 elementos/s») tiene
//  que partirse en líneas dentro de esa columna, no acabar en «98,2 elementos…».
//  La prueba mide la altura que ocupa la celda real: una cifra que cabe en una
//  línea mide lo mismo que una corta, y solo crece si se parte.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("La cifra de rendimiento de la lista no se corta", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RendimientoListaTests {
    private static func modeloDeFixture() throws -> ModeloSnapshot {
        let objeto = try Fixture.objeto("estado_app_exito")
        let estado = try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
        return try #require(estado.modelos.first)
    }

    /// Altura que ocupa la celda de rendimiento con su columna real.
    private static func alturaCelda(_ texto: String) throws -> CGFloat {
        FuentesBrida.registrar()
        let resumen = ResumenModelo(modelo: try modeloDeFixture(), estado: .ocioso, motorActual: "comfyui",
                                    publicado: nil, orientativo: nil)
        let celda = CeldaRendimiento(resumen: resumen,
                                     publicado: RendimientoInventario(texto: texto, detalle: "fuente de prueba"))
        let host = NSHostingView(rootView: celda.frame(width: CeldaRendimiento.ancho))
        host.frame = NSRect(x: 0, y: 0, width: CeldaRendimiento.ancho, height: 400)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test("«98,2 elementos/s» en 112 pt ocupa más altura que una cifra corta: se parte, no se corta")
    func cifraLargaSePartePorEspacio() throws {
        let corta = try Self.alturaCelda("98,2 s")
        let larga = try Self.alturaCelda("98,2 elementos/s")
        #expect(larga > corta)
    }
}

@Suite("El recuento de Civitai solo aparece cuando una búsqueda ha respondido", .serialized, .estadoCompartidoEnSerie)
struct RecuentoCivitaiTests {
    @Test("Antes de buscar, o mientras carga o falla, no se muestra «0 resultados»")
    func sinBusquedaNoHayRecuento() {
        #expect(FiltroModalidadCivitaiVista.muestraRecuento(fase: .inicial) == false)
        #expect(FiltroModalidadCivitaiVista.muestraRecuento(fase: .cargando) == false)
        #expect(FiltroModalidadCivitaiVista.muestraRecuento(fase: .error("sin respuesta")) == false)
    }

    @Test("Con resultados o con un vacío confirmado por el proveedor sí se muestra el recuento")
    func conBusquedaRespondidaHayRecuento() {
        #expect(FiltroModalidadCivitaiVista.muestraRecuento(fase: .listo) == true)
        #expect(FiltroModalidadCivitaiVista.muestraRecuento(fase: .vacio) == true)
    }
}
