//
//  TablaBridaTests — columnas de la tabla Brida
//
//  La geometría es pura y se prueba sin ventana. La alineación se mide en render: la
//  tabla se hospeda en una ventana fuera de pantalla y, en un único espacio de
//  coordenadas por tabla, cada fila informa del borde de su texto o icono. El borde de
//  cada columna en cada fila debe coincidir con el de su encabezado (izquierdo o
//  derecho, según la alineación) con ±1 pt, a 900, 1100, 1440 y 1920 pt.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tabla Brida: columnas y alineación", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TablaBridaTests {
    // MARK: Geometría pura

    @Test("Las fijas conservan su ancho y la flexible reparte el sobrante")
    func fijasYFlexible() {
        let espacio: CGFloat = 12
        let anchos = GeometriaTablaBrida.anchos(
            [.fijo(100), .flexible(minimo: 120), .fijo(64)], anchoTotal: 600, espacio: espacio)
        #expect(anchos == [100, 600 - 100 - 64 - 2 * espacio, 64])
        #expect(anchos.reduce(0, +) + 2 * espacio == 600)
    }

    @Test("Una flexible nunca baja de su mínimo aunque la ventana sea estrecha")
    func minimoRespetado() {
        let anchos = GeometriaTablaBrida.anchos([.flexible(minimo: 200), .fijo(100)], anchoTotal: 150, espacio: 12)
        #expect(anchos == [200, 100])
    }

    @Test("Con mínimos distintos, las flexibles no pasan del ancho de la tabla mientras quepan sus mínimos")
    func minimosDistintosSinDesborde() {
        let columnas: [AnchoColumnaTabla] = [.fijo(116), .fijo(160), .flexible(minimo: 120), .flexible(minimo: 316, maximo: 432)]
        for total in stride(from: CGFloat(760), through: 1600, by: 40) {
            let anchos = GeometriaTablaBrida.anchos(columnas, anchoTotal: total, espacio: 16)
            #expect(anchos.reduce(0, +) + 48 <= total + 0.5, "a \(total) pt la fila mide \(anchos)")
            #expect(anchos[2] >= 120 && anchos[3] >= 316)
            #expect(anchos.reduce(0, +) + 48 >= total - 0.5, "a \(total) pt sobra sitio: \(anchos)")
        }
    }

    @Test("La tabla de endpoints cabe en la columna de contenido a 1100 pt")
    func endpointsCabenEnVentana1100() {
        #expect(GeometriaEndpoints.anchoMinimo(espacio: Estilo.espacioGrupo) <= 780)
    }

    @Test("A 1920 pt la columna de modelo se topa y no separa el nombre de sus acciones")
    func modeloAcotadoEnVentana1920() {
        // Reproduce la geometría real de `VistaServidores` con su tope de modelo.
        let anchos: [AnchoColumnaTabla] = [
            .flexible(minimo: GeometriaEndpoints.anchoModelo,
                      maximo: GeometriaEndpoints.anchoModeloMaximo),
            .fijo(GeometriaEndpoints.anchoEstado),
            .fijo(GeometriaEndpoints.anchoPuerto),
            .fijo(GeometriaEndpoints.anchoURL),
            .fijo(GeometriaEndpoints.anchoAcciones),
        ]
        let reparto = GeometriaTablaBrida.anchos(anchos, anchoTotal: 1680, espacio: Estilo.espacioGrupo)
        #expect(reparto[0] == GeometriaEndpoints.anchoModeloMaximo,
                "el modelo no puede estirarse más allá de su tope")
        // A 1100 pt la flexible sigue por debajo del tope: conserva su reparto.
        let estrecho = GeometriaTablaBrida.anchos(anchos, anchoTotal: 860, espacio: Estilo.espacioGrupo)
        #expect(estrecho[0] == 860 - (anchos.reduce(0) { total, ancho in
            if case let .fijo(valor) = ancho { return total + valor }
            return total
        }) - Estilo.espacioGrupo * 4)
    }

    @Test("Varias flexibles reparten a partes iguales")
    func flexiblesIguales() {
        let anchos = GeometriaTablaBrida.anchos(
            [.flexible(minimo: 50), .flexible(minimo: 50)], anchoTotal: 224, espacio: 12)
        #expect(anchos == [106, 106])
    }

    @Test("La colocación de una fila reutiliza sus medidas al repetir el ancho")
    func cacheColocacionPorAncho() {
        var cache = CacheGeometriaFila<ClaveGeometriaFila, Int>()
        var mediciones = 0
        let clave = ClaveGeometriaFila(ancho: 900, anchos: [.fijo(100)],
                                       alineaciones: [.inicio], espacio: 12)

        let primera = cache.recuperar(clave: clave) { mediciones += 1; return mediciones }
        let colocacion = cache.recuperar(clave: clave) { mediciones += 1; return mediciones }
        #expect(primera == 1)
        #expect(colocacion == 1)
        #expect(mediciones == 1, "sizeThatFits y placeSubviews deben compartir la medida")

        let reloj = ContinuousClock()
        let inicio = reloj.now
        for _ in 0..<10_000 {
            _ = cache.recuperar(clave: clave) { mediciones += 1; return mediciones }
        }
        let transcurrido = inicio.duration(to: reloj.now)
        print("temporizado; 10.000 lecturas de geometría cacheada: \(transcurrido)")
        #expect(transcurrido < .seconds(1), "las lecturas de geometría reutilizada deben ser acotadas")
        #expect(mediciones == 1, "lecturas repetidas no vuelven a medir las celdas")

        let anchoDistinto = cache.recuperar(
            clave: ClaveGeometriaFila(ancho: 1100, anchos: [.fijo(100)],
                                      alineaciones: [.inicio], espacio: 12)
        ) { mediciones += 1; return mediciones }
        #expect(anchoDistinto == 2, "un ancho nuevo debe volver a medir")
        let configuracionDistinta = cache.recuperar(
            clave: ClaveGeometriaFila(ancho: 1100, anchos: [.fijo(120)],
                                      alineaciones: [.inicio], espacio: 12)
        ) { mediciones += 1; return mediciones }
        #expect(configuracionDistinta == 3, "la especificación de columnas también forma parte de la clave")
        cache.invalidar()
        let trasCambioDeSubvistas = cache.recuperar(
            clave: ClaveGeometriaFila(ancho: 1100, anchos: [.fijo(120)],
                                      alineaciones: [.inicio], espacio: 12)
        ) { mediciones += 1; return mediciones }
        #expect(trasCambioDeSubvistas == 4, "las subvistas nuevas no pueden reutilizar geometría vieja")
    }

    @Test("Una unidad con barra no deja una «s» sola en la línea siguiente, y el texto no cambia")
    func unidadSinCorte() {
        #expect(CeldaRendimiento.sinCorteEnUnidad("94,5 tok/s").replacingOccurrences(of: "\u{2060}", with: "") == "94,5 tok/s")
        let elementos = CeldaRendimiento.sinCorteEnUnidad("98,2 elementos/s")
        #expect(elementos.replacingOccurrences(of: "\u{2060}", with: "") == "98,2 elementos/s")
        #expect(elementos.contains("/\u{2060}s"))
    }

    // MARK: Render

    /// Fila de ejemplo con textos cortos y largos, como las de datos reales.
    private struct FilaEjemplo: Identifiable {
        let id: Int
        let nombre: String
        let motor: String
        let contexto: String
        let rendimiento: String
        let estado: String
    }

    private nonisolated enum ClaveEjemplo: Hashable, Sendable { case modelo, motor, contexto, rendimiento, estado }

    private static let columnas: [ColumnaTabla<ClaveEjemplo>] = [
        ColumnaTabla(.modelo, "Modelo", ancho: .flexible(minimo: 180)),
        ColumnaTabla(.motor, "Motor", ancho: .fijo(110)),
        ColumnaTabla(.contexto, "Contexto", ancho: .fijo(64), alineacion: .fin),
        ColumnaTabla(.rendimiento, "Rendimiento", ancho: .fijo(112), alineacion: .fin),
        ColumnaTabla(.estado, "Estado", ancho: .fijo(108)),
    ]

    private static let filas: [FilaEjemplo] = [
        FilaEjemplo(id: 0, nombre: "Hy Mt3 30B A3b", motor: "llamacpp", contexto: "8K", rendimiento: "94,5 tok/s", estado: "Cargado"),
        FilaEjemplo(id: 1, nombre: "Inkling 2 Mini Afinado con un nombre muy largo que se trunca", motor: "omlx", contexto: "256K", rendimiento: "40,6 tok/s", estado: "Parado"),
        FilaEjemplo(id: 2, nombre: "Qwen2.5 0.5B", motor: "mlx-serve", contexto: "32K", rendimiento: "Sin dato", estado: "Parado"),
    ]

    /// Cada celda mide su texto, que es la hoja que la alinea; un relleno interno lo desplazaría.
    private struct TablaEjemplo: View {
        let anchoOpcion: CGFloat

        var body: some View {
            TablaBrida(tabla: "ejemplo", columnas: TablaBridaTests.columnas, datos: TablaBridaTests.filas) { fila in
                FilaTablaBrida(tabla: "ejemplo", columnas: TablaBridaTests.columnas) { columna in
                    Self.celda(fila, columna.clave)
                }
            }
            .frame(width: anchoOpcion)
        }

        @ViewBuilder
        private static func celda(_ fila: FilaEjemplo, _ clave: ClaveEjemplo) -> some View {
            switch clave {
            case .modelo: Text(fila.nombre).lineLimit(1).truncationMode(.tail).medirContenidoTabla()
            case .motor: Text(fila.motor).lineLimit(1).medirContenidoTabla()
            // Tamaños distintos: si la alineación «línea» usara el borde superior, las líneas base no coincidirían.
            case .contexto: Text(fila.contexto).font(.system(size: 9)).monospacedDigit().lineLimit(1).medirContenidoTabla()
            case .rendimiento: Text(fila.rendimiento).font(.system(size: 16)).monospacedDigit().lineLimit(1).medirContenidoTabla()
            case .estado: Text(fila.estado).lineLimit(1).medirContenidoTabla()
            }
        }
    }

    private static func hospedar<V: View>(_ vista: V, ancho: CGFloat) -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 600),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: 600)
        ventana.contentView = host
        ventana.orderBack(nil)
        return ventana
    }

    @Test("Encabezado y cada fila comparten el borde de su contenido en 900, 1100, 1440 y 1920 pt",
          arguments: [900.0, 1100.0, 1440.0, 1920.0])
    func encabezadoAlineadoEnRender(ancho: CGFloat) async throws {
        let sonda = SondaTablaBrida()
        let vista = TablaEjemplo(anchoOpcion: ancho).environment(\.sondaTablaBrida, sonda)
        let ventana = Self.hospedar(vista, ancho: ancho)
        let contenido = try #require(ventana.contentView)
        await TablasSeccionesTests.asentar(contenido, sonda: sonda)

        let medidas = sonda.ultimos.values.filter(\.contenido)
        let cabeceras = medidas.filter(\.cabecera)
        let filas = medidas.filter { !$0.cabecera }
        #expect(cabeceras.count == Self.columnas.count, "un contenido de encabezado por columna")
        #expect(filas.count == Self.columnas.count * Self.filas.count,
                "cada fila mide el contenido de cada columna en el espacio común de la tabla")

        // Horizontal: el borde del contenido de cada fila coincide con el de su encabezado.
        for columna in Self.columnas {
            let id = "\(columna.clave)"
            let cabecera = try #require(cabeceras.first { $0.columna == id }).marco
            for celda in filas.filter({ $0.columna == id }) {
                switch columna.alineacion {
                case .inicio:
                    #expect(abs(cabecera.minX - celda.marco.minX) <= 1,
                            "\(id) a \(ancho) pt: borde izquierdo del encabezado \(cabecera.minX) frente a la fila \(celda.marco.minX)")
                case .fin:
                    #expect(abs(cabecera.maxX - celda.marco.maxX) <= 1,
                            "\(id) a \(ancho) pt: borde derecho del encabezado \(cabecera.maxX) frente a la fila \(celda.marco.maxX)")
                }
            }
        }

        // Vertical: en cada fila, todas las celdas comparten la línea base de su primer texto;
        // la cabecera, todas sus etiquetas en una misma línea base.
        for filaId in Set(filas.map(\.fila)) {
            let delaFila = filas.filter { $0.fila == filaId }
            let bases = try delaFila.map { try #require(sonda.lineasBase[$0.clave], "sin línea base medida") }
            #expect((bases.max() ?? 0) - (bases.min() ?? 0) <= 1,
                    "fila \(filaId) a \(ancho) pt: líneas base \(bases) no coinciden")
        }
        let basesCabecera = try cabeceras.map { try #require(sonda.lineasBase[$0.clave], "cabecera sin línea base") }
        #expect((basesCabecera.max() ?? 0) - (basesCabecera.min() ?? 0) <= 1,
                "a \(ancho) pt: etiquetas de cabecera en líneas base distintas \(basesCabecera)")

        let marcosCelda = sonda.ultimos.values.filter { !$0.contenido }
        // Separación entre el encabezado y su primera fila: la misma en toda tabla (regla de 1 pt y aire de fila).
        let rectoCabecera = marcosCelda.filter { $0.cabecera }.map(\.marco).reduce(CGRect.null) { $0.union($1) }
        let primeraFila = marcosCelda.filter { !$0.cabecera }.map(\.marco.minY).min() ?? 0
        #expect(abs((primeraFila - rectoCabecera.maxY) - (Estilo.espacioControl + 1 + 8)) <= 1,
                "a \(ancho) pt: separación cabecera–fila \(primeraFila - rectoCabecera.maxY)")
    }
}
