//
//  BarraFiltrosTests — la barra de filtros común no pasa de dos filas.
//
//  También que en todas quede a la vista lo mismo y el resto en «Más». Se mide la maquetación real en memoria con el
//  mismo montaje NSHostingView que BarraCifrasTests (MedidorBrida).
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Barra de filtros en dos filas como máximo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct BarraFiltrosFilasTests {
    /// Barra representativa de Inventario: búsqueda, «Filtros», un chip,
    /// orden, recuento y «Más».
    private struct BarraDePrueba: View {
        @State private var consulta = ""
        @State private var modo: ModoVistaBrida = .rejilla
        @State private var densidad: DensidadVistaBrida = .comoda
        @State private var plegada = false
        @State private var criterio: CriterioOrden = .nombre

        var body: some View {
            BarraFiltrosBrida(
                consulta: $consulta, indicacion: "Filtrar", seccion: "Inventario",
                activos: [FiltroActivoBrida(id: "modalidad", titulo: "Vídeo") {}],
                vista: $modo, densidad: $densidad, recuento: "34 modelos",
                plegada: $plegada
            ) {
                HStack(spacing: Estilo.espacioControl) {
                    MenuBrida("Orden",
                              opciones: CriterioOrden.allCases.map { ($0, $0.rawValue) },
                              seleccion: $criterio)
                    Button("Ascendente") {}
                        .buttonStyle(.bridaSecundario)
                }
            } filtros: {
                EmptyView()
            }
        }
    }

    /// Barra con la configuración del Explorador: búsqueda con botón, orden
    /// de prueba vacío y chips activos opcionales.
    private struct BarraExploradorPrueba: View {
        @State private var consulta = ""
        @State private var modo: ModoVistaBrida = .lista
        @State private var densidad: DensidadVistaBrida = .comoda
        @State private var plegada = false

        let activos: Int

        var body: some View {
            BarraFiltrosBrida(
                consulta: $consulta, indicacion: "Repo", seccion: "Explorador HF",
                activos: (0..<activos).map {
                    FiltroActivoBrida(id: "filtro-\($0)", titulo: "Filtro \($0)") {}
                },
                vista: $modo, densidad: $densidad, recuento: "12 modelos",
                plegada: $plegada,
                etiquetaBotonBusqueda: "Buscar", iconoBotonBusqueda: .buscar
            ) {
                EmptyView()
            } filtros: {
                EmptyView()
            }
        }
    }

    /// Altura de una fila de controles: la de la propia barra cuando le sobra ancho.
    private func altoFila() throws -> CGFloat {
        try MedidorBrida.medir(BarraDePrueba(), ancho: 4000).height
    }

    @Test("la barra no supera dos filas en ningún ancho de contenido")
    func nuncaMasDeDosFilas() throws {
        let tope = 2 * (try altoFila()) + Estilo.espacioControl + 1
        // 420 pt reproduce el contenido de 1100 con el inspector abierto.
        for ancho in [360, 420, 700, 1060, 1380] {
            let alto = try MedidorBrida.medir(
                BarraDePrueba(), ancho: CGFloat(ancho)
            ).height
            #expect(alto <= tope,
                    "a \(ancho) pt la barra mide \(alto) pt; dos filas son como máximo \(tope) pt")
        }
    }

    @Test("a ancho amplio la barra cabe en una sola fila")
    func unaFilaCuandoCabe() throws {
        let tope = try altoFila() + 1
        let alto = try MedidorBrida.medir(BarraDePrueba(), ancho: 1380).height
        #expect(alto <= tope, "a 1380 pt la barra mide \(alto) pt; una fila son \(tope) pt")
    }

    @Test("«Más» solo sale si ofrece algo más que ocultar la barra")
    func masConAlgoDentro() {
        func barra(vista: Bool, extra: [AccionMenuBrida] = []) -> BarraFiltrosBrida<EmptyView, EmptyView> {
            BarraFiltrosBrida(consulta: .constant(""), seccion: "Uso", activos: [], vista: .constant(.lista), plegada: .constant(false),
                              mostrarVista: vista, accionesMasExtra: extra, orden: { EmptyView() }, filtros: { EmptyView() })
        }
        let ocultar = TextosZona02d.t("filtros.ocultar-barra")
        #expect(barra(vista: false).accionesMas.isEmpty, "Uso, Descargas, Motores, Actividad y Búsqueda semántica")
        #expect(barra(vista: true).accionesMas.map(\.titulo).last == ocultar)
        #expect(barra(vista: false, extra: [AccionMenuBrida(titulo: "Exportar") {}]).accionesMas.map(\.titulo) == ["Exportar", ocultar])
    }

    /// Dice si la fila que la barra acaba enseñando lleva palabras.
    private struct TestigoRotulos: View {
        let alAparecer: (Bool) -> Void
        @Environment(\.controlesRotulados) private var rotulados
        var body: some View { Color.clear.frame(width: 1, height: 1).onAppear { alAparecer(rotulados) } }
    }

    private func rotulada(ancho: CGFloat, controles: Int) async throws -> Bool {
        var resultado: Bool?
        let vista = BarraFiltrosBrida(
            consulta: .constant(""), seccion: "Cualquiera", activos: [], vista: .constant(.lista),
            recuento: "34 modelos", plegada: .constant(false)
        ) {
            HStack {
                ForEach(0..<controles, id: \.self) { _ in Color.clear.frame(width: 120, height: 20) }
                TestigoRotulos { resultado = $0 }
            }
        } filtros: { EmptyView() }
        let host = NSHostingView(rootView: vista.frame(width: ancho, alignment: .leading))
        let ventana = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 120),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.close() }
        _ = await esperarConPlazo(cada: .milliseconds(25)) {
            host.layoutSubtreeIfNeeded()
            return resultado != nil
        }
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(25)) }
        return try #require(resultado)
    }

    @Test("Los botones llevan palabra mientras cabe y solo icono cuando no, sin que la sección lo elija")
    func unaReglaDeRotulos() async throws {
        #expect(try await rotulada(ancho: 1100, controles: 1))
        #expect(try await rotulada(ancho: 1100, controles: 9) == false)
        // En dos filas caben las palabras aunque la ventana sea estrecha.
        #expect(try await rotulada(ancho: 360, controles: 1))
        #expect(try await rotulada(ancho: 360, controles: 4) == false)
    }

    @Test("la barra del Explorador con rótulos no pasa de dos filas en ancho estrecho")
    func exploradorConRotulosSinDesborde() throws {
        let tope = 2 * (try altoFila()) + Estilo.espacioControl + 1
        for ancho in [360, 420, 700, 900, 1060] {
            let alto = try MedidorBrida.medir(
                BarraExploradorPrueba(activos: 1),
                ancho: CGFloat(ancho)).height
            #expect(alto <= tope,
                    "a \(ancho) pt la barra con rótulos mide \(alto) pt; dos filas son \(tope) pt")
        }
    }

    private func textos(activos: [FiltroActivoBrida], plegada: Bool = false) async throws -> [String] {
        let vista = BarraFiltrosBrida(
            consulta: .constant(""), seccion: "Cualquiera", activos: activos, vista: .constant(.lista),
            densidad: .constant(.comoda), recuento: "34 modelos", plegada: .constant(plegada), limpiar: {}
        ) { EmptyView() } filtros: { EmptyView() }
        let escena = EscenaArbol(vista, ancho: 1_000, alto: 80)
        defer { escena.cerrar() }
        try await escena.asentar()
        return escena.textos
    }

    @Test("A la vista queda lo de cada día; la forma, la densidad y ocultar la barra están en «Más»")
    func mismoCriterio() async throws {
        let sinFiltros = try await textos(activos: [])
        #expect(sinFiltros.contains("Filtros de Cualquiera") && sinFiltros.contains("34 modelos"))
        for oculto in ["Ocultar barra", "Ver en rejilla", "Ver en lista", "Más espacio entre modelos", "Limpiar filtros de Cualquiera"] {
            #expect(!sinFiltros.contains(oculto), "«\(oculto)» ocupa la barra")
        }
        #expect(try await textos(activos: [FiltroActivoBrida(id: "v", titulo: "Vídeo") {}]).contains("Limpiar filtros de Cualquiera"))
    }

    @Test("Todo lo que sale de la barra sigue a un clic, en «Más», y hace lo que dice")
    func nadaSePierde() throws {
        var vista = ModoVistaBrida.lista, densidad = DensidadVistaBrida.comoda, plegada = false, propia = false
        let barra = BarraFiltrosBrida(
            consulta: .constant(""), seccion: "Cualquiera", activos: [],
            vista: Binding(get: { vista }, set: { vista = $0 }),
            densidad: Binding(get: { densidad }, set: { densidad = $0 }),
            plegada: Binding(get: { plegada }, set: { plegada = $0 }),
            accionesMasExtra: [AccionMenuBrida(titulo: "Propia") { propia = true }]
        ) { EmptyView() } filtros: { EmptyView() }
        #expect(barra.accionesMas.map(\.titulo) == [
            "Propia", "Ver en rejilla", "Ver en lista", "Más espacio entre modelos", "Menos espacio entre modelos", "Ocultar barra",
        ])
        #expect(barra.accionesMas.filter(\.marcada).map(\.titulo) == ["Ver en lista", "Más espacio entre modelos"])
        for accion in barra.accionesMas where accion.titulo != "Ver en lista" && accion.titulo != "Más espacio entre modelos" {
            accion.accion()
        }
        #expect(vista == .rejilla && densidad == .compacta && plegada && propia)
    }
}
