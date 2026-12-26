//
//  VistaAjustes+Tema.swift — filas de ajuste, icono del Dock y contenido
//
//  La galería de estilos está en `VistaAjustes+Estilos.swift`. El icono cambia
//  en el Dock al momento, sin relanzar y sin tocar el bundle.
//

import GestorModelosCore
import SwiftUI

/// Fila «etiqueta · control» que se apila cuando la columna no da para las dos.
///
/// La etiqueta en fila se mide por su ancho **intrínseco** (sin truncar): si el
/// par no cabe, `ViewThatFits` elige la variante apilada y allí la etiqueta
/// envuelve. Antes la etiqueta tenía un ancho fijo de 72 pt con una sola línea,
/// así que a tamaño de texto grande «Actualizar» se recortaba a «Actua…» en vez
/// de apilar la fila. `anchoEtiqueta` expone la medida real para poder probarla.
struct FilaAjusteBrida<Control: View>: View {
    let etiqueta: String
    /// Con un control de varias líneas, la etiqueta va con la primera.
    var alineacion: VerticalAlignment
    @ViewBuilder let control: Control
    @Environment(\.anchoEtiquetaAjuste) private var anchoColumna

    init(_ etiqueta: String, alineacion: VerticalAlignment = .center, @ViewBuilder control: () -> Control) {
        self.etiqueta = etiqueta
        self.alineacion = alineacion
        self.control = control()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: alineacion, spacing: Estilo.espacioGrupo) {
                // Sin `lineLimit`: con `fixedSize` horizontal la etiqueta ocupa su
                // ancho real y nunca se recorta; si no cabe, no se elige esta fila.
                EtiquetaBrida(etiqueta)
                    .fixedSize(horizontal: true, vertical: false)
                    .background {
                        GeometryReader { Color.clear.preference(key: AnchoEtiquetaAjuste.self, value: $0.size.width.rounded(.up)) }
                    }
                    .frame(minWidth: anchoColumna, alignment: .leading)
                control
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                // Sin `lineLimit`: apilada, la etiqueta envuelve en vez de recortarse.
                Text(Estilo.rotuloEtiqueta(etiqueta))
                    .font(Estilo.etiqueta)
                    .tracking(Estilo.seguimientoEtiqueta)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                control
            }
        }
    }

    /// Ancho real que ocupa un texto de etiqueta en mono, con el paso de
    /// tamaño vigente. Función pura (pruebas) para comprobar que la columna de
    /// etiqueta nunca queda por debajo de lo que mide el texto.
    static func anchoEtiqueta(_ texto: String, tamano: Estilo.TamanoTexto = Estilo.tamanoActual) -> CGFloat {
        let ancho = (Estilo.rotuloEtiqueta(texto) as NSString)
            .size(withAttributes: [.font: Estilo.nsFuente(.etiqueta, tamano: tamano),
                                   .kern: Estilo.seguimientoEtiqueta]).width
        return ancho.rounded(.up)
    }
}

/// El rótulo más ancho de un grupo de filas de ajuste.
private struct AnchoEtiquetaAjuste: PreferenceKey {
    static let defaultValue: CGFloat = Estilo.anchoEtiquetaCorta
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension EnvironmentValues {
    @Entry var anchoEtiquetaAjuste: CGFloat = Estilo.anchoEtiquetaCorta
}

extension View {
    /// Los controles de las filas de este grupo empiezan en la misma columna: la que pide su rótulo más largo.
    func etiquetasAjusteAlineadas() -> some View { modifier(EtiquetasAjusteAlineadas()) }
}

private struct EtiquetasAjusteAlineadas: ViewModifier {
    @State private var ancho = Estilo.anchoEtiquetaCorta

    func body(content: Content) -> some View {
        content
            .environment(\.anchoEtiquetaAjuste, ancho)
            .onPreferenceChange(AnchoEtiquetaAjuste.self) { ancho = $0 }
    }
}

/// «Contenido para adultos», sobre la preferencia de Civitai: viene apagado. Encendido, las muestras se ven como el
/// resto, sin aviso de edad; difuminarlas es opcional y solo cambia el píxel mostrado.
struct AjustesContenidoVista: View {
    @State private var civitai = PreferenciasCivitai.compartidas
    @State private var contenido = PreferenciasContenido.compartidas

    static func descripcion(adultos: Bool) -> String {
        guard adultos else { return TextosZona02c.t("tema.contenido-sin-adultos") }
        return TextosZona02c.t("tema.contenido-con-adultos")
    }

    static func descripcionDifuminado(_ activo: Bool) -> String {
        activo
            ? TextosZona02c.t("tema.difuminar-si")
            : TextosZona02c.t("tema.difuminar-no")
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("tema.contenido-titulo"),
                   detalle: Self.descripcion(adultos: civitai.contenidoAdultos)) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                InterruptorBrida(TextosZona02c.t("tema.contenido-adultos"), activo: $civitai.contenidoAdultos)
                // Sin contenido adulto no hay nada que difuminar.
                if civitai.contenidoAdultos {
                    ReglaBrida()
                    InterruptorBrida(TextosZona02c.t("tema.difuminar"), activo: $contenido.difuminar)
                    Text(Self.descripcionDifuminado(contenido.difuminar))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .anclaAjuste("contenido.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var icono: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "icono", titulo: TextosEstilos.t("iconos.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "icono.panel", control: TextosEstilos.t("iconos.control"),
                    terminos: ["icono", "iconos", "dock", "colección", "coleccion", "collection",
                               "aplicación", "aplicacion", "app"]),
            ])
    }

    static var contenido: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "contenido", titulo: TextosZona02c.t("tema.contenido-titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "contenido.panel", control: TextosZona02c.t("tema.contenido-control"),
                    terminos: ["contenido", "adultos", "adulto", "difuminar", "difuminado",
                               "civitai", "nsfw"]),
            ])
    }
}
