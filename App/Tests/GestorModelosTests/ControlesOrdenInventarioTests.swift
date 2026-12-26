//
//  ControlesOrdenInventarioTests.swift — los controles del Inventario llevan su palabra mientras cabe
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Rótulos de la barra del Inventario", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ControlesOrdenInventarioTests {
    @MainActor private final class Registro { var rotulado: Bool? }

    /// Barra del Inventario con sus controles reales y un testigo de lo que la barra les pide.
    private struct Barra: View {
        let registro: Registro
        var activos: [FiltroActivoBrida] = []
        @State private var consulta = ""
        @State private var modo: ModoVistaBrida = .rejilla
        @State private var densidad: DensidadVistaBrida = .comoda
        @State private var plegada = false
        @State private var criterio: CriterioOrden = .rendimiento
        @State private var ascendente = false
        @State private var seleccion = false

        var body: some View {
            BarraFiltrosBrida(
                consulta: $consulta, seccion: "Inventario", activos: activos, vista: $modo, densidad: $densidad,
                recuento: TextosZona02d.cantidad(128, uno: "inventario.modelo-uno", varios: "inventario.modelo-otros"),
                plegada: $plegada
            ) {
                ControlesOrdenInventario(
                    criterio: $criterio, ascendente: $ascendente, modoSeleccion: $seleccion,
                    actualizacionesPendientes: 12, seleccionBloqueada: false) {}
                    .background { Testigo(registro: registro) }
            } filtros: { EmptyView() }
        }
    }

    /// Solo aparece en pantalla la fila que la barra elige.
    private struct Testigo: View {
        let registro: Registro
        @Environment(\.controlesRotulados) private var rotulados
        var body: some View { Color.clear.onAppear { registro.rotulado = rotulados } }
    }

    private func rotulado(ancho: CGFloat, idioma: String, activos: [FiltroActivoBrida] = []) async throws -> Bool {
        // Lo que se mira es lo que elige la barra al medirse, no lo que cupo en la prueba anterior.
        MedidaVariante.recordadas = [:]
        let registro = Registro()
        let propio = RegistroIdiomaActivo()
        propio.poner(try #require(SeleccionIdiomaApp(rawValue: idioma)))
        return try await RegistroIdiomaActivo.$compartido.withValue(propio) {
            try await rotulado(ancho: ancho, registro: registro, activos: activos)
        }
    }

    private func rotulado(ancho: CGFloat, registro: Registro, activos: [FiltroActivoBrida]) async throws -> Bool {
        let host = NSHostingView(rootView: Barra(registro: registro, activos: activos)
            .frame(width: ancho, alignment: .leading))
        let ventana = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 120),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.close() }
        _ = await esperarConPlazo(cada: .milliseconds(25)) {
            host.layoutSubtreeIfNeeded()
            return registro.rotulado != nil
        }
        return try #require(registro.rotulado, "la barra no llegó a mostrarse")
    }

    /// Ancho de la barra con la ventana a 1440: sin el navegador ni los márgenes.
    private let anchoEn1440 = 1440 - Estilo.anchoNavegador - 2 * Estilo.margenContenido

    @Test("A 1440 los controles llevan rótulo en los tres idiomas, también con un filtro puesto",
          arguments: ["es", "en", "zh-Hans"])
    func rotulosEnVentanaAncha(idioma: String) async throws {
        #expect(try await rotulado(ancho: anchoEn1440, idioma: idioma))
        #expect(try await rotulado(ancho: anchoEn1440, idioma: idioma,
                                   activos: [FiltroActivoBrida(id: "v", titulo: "Vídeo") {}]))
    }

    @Test("Sin sitio ni en dos filas quedan los iconos, en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func compactosSinSitio(idioma: String) async throws {
        let ancho: CGFloat = 300
        #expect(try await rotulado(ancho: ancho, idioma: idioma) == false)
    }

    @Test("El sentido, seleccionar y las actualizaciones siguen a un clic: en «Más», o a la vista si piden atención")
    func enMas() {
        var ascendente = true, seleccion = false, abiertas = 0
        func controles(pendientes: Int) -> ControlesOrdenInventario {
            ControlesOrdenInventario(
                criterio: .constant(.nombre), ascendente: Binding(get: { ascendente }, set: { ascendente = $0 }),
                modoSeleccion: Binding(get: { seleccion }, set: { seleccion = $0 }),
                actualizacionesPendientes: pendientes, seleccionBloqueada: false) { abiertas += 1 }
        }
        #expect(controles(pendientes: 0).accionesMas.map(\.titulo)
                == ["Orden ascendente", "Orden descendente", "Seleccionar varios", "Actualizaciones de modelos"])
        #expect(!controles(pendientes: 3).accionesMas.map(\.titulo).contains("Actualizaciones de modelos"))
        controles(pendientes: 0).accionesMas.forEach { $0.accion() }
        #expect(!ascendente && seleccion && abiertas == 1)
        // Mientras se seleccionan, el botón para terminar está en la barra, no en el menú.
        #expect(!controles(pendientes: 0).accionesMas.map(\.titulo).contains("Seleccionar varios"))
    }
}
