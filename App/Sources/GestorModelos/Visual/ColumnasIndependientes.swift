//
//  ColumnasIndependientes.swift — paneles de alturas muy distintas, sin huecos
//
//  Ningún panel se estira para igualar al de al lado. Donde los de una misma fila se comparan entre sí, se usa
//  `RejillaFilasIguales`.
//

import SwiftUI

struct ColumnasIndependientes: Layout {
    var minimo: CGFloat = 320
    var espacio: CGFloat = 16
    var maximoColumnas: Int = 2
    /// Mientras los paneles leen sus datos se reparten otra vez por su altura; con `quieto`, ninguno cambia de lado aunque
    /// crezca, para no moverle nada a quien ya está leyendo.
    var quieto = true

    /// A qué columna va cada pieza.
    struct Reparto {
        var columnas = 0
        var destino: [Int] = []
        var alturas: [CGFloat] = []
        var ancho: CGFloat?
    }

    func makeCache(subviews: Subviews) -> Reparto { Reparto() }

    /// Han cambiado las piezas: se vuelven a medir.
    func updateCache(_ cache: inout Reparto, subviews: Subviews) { cache.ancho = nil }

    /// Cada pieza nueva, a la columna que va más corta; en empate, la de la izquierda. Las últimas se reparten de la forma
    /// que deja las columnas más iguales: si no, la última tarjeta larga dejaba un hueco de su alto al lado.
    static func reparto(alturas: [CGFloat], columnas: Int, espacio: CGFloat, conservando previo: [Int] = []) -> [Int] {
        let columnas = max(1, columnas)
        // Una tarjeta sin nada que decir mide cero, y tampoco deja su separación.
        func ocupa(_ alto: CGFloat) -> CGFloat { alto > 0.5 ? alto + espacio : 0 }
        var altos = [CGFloat](repeating: 0, count: columnas)
        var destino: [Int] = []
        let finales = columnas == 2 ? min(8, max(0, alturas.count - previo.count)) : 0
        for (indice, alto) in alturas.enumerated().dropLast(finales) {
            let columna = previo.indices.contains(indice) ? previo[indice] : altos.indices.min { altos[$0] < altos[$1] } ?? 0
            altos[columna] += ocupa(alto)
            destino.append(columna)
        }
        guard finales > 0 else { return destino }
        let ultimas = alturas.suffix(finales).map(ocupa)
        let diferencia = altos[0] - altos[1]
        // Cada bit dice si esa pieza va a la derecha.
        func desnivel(_ reparto: Int) -> CGFloat {
            abs(ultimas.enumerated().reduce(diferencia) { $0 + (reparto >> $1.offset & 1 == 0 ? $1.element : -$1.element) })
        }
        let mejor = (0..<(1 << finales)).min { desnivel($0) < desnivel($1) } ?? 0
        // Vueltas del revés miden lo mismo: se empieza a leer por la izquierda, y ahí va la primera.
        let primera = destino.isEmpty ? ultimas.firstIndex { $0 > 0 }.map { mejor >> ($0 - ultimas.startIndex) & 1 } ?? 0 : 0
        return destino + (0..<finales).map { (mejor >> $0 & 1) ^ primera }
    }

    private func preparar(ancho: CGFloat, subviews: Subviews, cache: inout Reparto) -> CGFloat {
        let columnas = RejillaFilasIguales.columnas(ancho: ancho, minimo: minimo, espacio: espacio, maximo: maximoColumnas)
        let columna = RejillaFilasIguales.anchoColumna(ancho: ancho, columnas: columnas, espacio: espacio)
        if cache.ancho != ancho {
            cache.alturas = subviews.map { $0.sizeThatFits(ProposedViewSize(width: columna, height: nil)).height }
            cache.destino = Self.reparto(alturas: cache.alturas, columnas: columnas, espacio: espacio,
                                         conservando: quieto && cache.columnas == columnas ? cache.destino : [])
            cache.columnas = columnas
            cache.ancho = ancho
        }
        return columna
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Reparto) -> CGSize {
        let ancho = proposal.width ?? (minimo * 2 + espacio)
        _ = preparar(ancho: ancho, subviews: subviews, cache: &cache)
        var altos = [CGFloat](repeating: 0, count: max(1, cache.columnas))
        for (alto, columna) in zip(cache.alturas, cache.destino) where alto > 0.5 { altos[columna] += alto + espacio }
        return CGSize(width: ancho, height: max(0, (altos.max() ?? 0) - espacio))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Reparto) {
        let ancho = preparar(ancho: bounds.width, subviews: subviews, cache: &cache)
        var altos = [CGFloat](repeating: bounds.minY, count: max(1, cache.columnas))
        for (indice, pieza) in subviews.enumerated() {
            let columna = cache.destino[indice], alto = cache.alturas[indice]
            pieza.place(at: CGPoint(x: bounds.minX + CGFloat(columna) * (ancho + espacio), y: altos[columna]), anchor: .topLeading,
                        proposal: ProposedViewSize(width: ancho, height: alto))
            if alto > 0.5 { altos[columna] += alto + espacio }
        }
    }
}

/// Las columnas de una sección larga: se equilibran mientras llegan los datos y se quedan quietas en cuanto alguien baja a
/// leerlas, o a los pocos segundos.
struct ColumnasQueSeAsientan<Contenido: View>: View {
    var minimo: CGFloat = 320
    var espacio: CGFloat = 16
    var alAcabar: () -> Void = {}
    @ViewBuilder let contenido: Contenido
    @State private var quieto = false

    var body: some View {
        PorPiezas(en: ColumnasIndependientes(minimo: minimo, espacio: espacio, quieto: quieto), alAcabar: alAcabar) { contenido }
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < 160 } action: { if $0 { quieto = true } }
            .task {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }   // la sección se ha cerrado
                quieto = true
            }
    }
}

extension RejillaFilasIguales {
    /// Las columnas que caben sin dejar una tarjeta sola en la última fila, si se puede evitar.
    static func columnasSinSuelta(_ piezas: Int, caben: Int) -> Int {
        guard caben > 2, piezas > caben, piezas % caben == 1 else { return caben }
        return stride(from: caben - 1, through: 2, by: -1).first { piezas % $0 != 1 } ?? caben
    }
}
