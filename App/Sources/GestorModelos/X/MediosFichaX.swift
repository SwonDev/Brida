//
//  MediosFichaX.swift — las imágenes de una publicación y su visor
//

import GestorModelosCore
import SwiftUI

/// Hasta cuatro en una fila. Cada una abre el visor; la de un vídeo lo dice y se ve en X, porque Brida no lo descarga.
struct MediosFichaX: View {
    let medios: [MedioX]
    let alVerEnX: () -> Void
    @State private var abierta: MedioX?

    static let alto: CGFloat = 160

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            ForEach(medios.prefix(4)) { medio in
                Button { abierta = medio } label: {
                    ImagenCivitai(url: medio.pequena, descripcion: TextosZona02e.t("x.miniatura"), compacta: true, seccion: "x")
                        .frame(maxWidth: medios.count == 1 ? 284 : .infinity).frame(height: Self.alto)
                        .clipShape(Estilo.forma(.control))
                        .overlay(alignment: .bottomLeading) {
                            // Sobre una imagen cualquiera, la insignia necesita su propio fondo opaco para poder leerse.
                            if medio.esVideo {
                                InsigniaBrida(TextosZona02e.t("x.contenido.video"), tono: .neutro)
                                    .background(Estilo.fondo, in: Estilo.forma(.control))
                                    .padding(Estilo.espacioControl)
                            }
                        }
                        .overlay {
                            if medio == medios.prefix(4).last, medios.count > 4 {
                                Text(verbatim: "+\(medios.count - 4)").font(Estilo.encabezado).foregroundStyle(Estilo.texto).monospacedDigit()
                                    .padding(.horizontal, Estilo.espacioGrupo).padding(.vertical, Estilo.espacioControl)
                                    .background(Estilo.fondo, in: Estilo.forma(.control))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(EtiquetaSinAtenuarBrida())
                .accessibilityLabel(TextosZona02e.t(medio.esVideo ? "x.medio.ver-video" : "x.medio.ver-imagen"))
            }
        }
        .hojaBrida(item: $abierta, titulo: TextosZona02e.t("x.medio.titulo"), anchoMaximo: 1_100) { medio in
            VisorMediosX(medios: medios, actual: medio, alVerEnX: alVerEnX)
        }
    }
}

struct VisorMediosX: View {
    let medios: [MedioX]
    @State var actual: MedioX
    let alVerEnX: () -> Void

    private var indice: Int { medios.firstIndex(of: actual) ?? 0 }

    var body: some View {
        VStack(spacing: Estilo.espacioGrupo) {
            ImagenCivitai(url: actual.grande, relleno: .fit, descripcion: TextosZona02e.t("x.miniatura"), seccion: "x")
                .id(actual.id)
                .frame(maxWidth: .infinity, minHeight: 320, idealHeight: 620)
            HStack(spacing: Estilo.espacioControl) {
                if medios.count > 1 {
                    Button(TextosZona02e.t("x.medio.anterior")) { mover(-1) }.disabled(indice == 0).keyboardShortcut(.leftArrow, modifiers: [])
                    Text(verbatim: "\(indice + 1) / \(medios.count)")
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                    Button(TextosZona02e.t("x.medio.siguiente")) { mover(1) }.disabled(indice == medios.count - 1).keyboardShortcut(.rightArrow, modifiers: [])
                }
                Spacer(minLength: 0)
                Button(TextosZona02e.t(actual.esVideo ? "x.medio.video-en-x" : "x.medio.en-x"), action: alVerEnX)
            }
            .buttonStyle(.bridaSecundario)
        }
    }

    private func mover(_ paso: Int) {
        let otro = indice + paso
        if medios.indices.contains(otro) { actual = medios[otro] }
    }
}
