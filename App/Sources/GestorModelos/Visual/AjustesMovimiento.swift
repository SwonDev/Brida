//
//  AjustesMovimiento.swift — panel «Movimiento» de Ajustes
//
//  Una sola elección para toda la app y la barra de menús. Si macOS reduce el movimiento y Brida lo
//  sigue, se dice aquí y se ofrece lo contrario: quien ve la app quieta tiene que saber por qué.
//

import GestorModelosCore
import SwiftUI

extension AjusteMovimiento {
    var titulo: String {
        switch self {
        case .sistema: TextosZona02d.t("movimiento.sistema")
        case .completo: TextosZona02d.t("movimiento.completo")
        case .reducido: TextosZona02d.t("movimiento.reducido")
        }
    }

    /// Brida casi no se mueve y la causa está en macOS, no aquí.
    static func avisaDeMacOS(_ ajuste: AjusteMovimiento, sistemaReduce: Bool) -> Bool {
        ajuste == .sistema && sistemaReduce
    }
}

struct AjustesMovimientoVista: View {
    @Bindable var preferencias: PreferenciasApp
    /// Lo que pide macOS; las pruebas lo fijan.
    var sistemaReduce: Bool = MovimientoActivo.compartido.sistemaReduce

    private var avisa: Bool {
        AjusteMovimiento.avisaDeMacOS(preferencias.movimiento, sistemaReduce: sistemaReduce)
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("movimiento.titulo"), detalle: TextosZona02d.t("movimiento.detalle")) {
            FilaAjusteBrida(TextosZona02d.t("movimiento.cantidad")) {
                SelectorBrida(
                    opciones: AjusteMovimiento.allCases.map { ($0, $0.titulo) },
                    seleccion: $preferencias.movimiento,
                    etiquetaAccesible: TextosZona02d.t("movimiento.cantidad"))
            }
            if avisa {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02d.t("movimiento.macos-reduce"))
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextosZona02d.t("movimiento.usar-completo")) { preferencias.movimiento = .completo }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityHint(TextosZona02d.t("movimiento.usar-completo-pista"))
                }
            } else {
                Text(TextosZona02d.t("movimiento.pie"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .etiquetasAjusteAlineadas()
        .anclaAjuste("movimiento.panel")
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var movimiento: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "movimiento", titulo: TextosZona02d.t("movimiento.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "movimiento.panel", control: TextosZona02d.t("movimiento.cantidad"),
                    terminos: ["movimiento", "animaciones", "animación", "efectos", "transiciones", "reducir movimiento",
                               "accesibilidad", "mareo", "completo", "reducido", "aspecto",
                               "motion", "animations", "effects", "reduce motion", "动态", "动画", "减弱动态效果"]),
            ])
    }
}
