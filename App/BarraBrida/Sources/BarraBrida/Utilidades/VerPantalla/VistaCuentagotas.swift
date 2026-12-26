//
//  VistaCuentagotas.swift — elegir color, ver sus formatos y los últimos guardados
//

import AppKit
import GestorModelosCore
import SwiftUI

struct MandoCuentagotas: View {
    let utilidad: UtilidadCuentagotas

    var body: some View {
        Button(TextosCuentagotas.t(utilidad.situacion == .eligiendo ? "color.eligiendo" : "color.mando")) {
            utilidad.empezarMuestreo()
        }
        .buttonStyle(EstiloBotonBarra(mini: true))
        .aroFocoBarra()
        .fixedSize()
        .disabled(utilidad.situacion != .lista)
        .help(TextosCuentagotas.t("color.elegir.ayuda"))
    }
}

struct VistaCuentagotas: View {
    let utilidad: UtilidadCuentagotas
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Con un color elegido, su muestra ya dice cómo está.
            if utilidad.elegido == nil || utilidad.fallo || utilidad.situacion == .eligiendo {
                HStack(spacing: 8) {
                    PuntoEstadoBarra(tono: utilidad.tono)
                    Text(utilidad.estado)
                        .font(DisenoBarra.lectura(13))
                        .foregroundStyle(utilidad.fallo ? DisenoBarra.error : DisenoBarra.texto)
                        .enteroBarra()
                    Spacer(minLength: 8)
                }
            }
            if let elegido = utilidad.elegido {
                muestra(elegido)
            }
            SelectorBarra(etiqueta: TextosCuentagotas.t("color.formato"),
                          opciones: FormatoColor.allCases.map { ($0, $0.titulo) },
                          elegido: utilidad.formato, mini: true) { utilidad.elegirFormato($0) }
            HStack(spacing: 6) {
                Button(TextosCuentagotas.t("color.elegir")) { utilidad.empezarMuestreo() }
                    .buttonStyle(EstiloBotonBarra(tipo: .primario, mini: true))
                    .aroFocoBarra()
                    .disabled(utilidad.situacion != .lista)
                    .help(TextosCuentagotas.t("color.elegir.ayuda"))
                Button(TextosCuentagotas.t("color.copiar")) { utilidad.copiarActual() }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .disabled(utilidad.elegido == nil || utilidad.situacion != .lista)
                    .help(TextosCuentagotas.t("color.copiar.ayuda"))
                Spacer(minLength: 4)
            }
            Text(TextosCuentagotas.t("color.ayuda"))
                .font(DisenoBarra.lectura(11))
                .foregroundStyle(DisenoBarra.textoSecundario)
                .enteroBarra()
            VStack(alignment: .leading, spacing: 6) {
                EtiquetaBarra(texto: TextosCuentagotas.t("color.recientes")).accessibilityAddTraits(.isHeader)
                if utilidad.historial.isEmpty {
                    Text(TextosCuentagotas.t("color.sin-colores"))
                        .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                    Text(TextosCuentagotas.t("color.sin-colores.ayuda"))
                        .font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                } else {
                    recientes
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: utilidad.situacion) { almacen?.alCambiar() }
        .onChange(of: utilidad.elegido) { almacen?.alCambiar() }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
        .onChange(of: utilidad.historial) { almacen?.alCambiar() }
        .onChange(of: utilidad.formato) { almacen?.alCambiar() }
    }

    private func muestra(_ color: ColorBarra) -> some View {
        HStack(spacing: 10) {
            DisenoBarra.forma(.control)
                .fill(colorDe(color))
                .frame(width: 44, height: 44)
                .overlay(DisenoBarra.forma(.control).strokeBorder(DisenoBarra.bordeControl, lineWidth: 1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(utilidad.formato.texto(color))
                    .font(DisenoBarra.mono(13))
                    .foregroundStyle(DisenoBarra.texto)
                    .enteroBarra()
                Text(pieMuestra)
                    .font(DisenoBarra.lectura(11))
                    .foregroundStyle(DisenoBarra.textoSecundario)
                    .enteroBarra()
            }
            Spacer(minLength: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosCuentagotas.t("color.muestra.actual", utilidad.formato.titulo, utilidad.formato.texto(color)))
        .accessibilityValue(pieMuestra)
    }

    private var pieMuestra: String {
        [utilidad.copiado ? "color.copiado" : "color.sin-copiar", utilidad.aproximado ? "color.aproximado" : nil]
            .compactMap { $0.map { TextosCuentagotas.t($0) } }.joined(separator: " ")
    }

    private var recientes: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 4, alignment: .leading), count: 12),
                  alignment: .leading, spacing: 4) {
            ForEach(utilidad.historial, id: \.self) { color in
                muestraBoton(color)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosCuentagotas.t("color.recientes"))
    }

    private func muestraBoton(_ color: ColorBarra) -> some View {
        let elegido = utilidad.elegido == color
        let hex = FormatoColor.hex.texto(color)
        return Button { utilidad.elegir(color) } label: {
            DisenoBarra.forma(.control)
                .fill(colorDe(color))
                .frame(width: 24, height: 24)
                .overlay(DisenoBarra.forma(.control).strokeBorder(elegido ? DisenoBarra.acento : DisenoBarra.bordeControl, lineWidth: elegido ? 2 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .aroFocoBarra()
        .help(hex)
        .accessibilityLabel(TextosCuentagotas.t("color.muestra", hex))
        .accessibilityValue(elegido ? TextosCuentagotas.t("color.muestra.elegida") : "")
        .accessibilityAddTraits(elegido ? .isSelected : [])
    }

    private func colorDe(_ color: ColorBarra) -> Color {
        Color(.sRGB, red: color.rojo, green: color.verde, blue: color.azul)
    }
}
