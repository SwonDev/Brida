//
//  LectorMarkdownBrida.swift — README saneado con la tipografía de DESIGN.md
//
//  Pinta las líneas de `MarkdownSaneado` siempre igual: títulos en mono
//  (15 pt el primer nivel, 13 pt el resto), párrafos y viñetas en Inter 13
//  (`cuerpo`) y las tablas como bloques de pares clave–valor con reglas de
//  1 pt, nunca con barras en crudo. Todo es texto verbatim: sin enlaces
//  activos ni HTML. Hay más aire encima de cada título que debajo.
//

import GestorModelosCore
import SwiftUI

struct LectorMarkdownBrida: View {
    let lineas: [LineaCard]

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(Array(lineas.enumerated()), id: \.element.id) { indice, linea in
                bloque(linea, anterior: indice > 0 ? lineas[indice - 1] : nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func bloque(_ linea: LineaCard, anterior: LineaCard?) -> some View {
        switch linea.nivel {
        case 1:
            titulo(linea.texto, fuente: Estilo.fuente(.valor), color: Estilo.texto)
        case 2:
            titulo(linea.texto, fuente: Estilo.mono(13), color: Estilo.texto)
        case 3:
            titulo(linea.texto, fuente: Estilo.mono(13), color: Estilo.textoEnfasis)
        case -1:
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(verbatim: "•").font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
                parrafo(linea.texto)
            }
            .accessibilityElement(children: .combine)
        case LineaCard.nivelFilaTabla:
            filaTabla(linea, abreTabla: anterior?.esFilaTabla != true || anterior?.cabecera != linea.cabecera)
        default:
            parrafo(linea.texto)
        }
    }

    private func titulo(_ texto: String, fuente: Font, color: Color) -> some View {
        Text(verbatim: texto)
            .font(fuente)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Estilo.espacioControl)
            .seleccionBrida()
            .accessibilityAddTraits(.isHeader)
    }

    private func parrafo(_ texto: String) -> some View {
        Text(verbatim: texto)
            .font(Estilo.cuerpo)
            .foregroundStyle(Estilo.textoCuerpo)
            .fixedSize(horizontal: false, vertical: true)
            .seleccionBrida()
    }

    /// Una fila de tabla: la primera celda como nombre y el resto como pares
    /// «cabecera — valor». Las celdas vacías (enlaces retirados) no se pintan.
    @ViewBuilder
    private func filaTabla(_ linea: LineaCard, abreTabla: Bool) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if abreTabla {
                if let rotulo = linea.cabecera.first, !rotulo.isEmpty {
                    EtiquetaBrida(rotulo).padding(.top, Estilo.espacioControl)
                }
                ReglaBrida()
            }
            if let nombre = linea.celdas.first, !nombre.isEmpty {
                Text(verbatim: nombre)
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Estilo.espacioMicro)
            }
            ForEach(Array(linea.celdas.enumerated().dropFirst()), id: \.offset) { indice, celda in
                if !celda.isEmpty {
                    FilaClaveValor(indice < linea.cabecera.count ? linea.cabecera[indice] : "",
                                   celda, anchoClave: 112)
                }
            }
            ReglaBrida().padding(.top, Estilo.espacioMicro)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(linea.texto)
    }
}
