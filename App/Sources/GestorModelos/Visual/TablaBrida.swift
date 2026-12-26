//
//  TablaBrida.swift — tabla de columnas: encabezado y filas con una sola especificación
//
//  El encabezado y cada fila pasan por el mismo `LayoutFilaTabla` y reciben el mismo
//  `[ColumnaTabla]`. Por eso los bordes de una columna coinciden a cualquier ancho:
//  no hay dos maquetaciones que puedan separarse. El texto y el estado van a la
//  izquierda con su encabezado; las cifras, a la derecha con el suyo. En vertical, todas
//  las celdas de una fila comparten la línea base de su primer texto: insignias y botones
//  se alinean por su texto, nunca por el centro de la fila. La cabecera también.
//

import SwiftUI

/// Ancho de una columna: fijo, o flexible con un mínimo y, opcionalmente, un
/// máximo. Las flexibles reparten el sobrante sin pasar de su tope: en ventanas
/// muy anchas el contenido no se estira más de lo que sus datos necesitan.
nonisolated enum AnchoColumnaTabla: Equatable, Sendable {
    case fijo(CGFloat)
    case flexible(minimo: CGFloat, maximo: CGFloat? = nil)
}

/// Lado al que se pega el contenido dentro de su columna, igual en el encabezado y en las filas.
nonisolated enum AlineacionColumnaTabla: Equatable, Sendable {
    /// Texto, estado y acciones: a la izquierda, con su encabezado a la izquierda.
    case inicio
    /// Cifras: a la derecha, con su encabezado a la derecha.
    case fin
}

nonisolated struct ClaveGeometriaFila: Equatable {
    let ancho: CGFloat
    let anchos: [AnchoColumnaTabla]
    let alineaciones: [AlineacionColumnaTabla]
    let espacio: CGFloat
    var escala: CGFloat = 1
}

/// Especificación de una columna: la única fuente de su ancho y alineación.
struct ColumnaTabla<Clave: Hashable & Sendable>: Equatable, Sendable {
    let clave: Clave
    let titulo: String
    let ancho: AnchoColumnaTabla
    let alineacion: AlineacionColumnaTabla

    init(_ clave: Clave, _ titulo: String, ancho: AnchoColumnaTabla,
         alineacion: AlineacionColumnaTabla = .inicio) {
        self.clave = clave
        self.titulo = titulo
        self.ancho = ancho
        self.alineacion = alineacion
    }
}

