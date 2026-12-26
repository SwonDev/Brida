//
//  CabidaTareasVista.swift — cuántas tareas más puede atender cada modelo y lo que ocupa cada una, dentro de Capacidad
//
//  La cuenta es la de la cola que las reparte: lo que se lee aquí es lo que pasaría al pedir otra.
//

import GestorModelosCore
import SwiftUI

struct CabidaTareasVista: View {
    /// Cómo se llama un modelo y cómo se escribe una cantidad de memoria, igual que en el resto del panel.
    let nombre: (String) -> String
    let memoria: (Double) -> String
    /// Al cambiar se vuelve a mirar.
    let lectura: Date?
    var mirar: () async throws -> CabidaTareas = { try await AgentesCliente().caben() }

    @State private var cabida: CabidaTareas?
    @State private var falla = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let cabida {
                EtiquetaBrida(TextosZona02c.t("trabajar.caben.titulo"))
                ForEach(cabida.modelos) { modelo in
                    Text(Self.frase(modelo, nombre: nombre(modelo.modelo)))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                    if let porque = modelo.frase {
                        Text(porque).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(cabida.programas) { programa in
                    HStack(spacing: Estilo.espacioControl) {
                        Text(programa.titulo).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                            .lineLimit(1).truncationMode(.tail).tooltipBrida(programa.titulo)
                        Spacer(minLength: 0)
                        Text(memoria(programa.memoriaGib))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            } else if falla {
                EtiquetaBrida(TextosZona02c.t("trabajar.caben.titulo"))
                Text(TextosZona02c.t("trabajar.caben.fallo")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: lectura) {
            do {
                cabida = try await mirar()
            } catch is CancellationError {
                return
            } catch {
                (cabida, falla) = (nil, true)
            }
        }
    }

    static func frase(_ modelo: CabidaTareas.Modelo, nombre: String) -> String {
        guard let mas = modelo.mas else { return TextosZona02c.t("trabajar.caben.sin-saber", nombre) }
        return switch (modelo.trabajan, mas) {
        case (0, 0): TextosZona02c.t("trabajar.caben.ninguna", nombre)
        case (0, _): TextosZona02c.t("trabajar.caben.mas", nombre, String(mas))
        case (let trabajan, 0): TextosZona02c.t("trabajar.caben.llenas", nombre, String(trabajan))
        case (let trabajan, _): TextosZona02c.t("trabajar.caben.trabaja-y-mas", nombre, String(trabajan), String(mas))
        }
    }
}
