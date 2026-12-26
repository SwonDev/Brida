//
//  OtrasVersionesRecomendado.swift — las otras precisiones de un modelo recomendado
//
//  Cada modelo ocupa una recomendación, con la versión que conviene a este Mac. Quien quiera otra la tiene aquí,
//  con lo que ocupa.
//

import GestorModelosCore
import SwiftUI

struct OtrasVersionesRecomendado: View {
    let versiones: [CandidatoRecomendacion]
    let descargar: (CandidatoRecomendacion) -> Void

    var body: some View {
        if !versiones.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02d.t("recomendados.otras-versiones"))
                ForEach(versiones) { version in
                    HStack(spacing: Estilo.espacioControl) {
                        Text(Self.precision(version)).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        Text(FormatoNumeros.bytes(version.bytes)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .monospacedDigit()
                        Button(TextosZona02a.t("ejecucion.descargar")) { descargar(version) }
                            .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                            .deshabilitadaPorCondicion(.descargar, ayuda: version.repo)
                            .accessibilityLabel("\(TextosZona02a.t("ejecucion.descargar")): \(NombreModelo.visible(version.repo).conInsignias)")
                    }
                    .tooltipBrida(version.repo)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Lo que la distingue: su precisión o, si el nombre no la dice, quién la publica.
    static func precision(_ version: CandidatoRecomendacion) -> String {
        let insignias = NombreModelo.insigniasDePrecision(NombreModelo.visible(version.repo).insignias)
        return insignias.first ?? version.cuantizacion ?? NombreModelo.organizacion(version.repo) ?? version.repo
    }
}