/// Geometría de las columnas. Función pura: el `Layout` y las pruebas usan la misma.
nonisolated enum GeometriaTablaBrida {
    /// Ancho mínimo que cabe en la suma de columnas, con sus espacios.
    static func anchoMinimo(_ anchos: [AnchoColumnaTabla], espacio: CGFloat) -> CGFloat {
        var total: CGFloat = 0
        for ancho in anchos {
            switch ancho {
            case let .fijo(valor): total += valor
            case let .flexible(minimo, _): total += minimo
            }
        }
        return total + espacio * CGFloat(max(0, anchos.count - 1))
    }

    /// Las columnas fijas crecen con la letra hasta donde la tabla cabe: nunca la sacan de su margen.
    static func conLetra(_ anchos: [AnchoColumnaTabla], escala: CGFloat, anchoTotal: CGFloat?, espacio: CGFloat) -> [AnchoColumnaTabla] {
        let fijas = anchos.reduce(CGFloat(0)) { suma, ancho in
            if case let .fijo(valor) = ancho { suma + valor } else { suma }
        }
        guard escala > 1, fijas > 0 else { return anchos }
        let sitio = anchoTotal.map { ($0 - anchoMinimo(anchos, espacio: espacio) + fijas) / fijas } ?? escala
        let factor = min(escala, max(1, sitio))
        return anchos.map { ancho in
            switch ancho {
            case let .fijo(valor): .fijo((valor * factor).rounded(.down))
            case let .flexible(minimo, maximo): .flexible(minimo: minimo, maximo: maximo.map { $0 * factor })
            }
        }
    }

    /// Anchos reales para `anchoTotal`. Las fijas conservan su medida; las flexibles
    /// reparten lo que sobra y nunca bajan de su mínimo ni suben de su máximo (si lo
    /// tienen). Con todas topadas, el sobrante queda a la derecha: la tabla no se
    /// estira más de lo que sus datos necesitan.
    static func anchos(_ anchos: [AnchoColumnaTabla], anchoTotal: CGFloat, espacio: CGFloat) -> [CGFloat] {
        var reales = anchos.map { ancho -> CGFloat in
            switch ancho {
            case let .fijo(valor): valor
            case let .flexible(minimo, _): minimo
            }
        }
        // Las que en su parte igual no caben se quedan en su mínimo, y las que la pasan, en su
        // máximo; las demás se reparten el resto. Así la fila no se sale ni deja hueco de más.
        var libres = anchos.indices.filter { if case .flexible = anchos[$0] { true } else { false } }
        var resto = max(0, anchoTotal - reales.reduce(0, +) - espacio * CGFloat(max(0, anchos.count - 1))
            + libres.reduce(0) { $0 + reales[$1] })
        func limites(_ indice: Int) -> (minimo: CGFloat, maximo: CGFloat) {
            guard case let .flexible(minimo, maximo) = anchos[indice] else { return (0, 0) }
            return (minimo, max(minimo, maximo ?? .infinity))
        }
        while !libres.isEmpty {
            let parte = resto / CGFloat(libres.count)
            // Primero los mínimos: lo que piden sale de la parte de las otras.
            var topadas = libres.filter { limites($0).minimo > parte }
            if topadas.isEmpty { topadas = libres.filter { limites($0).maximo < parte } }
            if topadas.isEmpty {
                for indice in libres { reales[indice] = parte }
                break
            }
            for indice in topadas {
                let (minimo, maximo) = limites(indice)
                reales[indice] = minimo > parte ? minimo : maximo
                resto = max(0, resto - reales[indice])
            }
            libres.removeAll(where: topadas.contains)
        }
        return reales
    }
}

/// Dispone las celdas de una fila en sus columnas. Cada hijo recibe su columna exacta;
/// en columnas de cifras el contenido se pega a la derecha, junto a su encabezado.
/// Verticalmente, todas las celdas alinean su primera línea base con la de la celda más baja
/// de la fila: texto, insignias y botones quedan en la misma línea.
nonisolated struct CacheGeometriaFila<Clave: Equatable, Valor> {
    private var clave: Clave?
    private var valor: Valor?

    mutating func recuperar(clave: Clave, calcular: () -> Valor) -> Valor {
        if self.clave == clave, let valor { return valor }
        let nuevo = calcular()
        self.clave = clave
        valor = nuevo
        return nuevo
    }

    mutating func invalidar() {
        clave = nil
        valor = nil
    }
}

