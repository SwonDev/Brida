//
//  OcultosFormularioBrida.swift — «No me interesa» con motivo
//
//  Pide el motivo para ocultar un candidato y bloquea el botón hasta que
//  haya uno. Reutiliza el patrón de campo plano de los ajustes; el texto
//  visible no usa términos internos.
//

import GestorModelosCore
import SwiftUI

/// Campo inline con el motivo que pide «No me interesa». El motivo no es
/// opcional: sin él no se oculta nada y se dice por qué.
struct OcultosFormularioBrida: View {
    let candidato: CandidatoRecomendacion
    /// El motivo validado ya oculta el candidato (vía el almacen).
    let onConfirmar: (String) -> Void

    @State private var motivo = ""
    @State private var errorMotivo: String? = nil
    @FocusState private var enfocado: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02b.texto("zona02b.ocultosformulariobridaswift.001"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
            TextField(TextosZona02b.texto("zona02b.ocultosformulariobridaswift.002"), text: $motivo)
                .textFieldStyle(.plain)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                .tint(Estilo.acento)
                .focused($enfocado)
                .menuEdicionBrida { enfocado = true }
                .onSubmit { confirmar() }
                .padding(.horizontal, Estilo.espacioControl)
                .frame(minHeight: Estilo.altoControl)
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .accessibilityLabel(TextosZona02b.texto("zona02b.ocultosformulariobridaswift.003", [String(describing: (NombreModelo.presentable(candidato.repo)))]))
            if let errorMotivo {
                Text(errorMotivo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .accessibilityLabel(errorMotivo)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.ocultosformulariobridaswift.004")) {
                    confirmar()
                }
                .buttonStyle(.bridaPrimario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.ocultosformulariobridaswift.005", [String(describing: (NombreModelo.presentable(candidato.repo)))]))
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func confirmar() {
        let limpio = motivo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else {
            errorMotivo = TextosZona02b.texto("zona02b.ocultosformulariobridaswift.006")
            return
        }
        errorMotivo = nil
        onConfirmar(limpio)
    }
}
