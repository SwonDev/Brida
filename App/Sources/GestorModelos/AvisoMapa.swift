//
//  AvisoMapa.swift — cómo va lo último que se pidió en el mapa, junto a lo que se pulsó
//

import GestorModelosCore
import SwiftUI

struct AvisoMapa: Identifiable, Equatable {
    /// A qué fila corresponde. `modelo`: a ninguna, va junto a su nombre.
    enum Asunto: Hashable { case modelo, motor(String), mejora(String), actualizar, comprobar }
    enum Contenido: Equatable {
        /// En marcha: lo que está haciendo.
        case fase(String)
        case resultado(ResultadoAccionModelo)
        case nota(String)
        case fallo(String)
    }

    let asunto: Asunto
    let contenido: Contenido

    var id: Asunto { asunto }
    var enMarcha: Bool { if case .fase = contenido { true } else { false } }

    /// La fila que lo enseña: la que se pulsó o, si no, la primera que hace eso. `nil`: ninguna está a la vista.
    func fila(en filas: [RelacionGrafoConsulta], pulsada: String?) -> String? {
        let suyas = filas.filter { relacion in
            switch asunto {
            case .modelo: false
            case let .motor(motor): relacion.tipo == "motor_compatible" && relacion.nodo.id == "motor:\(motor)"
            case let .mejora(clase): relacion.tipo == "mejora" && relacion.nodo.datos?.clase == clase
            case .actualizar: PresentacionHechosModelo.accion(relacion) == .actualizar
            case .comprobar: PresentacionHechosModelo.accion(relacion) == .comprobar
            }
        }
        return (suyas.first { $0.id == pulsada } ?? suyas.first)?.id
    }
}

struct AvisoMapaVista: View {
    let aviso: AvisoMapa

    var body: some View {
        switch aviso.contenido {
        case let .fase(texto): linea(texto, Estilo.textoSecundario)
        case let .resultado(resultado): ResultadoAccionModeloVista(resultado: resultado, compacto: true)
        case let .nota(texto): linea(texto, Estilo.textoCuerpo)
        case let .fallo(texto): linea(texto, Estilo.estadoError)
        }
    }

    private func linea(_ texto: String, _ color: Color) -> some View {
        Text(texto).font(Estilo.descripcion).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: texto, initial: true) { _, nuevo in AccessibilityNotification.Announcement(nuevo).post() }
    }
}
