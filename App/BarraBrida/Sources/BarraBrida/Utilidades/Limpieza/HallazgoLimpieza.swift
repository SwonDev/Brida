//
//  HallazgoLimpieza.swift — algo que se puede limpiar
//

import Foundation

/// En qué orden y con qué nombre se enseña. Las primeras se rehacen solas y vienen marcadas; las demás las decide la persona.
enum ClaseLimpieza: String, CaseIterable, Sendable, Codable {
    case caches, navegadores, desarrollo, registros
    case asistentes, restos, proyectos, instaladores

    var marcadaDeFabrica: Bool {
        switch self {
        case .caches, .navegadores, .desarrollo, .registros: true
        case .asistentes, .restos, .proyectos, .instaladores: false
        }
    }
}

/// Qué pasa si se quita, para decirlo al lado.
enum DetalleLimpieza: Equatable, Sendable {
    case seRehace, seDescarga, seCompila
    case registro, informes
    case versionAnterior, sesiones
    case appBorrada, arranqueRoto
    case proyecto(String)
    case instalador(String)
}

struct HallazgoLimpieza: Identifiable, Equatable, Sendable {
    let clase: ClaseLimpieza
    let nombre: String
    let detalle: DetalleLimpieza
    var piezas: [PiezaEspacio]
    /// Las apps que lo usan: con una abierta no se toca.
    var duenas: Set<String> = []
    var completa = true
    var cambio: Date?
    /// Por qué no se puede ahora.
    var veto: VetoEspacio?

    var id: String { "\(clase.rawValue)|\(piezas.first?.ruta ?? nombre)" }
    /// Con qué se recuerda que la persona no la quiere ver. No depende de las carpetas que tenga hoy: mañana puede haber otra.
    var exclusion: String {
        switch clase {
        case .proyectos, .instaladores: piezas.first?.ruta ?? nombre
        default: "\(clase.rawValue)|\(nombre)|\(detalle == .versionAnterior ? "versiones" : "")"
        }
    }
    var bytes: Int64 { piezas.reduce(0) { $0 + $1.bytes } }
}
