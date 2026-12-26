//
//  TablaChatVLM.swift — las tablas de una respuesta: un marco con esquinas y, dentro, líneas rectas
//

import SwiftUI

/// Reparte el ancho entre las columnas: si todo cabe en una línea, cada una mide lo suyo; si no, las largas parten su texto.
struct RepartoTabla: Layout {
    let columnas: Int
    /// Por debajo de esto una columna ya no se lee; con todas así, la tabla se desplaza.
    static let minimo: CGFloat = 104
    static let maximo: CGFloat = 420

    struct Medidas { var anchos: [CGFloat] = [], altos: [CGFloat] = [] }

    static func repartir(ideales: [CGFloat], disponible: CGFloat?) -> [CGFloat] {
        let topados = ideales.map { min($0, maximo) }
        let minimos = topados.map { min($0, minimo) }
        // Sin medida se contesta lo menos que puede ocupar: con eso se decide si cabe.
        guard let disponible else { return minimos }
        guard topados.reduce(0, +) > disponible else { return topados }
        let sobra = disponible - minimos.reduce(0, +)
        guard sobra > 0 else { return minimos }
        // Las que caben en su parte se quedan como son, y lo que dejan es para las demás.
        var anchos = topados, abiertas = Set(topados.indices), queda = disponible
        while !abiertas.isEmpty {
            let parte = queda / CGFloat(abiertas.count)
            let caben = abiertas.filter { topados[$0] <= parte }
            if caben.isEmpty {
                for k in abiertas { anchos[k] = parte.rounded(.down) }
                break
            }
            for k in caben { queda -= topados[k] }
            abiertas.subtract(caben)
        }
        return anchos.enumerated().map { max($1, minimos[$0]) }
    }

    private func medir(_ disponible: CGFloat?, _ celdas: Subviews) -> Medidas {
        guard columnas > 0 else { return Medidas() }
        var ideales = Array(repeating: CGFloat.zero, count: columnas)
        for (indice, celda) in celdas.enumerated() {
            ideales[indice % columnas] = max(ideales[indice % columnas], celda.sizeThatFits(.unspecified).width.rounded(.up))
        }
        var medidas = Medidas(anchos: Self.repartir(ideales: ideales, disponible: disponible))
        for fila in stride(from: 0, to: celdas.count, by: columnas) {
            medidas.altos.append((0..<columnas).map { columna in
                celdas[fila + columna].sizeThatFits(.init(width: medidas.anchos[columna], height: nil)).height.rounded(.up)
            }.max() ?? 0)
        }
        return medidas
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let medidas = medir(proposal.width, subviews)
        return CGSize(width: medidas.anchos.reduce(0, +), height: medidas.altos.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let medidas = medir(bounds.width, subviews)
        var y = bounds.minY
        for (fila, alto) in medidas.altos.enumerated() {
            var x = bounds.minX
            for (columna, ancho) in medidas.anchos.enumerated() {
                subviews[fila * columnas + columna].place(at: CGPoint(x: x, y: y), proposal: .init(width: ancho, height: alto))
                x += ancho
            }
            y += alto
        }
    }
}

struct VistaTablaChatVLM: View {
    let encabezados: [String]
    let alineaciones: [AlineacionTablaMarkdownChatVLM]
    let filas: [[String]]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabla.marcoDeRespuesta()
            // El marco se queda quieto y lo de dentro se desplaza.
            ScrollView(.horizontal) { tabla.frame(width: anchoAmplio, alignment: .leading) }.barrasBrida().marcoDeRespuesta()
        }
        .accessibilityElement(children: .contain)
    }

    /// Una tabla que no cabe se abre: cada columna, con sitio para leerse.
    private var anchoAmplio: CGFloat { CGFloat(encabezados.count) * Estilo.escalado(160) }

    private var tabla: some View {
        RepartoTabla(columnas: encabezados.count) {
            ForEach(Array(encabezados.enumerated()), id: \.offset) { columna, texto in celda(texto, columna, fila: nil) }
            ForEach(Array(filas.enumerated()), id: \.offset) { fila, suyas in
                ForEach(Array(suyas.enumerated()), id: \.offset) { columna, texto in celda(texto, columna, fila: fila) }
            }
        }
    }

    private func celda(_ texto: String, _ columna: Int, fila: Int?) -> some View {
        let lado: (Alignment, TextAlignment) = switch columna < alineaciones.count ? alineaciones[columna] : .izquierda {
        case .izquierda: (.topLeading, .leading)
        case .centro: (.top, .center)
        case .derecha: (.topTrailing, .trailing)
        }
        return Text(TextoInlineChatVLM.atribuido(texto.replacingOccurrences(of: "<br>", with: "\n"), fuerte: fila == nil, escala: 0.95))
            .font(Font(Estilo.nsConversacion(fuerte: fila == nil, escala: 0.95)))
            .monospacedDigit()
            .lineSpacing(3)
            .foregroundStyle(fila == nil ? Estilo.texto : Estilo.textoEnfasis)
            .multilineTextAlignment(lado.1)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Estilo.espacioGrupo)
            .padding(.vertical, Estilo.espacioControl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: lado.0)
            .background(fila == nil ? Estilo.relleno : .clear)
            .overlay(alignment: .top) { if fila != nil { ReglaBrida() } }
            .overlay(alignment: .leading) { if columna > 0 { ReglaBrida(vertical: true) } }
            .seleccionBrida()
    }
}
