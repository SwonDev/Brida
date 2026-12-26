//
//  TerminalNoDisponibleVista.swift — donde iría el terminal, cuando esta Brida no lo lleva o no se puede abrir
//

import SwiftUI

/// Qué pasa y cómo seguir trabajando, con la forma de cualquier otro estado vacío de Brida.
struct TerminalNoDisponibleVista: View {
    /// Por qué ha fallado, o nada si esta copia de Brida no lleva el terminal.
    let motivo: String?
    let abrirFuera: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            IconoPixel(.modalidadCodigo, tamano: .grande)
                .foregroundStyle(Estilo.acento)
                .frame(width: 52, height: 52)
                .background(Estilo.superficieSecundaria)
                .marcoBrida(pieza: .control)
                .accessibilityHidden(true)
            Text(TextosZona02c.t(motivo == nil ? "motor-terminal.falta" : "motor-terminal.falla"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(motivo ?? TextosZona02c.t("motor-terminal.falta-detalle"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02c.t("motor-terminal.abrir-fuera"), action: abrirFuera)
                .buttonStyle(.bridaSecundario)
                .padding(.top, Estilo.espacioMicro)
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioSeccion)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.superficie)
    }
}
