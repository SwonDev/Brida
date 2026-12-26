//
//  GruposTareas.swift — qué tareas le tocan a la persona, cuáles siguen solas y cuáles se pararán a esperarla
//

import Foundation
import GestorModelosCore

/// Las tareas repartidas por lo que toca hacer con ellas.
struct GruposTareas: Equatable {
    enum Grupo: String, CaseIterable {
        case esperan, marcha, despues, acabadas
    }

    let esperan: [TareaBrida]
    let marcha: [TareaBrida]
    let despues: [TareaBrida]
    let acabadas: [TareaBrida]

    init(_ tareas: [TareaBrida]) {
        var grupos: [Grupo: [TareaBrida]] = [:]
        for tarea in tareas { grupos[Self.grupo(tarea, entre: tareas), default: []].append(tarea) }
        // Arriba, la que pide internet, que se contesta sola que no en menos de un minuto; luego, la que más lleva esperando.
        func orden(_ tarea: TareaBrida) -> (Int, Date, String) { (tarea.fase == .teEspera(que: "internet") ? 0 : 1, tarea.desde, tarea.id.uuidString) }
        esperan = grupos[.esperan, default: []].sorted { orden($0) < orden($1) }
        marcha = grupos[.marcha, default: []]
        // La cola en su orden y, detrás, las que paró la persona.
        despues = grupos[.despues, default: []].enumerated().sorted { ($0.element.turno ?? .max, $0.offset) < ($1.element.turno ?? .max, $1.offset) }.map(\.element)
        acabadas = grupos[.acabadas, default: []].sorted { $0.desde > $1.desde }
    }

    /// Las que empezarán cuando les toque. Las que paró la persona, no.
    var enCola: [TareaBrida] { despues.filter { if case .enEspera = $0.fase { true } else { false } } }

    subscript(grupo: Grupo) -> [TareaBrida] {
        switch grupo {
        case .esperan: esperan
        case .marcha: marcha
        case .despues: despues
        case .acabadas: acabadas
        }
    }

    static func grupo(_ tarea: TareaBrida, entre todas: [TareaBrida]) -> Grupo {
        switch tarea.fase {
        case .teEspera: .esperan
        // La que paró la persona ya sabe ella que está parada.
        case .parada(let causa): causa == "pedida" ? .despues : .esperan
        case .lista: siguiente(a: tarea, entre: todas) == nil ? .esperan : .marcha
        case .preparando, .trabajando, .repasando, .otra: .marcha
        case .enEspera: .despues
        case .enCarpeta, .descartada: .acabadas
        }
    }

    /// La que ya ha salido de la copia de `tarea` y no ha acabado: al llevar esa van las dos, así que esta no pide nada.
    static func siguiente(a tarea: TareaBrida, entre todas: [TareaBrida]) -> TareaBrida? {
        todas.first { $0.parteDe == tarea.id && !$0.fase.acabada }
    }

    /// Todas las que irían a la carpeta al llevar `tarea`, de la primera a la última, sin contarla.
    static func incluidas(en tarea: TareaBrida, entre todas: [TareaBrida]) -> [TareaBrida] {
        var hechas: [TareaBrida] = [], de = tarea.parteDe
        while let id = de, let otra = todas.first(where: { $0.id == id }), otra.fase != .enCarpeta, !hechas.contains(where: { $0.id == id }) {
            hechas.insert(otra, at: 0)
            de = otra.parteDe
        }
        return hechas
    }
}

/// La cola guarda la ruta de verdad de cada carpeta, y la persona puede haberla elegido a través de un enlace.
@MainActor
enum CarpetaDeVerdad {
    /// Se pregunta al dibujar, así que solo se mira el disco una vez por ruta.
    private static var vistas: [String: String] = [:]

    static func son(_ una: String, _ otra: String) -> Bool { una == otra || de(una) == de(otra) }

    private static func de(_ ruta: String) -> String {
        if let vista = vistas[ruta] { return vista }
        let real = URL(filePath: ruta, directoryHint: .isDirectory).resolvingSymlinksInPath().path
        vistas[ruta] = real
        return real
    }
}

/// Una tarea que no empezará hasta que la persona lleve otra a su carpeta.
struct CadenaParada: Equatable, Identifiable {
    /// La que hay que llevar.
    let primera: TareaBrida
    let segunda: TareaBrida
    /// La primera ya ha acabado: está parada ahora mismo. Si no, se parará cuando acabe.
    let ya: Bool
    var id: UUID { segunda.id }

    /// Las que esperan a la persona o la esperarán. Una que ya la espera por otra cosa no se repite aquí.
    static func buscar(en tareas: [TareaBrida]) -> [CadenaParada] {
        tareas.compactMap { segunda in
            guard case .enEspera(motivo: "tras") = segunda.fase, !segunda.sigueSola,
                  let primera = segunda.tras.lazy.compactMap({ id in tareas.first { $0.id == id } }).first(where: { $0.fase != .enCarpeta }),
                  primera.fase != .descartada else { return nil }
            if case .lista = primera.fase { return CadenaParada(primera: primera, segunda: segunda, ya: true) }
            return CadenaParada(primera: primera, segunda: segunda, ya: false)
        }
    }

    /// Se puede pedir que siga sola: va detrás de una sola y sobre la misma carpeta.
    var puedeSeguirSola: Bool { segunda.tras.count == 1 && CarpetaDeVerdad.son(segunda.carpeta, primera.carpeta) }
}
