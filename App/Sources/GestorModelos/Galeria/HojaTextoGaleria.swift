//
//  HojaTextoGaleria.swift — hoja de un campo para nombrar tableros y etiquetas
//

import SwiftUI

struct HojaTextoGaleria: View {
    let marcador: String
    let accion: String
    let errorAlFallar: String
    /// Solo capturas y pruebas: la hoja abre con este texto ya escrito.
    var textoInicial: String = ""
    let alConfirmar: (String) -> Bool

    @State private var texto = ""
    @State private var fallo: String?
    /// Cierra solo la hoja; nunca la ventana ni el proceso. Lo inyecta `hojaBrida`.
    @Environment(\.cerrarBrida) private var cerrar

    private var confirmable: Bool {
        !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            CampoTextoBrida(marcador, texto: $texto)
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.galeriahojatextogaleriaswift.001")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                Button(accion, action: confirmar)
                    .buttonStyle(.bridaPrimario)
                    .disabled(!confirmable)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 360)
        .background(Estilo.superficie)
        .onAppear { if texto.isEmpty { texto = textoInicial } }
        .onChange(of: texto) { fallo = nil }
    }

    private func confirmar() {
        guard confirmable else { return }
        if alConfirmar(texto) {
            cerrar()
        } else {
            fallo = errorAlFallar
        }
    }
}
