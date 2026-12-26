//
//  AvisosTareas.swift — cuándo se avisa fuera de Brida de lo que pasa con las tareas
//
//  Solo cuando la persona tiene que hacer algo: contestar, mirar una que está lista o ver por qué se ha parado otra. Que empiece,
//  que se compruebe o que acabe un turno no avisa. Varias en un minuto son un solo aviso.
//

import Foundation
import GestorModelosCore

/// Lo que se cuenta de las tareas. Sin nombres: un aviso se lee con la pantalla bloqueada.
struct AvisoTareas: Equatable, Sendable {
    enum Clase: Sendable { case pide, internet, lista, parada }

    /// La que se abre al pulsarlo, si es una sola.
    let una: UUID?
    let cuantas: Int
    /// Nil si las hay de varias clases.
    let clase: Clase?
    /// Alguna de ellas tiene a otra esperando a que la persona la lleve a su carpeta.
    let otrasEsperan: Bool
}

@MainActor
final class AvisosTareas {
    /// Lo que se espera a que se junten otras, y lo que se calla después de avisar.
    private let recoger: Duration
    private let calma: Duration
    /// La persona ya la está viendo.
    private let seMira: (UUID) -> Bool
    private let avisar: (AvisoDeTrabajo) -> Void

    private struct Novedad {
        let clase: AvisoTareas.Clase
        let otrasEsperan: Bool
    }

    private var pendientes: [UUID: Novedad] = [:]
    private var avisadas: Set<UUID> = []
    private var ultimo: ContinuousClock.Instant?
    private var envio: Task<Void, Never>?
    /// El que está en camino es de los que no esperan.
    private var envioCorre = false

    init(recoger: Duration = .seconds(4), calma: Duration = .seconds(60), seMira: @escaping (UUID) -> Bool, avisar: @escaping (AvisoDeTrabajo) -> Void) {
        self.recoger = recoger
        self.calma = calma
        self.seMira = seMira
        self.avisar = avisar
    }

    /// `antes` es nil la primera vez que se leen: lo que ya estaba así no es una novedad.
    func cambian(antes: [TareaBrida]?, ahora: [TareaBrida]) {
        let esperan = Set(GruposTareas(ahora).esperan.map(\.id))
        pendientes = pendientes.filter { esperan.contains($0.key) }
        let quedan = avisadas.intersection(esperan)
        if quedan.isEmpty, !avisadas.isEmpty { avisar(.tareas(nil)) }
        avisadas = quedan
        guard let antes else { return }
        let fases = Dictionary(antes.map { ($0.id, $0.fase) }) { primera, _ in primera }
        for tarea in ahora where esperan.contains(tarea.id) && fases[tarea.id] != tarea.fase {
            guard let clase = Self.clase(tarea.fase) else { continue }
            pendientes[tarea.id] = Novedad(clase: clase, otrasEsperan: !tarea.laEsperan.isEmpty)
        }
        programar()
    }

    private static func clase(_ fase: FaseTarea) -> AvisoTareas.Clase? {
        switch fase {
        case .teEspera("internet"): .internet
        case .teEspera: .pide
        case .lista: .lista
        case .parada: .parada
        default: nil
        }
    }

    private func programar() {
        guard !pendientes.isEmpty else { return }
        // Una pregunta de internet se contesta sola que no en menos de un minuto: no puede esperar a la calma.
        let corre = pendientes.values.contains { $0.clase == .internet }
        // Una vez en camino no vuelve a empezar: con mucho movimiento no saldría nunca.
        if envio != nil, !corre || envioCorre { return }
        envio?.cancel()
        envioCorre = corre
        let faltan = corre ? .zero : ultimo.map { max(.zero, calma - $0.duration(to: .now)) } ?? .zero
        envio = Task { [weak self, recoger] in
            do { try await Task.sleep(for: max(recoger, faltan)) } catch { return }
            self?.enviar()
        }
    }

    private func enviar() {
        (envio, envioCorre) = (nil, false)
        pendientes = pendientes.filter { !seMira($0.key) }
        guard !pendientes.isEmpty else { return }
        let clases = Set(pendientes.values.map(\.clase))
        avisar(.tareas(AvisoTareas(una: pendientes.count == 1 ? pendientes.keys.first : nil, cuantas: pendientes.count,
                                   clase: clases.count == 1 ? clases.first : nil, otrasEsperan: pendientes.values.contains(where: \.otrasEsperan))))
        avisadas.formUnion(pendientes.keys)
        pendientes = [:]
        ultimo = .now
    }
}
