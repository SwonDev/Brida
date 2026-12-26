//
//  AjustesFondo.swift — selector plano y ajuste «Fondo» (DESIGN.md)
//
//  `SelectorBrida` sustituye al Picker segmentado nativo: opciones en mono,
//  la elegida por inversión de texto y fondo, esquinas rectas.
//

import GestorModelosCore
import SwiftUI

/// Selector plano de una opción entre pocas.
///
/// La opción elegida lleva la marca del estilo (`MarcaElegida`), como
/// manda DESIGN.md. Al cambiar de opción, la marca se desplaza
/// entre opciones con el token «estándar» (0,20 s) mediante geometría
/// compartida; con Reducir movimiento el cambio es instantáneo. Cada
/// disposición (fila o rejilla) tiene su propio espacio de geometría, porque
/// `ViewThatFits` construye las dos a la vez para medirlas y un mismo id en
/// ambos rompería la interpolación.
struct SelectorBrida<Valor: Hashable>: View {
    let opciones: [(valor: Valor, titulo: String)]
    @Binding var seleccion: Valor
    let etiquetaAccesible: String
    var accesibilidad: AccesibilidadSelectorBrida? = nil
    @FocusState private var opcionEnfocada: Valor?
    /// Marco en pantalla del selector visual; coloca sus opciones accesibles.
    @State private var marcoSelector: CGRect = .zero
    /// Marco real de cada opción (fila o rejilla): es el que ve el puntero.
    @State private var marcosOpciones: [Int: CGRect] = [:]
    @Environment(\.selectorSecundario) private var secundario

    private var tituloSeleccionado: String {
        opciones.first(where: { $0.valor == seleccion })?.titulo ?? TextosZona02d.t("fondo.sin-elegir")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            FilaSelectorBrida(opciones: opciones, seleccion: $seleccion,
                              etiquetaAccesible: etiquetaAccesible, accesibilidad: accesibilidad,
                              foco: $opcionEnfocada,
                              moverFoco: moverFoco, alMedir: medir)
            RejillaSelectorBrida(opciones: opciones, seleccion: $seleccion,
                                 etiquetaAccesible: etiquetaAccesible, accesibilidad: accesibilidad,
                                 foco: $opcionEnfocada,
                                 moverFoco: moverFoco, alMedir: medir)
        }
        // El secundario se marca con una raya: sobre una cara redondeada, la raya se saldría por la esquina.
        .background { if !(secundario && CaraControl.sinBorde(Estilo.ficha.panel)) { CaraControl() } }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: opciones.count) { _, _ in marcosOpciones = [:] }
        .background {
            MedidorMarcoPantalla { marcoSelector = $0 }
                .allowsHitTesting(false)
        }
        // Las opciones son `Button` nativos con etiqueta, valor y estado. Su
        // representación AX propia es la que permite informar el foco de
        // teclado: una representación sustituida ocultaba el primer respondedor
        // y Tab caía en paradas que el sistema no anunciaba.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
        .accessibilityValue(tituloSeleccionado)
    }

    private func medir(_ indice: Int, _ rect: CGRect) {
        guard rect.width > 0, rect.height > 0, marcosOpciones[indice] != rect else { return }
        marcosOpciones[indice] = rect
    }

    private func moverFoco(desde indice: Int, paso: Int) {
        guard !opciones.isEmpty else { return }
        let siguiente = (indice + paso + opciones.count) % opciones.count
        opcionEnfocada = opciones[siguiente].valor
        seleccion = opciones[siguiente].valor
    }
}

struct AccesibilidadSelectorBrida {
    let valorSeleccionada: String
    let valorNoSeleccionada: String
    let pistaSeleccionada: String
    let pistaNoSeleccionada: String

    func valor(elegida: Bool) -> String {
        elegida ? valorSeleccionada : valorNoSeleccionada
    }

    func pista(elegida: Bool) -> String {
        elegida ? pistaSeleccionada : pistaNoSeleccionada
    }
}