nonisolated struct LayoutFilaTabla: Layout {
    let anchos: [AnchoColumnaTabla]
    let alineaciones: [AlineacionColumnaTabla]
    let espacio: CGFloat
    /// Lo que ha crecido la letra sobre el tamaño estándar.
    var escala: CGFloat = 1

    /// Origen de una celda dentro de la fila y la propuesta con la que se coloca.
    struct Colocacion {
        let origen: CGPoint
        let propuesta: ProposedViewSize
    }

    /// Última maquetación medida para un ancho. `sizeThatFits` y `placeSubviews` piden el mismo
    /// ancho en cada pasada: la segunda reutiliza la primera en vez de volver a medir cada celda.
    struct EstadoColocacion {
        let colocaciones: [Colocacion]
        let alto: CGFloat
        let lineaBase: CGFloat
    }

    typealias Cache = CacheGeometriaFila<ClaveGeometriaFila, EstadoColocacion>

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// Cambian las subvistas: la medida guardada ya no describe la fila.
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache.invalidar() }

    private func columnas(_ anchoTotal: CGFloat?) -> [CGFloat] {
        let crecidas = GeometriaTablaBrida.conLetra(anchos, escala: escala, anchoTotal: anchoTotal, espacio: espacio)
        let total = anchoTotal ?? GeometriaTablaBrida.anchoMinimo(crecidas, espacio: espacio)
        return GeometriaTablaBrida.anchos(crecidas, anchoTotal: total, espacio: espacio)
    }

    private func clave(_ ancho: CGFloat) -> ClaveGeometriaFila {
        ClaveGeometriaFila(ancho: ancho, anchos: anchos, alineaciones: alineaciones, espacio: espacio, escala: escala)
    }

    private func colocar(_ subviews: Subviews, anchoTotal: CGFloat?) -> EstadoColocacion {
        let medidas = columnas(anchoTotal)
        let cantidad = min(subviews.count, medidas.count)
        let dimensiones = (0..<cantidad).map { indice in
            subviews[indice].dimensions(in: ProposedViewSize(width: medidas[indice], height: nil))
        }
        let lineaBase = (0..<cantidad)
            .map { dimensiones[$0][VerticalAlignment.firstTextBaseline] }
            .max() ?? 0
        var alto: CGFloat = 0
        for indice in 0..<cantidad {
            alto = max(alto, lineaBase - dimensiones[indice][VerticalAlignment.firstTextBaseline] + dimensiones[indice].height)
        }
        var x: CGFloat = 0
        var colocaciones: [Colocacion] = []
        for indice in 0..<cantidad {
            let ancho = medidas[indice]
            let y = lineaBase - dimensiones[indice][VerticalAlignment.firstTextBaseline]
            let alineacion = indice < alineaciones.count ? alineaciones[indice] : .inicio
            switch alineacion {
            case .inicio:
                colocaciones.append(Colocacion(origen: CGPoint(x: x, y: y),
                                               propuesta: ProposedViewSize(width: ancho, height: nil)))
            case .fin:
                let usado = min(dimensiones[indice].width, ancho)
                colocaciones.append(Colocacion(origen: CGPoint(x: x + ancho - usado, y: y),
                                               propuesta: ProposedViewSize(width: ancho, height: nil)))
            }
            x += ancho + espacio
        }
        return EstadoColocacion(colocaciones: colocaciones, alto: alto, lineaBase: lineaBase)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let crecidas = GeometriaTablaBrida.conLetra(anchos, escala: escala, anchoTotal: nil, espacio: espacio)
        let anchoMinimo = GeometriaTablaBrida.anchoMinimo(crecidas, espacio: espacio)
        let anchoCache = proposal.width ?? anchoMinimo
        let estado = cache.recuperar(clave: clave(anchoCache)) {
            colocar(subviews, anchoTotal: proposal.width)
        }
        return CGSize(width: proposal.width ?? anchoMinimo, height: estado.alto)
    }

    func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing { ViewSpacing() }

    /// Nadie alinea una fila por una guía horizontal suya: buscarla en cada celda volvía a colocarlas todas.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }

    /// La línea base de la fila es la de sus celdas: lo que se le ponga encima puede alinearse con su primera línea.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? {
        guard guide == .firstTextBaseline else { return nil }
        return bounds.minY + cache.recuperar(clave: clave(bounds.width)) { colocar(subviews, anchoTotal: bounds.width) }.lineaBase
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let estado = cache.recuperar(clave: clave(bounds.width)) {
            colocar(subviews, anchoTotal: bounds.width)
        }
        for (indice, colocacion) in estado.colocaciones.enumerated() {
            subviews[indice].place(at: CGPoint(x: bounds.minX + colocacion.origen.x, y: bounds.minY + colocacion.origen.y),
                                   anchor: .topLeading, proposal: colocacion.propuesta)
        }
    }
}

/// Celda que pinta una fila: su tabla, la identidad de su fila y su columna. La lee el medidor de contenido.
struct CeldaTablaActual: Equatable, Sendable {
    let tabla: String
    let fila: String
    let columna: String
    let cabecera: Bool
    let alineacion: AlineacionColumnaTabla
}

/// Marco medido en render: la celda entera o el borde de su contenido (texto o icono),
/// siempre en el espacio común de su tabla. Solo lo recibe la sonda de las pruebas.
struct MarcoCeldaTabla: Equatable, Sendable {
    let tabla: String
    let fila: String
    let columna: String
    let cabecera: Bool
    let alineacion: AlineacionColumnaTabla
    let contenido: Bool
    let marco: CGRect

