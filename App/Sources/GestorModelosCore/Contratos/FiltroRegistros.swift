//
//  FiltroRegistros.swift — filtros locales puros de la pestaña de servidores
//
//  Sin estado y sin dependencias de interfaz: las mismas reglas se prueban en
//  la suite Swift y se usan en la barra de filtros contraíble.
//

import Foundation

public enum FiltroRegistros {
    private static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_ES"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func endpoints(_ lista: [EndpointServidor], consulta: String) -> [EndpointServidor] {
        let aguja = normalizar(consulta)
        guard !aguja.isEmpty else { return lista }
        return lista.filter { servidor in
            normalizar([servidor.idModelo, servidor.baseUrl, servidor.motor ?? "",
                        servidor.nombreOrigen, servidor.instancia ?? ""].joined(separator: " "))
                .contains(aguja)
        }
    }

    public static func lineas(_ lista: [String], consulta: String) -> [String] {
        let aguja = normalizar(consulta)
        guard !aguja.isEmpty else { return lista }
        return lista.filter { normalizar($0).contains(aguja) }
    }

    /// La cola conserva el id de cada línea al filtrar, para que la vista no
    /// reconstruya filas con índices que cambian cuando llegan líneas nuevas.
    public static func lineas(_ lista: [LineaRegistro], consulta: String) -> [LineaRegistro] {
        let aguja = normalizar(consulta)
        guard !aguja.isEmpty else { return lista }
        return lista.filter { normalizar($0.texto).contains(aguja) }
    }
}

extension EndpointServidor {
    /// Nombre del proceso que escribe el log: la instancia compartida o el modelo propio.
    public var servidorLogs: String {
        origen == "compartido" ? (instancia ?? idModelo) : idModelo
    }
}
