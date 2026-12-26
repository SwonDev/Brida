//
//  FichasDeLista.swift — una ficha que no se lee no tira la lista
//
//  Los datos de un Mac cambian con cada versión y alguno acaba a medias o sin un campo. Una lista de fichas salta la que
//  no se puede leer y enseña las demás. Si no se lee ninguna sí falla: eso no es una ficha mala, es otro formato, y
//  decir «no hay nada» sería mentira.
//
//  Solo para lo que se enseña. Lo que se confirma antes de borrar o de cambiar sigue siendo estricto: nadie puede dar
//  el visto bueno a una fila que no ha visto. Tampoco la salud: callar una comprobación ilegible sería dar por bueno
//  lo que quizá está roto.
//

import Foundation

/// Un tipo que llega en listas y del que se puede prescindir si viene mal.
public protocol FichaDeLista: Decodable {}

/// Lee un valor o lo deja en nada, sin perder el sitio en la lista.
struct SiSeLee<Valor: Decodable>: Decodable {
    let valor: Valor?
    let fallo: (any Error)?

    init(from decoder: any Decoder) throws {
        do { (valor, fallo) = (try Valor(from: decoder), nil) } catch { (valor, fallo) = (nil, error) }
    }
}

extension Array where Element: FichaDeLista {
    /// Las que se leen de una lista suelta; con todas ilegibles, el motivo de la primera.
    static func legibles(_ fichas: [SiSeLee<Element>]) throws -> [Element] {
        let buenas = fichas.compactMap(\.valor)
        if buenas.isEmpty, let fallo = fichas.first?.fallo { throw fallo }
        return buenas
    }
}

// Los `init(from:)` que escribe el compilador también usan estas variantes: son más concretas que las de Foundation.
extension KeyedDecodingContainer {
    func decode<F: FichaDeLista>(_ tipo: [F].Type, forKey clave: Key) throws -> [F] {
        try [F].legibles(try decode([SiSeLee<F>].self, forKey: clave))
    }

    func decodeIfPresent<F: FichaDeLista>(_ tipo: [F].Type, forKey clave: Key) throws -> [F]? {
        try decodeIfPresent([SiSeLee<F>].self, forKey: clave).map { try [F].legibles($0) }
    }

    func decode<F: FichaDeLista>(_ tipo: [String: F].Type, forKey clave: Key) throws -> [String: F] {
        try Self.legibles(try decode([String: SiSeLee<F>].self, forKey: clave))
    }

    func decodeIfPresent<F: FichaDeLista>(_ tipo: [String: F].Type, forKey clave: Key) throws -> [String: F]? {
        try decodeIfPresent([String: SiSeLee<F>].self, forKey: clave).map(Self.legibles)
    }

    /// Varias listas con nombre, como las combinaciones que caben con cada reserva.
    func decode<F: FichaDeLista>(_ tipo: [String: [F]].Type, forKey clave: Key) throws -> [String: [F]] {
        try decode([String: [SiSeLee<F>]].self, forKey: clave).mapValues { try [F].legibles($0) }
    }

    func decodeIfPresent<F: FichaDeLista>(_ tipo: [String: [F]].Type, forKey clave: Key) throws -> [String: [F]]? {
        try decodeIfPresent([String: [SiSeLee<F>]].self, forKey: clave)?.mapValues { try [F].legibles($0) }
    }

    private static func legibles<F>(_ fichas: [String: SiSeLee<F>]) throws -> [String: F] {
        let buenas = fichas.compactMapValues(\.valor)
        if buenas.isEmpty, let fallo = fichas.values.first?.fallo { throw fallo }
        return buenas
    }
}

/// Medidas y curvas: modelo → motor → tipo → hoja. Se salta lo ilegible en cualquiera de los tres niveles.
struct HojasPorModelo<Hoja: Decodable>: Decodable {
    let porModelo: [String: [String: [String: Hoja]]]

