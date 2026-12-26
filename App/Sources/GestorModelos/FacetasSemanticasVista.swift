//
//  FacetasSemanticasVista.swift — facetas visibles sobre los resultados de
//  `busqueda_semantica`
//
//  Cuatro grupos compactos (fabricante con logo, formato, arquitectura y
//  modalidad) con el recuento real del backend. Pulsar una opción fija esa
//  faceta y repite la búsqueda; las opciones de otros grupos se conservan.
//  A anchos estrechos los grupos pasan de una fila a dos sin ocultarse.
//

import GestorModelosCore
import SwiftUI

struct FacetasSemanticasVista: View {
    @Environment(AlmacenApp.self) private var almacen

    private var respuesta: RespuestaBusquedaSemantica? { almacen.busqueda.respuesta }
    private var recuentos: [String: [String: Int]] { respuesta?.recuentos ?? [:] }
    private var filtros: FiltrosFacetas { almacen.busqueda.filtros }
    private var interpretadas: FiltrosFacetas { respuesta?.facetasFiltros ?? FiltrosFacetas() }

    private var grupos: [String] {
        FacetasSemanticasVisibles.claves.filter { !(recuentos[$0] ?? [:]).isEmpty }
    }

    var body: some View {
        if !grupos.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                    ForEach(grupos, id: \.self) { grupo($0) }
                }
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(minimum: 150), spacing: Estilo.espacioGrupo),
                                   count: 2),
                    alignment: .leading,
                    spacing: Estilo.espacioGrupo
                ) {
                    ForEach(grupos, id: \.self) { grupo($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02a.t("facetas.etiqueta"))
        }
    }

    private func grupo(_ clave: String) -> some View {
        let opciones = FacetasSemanticasVisibles.opciones(
            recuentos: recuentos, filtros: filtros, interpretadas: interpretadas, clave: clave)
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(PresentacionFaceta.nombre(clave))
            FlujoBrida(espacio: Estilo.espacioMicro) {
                ForEach(opciones) { opcion($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func opcion(_ opcion: OpcionFacetaSemantica) -> some View {
        let texto = FacetasSemanticasVisibles.etiqueta(opcion.clave, opcion.valor)
        Button {
            Task { await almacen.fijarFaceta(opcion.clave, valor: opcion.valor) }
        } label: {
            HStack(spacing: Estilo.espacioMicro) {
                if opcion.clave == "fabricante" {
                    IconoModelo(id: FacetasSemanticasVisibles.idLogo(opcion.valor), tamano: 16)
                        .accessibilityHidden(true)
                }
                Text(opcion.clave == "fabricante" ? texto.capitalized : texto)
                    .font(Estilo.procedencia)
                    .foregroundStyle(opcion.seleccionada ? Estilo.texto : Estilo.textoCuerpo)
                    .lineLimit(1)
                Text(FormatoNumeros.entero(opcion.cuenta))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
            }
            .padding(.horizontal, Estilo.espacioControl)
            .frame(minHeight: Estilo.altoControl - 4)
            .background { CaraControl() }
            .overlay { if opcion.seleccionada { Estilo.forma(.control).strokeBorder(Estilo.texto, lineWidth: 2) } }
            .fixedSize()
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityLabel(
            TextosZona02a.t(
                "facetas.opcion.etiqueta",
                PresentacionFaceta.nombre(opcion.clave),
                texto,
                FormatoNumeros.plural(
                    opcion.cuenta,
                    TextosZona02a.t("facetas.modelo.uno"),
                    TextosZona02a.t("facetas.modelo.varios"))))
        .accessibilityValue(opcion.seleccionada ? TextosZona02a.t("facetas.seleccionado") : TextosZona02a.t("facetas.no-seleccionado"))
        .accessibilityAddTraits(opcion.seleccionada ? .isSelected : [])
    }
}
