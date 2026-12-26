//
//  InsigniasModeloVista.swift — insignias de formato, cuantización y MoE
//
//  Etiquetas pequeñas y neutras, con la caja que les dé el estilo: nunca rellenos de
//  acento ni color de estado (el color no transmite nada aquí). Se ajustan en
//  varias líneas con `FlujoBrida`. Cada insignia se lee como frase completa.
//

import GestorModelosCore
import SwiftUI

/// Dato corto de un modelo («INT4», «GGUF»): etiqueta neutra, sin icono porque no es un estado.
struct EtiquetaDatoModelo: View {
    let texto: String
    let fuente: Font

    init(_ texto: String, fuente: Font = Estilo.procedencia) {
        self.texto = texto
        self.fuente = fuente
    }

    var body: some View {
        Text(texto)
            .font(fuente)
            .foregroundStyle(Estilo.textoEnfasis)
            .lineLimit(1)
            .padding(.horizontal, Estilo.espacioMicro + 2)
            .padding(.vertical, 2)
            .background { FondoInsignia(color: Estilo.lineaFuerte, neutra: true) }
            .fixedSize()
    }
}

/// Fila de insignias de un modelo. Sin insignias, no ocupa espacio.
struct InsigniasModeloVista: View {
    let insignias: InsigniasModelo

    var body: some View {
        let lista = insignias.insignias
        if !lista.isEmpty {
            FlujoBrida(espacio: Estilo.espacioMicro) {
                ForEach(lista) { insignia in
                    EtiquetaDatoModelo(insignia.texto, fuente: insignia.tipo == .moe ? Estilo.mono(11) : Estilo.procedencia)
                        .tooltipBrida(insignia.accesible)
                        .accessibilityLabel(insignia.accesible)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02d.t("formato.formato-y-cuantizacion"))
        }
    }
}
