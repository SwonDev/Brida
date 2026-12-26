//
//  ResumenMotoresEstudio.swift — motores y versiones del Estudio, sin recortes
//
//  La cabecera de sección solo tiene una línea; el detalle de cada motor
//  (versión instalada o modalidad que lo requiere) se dibuja aquí, en el
//  contenido desplazable, con una fila por motor y salto de línea natural.
//  Así no se pierde información a 900, 1440 ni 1920 px y VoiceOver recibe
//  cada motor como un texto completo.
//
//  La fila pinta la etiqueta breve («Instalado» o «Falta · Voz»); el motivo
//  completo sigue en el tooltip y en la etiqueta de VoiceOver, de modo que
//  nada se pierde al acortar.
//

import GestorModelosCore
import SwiftUI

struct ResumenMotoresEstudio: View {
    let recursos: RespuestaRecursosGenerar?

    private var filas: [VistaEstudio.FilaResumenMotor] { VistaEstudio.filasMotores(recursos) }

    var body: some View {
        if !filas.isEmpty {
            DesplegableBrida(TextosZona02c.t("estudio.motores-y-requisitos")) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(filas, id: \.nombre) { fila in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            Text(fila.nombre)
                                .font(Estilo.mono(11))
                                .foregroundStyle(Estilo.textoEnfasis)
                                .frame(minWidth: 92, alignment: .leading)
                            Text(fila.compacto)
                                .font(Estilo.procedencia)
                                .foregroundStyle(fila.instalado ? Estilo.textoSecundario : Estilo.textoEnfasis)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .tooltipBrida(fila.detalle)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(TextosZona02c.t("estudio.motor-accesible", fila.nombre, fila.detalle))
                    }
                }
                .padding(.top, Estilo.espacioMicro)
            }
            .padding(.vertical, Estilo.espacioMicro)
        }
    }
}
