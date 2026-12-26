//
//  MejoraDeVersionVista.swift — en la ficha de un modelo, la versión que le iría mejor a este Mac
//

import GestorModelosCore
import SwiftUI

struct MejoraDeVersionVista: View {
    let fila: FilaModelo
    /// Abre el plan de descarga de un repositorio.
    let descargar: (String) -> Void
    @Environment(AlmacenApp.self) private var app
    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?

    private var mejora: MejoraDeVersion? {
        let cache = app.recomendados.cache.valor
        return MejoraDeVersion.mejor(
            para: fila, bytes: gestion?.modelo(fila.id)?.bytesTotal.map(Int.init), techoGib: cache?.topeParaModelosGib,
            entre: cache?.versionesDeLoInstalado ?? [], contexto: app.recomendados.contexto)
    }

    var body: some View {
        if let mejora {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02d.t("mejora-version.titulo")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.frase(mejora)).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02d.t("mejora-version.ver")) { descargar(mejora.candidato.repo) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel("\(TextosZona02d.t("mejora-version.ver")): \(mejora.candidato.repo)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Qué versión es, por qué va mejor y lo que hay que bajar.
    static func frase(_ mejora: MejoraDeVersion) -> String {
        let candidato = mejora.candidato
        let version = [NombreModelo.visible(candidato.repo).nombre, candidato.cuantizacion].compactMap(\.self).joined(separator: " · ")
        let porque = switch mejora.motivo {
        case .cabe: TextosZona02d.t("mejora-version.cabe", version)
        case .veImagenes: TextosZona02d.t("mejora-version.imagenes", version)
        case .masRapida(let veces): TextosZona02d.t("mejora-version.rapida", version, FormatoNumeros.decimal(veces, fraccion: 0...1))
        }
        return FormatoNumeros.unirFrases([porque, TextosZona02d.t("mejora-version.ocupa", FormatoNumeros.bytes(candidato.bytes))])
    }
}
