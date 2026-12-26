//
//  FilaDescargaHF.swift — fila de cuantización o archivo con su descarga
//
//  La misma fila sirve en Cuantizaciones y en Archivos: nombre, tamaño, encaje y
//  destino en una línea secundaria, y la acción a la derecha. Si ya está en el
//  inventario, la acción lleva al Inventario; si falta parte, ofrece completarla.
//

import GestorModelosCore
import SwiftUI

struct FilaDescargaHF: View {
    let titulo: String
    var ruta: String? = nil
    var detalle: String? = nil
    let estado: EstadoDescargaHF
    var esCarpeta = false
    /// Línea de procedencia (último commit en Archivos).
    var secundaria: String? = nil
    var descargar: (() -> Void)? = nil
    var verInventario: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(esCarpeta ? .inventario : .planificarDescarga)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                Text(verbatim: titulo)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .tooltipBrida(ruta ?? titulo)
                Spacer(minLength: Estilo.espacioControl)
                accion
            }
            if let secundaria {
                Text(verbatim: secundaria)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.leading, 20)
            }
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(detalleCompleto)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(detalleCompleto)
                Spacer(minLength: 0)
            }
            .padding(.leading, 20)
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiqueta)
    }

    @ViewBuilder
    private var accion: some View {
        switch estado {
        case .instalado:
            if let verInventario {
                Button(action: verInventario) {
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.inventario)
                        Text(TextosZona02a.t("hf.fila.en-inventario"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .tooltipBrida(TextosZona02a.t("hf.fila.abrir-inventario", titulo))
                .accessibilityLabel(TextosZona02a.t("hf.fila.ver-inventario", titulo))
            }
        case .parcial:
            if let descargar {
                Button(TextosZona02a.t("hf.fila.completar"), action: descargar)
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .tooltipBrida(TextosZona02a.t("hf.fila.completar.ayuda"))
                    .accessibilityLabel(TextosZona02a.t("hf.fila.completar.etiqueta", titulo))
            }
        case .descargar:
            if let descargar {
                Button(TextosZona02a.t("comun.descargar"), action: descargar)
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .tooltipBrida(TextosZona02a.t("hf.fila.descargar.ayuda"))
                    .accessibilityLabel(TextosZona02a.t("hf.fila.descargar.etiqueta", titulo))
            }
        }
    }

    private var detalleCompleto: String {
        let base = detalle ?? TextosZona02a.t("zona02a.filadescargahfswift.001")
        guard case let .parcial(presentes, total) = estado else { return base }
        return TextosZona02a.t("zona02a.filadescargahfswift.002", String(describing: (base)), String(describing: (presentes)), String(describing: (total)))
    }

    /// Texto para el etiquetado accesible. No anuncia «listo para descargar» si
    /// la fila no tiene acción (auxiliares, MLX, cuantización sin archivo);
    /// VoiceOver decía que se podía descargar donde no había botón.
    static func estadoTexto(_ estado: EstadoDescargaHF, hayDescarga: Bool) -> String {
        switch estado {
        case .descargar: return hayDescarga ? TextosZona02a.t("zona02a.filadescargahfswift.003") : TextosZona02a.t("zona02a.filadescargahfswift.004")
        case let .parcial(presentes, total): return TextosZona02a.t("zona02a.filadescargahfswift.005", String(describing: (presentes)), String(describing: (total)))
        case .instalado: return TextosZona02a.t("zona02a.filadescargahfswift.006")
        }
    }

    private var etiqueta: String {
        [titulo, detalle, Self.estadoTexto(estado, hayDescarga: descargar != nil)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
