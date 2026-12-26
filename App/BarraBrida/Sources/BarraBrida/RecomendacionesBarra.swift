//
//  RecomendacionesBarra.swift — «Añadir modelos» recomienda lo mismo que la app
//
//  La lista, su orden y las palabras salen de las mismas piezas que Recomendados: se quitan los que ya están en este Mac y
//  los que la persona ocultó, de cada modelo queda una versión y el ritmo no promete más de lo medido aquí. Solo se lee al
//  abrir esa pantalla.
//

import Foundation
import GestorModelosCore

public struct CandidatoBarra: Identifiable, Sendable, Equatable {
    public let repo: String
    public let bytes: Int
    /// Nil si aún no se sabe lo que ha dado cada motor en este Mac.
    public let ritmo: RitmoRespuesta?
    public var id: String { repo }
    public var nombre: String { NombreModelo.visible(repo).nombre }
    /// «18,1 GB · Cabe · Rápido».
    public var linea: String {
        [FormatoNumeros.bytes(bytes), TextosZona02e.t("encaje.cabe"), ritmo == .sinDato ? nil : ritmo?.titulo]
            .compactMap(\.self).joined(separator: " · ")
    }
}

public enum LecturaRecomendacionesBarra: Sendable, Equatable {
    case leyendo
    /// Aún no se han calculado nunca.
    case sinCalcular
    case fallo
    /// Vacía si ya se tiene, o se ha ocultado, todo lo que se recomendaría.
    case lista([CandidatoBarra], fecha: String)
}

extension LectorBarra {
    /// Los que caben en la pantalla sin convertirla en un catálogo: el resto está en la app.
    static let maximoRecomendados = 6

    /// `medidas`: lo que ha dado cada motor aquí; `memoria`: lo que ocupa ahora cada modelo cargado, por su id.
    public func recomendaciones(medidas: RespuestaMedidas?, memoria: [String: Double]) async -> LecturaRecomendacionesBarra {
        let archivo = rutas.estado("recomendaciones.json")
        guard FileManager.default.fileExists(atPath: archivo.path) else { return .sinCalcular }
        guard let datos = try? Data(contentsOf: archivo),
              let cache = try? JSONDecoder().decode(CacheRecomendaciones.self, from: datos) else { return .fallo }
        let modelos = (try? CatalogoBarra.leer(rutas.catalogo)) ?? []
        let locales = ArchivoLocalRecomendados(directorio: rutas.datosDeBrida).leer().datos
        let contexto = ContextoRecomendados(
            instalados: instalados(modelos), usoPorModelo: locales.usoPorModelo, usoPorModalidad: locales.usoPorModalidad,
            medidas: medidas.map { Self.medidas($0, de: modelos, memoria: memoria) } ?? [:])
        let descargables = cache.candidatos.filter { $0.repo.contains("/") && AccionBarra.repositorio($0.repo) != nil }
        let visibles = RazonYOrdenRecomendados.visibles(descargables, contexto: contexto, ocultos: locales.clavesOcultas)
        let elegidos = RazonYOrdenRecomendados.ordenar(visibles, por: .conveniencia, contexto: contexto).prefix(Self.maximoRecomendados)
        return .lista(elegidos.map { candidato in
            CandidatoBarra(repo: candidato.repo, bytes: candidato.bytes,
                           ritmo: medidas == nil ? nil : RitmoRespuesta(tokS: contexto.velocidad(de: candidato)))
        }, fecha: cache.fecha)
    }

    /// Los repositorios que hay en el disco, el modelo del que sale cada uno y los del catálogo por su nombre.
    private func instalados(_ modelos: [SpecBarra]) -> Set<String> {
        let indice = JSONBarra.leer(rutas.estado("indice-instalados.json")) as? [String: Any]
        let repos = indice?["repos_hf"] as? [String] ?? []
        let origenes = (indice?["origenes"] as? [String: String]).map { Array($0.values) } ?? []
        return Set(repos + origenes + modelos.map(\.nombreCompleto))
    }

    static func medidas(_ medidas: RespuestaMedidas, de modelos: [SpecBarra], memoria: [String: Double]) -> [String: [MedidaMotorLocal]] {
        ContextoRecomendados.medidas(de: modelos.map { spec in
            let modelo = ModeloSnapshot(
                idBackend: spec.id, nombre: spec.nombreVisible, motor: spec.motor, servidorPropio: spec.propio, activo: false,
                trabajando: false, ramGib: memoria[spec.id], usuarios: [], contexto: spec.contexto, vision: spec.vision,
                opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
                motores: spec.motores, motorElegido: spec.motorElegido, tokS: nil)
            return FilaModelo(resumen: .construir(modelo: modelo, medidas: medidas, pruebas: []), memoriaPrevistaGib: spec.pesosGib)
        })
    }
}
