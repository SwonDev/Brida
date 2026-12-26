//
//  EstadoFichaGeneracion.swift — qué muestra la ficha de una generación
//
//  La divulgación progresiva oculta los datos de la generación tras «Detalles»,
//  pero el fallo de carga (motivo, reintento) debe seguir visible fuera de él.
//  Esta decisión vive aquí, sin vista, para que la ficha y las pruebas usen la misma regla.
//

import Foundation

enum EstadoFichaGeneracion: Equatable {
    /// La generación está cargada: sus datos van en «Detalles».
    case datos
    /// La fuente no la devolvió: causa visible y reintento accionable.
    case error(String)
    /// No hay generación ni motivo: no hay nada que mostrar.
    case sinDatos

    static func resolver(hayGeneracion: Bool, motivoError: String?) -> EstadoFichaGeneracion {
        if hayGeneracion { return .datos }
        if let motivoError { return .error(motivoError) }
        return .sinDatos
    }

    /// Etiqueta del estado: el de la generación, o «Error» si no se pudo cargar.
    static func etiqueta(estado: String?, motivoError: String?) -> String {
        if let estado { return estado }
        return motivoError == nil ? TextosZona02a.t("zona02a.estadofichageneracionswift.001") : TextosZona02a.t("zona02a.estadofichageneracionswift.002")
    }

    static func icono(paraEstado estado: String) -> IconoBrida {
        switch estado.lowercased() {
        case "completado", "completada", "listo", "lista": .aplicado
        case "fallo", "error", "cancelado", "cancelada": .error
        default: .enCurso
        }
    }
}
