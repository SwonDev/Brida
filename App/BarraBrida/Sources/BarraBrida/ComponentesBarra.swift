//
//  ComponentesBarra.swift — el vocabulario visual del panel
//
//  Rectángulos, reglas de 1 pt y una sola gramática de estado. Todo control
//  mide 24 pt o más, lleva nombre accesible y dibuja su foco con el estilo.
//

import GestorModelosCore
import AppKit
import SwiftUI

extension View {
    /// Un texto del panel se lee entero: si no cabe en su línea, baja a otra. Nunca acaba en puntos suspensivos.
    func enteroBarra() -> some View { fixedSize(horizontal: false, vertical: true) }
}

struct EtiquetaBarra: View {
    let texto: String
    var color: Color = DisenoBarra.textoSecundario

    var body: some View {
        // Como en la app: las letras técnicas rotulan en mayúsculas; las demás, como una frase.
        Text(AspectoBarra.compartido.ficha.letra.etiquetasEnMayusculas ? texto.uppercased() : texto)
            .font(DisenoBarra.lectura(11))
            .tracking(0.4)
            .foregroundStyle(color)
            .enteroBarra()
    }
}

struct ReglaBarra: View {
    var color: Color = DisenoBarra.linea
    var body: some View {
        Rectangle().fill(color).frame(height: 1)
    }
}

struct InsigniaBarra: View {
    enum Tono { case activo, enMarcha, aviso, neutro }

    let texto: String
    var tono: Tono = .neutro

    private var forma: SenalDeEstado.Forma {
        switch tono {
        case .activo: .bien
        case .enMarcha: .enMarcha
        case .aviso: .mal
        case .neutro: .sinSaber
        }
    }

    private var color: Color {
        switch tono {
        case .activo: return DisenoBarra.activo
        case .enMarcha: return DisenoBarra.enMarcha
        case .aviso: return DisenoBarra.trabajando
        case .neutro: return DisenoBarra.textoSecundario
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            SenalDeEstado(forma, color: color, lado: 6)
            Text(texto)
                .font(DisenoBarra.lectura(11))
                // El acento de algunos estilos no llega a leerse como letra: lo lleva el punto.
                .foregroundStyle(tono == .enMarcha ? DisenoBarra.texto : color)
                .enteroBarra()
        }
        .padding(.horizontal, 7)
        .frame(minHeight: DisenoBarra.escalado(20))
        .overlay(DisenoBarra.forma(.insignia).strokeBorder(color.opacity(0.55), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(texto)
    }
}

struct BarraCapacidad: View {
    let fraccion: Double
    var tinte: Color = DisenoBarra.acento
    var etiqueta: String? = nil
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        GeometryReader { geometria in
            ZStack(alignment: .leading) {
                DisenoBarra.forma(.medidor).fill(tinte.opacity(0.14))
                DisenoBarra.forma(.medidor).fill(tinte)
                    .frame(width: max(0, min(1, fraccion)) * geometria.size.width)
                    .animation(MovimientoBarra.animacion(TiemposMovimiento.estandar, reducir: reducir), value: fraccion)
            }
        }
        .frame(height: 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etiqueta ?? TextosZona02e.t("barra.componente.progreso"))
        .accessibilityValue(FormatoBarra.porcentaje(fraccion))
    }
}

/// Las duraciones y la curva de la app, también en la barra.
enum MovimientoBarra {
    static func animacion(_ segundos: Double, reducir: Bool) -> Animation? {
        reducir ? nil : CaracterMovimiento.sereno.animacion(segundos)
    }
}

/// Una cifra que cambia rueda hasta la nueva.
struct CifraVivaBarra: ViewModifier {
    let valor: String
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .contentTransition(reducir ? .identity : .numericText())
            .animation(MovimientoBarra.animacion(TiemposMovimiento.estandar, reducir: reducir), value: valor)
    }
}

struct EstiloBotonBarra: ButtonStyle {
    enum Tipo { case primario, secundario, peligro }
    var tipo: Tipo = .secundario
    var mini = false
    var expande = false

    func makeBody(configuration: Configuration) -> some View {
        CuerpoBotonBarra(configuracion: configuration, tipo: tipo, mini: mini, expande: expande)
    }
}

private struct CuerpoBotonBarra: View {
    let configuracion: ButtonStyleConfiguration
    let tipo: EstiloBotonBarra.Tipo
    let mini: Bool
    let expande: Bool
    @Environment(\.isEnabled) private var activo
    @State private var encima = false
    @Environment(\.reducirMovimientoBrida) private var reducir
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles

    /// Como en la app: en los estilos de cristal y de volumen, un botón es su relleno.
    private var sinBorde: Bool { AspectoBarra.compartido.ficha.panel.controlesSinBorde && !bordesVisibles }
    private var alto: CGFloat { DisenoBarra.escalado(mini ? 24 : 28) }
    private var colorTexto: Color {
        guard activo else { return DisenoBarra.textoSecundario }
        switch tipo {
        case .primario: return DisenoBarra.textoSobreAcento
        case .peligro: return DisenoBarra.error
        case .secundario: return DisenoBarra.texto
        }
    }

