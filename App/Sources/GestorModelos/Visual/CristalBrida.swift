//
//  CristalBrida.swift — la ventana translúcida y el cromo de Liquid Glass
//
//  Detrás de todo va el material de macOS que deja ver el escritorio; encima, el fondo del estilo con la
//  opacidad que calcula `CristalTema`. El cristal de Apple se usa donde toca: barra lateral, barra superior,
//  menús, avisos y hojas. Las cajas con datos son contenido, no cristal: solo se aclaran.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Deja que la ventana enseñe lo que tiene detrás, solo mientras el estilo lleva cristal.
private struct VentanaTranslucida: NSViewRepresentable {
    let activa: Bool

    func makeNSView(context: Context) -> Vista { Vista() }

    func updateNSView(_ vista: Vista, context: Context) {
        vista.activa = activa
        vista.aplicar()
    }

    final class Vista: NSView {
        var activa = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            aplicar()
        }

        func aplicar() {
            guard let window, window.isOpaque == activa else { return }
            window.isOpaque = !activa
            window.backgroundColor = activa ? .clear : .windowBackgroundColor
            window.invalidateShadow()
        }
    }
}

/// Lo que hay detrás de todo en una ventana de Brida: el escritorio difuminado y, encima, el fondo del estilo.
struct RespaldoVentana<Fondo: View>: View {
    /// El fondo del estilo, con la opacidad que le toca. La aplica él: un lienzo de varias capas la necesita en
    /// el conjunto, y `.opacity` la repetiría en cada una.
    @ViewBuilder let fondo: (Double) -> Fondo
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let cristal = TemaActivo.compartido.colores
        let velo = (esquema == .dark ? cristal.cristalOscuro : cristal.cristalClaro).velo
        ZStack {
            if velo < 1 { MaterialDetras() }
            fondo(velo)
        }
        .background(VentanaTranslucida(activa: velo < 1))
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// La lista va sobre su propio plano: no necesita una regla que la abra.
    @Entry var sobrePlanoDeLectura = false
}

extension View {
    /// Fondo de una ventana sin dibujo animado: el papel del estilo, con el cristal que lleve. Los enlaces van en
    /// el acento, no en el azul de macOS.
    func respaldoVentana() -> some View {
        background { RespaldoVentana { Estilo.fondo.opacity($0) } }.tint(Estilo.acento)
    }

    /// Plano propio de una lista o de una tabla que no va dentro de una caja: nada que se lea va directamente sobre el
    /// dibujo del fondo. Mide lo mismo que las cajas de encima y de debajo, con su misma esquina y su mismo canto; el
    /// contenido entra por dentro. `sangria`: el margen lateral, menos en las listas cuyas filas ya traen el suyo.
    /// `ListaBrida` y `TablaBrida` lo ponen solas; dentro de una caja o de otro plano no hace nada.
    func planoDeLectura(sangria: CGFloat = Estilo.espacioTarjeta) -> some View {
        modifier(PlanoDeLectura(sangria: sangria))
    }

    /// Cromo de la ventana: cristal de Apple si el estilo lo lleva; si no, el color de la barra.
    func cromoBrida<Forma: InsettableShape>(en forma: Forma) -> some View { modifier(CromoCristal(forma: forma)) }
}

private struct PlanoDeLectura: ViewModifier {
    let sangria: CGFloat
    @Environment(\.dentroDeCaja) private var dentroDeCaja
    @Environment(\.sobrePlanoDeLectura) private var sobrePlano

    func body(content: Content) -> some View {
        if dentroDeCaja || sobrePlano {
            content
        } else {
            content
                .environment(\.sobrePlanoDeLectura, true)
                .padding(.vertical, Estilo.espacioGrupo)
                .padding(.horizontal, Estilo.margenLateralPlano(sangria))
                .planoBrida()
        }
    }
}

extension Estilo {
    /// Los estilos sin caja no tienen de qué separarse a los lados, tampoco en un plano.
    static func margenLateralPlano(_ sangria: CGFloat = espacioTarjeta) -> CGFloat { ficha.panel == .regla ? 0 : sangria }

    /// Lo que queda para las columnas de una tabla que va en su plano, si a la sección le dan `ancho`.
    static func anchoEnPlano(_ ancho: CGFloat) -> CGFloat { max(0, ancho - 2 * margenLateralPlano()) }
}

private struct CromoCristal<Forma: InsettableShape>: ViewModifier {
    let forma: Forma

    func body(content: Content) -> some View {
        if TemaActivo.compartido.cristal > 0 {
            content.glassEffect(.regular.tint(Estilo.barraFondo), in: forma)
        } else {
            content.background(Estilo.barraFondo, in: forma).overlay {
                // Sin el cristal de Apple, que trae su canto, la barra que flota lleva el de las cajas.
                if Estilo.ficha.panel == .cristal { CantoCristal(forma: forma).allowsHitTesting(false) }
            }
        }
    }
}

/// Fondo de un menú, una ayuda o un aviso, que viven en su propio panel sin ventana detrás.
struct FondoFlotante: View {
    var body: some View {
        let forma = Estilo.forma(.flotante)
        ZStack {
            if TemaActivo.compartido.cristal > 0 {
                MaterialDetras().clipShape(forma)
                forma.fill(Estilo.superficieOpaca.opacity(0.78))
            } else {
                forma.fill(Estilo.superficieOpaca)
            }
        }
    }
}
