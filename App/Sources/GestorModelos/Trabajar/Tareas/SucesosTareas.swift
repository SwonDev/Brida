//
//  SucesosTareas.swift — lo que se decide de las tareas, en Actividad
//
//  Qué se llevó a una carpeta, qué se descartó y a qué sitios se dejó salir. Con el título de la tarea —sacado de la primera línea
//  del encargo, hasta 60 caracteres, y sin lo que parece una clave o una contraseña— y nada de la conversación.
//

import Foundation
import GestorModelosCore

nonisolated enum SucesosTareas {
    static func evento(_ suceso: SucesoCopia) -> EventoActividad? {
        let titulo = suceso.titulo
        let (frase, resultado): (String, String?)
        switch (suceso.que, suceso.respuesta) {
        case ("llevada", _):
            (frase, resultado) = (TextosTareas.t(suceso.deshecha ? "actividad.deshecha" : "actividad.llevada", titulo), suceso.deshecha ? "revertido" : "completado")
        case ("descartada", _): (frase, resultado) = (TextosTareas.t("actividad.descartada", titulo), "cancelado")
        case ("internet", "permitidos"): (frase, resultado) = (TextosTareas.t("actividad.internet.permitido", titulo, suceso.destino ?? ""), nil)
        case ("internet", "negados"): (frase, resultado) = (TextosTareas.t("actividad.internet.negado", titulo, suceso.destino ?? ""), nil)
        case ("internet", _): (frase, resultado) = (TextosTareas.t("actividad.internet.sin-respuesta", titulo, suceso.destino ?? ""), nil)
        default: return nil
        }
        let fecha = suceso.cuando.formatted(.iso8601)
        // Cada decisión es una operación: dos de la misma tarea no se juntan en una.
        let id = "tarea.\(suceso.copia).\(suceso.que).\(suceso.destino ?? "").\(Int(suceso.cuando.timeIntervalSince1970))"
        return EventoActividad(id: id, fecha: fecha, fuente: fuente, severidad: .info, resultado: resultado, tipo: "tarea", resumen: frase, operacionId: id,
                               detalleRedactado: suceso.ambito == "proyecto" && suceso.respuesta != "sin_respuesta" ? TextosTareas.t("actividad.internet.proyecto") : nil,
                               frase: frase)
    }

    /// Bajo qué nombre salen en Actividad.
    static let fuente = "tareas"
}