    init(from decoder: any Decoder) throws {
        let modelos = try decoder.singleValueContainer().decode([String: SiSeLee<[String: SiSeLee<[String: SiSeLee<Hoja>]>]>].self)
        porModelo = modelos.compactMapValues { modelo in
            modelo.valor?.compactMapValues { motor in motor.valor?.compactMapValues(\.valor) }
        }
    }
}

// MARK: - Qué es una ficha

extension ModeloSnapshot: FichaDeLista {}
extension SueltoSnapshot: FichaDeLista {}
extension MotorCatalogo: FichaDeLista {}
extension ModeloMotor: FichaDeLista {}
extension InstanciaHarness: FichaDeLista {}
extension EventoActividad: FichaDeLista {}
extension ModeloActualizacion: FichaDeLista {}
extension ElementoActualizable: FichaDeLista {}
extension SnapshotElementoActualizacion: FichaDeLista {}
extension Descarga: FichaDeLista {}
extension EntradaAlmacenamiento: FichaDeLista {}
extension HuerfanoAlmacenamiento: FichaDeLista {}
extension RevisionAlmacenamiento: FichaDeLista {}
extension ConsumidorAlmacenamiento: FichaDeLista {}
extension ElementoLimpieza: FichaDeLista {}   // la propuesta de Almacenamiento es informativa; la que se confirma es otra
extension NovedadMotores: FichaDeLista {}
extension ItemNovedadX: FichaDeLista {}
extension FichaCatalogoMotor: FichaDeLista {}
extension EntradaHistorialOperaciones: FichaDeLista {}
extension FuenteHistorialOperaciones: FichaDeLista {}
extension EjecucionBenchmark: FichaDeLista {}
extension TrabajoHistorialBenchmark: FichaDeLista {}
extension MedidaBenchmarkMultimedia: FichaDeLista {}
extension SerieMedidaMultimedia: FichaDeLista {}
extension SerieBenchmarkMultimedia: FichaDeLista {}
extension ModeloCapacidad: FichaDeLista {}
extension ModeloCombinacionCapacidad: FichaDeLista {}
extension CombinacionCapacidad: FichaDeLista {}
extension FilaUso: FichaDeLista {}
extension CacheMotorUso: FichaDeLista {}
extension PeticionActiva: FichaDeLista {}
extension RetencionModelo: FichaDeLista {}
extension GGUFLocalDescubierto: FichaDeLista {}
extension ModeloCatalogoMagnitude: FichaDeLista {}
extension CuantizacionMagnitude: FichaDeLista {}
extension AceleradorMagnitude: FichaDeLista {}
extension ModeloManifiesto: FichaDeLista {}
extension CandidatoRecomendacion: FichaDeLista {}
extension SenalRecomendacion: FichaDeLista {}
extension ResultadoEvaluacionRecomendacion: FichaDeLista {}
extension FrescuraFuente: FichaDeLista {}
extension ItemRadarLoRA: FichaDeLista {}
extension PerfilRecomendacion: FichaDeLista {}
extension ModeloInventarioGestion: FichaDeLista {}
extension RecursoGenerar: FichaDeLista {}
extension PlantillaRecursoGenerar: FichaDeLista {}
extension MotorRecursoGenerar: FichaDeLista {}
extension PredeterminadoGenerar: FichaDeLista {}
extension ElementoGaleria: FichaDeLista {}
extension FlujoComfyUI: FichaDeLista {}
extension ModeloEjecutable: FichaDeLista {}
extension ColeccionDocumentos: FichaDeLista {}
extension TareaAgenteBrida: FichaDeLista {}
extension PiezaBase: FichaDeLista {}
extension InstanciaServidorMotor: FichaDeLista {}
extension RelacionGrafoConsulta: FichaDeLista {}
extension ResultadoSemantico: FichaDeLista {}
extension ResultadoArtefacto: FichaDeLista {}
extension FilaSimilares: FichaDeLista {}
extension FragmentoDocumento: FichaDeLista {}
extension EstadoCargaDTO: FichaDeLista {}