    /// Identidad de la medida dentro de la sonda: una fila recreada la sustituye.
    var clave: String { "\(tabla)|\(fila)|\(columna)|\(contenido)" }
}

/// Sonda de medición para pruebas de render. Guarda el último marco de cada celda y de cada
/// contenido por fila, y la línea base del texto de cada contenido. La fila se identifica por
/// su dato, así que una fila recreada por layout sustituye a su marco anterior en lugar de añadir otro.
@MainActor
final class SondaTablaBrida {
    /// En la app no hay sonda nunca: sin esto, cada celda de cada fila cargaba con dos medidores que no medían nada, y al
    /// desplazar una lista se montan decenas por segundo.
    private(set) static var enUso = false

    init() { Self.enUso = true }

    private(set) var ultimos: [String: MarcoCeldaTabla] = [:]
    /// Y de la línea base del contenido, en el espacio común de su tabla.
    private(set) var lineasBase: [String: CGFloat] = [:]

    func registrar(_ marco: MarcoCeldaTabla) {
        ultimos[marco.clave] = marco
    }

    func registrarLineaBase(_ marco: MarcoCeldaTabla, y: CGFloat) {
        lineasBase[marco.clave] = y
    }
}

extension EnvironmentValues {
    /// Nil en la app; las pruebas la inyectan para medir la alineación en render.
    @Entry var sondaTablaBrida: SondaTablaBrida? = nil
    /// Celda que pinta la fila en curso. Nil fuera de una fila de tabla.
    @Entry var celdaTablaActual: CeldaTablaActual? = nil
    /// Identidad estable de la fila (su dato), para la sonda de las pruebas.
    @Entry var identidadFilaTabla: String = ""
}

/// Nombre del espacio en el que se miden las celdas de una tabla (solo pruebas de render).
nonisolated func nombreEspacioTabla(_ tabla: String) -> String { "tabla-medicion-\(tabla)" }

extension View {
    /// Espacio común de medición de una tabla: encabezado y filas se miden en él.
    /// No cambia el aspecto; lo usan las tablas que no son `TablaBrida`.
    func espacioTablaBrida(_ tabla: String) -> some View {
        coordinateSpace(name: nombreEspacioTabla(tabla))
    }

    /// Mide el borde del texto o icono de la celda, no solo su columna (solo pruebas de render).
    @ViewBuilder
    func medirContenidoTabla() -> some View {
        if SondaTablaBrida.enUso { modifier(MedidorContenidoTabla()) } else { self }
    }
}

/// Informa del marco de una celda o de su contenido solo cuando hay sonda.
private struct MedidaTabla: ViewModifier {
    let celda: CeldaTablaActual
    let contenido: Bool
    @Environment(\.sondaTablaBrida) private var sonda

    @ViewBuilder
    func body(content: Content) -> some View {
        if let sonda {
            let espacio = nombreEspacioTabla(celda.tabla)
            let medida = { (marco: CGRect) in
                MarcoCeldaTabla(tabla: celda.tabla, fila: celda.fila, columna: celda.columna,
                                cabecera: celda.cabecera, alineacion: celda.alineacion,
                                contenido: contenido, marco: marco)
            }
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(espacio)) } action: { marco in
                    sonda.registrar(medida(marco))
                }
                .overlay(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) {
                    // Un marco de altura 0 alineado con la línea base del contenido: su Y es la de esa línea.
                    if contenido {
                        Color.clear.frame(width: 1, height: 0)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(espacio)).minY } action: { y in
                                sonda.registrarLineaBase(medida(.zero), y: y)
                            }
                    }
                }
        } else {
            content
        }
    }
}

private struct MedidorContenidoTabla: ViewModifier {
    @Environment(\.celdaTablaActual) private var celda

    @ViewBuilder
    func body(content: Content) -> some View {
        if let celda {
            content.modifier(MedidaTabla(celda: celda, contenido: true))
        } else {
            content
        }
    }
}

/// Aire vertical de cada fila de datos (lista densa de Brida).
private let margenFilaTabla: CGFloat = 8

