//
//  InsigniaModalidad.swift — modalidad visible con icono pixel propio
//
//  La clave viene siempre del backend. Si no está o está vacía se dice
//  «Sin clasificar»; si es una clave futura se conserva su texto legible con
//  el icono genérico, sin absorberla en «Otro» ni deducirla del nombre.
//

import SwiftUI

/// Insignia neutra de modalidad: icono pixel y nombre, nunca solo color.
struct InsigniaModalidad: View {
    let clave: String?
    /// `true` para listas densas donde el nombre ya aparece en otra columna.
    var soloIcono = false
    /// Todas las modalidades del modelo cuando hay más de una («Texto · Imagen»); el icono sigue
    /// siendo el de `clave`, la principal.
    var completo: String?
    /// Renglones que puede ocupar donde el ancho es escaso; así se lee entera sin ensanchar a quien la lleva.
    var lineas = 1

    private var modalidad: ModalidadBrida? { ModalidadBrida.desdeClave(clave) }

    var texto: String {
        if let completo { return completo }
        guard let clave, !clave.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return PresentacionModalidad.sinClasificar
        }
        return PresentacionModalidad.titulo(clave)
    }

    /// Texto para una etiqueta accesible compuesta, sin prefijar.
    var textoAccesible: String { TextosZona02d.t("insignia-modalidad.modalidad", "\(texto)") }

    var body: some View {
        HStack(alignment: lineas > 1 ? .top : .center, spacing: Estilo.espacioMicro) {
            IconoPixel(modalidad?.icono ?? .modeloGenerico)
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            if !soloIcono {
                Text(texto)
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(lineas)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .tooltipBrida(texto == PresentacionModalidad.sinClasificar
            ? TextosZona02d.t("insignia-modalidad.el-servicio-local-no-declaro-la")
            : TextosZona02d.t("insignia-modalidad.modalidad-declarada-por-el-servicio-local"))
        .accessibilityLabel(TextosZona02d.t("insignia-modalidad.modalidad-2", "\(texto)"))
    }
}
