//
//  ControlesOrdenInventario.swift — orden, actualizaciones y selección del Inventario
//
//  A la vista va el orden y lo que pide atención: las actualizaciones cuando las hay y «Terminar» mientras se
//  seleccionan modelos. Lo demás es de «Más» (`accionesMas`). Con sitio, cada control lleva su palabra; cuando
//  la barra no la admite queda el icono, con el mismo nombre en la ayuda y en VoiceOver.
//

import SwiftUI

extension EnvironmentValues {
    /// La barra de filtros ofrece sitio para que sus controles de orden enseñen la palabra.
    @Entry var controlesRotulados = false
}

struct ControlesOrdenInventario: View {
    @Binding var criterio: CriterioOrden
    @Binding var ascendente: Bool
    @Binding var modoSeleccion: Bool
    let actualizacionesPendientes: Int
    let seleccionBloqueada: Bool
    let abrirActualizaciones: () -> Void
    @Environment(\.controlesRotulados) private var rotulados

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            MenuBrida(TextosZona02d.t("inventario.orden"),
                      opciones: CriterioOrden.allCases.map { ($0, $0.titulo) },
                      seleccion: $criterio, mostrarEtiqueta: rotulados)
                .tooltipBrida(TextosZona02d.t("inventario.ordenar-por"))
                .accessibilityLabel(TextosZona02d.t("explorador.orden", "\(criterio.titulo)"))
            if actualizacionesPendientes > 0 { botonActualizaciones }
            if modoSeleccion {
                Button { modoSeleccion = false } label: {
                    contenido(.casillaMarcada, "inventario.rotulo-terminar-seleccion")
                }
                .tooltipBrida(TextosZona02d.t("inventario.salir-seleccion"))
                .accessibilityLabel(TextosZona02d.t("inventario.salir-seleccion"))
                .disabled(seleccionBloqueada)
            }
        }
        .buttonStyle(.bridaSecundario)
    }

    /// Lo que no se usa a diario, para el menú «Más» de la barra.
    var accionesMas: [AccionMenuBrida] {
        var acciones = [
            AccionMenuBrida(titulo: TextosZona02d.t("inventario.orden-ascendente"), marcada: ascendente) { ascendente = true },
            AccionMenuBrida(titulo: TextosZona02d.t("inventario.orden-descendente"), marcada: !ascendente) { ascendente = false },
        ]
        if !modoSeleccion {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.seleccionar-varios"),
                                            habilitada: !seleccionBloqueada) { modoSeleccion = true })
        }
        if actualizacionesPendientes == 0 {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.actualizaciones-titulo"),
                                            accion: abrirActualizaciones))
        }
        return acciones
    }

    /// Entrada a la gestión de actualizaciones del Inventario.
    private var botonActualizaciones: some View {
        let pendientes = actualizacionesPendientes
        return Button(action: abrirActualizaciones) {
            HStack(spacing: Estilo.espacioMicro) {
                contenido(.desactualizado, "inventario.rotulo-actualizaciones")
                Text(pendientes, format: .number).font(Estilo.mono(11)).monospacedDigit()
            }
        }
        .tooltipBrida(TextosZona02d.cantidad(pendientes, uno: "inventario.revision-disponible-uno",
                                             varios: "inventario.revision-disponible-otros"))
        .accessibilityLabel(TextosZona02d.t("inventario.actualizaciones-disponibles", "\(pendientes)"))
    }

    private func contenido(_ icono: IconoBrida, _ clave: String) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(icono)
            if rotulados { Text(TextosZona02d.t(clave)) }
        }
    }
}
