import Foundation
import GestorModelosCore

/// Proyección estable: el generador de tarjeta recibe cifras y procedencia
/// reales de `benchmark-ejecutar`, sin recalcular ni completar medidas
/// ausentes.
struct DatosTarjetaBenchmark: Sendable, Equatable, Identifiable {
    let id: String
    let modelo: String
    let motor: String
    let versionMotor: String?
    let revision: String?
    let cuantizacion: String?
    let fecha: String?
    let contexto: Int?
    let perfil: String?
    let longitudesPrompt: [Int]?
    let profundidadesGeneracion: [Int]?
    let chip: String?
    let ramGib: Double?
    let macos: String?
    let concurrente: Bool?
    let metricas: [MetricaTarjetaBenchmark]

    init(ejecucion: EjecucionBenchmark) {
        id = ejecucion.jobId
        modelo = ejecucion.modelo
        motor = ejecucion.motor
        versionMotor = ejecucion.version
        revision = ejecucion.revision
        cuantizacion = ejecucion.cuantizacion
        fecha = ejecucion.fecha
        contexto = ejecucion.contexto
        perfil = ejecucion.perfil
        longitudesPrompt = ejecucion.longitudesPrompt
        profundidadesGeneracion = ejecucion.profundidadesGeneracion
        chip = ejecucion.chip
        ramGib = ejecucion.ramGib
        macos = ejecucion.macos
        concurrente = ejecucion.concurrente
        metricas = MetricaBenchmark.catalogo.compactMap { metrica in
            guard let valor = metrica.valor(en: ejecucion.resultado) else { return nil }
            return MetricaTarjetaBenchmark(id: metrica.clave, titulo: metrica.titulo,
                                           valor: valor, unidad: metrica.unidad)
        }
    }
}

struct MetricaTarjetaBenchmark: Sendable, Equatable, Identifiable {
    let id: String
    let titulo: String
    let valor: Double
    let unidad: String
}
