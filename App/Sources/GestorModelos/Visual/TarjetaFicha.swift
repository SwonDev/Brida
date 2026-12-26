//
//  TarjetaFicha.swift — con qué se construye una ficha: su cabecera y sus tarjetas
//
//  La cabecera es la misma en el panel y en la ventana, para lo que hay en este Mac y para lo que está fuera: logo, nombre,
//  cómo está y lo que se puede hacer, con lo principal primero. Debajo, tarjetas como las de Inicio. Una tarjeta sin nada
//  que decir no se dibuja: quien la llena decide si hay algo después de leer sus datos.
//

import GestorModelosCore
import SwiftUI

struct CabeceraFicha<Insignias: View, Resumen: View, Acciones: View>: View {
    let id: String
    let nombre: String
    /// El nombre completo, para cuando el visible lo abrevia.
    var completo: String?
    @ViewBuilder let insignias: Insignias
    @ViewBuilder let resumen: Resumen
    @ViewBuilder let acciones: Acciones
    @Environment(\.fichaEnVentana) private var enVentana

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                IconoModelo(id: id, tamano: enVentana ? 56 : 44, nombre: nombre)
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(nombre)
                        .font(enVentana ? Estilo.tituloVista : Estilo.encabezado).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(completo ?? nombre)
                        .seleccionBrida()
                        .accessibilityAddTraits(.isHeader)
                    FlujoBrida(espacio: Estilo.espacioControl) { insignias }
                    resumen
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            FlujoBrida(espacio: Estilo.espacioControl) { acciones }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Una tarjeta de la ficha. Si `contenido` no ocupa nada, no hay tarjeta.
struct TarjetaFicha<Accion: View, Contenido: View>: View {
    var titulo: String?
    @ViewBuilder let accion: Accion
    @ViewBuilder let contenido: Contenido

    var body: some View {
        DisposicionTarjeta(margen: Estilo.espacioTarjeta, lados: Estilo.ficha.panel == .regla ? 0 : Estilo.espacioTarjeta,
                           separacion: Estilo.espacioGrupo) {
            Color.clear.cajaBrida()
            Group {
                if let titulo {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(titulo).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: Estilo.espacioControl)
                        accion
                    }
                } else {
                    Color.clear.frame(height: 0)
                }
            }
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) { contenido }
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.dentroDeCaja, true)
                .environment(\.rotuloEnTarjeta, titulo != nil)
        }
        // Un botón que no diga otra cosa es de Brida, no del sistema.
        .buttonStyle(.bridaSecundario)
        .accessibilityElement(children: .contain)
    }
}

extension TarjetaFicha where Accion == EmptyView {
    init(titulo: String? = nil, @ViewBuilder contenido: () -> Contenido) {
        self.init(titulo: titulo, accion: { EmptyView() }, contenido: contenido)
    }
}

/// La caja, el título y lo de dentro. Sin nada dentro, cero de alto.
struct DisposicionTarjeta: Layout {
    let margen: CGFloat
    let lados: CGFloat
    let separacion: CGFloat

    private func altos(_ ancho: CGFloat, _ piezas: Subviews) -> (titulo: CGFloat, contenido: CGFloat) {
        let dentro = ProposedViewSize(width: max(0, ancho - lados * 2), height: nil)
        return (piezas[1].sizeThatFits(dentro).height, piezas[2].sizeThatFits(dentro).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ancho = proposal.width ?? 460
        let (titulo, contenido) = altos(ancho, subviews)
        guard contenido > 0.5 else { return CGSize(width: ancho, height: 0) }
        return CGSize(width: ancho, height: margen * 2 + titulo + (titulo > 0 ? separacion : 0) + contenido)
    }

    func placeSubviews(in marco: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (titulo, contenido) = altos(marco.width, subviews)
        guard contenido > 0.5 else {
            // Fuera de la vista, y sin tamaño: que no se vea un título suelto ni una caja plana.
            for pieza in subviews { pieza.place(at: CGPoint(x: -20_000, y: 0), proposal: ProposedViewSize(width: marco.width, height: 0)) }
            return
        }
        let ancho = max(0, marco.width - lados * 2)
        subviews[0].place(at: marco.origin, proposal: ProposedViewSize(marco.size))
        subviews[1].place(at: CGPoint(x: marco.minX + lados, y: marco.minY + margen),
                          proposal: ProposedViewSize(width: ancho, height: titulo))
        subviews[2].place(at: CGPoint(x: marco.minX + lados, y: marco.minY + margen + titulo + (titulo > 0 ? separacion : 0)),
                          proposal: ProposedViewSize(width: ancho, height: contenido))
    }
}

extension EnvironmentValues {
    /// La tarjeta ya lleva el título: el bloque de dentro no lo repite.
    @Entry var rotuloEnTarjeta = false
}

/// El título de un bloque que puede ir en una tarjeta o suelto.
struct RotuloDeBloque: View {
    let texto: String
    @Environment(\.rotuloEnTarjeta) private var enTarjeta

    init(_ texto: String) { self.texto = texto }

    var body: some View {
        if !enTarjeta {
            Text(texto).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
        }
    }
}
