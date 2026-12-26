//
//  VistaAjustes+Iconos.swift — el selector de icono de la app: como el estilo o uno de la colección
//
//  El arte y los nombres salen del manifiesto de la colección (`IconosColeccion.swift`);
//  aquí solo se pinta la rejilla. El elegido lleva la marca del estilo (`MarcaElegida`)
//  y se cambia al momento en el Dock, con el fundido de `IconoDock`, y en el Finder (`IconoFinder`).
//

import AppKit
import GestorModelosCore
import SwiftUI

struct AjustesIconosColeccionVista: View {
    @Bindable var preferencias: PreferenciasApp
    var coleccion: ColeccionIconos = .compartida
    var finder: IconoFinder = .compartido
    @Environment(\.locale) private var locale

    /// Tamaño real del icono en la rejilla: el de un Dock grande, no una miniatura.
    nonisolated static let ladoIcono: CGFloat = 128

    var body: some View {
        PanelBrida(titulo: TextosEstilos.t("iconos.titulo", locale: locale),
                   detalle: TextosEstilos.t("iconos.detalle", locale: locale)) {
            if finder.rechazado {
                Text(TextosEstilos.t("iconos.finder-rechazado", locale: locale))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 220), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                comoElEstilo
                ForEach(coleccion.iconos) { icono in
                    let nombre = icono.nombre.texto(locale: locale)
                    let descripcion = icono.descripcion.texto(locale: locale)
                    TarjetaIcono(titulo: nombre, detalle: descripcion,
                                 etiquetaAccesible: TextosZona02c.t("tema.accesible-icono", nombre, locale: locale),
                                 ayudaAccesible: descripcion,
                                 elegida: !preferencias.iconoConEstilo && preferencias.iconoColeccion == icono.id) {
                        preferencias.elegirIconoDeColeccion(icono.id)
                    } dibujo: {
                        vistaPrevia(IconoDock.imagen(icono))
                    }
                }
            }
        }
        .anclaAjuste("icono.panel")
    }

    private var comoElEstilo: some View {
        TarjetaIcono(titulo: TextosEstilos.t("iconos.como-el-estilo", locale: locale),
                     detalle: TextosEstilos.t("iconos.como-el-estilo-detalle", locale: locale),
                     etiquetaAccesible: TextosEstilos.t("iconos.como-el-estilo", locale: locale),
                     ayudaAccesible: TextosEstilos.t("iconos.como-el-estilo-detalle", locale: locale),
                     elegida: preferencias.iconoConEstilo) {
            preferencias.usarIconoDelEstilo()
        } dibujo: {
            vistaPrevia(IconoDock.imagen(preferencias.aspecto.base))
        }
    }

    @ViewBuilder
    private func vistaPrevia(_ imagen: NSImage?) -> some View {
        if let imagen {
            Image(nsImage: imagen).resizable().interpolation(.high).scaledToFit()
                .frame(width: Self.ladoIcono, height: Self.ladoIcono)
                .accessibilityHidden(true)
        } else {
            RoundedRectangle(cornerRadius: Self.ladoIcono * 0.225, style: .continuous)
                .fill(Estilo.relleno)
                .frame(width: Self.ladoIcono, height: Self.ladoIcono)
                .accessibilityHidden(true)
        }
    }
}

/// Una tarjeta de la rejilla: el icono a tamaño real, su nombre y su descripción.
/// La elegida lleva `MarcaElegida`; el foco de teclado, el anillo coral del resto de la app.
private struct TarjetaIcono<Dibujo: View>: View {
    let titulo: String
    let detalle: String
    let etiquetaAccesible: String
    let ayudaAccesible: String
    let elegida: Bool
    let accion: () -> Void
    @ViewBuilder let dibujo: Dibujo
    @FocusState private var enfocada: Bool
    @State private var encima = false

    var body: some View {
        let tinta = Estilo.tinta(elegida: elegida)
        Button(action: accion) {
            VStack(spacing: 6) {
                dibujo
                    .padding(.bottom, 2)
                Text(titulo)
                    .font(Estilo.fuente(.boton))
                    .foregroundStyle(tinta.texto)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detalle)
                    .font(Estilo.ayuda)
                    .foregroundStyle(tinta.secundario)
                    .multilineTextAlignment(.center)
                    .lineLimit(3, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity)
            .background {
                if elegida {
                    MarcaElegida(pieza: .control)
                } else {
                    Estilo.forma(.control).fill(encima ? Estilo.rellenoHover : Color.clear)
                }
            }
            .overlay {
                Estilo.forma(.control).strokeBorder(
                    elegida ? Estilo.acento : (encima ? Estilo.bordeControl : Estilo.linea),
                    lineWidth: elegida ? Estilo.grosorFoco : Estilo.grosorLinea)
            }
            .anilloFocoBrida(enfocada, margen: -1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($enfocada)
        .focusEffectDisabled()
        .onHover { encima = $0 }
        .tooltipBrida(detalle.isEmpty ? titulo : detalle)
        .accessibilityLabel(etiquetaAccesible)
        .accessibilityHint(ayudaAccesible)
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}
