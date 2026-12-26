import SwiftUI

/// Rejilla única de los controles de filtro de la Galería (Buscar, Modelo, LoRA, Orden, Duración, Desde, Hasta).
/// Siempre cuatro columnas de igual ancho: los controles quedan alineados entre sí y entre filas, en cualquier
/// ancho de ventana. Cada celda crece hasta un tope y nunca baja de un mínimo; la rejilla va pegada a la izquierda.
struct LayoutFiltrosGaleria: View {
    static let columnas = 4
    static let anchoMinimo: CGFloat = 180
    static let anchoMaximo: CGFloat = 260

    let separacion: CGFloat
    let controles: [AnyView]

    /// Índices de los controles por fila: cuatro por fila, la última puede quedar incompleta.
    static func filas(cantidad: Int) -> [[Int]] {
        stride(from: 0, to: cantidad, by: columnas).map { inicio in
            Array(inicio..<min(inicio + columnas, cantidad))
        }
    }

    /// Ancho de cada celda para el ancho disponible: reparte el espacio entre cuatro columnas y lo acota.
    static func anchoCelda(anchoDisponible: CGFloat, separacion: CGFloat) -> CGFloat {
        let reparto = (anchoDisponible - CGFloat(columnas - 1) * separacion) / CGFloat(columnas)
        return min(anchoMaximo, max(anchoMinimo, reparto))
    }

    private var columnasRejilla: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: Self.anchoMinimo, maximum: Self.anchoMaximo),
                                  spacing: separacion, alignment: .leading),
              count: Self.columnas)
    }

    var body: some View {
        LazyVGrid(columns: columnasRejilla, alignment: .leading, spacing: separacion) {
            ForEach(controles.indices, id: \.self) { indice in
                // Recorte dentro de la celda: un rótulo largo no invade la columna vecina.
                controles[indice]
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
            }
        }
        .frame(maxWidth: CGFloat(Self.columnas) * Self.anchoMaximo + CGFloat(Self.columnas - 1) * separacion,
               alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
