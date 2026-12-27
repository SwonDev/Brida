//
//  HojaMoverX.swift — a qué colección van las publicaciones marcadas
//

import GestorModelosCore
import SwiftUI

struct HojaMoverX: View {
    let modelo: ModeloX
    let ids: Set<UUID>
    let alCerrar: () -> Void
    @State private var nueva = ""
    @State private var fallo: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                ForEach(modelo.colecciones) { coleccion in
                    Button(coleccion.titulo) { mover(a: coleccion.nombre) }.buttonStyle(.bridaSecundario)
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02d.t("favoritos.nombre-coleccion"), texto: $nueva).onSubmit { mover(a: nueva) }
                Button(TextosZona02e.t("x.coleccion.mover")) { mover(a: nueva) }
                    .buttonStyle(.bridaPrimario)
                    .disabled(nueva.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mover(a coleccion: String) {
        guard !coleccion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            fallo = await modelo.mover(ids, a: coleccion)
            if fallo == nil {
                modelo.seleccion = []
                alCerrar()
            }
        }
    }
}
