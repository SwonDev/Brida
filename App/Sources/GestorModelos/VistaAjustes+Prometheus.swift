//
//  VistaAjustes+Prometheus.swift — exportación a archivo, nunca HTTP
//
//  La interfaz solo ofrece `prometheus archivo on|off`. El estado devuelto
//  dice si HTTP está activo, pero no existe control para activarlo ni se
//  abre puerto desde la app.
//

import GestorModelosCore
import SwiftUI

struct PrometheusAjustesVista: View {
    @Environment(AlmacenApp.self) private var almacen
    let preferencias: PreferenciasApp

    private var estado: RespuestaPrometheus? { almacen.prometheus.valor }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("prometheus.titulo"),
                   detalle: TextosZona02c.t("prometheus.detalle")) {
            HStack(spacing: Estilo.espacioGrupo) {
                InterruptorBrida(TextosZona02c.t("prometheus.escribir-archivo"), activo: Binding(
                    get: { estado?.archivo ?? false },
                    set: { valor in
                        Task { await almacen.activarPrometheusArchivo(valor) }
                    }
                ))
                .disabled(estado == nil)
                .accessibilityLabel(TextosZona02c.t("prometheus.escribir-accesible"))
                Spacer(minLength: 0)
            }
            ReglaBrida()
            FilaClaveValor(TextosZona02c.t("prometheus.acceso-http"), httpTexto, anchoClave: 120)
            if let ruta = estado?.ruta, estado?.archivo == true {
                FilaClaveValor(TextosZona02c.t("prometheus.archivo"), ruta.abreviandoCarpetaPersonal, anchoClave: 120)
                    .seleccionBrida()
            }
            if let detalle = almacen.prometheus.detalle {
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case let .error(mensaje) = almacen.prometheus.fase {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .anclaAjuste("prometheus.panel")
    }

    private var httpTexto: String {
        guard let http = estado?.http else { return TextosZona02c.t("comun.sin-dato") }
        return http ? TextosZona02c.t("prometheus.activo") : TextosZona02c.t("prometheus.desactivado")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var prometheus: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "prometheus", titulo: TextosZona02c.t("prometheus.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "prometheus.panel", control: TextosZona02c.t("prometheus.control"),
                    terminos: ["prometheus", "métricas", "metricas", "archivo", "monitorización",
                               "monitorizacion"]),
            ])
    }
}