/// Disposición en fila con el bloque invertido deslizándose.
private struct FilaSelectorBrida<Valor: Hashable>: View {
    let opciones: [(valor: Valor, titulo: String)]
    @Binding var seleccion: Valor
    let etiquetaAccesible: String
    let accesibilidad: AccesibilidadSelectorBrida?
    let foco: FocusState<Valor?>.Binding
    let moverFoco: (Int, Int) -> Void
    let alMedir: (Int, CGRect) -> Void
    @Namespace private var indicador
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(opciones.enumerated()), id: \.element.titulo) { indice, opcion in
                boton(indice, opcion)
                if indice < opciones.count - 1 {
                    // Entre opciones con relleno propio sobra la regla.
                    if !CaraControl.sinBorde(Estilo.ficha.panel) {
                        ReglaBrida(vertical: true, color: Estilo.lineaFuerte)
                            .frame(height: Estilo.altoControl)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: seleccion)
    }

    private func boton(_ indice: Int, _ opcion: (valor: Valor, titulo: String)) -> some View {
        OpcionSelectorBrida(
            indice: indice, opcion: opcion, seleccion: $seleccion, etiquetaAccesible: etiquetaAccesible,
            accesibilidad: accesibilidad,
            foco: foco, moverFoco: moverFoco, anchoFlexible: false,
            alMedir: { alMedir(indice, $0) },
            espacioIndicador: indicador, animarIndicador: !reducir
        )
    }
}

/// Disposición en rejilla de dos columnas con su propio indicador.
private struct RejillaSelectorBrida<Valor: Hashable>: View {
    let opciones: [(valor: Valor, titulo: String)]
    @Binding var seleccion: Valor
    let etiquetaAccesible: String
    let accesibilidad: AccesibilidadSelectorBrida?
    let foco: FocusState<Valor?>.Binding
    let moverFoco: (Int, Int) -> Void
    let alMedir: (Int, CGRect) -> Void
    @Namespace private var indicador
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        // `Grid` y no `LazyVGrid`: iguala el alto de la fila, y el bloque de la opción elegida lo llena aunque la otra tenga dos líneas.
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(stride(from: 0, to: opciones.count, by: 2)), id: \.self) { primera in
                GridRow {
                    ForEach(primera..<min(primera + 2, opciones.count), id: \.self) { indice in
                        OpcionSelectorBrida(
                            indice: indice, opcion: opciones[indice], seleccion: $seleccion, etiquetaAccesible: etiquetaAccesible,
                            accesibilidad: accesibilidad,
                            foco: foco, moverFoco: moverFoco, anchoFlexible: true,
                            alMedir: { alMedir(indice, $0) },
                            espacioIndicador: indicador, animarIndicador: !reducir
                        )
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: seleccion)
    }
}

/// Una opción del selector: etiqueta y, si está elegida, el bloque invertido
/// que viaja entre opciones con `matchedGeometryEffect`.
private struct OpcionSelectorBrida<Valor: Hashable>: View {
    let indice: Int
    let opcion: (valor: Valor, titulo: String)
    @Binding var seleccion: Valor
    let etiquetaAccesible: String
    let accesibilidad: AccesibilidadSelectorBrida?
    let foco: FocusState<Valor?>.Binding
    let moverFoco: (Int, Int) -> Void
    let anchoFlexible: Bool
    let alMedir: (CGRect) -> Void
    let espacioIndicador: Namespace.ID
    let animarIndicador: Bool

    @Environment(\.selectorSecundario) private var secundario
    @Environment(\.isEnabled) private var habilitado

    private var elegida: Bool { opcion.valor == seleccion }
    @ViewBuilder
    private var marca: some View {
        if secundario {
            Rectangle().fill(habilitado ? Estilo.texto : Estilo.textoDesactivado)
                .padding(.horizontal, CaraControl.sinBorde(Estilo.ficha.panel) ? 12 : 0)
        } else if !habilitado, solida {
            Estilo.forma(.control).fill(Estilo.textoDesactivado)
        } else {
            MarcaElegida()
        }
    }
    private var colorTexto: Color {
        if !habilitado { return elegida && !secundario && solida ? Estilo.fondo : Estilo.textoDesactivado }
        if secundario { return elegida ? Estilo.texto : Estilo.textoSecundario }
        return elegida ? Estilo.textoElegido() : Estilo.textoEnfasis
    }
    /// La marca del estilo es un bloque de color: desactivada, sigue siéndolo en gris.
    private var solida: Bool { Estilo.ficha.seleccion == .invertida || Estilo.ficha.seleccion == .bloque }

