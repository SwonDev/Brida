//
//  HojaVincularFicha.swift — dice a Brida de qué ficha salió un modelo
//

import GestorModelosCore
import SwiftUI

struct HojaVincularFicha: View {
    let modelo: ModeloSnapshot
    @RutaDeBrida(AlmacenBrida.base()) var directorio
    let alVincular: () -> Void
    @Environment(\.cerrarBrida) private var cerrar
    @State private var texto = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02a.t("descripcion.vincular.explicacion", modelo.nombreVisible))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            CampoTextoBrida(TextosZona02a.t("descripcion.vincular.campo"), texto: $texto)
                .onSubmit(vincular)
            if let error {
                Text(error)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02a.t("descripcion.vincular.boton"), action: vincular)
                    .buttonStyle(.bridaPrimario)
            }
        }
        .onChange(of: texto) { error = nil }
    }

    private func vincular() {
        do {
            try FichasVinculadas.vincular(texto, a: modelo.idBackend, en: directorio)
            alVincular()
            cerrar()
        } catch {
            self.error = Self.mensaje(error)
        }
    }

    static func mensaje(_ error: any Error) -> String {
        switch error as? FichasVinculadas.ErrorVincular {
        case .noReconocido: TextosZona02a.t("descripcion.vincular.no-reconocido")
        case .versionPosterior: TextosZona02a.t("descripcion.vincular.version")
        case .escritura, nil: TextosZona02a.t("descripcion.vincular.escritura")
        }
    }
}
