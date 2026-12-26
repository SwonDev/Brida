//
//  VistaVentanas.swift — cada sitio se elige por su dibujo
//

import GestorModelosCore
import SwiftUI

struct MandoVentanas: View {
    let utilidad: UtilidadVentanas

    var body: some View {
        Button(SitioVentana.maximizar.nombre) { utilidad.usar(.maximizar) }
            .buttonStyle(EstiloBotonBarra(mini: true))
            .aroFocoBarra()
            .fixedSize()
    }
}

struct VistaVentanas: View {
    let utilidad: UtilidadVentanas
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if utilidad.enAtajos, let almacen { atajos(almacen) } else { sitios }
            if !utilidad.enAtajos {
                HStack(spacing: 8) {
                    if let nota = utilidad.nota { TextoFalloBarra(texto: nota) }
                    Spacer(minLength: 0)
                    Button(TextosVentanas.t("ventanas.atajos")) { utilidad.enAtajos = true }
                        .buttonStyle(EstiloBotonBarra(mini: true))
                        .aroFocoBarra()
                        .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .onChange(of: utilidad.enAtajos) { almacen?.alCambiar() }
    }

    private var sitios: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(TextosVentanas.t("ventanas.ayuda"))
                .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            // Una fila por clase: con una sola pantalla la primera lleva tres, y las mitades y los cuartos siguen en su sitio.
            VStack(spacing: 8) {
                ForEach(SitioVentana.Clase.allCases, id: \.self) { clase in
                    HStack(spacing: 8) {
                        ForEach(utilidad.sitios.filter { $0.clase == clase }, id: \.self) { sitio in
                            BotonSitioVentana(sitio: sitio, atajo: almacen?.ajustes.atajo(ClaveAtajo(.ventanas, sitio.rawValue))?.texto) { utilidad.usar(sitio) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func atajos(_ almacen: AlmacenUtilidades) -> some View {
        ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen.alCambiar() }) {
            ForEach(utilidad.sitios, id: \.self) { sitio in
                HStack(spacing: 6) {
                    DibujoSitioVentana(sitio: sitio, color: DisenoBarra.texto).frame(width: 24, height: 16).padding(.trailing, 4)
                    Text(sitio.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                    if almacen.grabandoAtajo != ClaveAtajo(.ventanas, sitio.rawValue) { Spacer(minLength: 4) }
                    BotonAtajoBarra(almacen: almacen, clave: ClaveAtajo(.ventanas, sitio.rawValue), corto: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .overlay(alignment: .top) { ReglaBarra() }
            }
        }
    }
}

private struct BotonSitioVentana: View {
    let sitio: SitioVentana
    let atajo: String?
    let accion: () -> Void
    @State private var encima = false

    var body: some View {
        Button(action: accion) {
            VStack(spacing: 5) {
                DibujoSitioVentana(sitio: sitio, color: DisenoBarra.texto).frame(width: 42, height: 28)
                // «Arriba izquierda» toca los bordes en una línea: los cuatro cuartos van siempre en dos.
                Text(sitio.clase == .cuarto ? sitio.nombre.replacing(" ", with: "\n", maxReplacements: 1) : sitio.nombre)
                    .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.texto)
                    .multilineTextAlignment(.center).enteroBarra()
                Text(atajo ?? " ").font(DisenoBarra.mono(11)).foregroundStyle(DisenoBarra.textoSecundario)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(encima ? DisenoBarra.rellenoHover : .clear, in: DisenoBarra.forma(.control))
            .overlay(DisenoBarra.forma(.control).strokeBorder(DisenoBarra.bordeControl, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .aroFocoBarra()
        .onHover { encima = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sitio.nombre)
        .accessibilityHint(atajo ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, accion)
    }
}

/// La pantalla y, dentro, dónde quedará la ventana.
struct DibujoSitioVentana: View {
    let sitio: SitioVentana
    let color: Color

    var body: some View {
        GeometryReader { geometria in
            let hueco = CGRect(origin: .zero, size: geometria.size).insetBy(dx: 3, dy: 3)
            Rectangle().strokeBorder(color, lineWidth: 1)
            if let ventana = Self.ventana(sitio) {
                Rectangle().fill(color)
                    .frame(width: ventana.width * hueco.width, height: ventana.height * hueco.height)
                    .offset(x: hueco.minX + ventana.minX * hueco.width, y: hueco.minY + ventana.minY * hueco.height)
            } else {
                VistaIconoBarra(icono: sitio == .volver ? .deshacer : .otraPantalla, lado: min(geometria.size.height - 4, 16), color: color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private static func ventana(_ sitio: SitioVentana) -> CGRect? {
        sitio == .centro ? CGRect(x: 0.2, y: 0.18, width: 0.6, height: 0.64) : sitio.parte
    }
}
