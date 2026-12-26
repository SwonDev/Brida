//
//  BarraModalidadSeccion.swift — filtro de modalidad con la barra compacta
//
//  Única forma de filtrar por modalidad en Descargas, Motores, Uso y Almacenamiento: la
//  barra contraíble `BarraFiltrosBrida` sin búsqueda de texto ni selector de vista
//  (esas secciones no las tienen). El estado plegado lo guarda la vista que la usa.
//

import GestorModelosCore
import SwiftUI

struct BarraModalidadSeccion: View {
    let seccion: String
    /// Recuentos por modalidad de lo cargado; `nil` cuando el backend filtra.
    let recuentos: [ModalidadBrida: Int]?
    let filtradas: Int
    let total: Int
    let singular: String
    let plural: String
    @Binding var seleccion: ModalidadBrida?
    @Binding var plegada: Bool

    private var opciones: [(valor: ModalidadBrida?, titulo: String, recuento: Int?)] {
        [(nil, TextosZona02d.t("x.filtro.todas"), nil)] + ModalidadBrida.allCases.map { modalidad in
            (modalidad, modalidad.titulo, recuentos?[modalidad] ?? 0)
        }
    }

    private var activos: [FiltroActivoBrida] {
        guard let elegida = seleccion else { return [] }
        return [FiltroActivoBrida(id: "modalidad", titulo: elegida.titulo) { seleccion = nil }]
    }

    private var recuentoTexto: String {
        return filtradas == total
            ? FormatoNumeros.plural(total, singular, plural)
            : TextosZona02d.t("x.recuento", "\(FormatoNumeros.entero(filtradas))", "\(FormatoNumeros.plural(total, singular, plural))")
    }

    var body: some View {
        BarraFiltrosBrida(
            consulta: .constant(""),
            seccion: seccion,
            activos: activos,
            vista: .constant(.lista),
            recuento: recuentoTexto,
            plegada: $plegada,
            mostrarBusqueda: false,
            mostrarVista: false,
            orden: { EmptyView() },
            filtros: {
                ForEach(Array(opciones.enumerated()), id: \.offset) { _, opcion in
                    FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.recuento,
                                      elegida: seleccion == opcion.valor) {
                        seleccion = opcion.valor
                    }
                }
            })
    }
}
