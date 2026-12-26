//
//  VistaArchivosYCard.swift — variantes y model card saneado
//

import GestorModelosCore
import SwiftUI

struct VistaArchivos: View {
    let item: ItemCatalogo

    var body: some View {
        DesplegableBrida(TextosZona02c.t("archivos.desplegable", String(item.archivos.count))) {
            VStack(alignment: .leading, spacing: 0) {
                ReglaBrida()
                ForEach(item.archivos, id: \.nombre) { archivo in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(archivo.nombre)
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([archivo.formato ?? TextosZona02c.t("archivos.sin-formato"), PresentacionCatalogo.tamano(archivo.bytes),
                              archivo.principal == true ? TextosZona02c.t("archivos.principal") : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .monospacedDigit()
                        if archivo.pickleScan != nil || archivo.virusScan != nil {
                            Text(TextosZona02c.t("archivos.escaneo-seguridad", archivo.pickleScan ?? TextosZona02c.t("comun.sin-dato"), archivo.virusScan ?? TextosZona02c.t("comun.sin-dato")))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, Estilo.espacioControl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    ReglaBrida()
                }
                Text(TextosZona02c.t("archivos.cabe-explicacion", PresentacionCatalogo.cabe(item.cabeAhora)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Estilo.espacioControl)
            }
            .padding(.top, Estilo.espacioControl)
        }
        .accessibilityLabel(TextosZona02c.t("archivos.accesible"))
    }
}

struct VistaCard: View {
    let markdown: String?

    private var lineas: [LineaCard] { MarkdownSaneado.lineas(markdown) }

    var body: some View {
        DesplegableBrida(TextosZona02c.t("archivos.model-card")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if lineas.isEmpty {
                    Text(TextosZona02c.t("archivos.sin-ficha"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                } else {
                    LectorMarkdownBrida(lineas: lineas)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Estilo.espacioControl)
        }
        .accessibilityLabel(TextosZona02c.t("archivos.model-card-saneado"))
    }
}