/// Una fila de columnas. Las filas de datos dejan aire vertical de lista densa; el
/// encabezado solo deja el hueco hasta la primera regla.
struct FilaTablaBrida<Clave: Hashable & Sendable, Celda: View>: View {
    let tabla: String
    let columnas: [ColumnaTabla<Clave>]
    let esCabecera: Bool
    @ViewBuilder let celda: (ColumnaTabla<Clave>) -> Celda
    @Environment(\.identidadFilaTabla) private var identidadFila

    init(tabla: String, columnas: [ColumnaTabla<Clave>], esCabecera: Bool = false,
         @ViewBuilder celda: @escaping (ColumnaTabla<Clave>) -> Celda) {
        self.tabla = tabla
        self.columnas = columnas
        self.esCabecera = esCabecera
        self.celda = celda
    }

    var body: some View {
        let identidad = esCabecera ? "cabecera" : identidadFila
        LayoutFilaTabla(anchos: columnas.map(\.ancho),
                        alineaciones: columnas.map(\.alineacion),
                        espacio: Estilo.espacioGrupo,
                        escala: Estilo.escalaLetra) {
            ForEach(columnas, id: \.clave) { columna in
                if SondaTablaBrida.enUso {
                    let actual = CeldaTablaActual(tabla: tabla, fila: identidad, columna: "\(columna.clave)",
                                                  cabecera: esCabecera, alineacion: columna.alineacion)
                    celda(columna)
                        .environment(\.celdaTablaActual, actual)
                        .modifier(MedidaTabla(celda: actual, contenido: false))
                } else {
                    celda(columna)
                }
            }
        }
        .padding(.vertical, esCabecera ? 0 : margenFilaTabla)
        .padding(.bottom, esCabecera ? Estilo.espacioControl : 0)
    }
}

/// Encabezado de una tabla: los rótulos pasan por la misma especificación que las filas.
struct CabeceraTablaBrida<Clave: Hashable & Sendable>: View {
    let tabla: String
    let columnas: [ColumnaTabla<Clave>]

    var body: some View {
        FilaTablaBrida(tabla: tabla, columnas: columnas, esCabecera: true) { columna in
            EtiquetaBrida(columna.titulo)
                .accessibilityAddTraits(.isHeader)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosAccesibilidadBrida.etiquetaCabeceraTabla(columnas: columnas.map(\.titulo)))
    }
}

/// Lista de filas con encabezado y reglas de 1 pt. Cada fila la construye el llamador
/// con `FilaTablaBrida`, así que puede añadir su acción, menú o detalle.
struct TablaBrida<Clave: Hashable & Sendable, Datos: RandomAccessCollection, Fila: View>: View
where Datos.Element: Identifiable {
    let tabla: String
    let columnas: [ColumnaTabla<Clave>]
    let datos: Datos
    /// Como en `ListaBrida`.
    var reciclada = false
    @ViewBuilder let fila: (Datos.Element) -> Fila
    /// Unas filas en cada fotograma hasta llenar la ventana: todas juntas pasaban de 100 ms.
    @State private var tanda = 1

    var body: some View {
        Group {
            if reciclada {
                VStack(alignment: .leading, spacing: 0) {
                    CabeceraTablaBrida(tabla: tabla, columnas: columnas)
                    ReglaBrida()
                    FilasRecicladas(Array(datos), id: { "\($0.id)" }) { elemento, _ in conRegla(elemento) }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    CabeceraTablaBrida(tabla: tabla, columnas: columnas)
                    ReglaBrida()
                    ForEach(datos.montadas(tanda)) { conRegla($0) }
                }
                .scrollTargetLayout()
                .montaPorTandas($tanda, total: TandaMontaje.ultima)
            }
        }
        .zonaDeMenusBrida()
        .espacioTablaBrida(tabla)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabla-\(tabla)")
        .planoDeLectura()
    }

    private func conRegla(_ elemento: Datos.Element) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if SondaTablaBrida.enUso {
                fila(elemento).environment(\.identidadFilaTabla, "\(elemento.id)")
            } else {
                fila(elemento)
            }
            if elemento.id != datos.last?.id { ReglaBrida() }
        }
    }
}