    var body: some View {
        configuracion.label
            .font(DisenoBarra.lectura(mini ? 11 : 12))
            .foregroundStyle(colorTexto)
            .padding(.horizontal, mini ? 8 : 10)
            .frame(minHeight: alto)
            .frame(maxWidth: expande ? .infinity : nil, alignment: expande ? .leading : .center)
            .background(fondo, in: DisenoBarra.forma(.control))
            .overlay(DisenoBarra.forma(.control).strokeBorder(borde, lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { encima = $0 }
            .opacity(configuracion.isPressed && tipo == .primario ? 0.86 : 1)
            .scaleEffect(configuracion.isPressed && activo && !reducir ? CaracterMovimiento.sereno.escalaPulsacion : 1)
            .animation(MovimientoBarra.animacion(configuracion.isPressed ? TiemposMovimiento.rapido : TiemposMovimiento.estandar,
                                                 reducir: reducir), value: configuracion.isPressed)
            .accessibilityElement(children: .combine)
    }

    private var borde: Color {
        if sinBorde { return .clear }
        guard activo else { return DisenoBarra.bordeControl }
        switch tipo {
        case .primario: return DisenoBarra.acento
        default: return DisenoBarra.bordeControl
        }
    }

    private var fondo: Color {
        guard activo else { return DisenoBarra.relleno }
        switch tipo {
        case .primario: return DisenoBarra.acento
        case .peligro, .secundario:
            if sinBorde { return DisenoBarra.texto.opacity(encima ? 0.095 : 0.06) }
            return encima ? DisenoBarra.rellenoHover : .clear
        }
    }
}

/// El aro de foco del estilo, con la forma del control y su acento. El de macOS es azul y, en un botón sin fondo, se
/// ciñe al dibujo del icono: parecía un emoji. Con «Mostrar bordes» o «Aumentar contraste», el borde se ve siempre.
private struct AroFocoBarra: ViewModifier {
    let margen: CGFloat
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles
    @FocusState private var enfocado: Bool

    func body(content: Content) -> some View {
        content
            .focused($enfocado)
            .focusEffectDisabled()
            .overlay {
                if enfocado {
                    DisenoBarra.forma(.control).strokeBorder(DisenoBarra.acento, lineWidth: 2)
                        .padding(margen)
                        .allowsHitTesting(false)
                } else if bordesVisibles {
                    DisenoBarra.forma(.control).strokeBorder(DisenoBarra.bordeControl, lineWidth: 1)
                        .padding(margen)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// `margen`: lo que el aro entra (positivo) o sale (negativo) del botón.
    func aroFocoBarra(margen: CGFloat = 0) -> some View { modifier(AroFocoBarra(margen: margen)) }
}

struct ChevronBarra: View {
    let abierto: Bool
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        VistaIconoBarra(icono: .chevronDerecha, lado: 11, color: DisenoBarra.icono)
            .rotationEffect(.degrees(abierto ? 90 : 0))
            .animation(MovimientoBarra.animacion(TiemposMovimiento.rapido, reducir: reducir), value: abierto)
    }
}

/// El punto de estado: la única señal coloreada, siempre acompañada de texto o cifra.
struct PuntoEstadoBarra: View {
    let tono: TonoEstadoBarra
    var lado: CGFloat = 7

    private var forma: SenalDeEstado.Forma {
        switch tono {
        case .activo: .bien
        case .trabajando: .enMarcha
        case .error: .mal
        case .desconocido: .sinSaber
        }
    }

    var body: some View {
        SenalDeEstado(forma, color: DisenoBarra.estadoColor(tono), lado: lado)
    }
}

/// Cifra, barra y etiqueta juntas: la barra nunca aparece separada de su cifra.
struct MedidorBarra: View {
    let cifra: String
    let fraccion: Double
    var etiqueta: String
    var tinte: Color = DisenoBarra.acento

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(cifra)
                    .font(DisenoBarra.mono(13))
                    .foregroundStyle(DisenoBarra.texto)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Text(etiqueta)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .enteroBarra()
            }
            BarraCapacidad(fraccion: fraccion, tinte: tinte, etiqueta: etiqueta)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etiqueta)
        .accessibilityValue(TextosZona02e.t("barra.seccion.progreso-accesible", cifra, FormatoBarra.porcentaje(fraccion)))
    }
}

/// Sección plegable: cabecera con resumen siempre visible, chevron y teclado.
struct SeccionPlegableBarra<Contenido: View>: View {
    let titulo: String
    let resumen: String
    let abierto: Bool
    /// `true` si se pulsó con Opción: vale para todas las secciones.
    let accion: (Bool) -> Void
    @ViewBuilder let contenido: () -> Contenido

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { accion(NSEvent.modifierFlags.contains(.option)) } label: {
                HStack(spacing: 8) {
                    EtiquetaBarra(texto: titulo).layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(resumen)
                        .font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario)
                        .multilineTextAlignment(.trailing)
                        .enteroBarra()
                    ChevronBarra(abierto: abierto)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra(margen: 4)
            .accessibilityLabel(resumen.isEmpty ? titulo : "\(titulo), \(resumen)")
            .accessibilityValue(abierto ? TextosZona02e.t("barra.seccion.desplegado") : TextosZona02e.t("barra.seccion.plegado"))
            .accessibilityHint(TextosZona02e.t("barra.seccion.hint-detalle", abierto ? TextosZona02e.t("barra.seccion.plegar") : TextosZona02e.t("barra.seccion.desplegar"), titulo))
            if abierto {
                VStack(alignment: .leading, spacing: 0) { contenido() }
                    .padding(.bottom, 8)
            }
        }
        .overlay(alignment: .top) { ReglaBarra() }
    }
}
