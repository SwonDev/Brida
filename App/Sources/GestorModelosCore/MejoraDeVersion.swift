//
//  MejoraDeVersion.swift — cuándo otra versión de un modelo que ya se tiene va claramente mejor en este Mac
//
//  Solo cuenta lo que se puede demostrar: que ahora no quepa y la otra sí, que la otra entienda imágenes o que conteste bastante
//  más deprisa sin perder precisión, con lo medido aquí. Pesar más o salir antes en la lista no es ser mejor.
//

import Foundation

public struct MejoraDeVersion: Sendable, Equatable {
    public enum Motivo: Sendable, Equatable {
        case cabe
        case veImagenes
        /// Cuántas veces más deprisa.
        case masRapida(Double)
    }

    public let candidato: CandidatoRecomendacion
    public let motivo: Motivo

    /// Por debajo de esto, la diferencia no se nota.
    static let vecesQueSeNotan = 1.3

    /// La mejor razón para cambiar de versión; `nil` si ninguna es claramente mejor. `bytes` es lo que ocupa la instalada.
    public static func mejor(para fila: FilaModelo, bytes: Int?, techoGib: Double?, entre versiones: [CandidatoRecomendacion],
                             contexto: ContextoRecomendados) -> MejoraDeVersion? {
        // El servicio dice de qué modelo de este Mac es versión cada una, también cuando ninguno de los dos declara su origen.
        let mios = Set(([fila.id, fila.repo] + fila.copias.map(\.repo)).compactMap { $0.map(IdentidadModeloRecomendados.clave) })
        let suyas = versiones.filter { version in
            version.instalado.map { mios.contains(IdentidadModeloRecomendados.clave($0)) } == true
                && techoGib.map { version.memoriaGib <= $0 } ?? false
        }
        func primera(_ motivo: Motivo, _ sirve: (CandidatoRecomendacion) -> Bool) -> MejoraDeVersion? {
            suyas.filter(sirve).max { $0.puntuacion < $1.puntuacion }.map { MejoraDeVersion(candidato: $0, motivo: motivo) }
        }
        if let memoria = fila.memoriaVisibleGib, let techoGib, memoria > techoGib, let cabe = primera(.cabe, { _ in true }) { return cabe }
        if !fila.modelo.vision, !fila.modalidades.contains("multimodal"), let ve = primera(.veImagenes, \.vision) { return ve }
        guard let bytes, let medida = fila.resumen.usoReal?.tokS ?? fila.resumen.tokS, medida > 0 else { return nil }
        // Con menos bytes tendría menos precisión, y sin una medida de su motor aquí su velocidad es solo una estimación.
        let rapidas = suyas.filter { $0.bytes >= bytes && contexto.medidas[$0.motor]?.isEmpty == false }
            .map { (candidato: $0, veces: contexto.velocidad(de: $0) / medida) }
        return rapidas.max { $0.veces < $1.veces }.flatMap { mejor in
            mejor.veces >= vecesQueSeNotan ? MejoraDeVersion(candidato: mejor.candidato, motivo: .masRapida(mejor.veces)) : nil
        }
    }
}
