//
//  FiltroModalidadCivitaiVista.swift — filtro de modalidad para la galería de
//  Civitai
//
//  Control de filtro y recuento de la zona fija del explorador de Civitai. La
//  modalidad no se filtra en local: viaja en la propia consulta al backend, que
//  la aplica con su tabla de `type` y `baseModel` y firma el cursor con ella,
//  así que la paginación conserva el filtro y el avance automático sigue
//  pidiendo páginas hasta encontrar resultados. Por eso aquí no hay recuento
//  por modalidad —solo se conoce lo que trajo la consulta— y el número visible
//  es el de resultados cargados.
//

import GestorModelosCore
import SwiftUI

/// Barra de filtro por modalidad con su recuento, para Civitai.
struct FiltroModalidadCivitaiVista: View {
    /// Resultados ya devueltos por la consulta con la modalidad elegida.
    let cargados: Int
    /// Fase de la búsqueda: sin una respuesta no hay recuento que decir.
    let fase: FaseExplorador
    @Binding var seleccion: ModalidadBrida?

    /// El recuento solo se dice cuando una búsqueda ha respondido. Antes, un «0 resultados»
    /// junto a «Busca un modelo» se lee como una búsqueda sin coincidencias.
    static func muestraRecuento(fase: FaseExplorador) -> Bool {
        switch fase {
        case .listo, .cargandoMas, .vacio: true
        case .inicial, .cargando, .requiereCuenta, .limite, .noDisponible, .error: false
        }
    }

    var body: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            FiltroModalidadBrida(recuentos: nil, total: cargados, seleccion: $seleccion)
            if Self.muestraRecuento(fase: fase) {
                // Con la altura de un control, el recuento queda centrado junto al menú.
                RecuentoFilasBrida(filtradas: cargados, total: cargados,
                                   singular: TextosZona02d.t("civitai.resultado-uno"),
                                   plural: TextosZona02d.t("civitai.resultado-otros"))
                    .frame(minHeight: Estilo.altoControl)
            }
        }
        .accessibilityLabel(TextosZona02d.t("civitai.filtro-de-modalidad-de-civitai"))
    }
}