    var body: some View {
        Button {
            seleccion = opcion.valor
        } label: {
            Text(opcion.titulo)
                .font(Estilo.fuente(.boton))
                .foregroundStyle(colorTexto)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: anchoFlexible ? .infinity : nil, minHeight: Estilo.altoControl,
                       maxHeight: anchoFlexible ? .infinity : nil)
                .background(alignment: .bottom) {
                    if elegida {
                        marca
                            .frame(height: secundario ? 2 : nil)
                            .matchedGeometryEffect(id: "indicador", in: espacioIndicador,
                                                   isSource: animarIndicador)
                    }
                }
                .anilloFocoBrida(foco.wrappedValue == opcion.valor)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloOpcionSelector())
        .background {
            MedidorMarcoPantalla { alMedir($0) }
                .allowsHitTesting(false)
        }
        .focused(foco, equals: opcion.valor)
        .onKeyPress(.leftArrow) { moverFoco(indice, -1); return .handled }
        .onKeyPress(.rightArrow) { moverFoco(indice, 1); return .handled }
        .onKeyPress(.upArrow) { moverFoco(indice, -1); return .handled }
        .onKeyPress(.downArrow) { moverFoco(indice, 1); return .handled }
        .accessibilityLabel(TextosZona02d.t("voz.texto-2", "\(etiquetaAccesible)", "\(opcion.titulo)"))
        .accessibilityValue(accesibilidad?.valor(elegida: elegida)
                            ?? (elegida ? TextosZona02d.t("fondo.seleccionada") : TextosZona02d.t("fondo.no-seleccionada")))
        .accessibilityHint(accesibilidad?.pista(elegida: elegida)
                           ?? (elegida ? TextosZona02d.t("fondo.opcion-actual") : TextosZona02d.t("fondo.pulsa-para-seleccionar-esta-opcion")))
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}

/// Como `.plain`, pero sin atenuar la opción desactivada: su color lo ponen los tokens de `Estilo`.
private struct EstiloOpcionSelector: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Ajuste «Fondo: animado / estático / ninguno» y la mira. Qué dibujo es, se elige con el estilo.
struct AjustesFondoVista: View {
    @Bindable var preferencias: PreferenciasApp

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("fondo.fondo-y-mira"),
                   detalle: TextosZona02d.t("fondo.el-fondo-se-mueve-solo-mientras")) {
            FilaAjusteBrida(TextosZona02d.t("fondo.modo")) {
                SelectorBrida(
                    opciones: ModoFondo.allCases.map { ($0, $0.titulo) },
                    seleccion: $preferencias.fondo,
                    etiquetaAccesible: TextosZona02d.t("fondo.modo-del-fondo"))
            }
            FilaAjusteBrida(TextosZona02d.t("fondo.mira")) {
                SelectorBrida(
                    opciones: [(true, TextosZona02d.t("fondo.activada")), (false, TextosZona02d.t("fondo.desactivada"))],
                    seleccion: $preferencias.miraNavegacion,
                    etiquetaAccesible: TextosZona02d.t("fondo.mira-que-sigue-al-puntero-en"))
            }
            Text(TextosZona02d.t("fondo.la-mira-solo-aparece-en-la"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .etiquetasAjusteAlineadas()
        .anclaAjuste("fondo.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var fondo: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "fondo", titulo: TextosZona02d.t("fondo.fondo-y-mira"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "fondo.panel", control: TextosZona02d.t("fondo.fondo-y-mira"),
                    terminos: ["fondo", "animado", "estático", "estatico",
                               "mira", "marca", "puntero", "movimiento", "transparencia"]),
            ])
    }
}
