//
//  EstadoTermicoEfectos.swift — estado térmico cualitativo del sistema
//
//  No es un termómetro: no muestra grados, no estima temperatura y no
//  toca SMC ni IOKit. Lee `ProcessInfo.thermalState` al crear el observador
//  y solo se actualiza con `thermalStateDidChangeNotification`.
//

import Foundation
import SwiftUI

enum EstadoTermicoEfectos: String, CaseIterable, Sendable, Equatable {
    case nominal, fair, serious, critical, sinDato

    var etiqueta: String {
        switch self {
        case .nominal: TextosZona02d.t("capacidad.normal")
        case .fair: TextosZona02d.t("termico.elevado")
        case .serious: TextosZona02d.t("termico.alto")
        case .critical: TextosZona02d.t("termico.critico")
        case .sinDato: TextosZona02d.t("comun.sin-dato")
        }
    }

    var texto: String { TextosZona02d.t("termico.estado-termico-del-sistema", "\(etiqueta)") }

    static func desde(_ estado: ProcessInfo.ThermalState) -> EstadoTermicoEfectos {
        switch estado {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .sinDato
        }
    }
}

@Observable
@MainActor
final class ObservadorTermico {
    private(set) var estado: EstadoTermicoEfectos = .sinDato

    @ObservationIgnored private var observador: NSObjectProtocol?

    init() {
        estado = Self.datoActual()
        observador = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.estado = Self.datoActual() }
        }
    }

    private static func datoActual() -> EstadoTermicoEfectos {
        EstadoTermicoEfectos.desde(ProcessInfo.processInfo.thermalState)
    }

    isolated deinit {
        if let observador { NotificationCenter.default.removeObserver(observador) }
    }
}

struct EtiquetaTermica: View {
    @State private var observador = ObservadorTermico()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("termico.estado-termico-del-sistema-2"))
            Text(observador.estado.etiqueta)
                .font(Estilo.mono(12))
                .foregroundStyle(observador.estado == .nominal
                                 ? Estilo.textoSecundario : Estilo.estadoTrabajando)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(observador.estado.texto)
    }
}
