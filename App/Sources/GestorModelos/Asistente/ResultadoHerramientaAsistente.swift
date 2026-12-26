//
//  ResultadoHerramientaAsistente.swift — lectura del resultado de una herramienta de Brida.
//
//  El servidor MCP devuelve siempre un JSON `{"estado": …}` con uno de cuatro valores:
//  ejecutada, pendiente_confirmacion, denegada o error (brida_mcp/nucleo.py, `Resultado`).
//  La app no adivina nada: si el texto no es ese JSON, el estado queda vacío y se muestra tal cual.
//

import Foundation

nonisolated enum EstadoHerramientaAsistente: String, Sendable, Equatable {
    case ejecutada
    case pendienteConfirmacion = "pendiente_confirmacion"
    case denegada
    case error
}

/// Acción que espera la decisión de la persona. Trae el impacto y, si lo hay, el objetivo.
/// La acción del backend que solo se ejecuta con la firma de la app, y la huella de lo que se preparó.
nonisolated struct AccionPorFirmarAsistente: Equatable, Sendable {
    let accion: String
    let huella: String
}

nonisolated struct ConfirmacionPendienteAsistente: Equatable, Sendable {
    let id: String
    var impacto: String
    let nivel: String
    let objetivo: String?
    /// Nombre real de la herramienta que pide la acción (lo informa el servidor).
    var herramienta: String? = nil
    /// SHA-256 de los argumentos que el servidor ejecutará si se aprueba, tal como los usa para
    /// el impacto que muestra la tarjeta. Se firma junto a la herramienta: sin ella, una
    /// aprobación benigna valdría para otra acción.
    var huella: String? = nil
    /// Caducidad que fijó el servidor, en milisegundos desde la época. Es la misma que viaja en el
    /// pendiente como `expira_ms` y la que se firma: reescribirla invalida la decisión.
    var expiraMs: Int64? = nil
    var firma: AccionPorFirmarAsistente? = nil
    /// Se haría sin preguntar, pero en la conversación hay texto de otros: el servidor solo manda el título.
    var porLoLeido = false
    /// Se haría sin preguntar, pero se ha pedido hablando y no tiene vuelta fácil: pudo oírse mal. También llega solo el título.
    var porLoOido = false
    /// Los datos de la llamada que se aprueba, en JSON, si el servidor solo manda el título.
    var argumentos: String? = nil
}

nonisolated struct ResultadoHerramientaAsistente: Equatable, Sendable {
    let estado: EstadoHerramientaAsistente?
    let motivo: String?
    let confirmacion: ConfirmacionPendienteAsistente?
    /// El Asistente nombró algo que puede ser más de uno: le toca preguntar cuál, no dar nada por hecho.
    var hayQueElegir = false

    static func interpretar(_ texto: String) -> ResultadoHerramientaAsistente {
        // Con `isError`, omp antepone «Error: » al texto del resultado; el JSON va después.
        let sinPrefijo = texto.hasPrefix("Error: ") ? String(texto.dropFirst("Error: ".count)) : texto
        guard let datos = sinPrefijo.data(using: .utf8),
              let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            return ResultadoHerramientaAsistente(estado: nil, motivo: nil, confirmacion: nil)
        }
        let estado = (objeto["estado"] as? String).flatMap(EstadoHerramientaAsistente.init(rawValue:))
        let motivo = objeto["motivo"] as? String
        var confirmacion: ConfirmacionPendienteAsistente?
        if let c = objeto["confirmacion"] as? [String: Any],
           let id = c["id"] as? String, let impacto = c["impacto"] as? String {
            confirmacion = ConfirmacionPendienteAsistente(
                id: id, impacto: impacto, nivel: c["nivel"] as? String ?? "",
                objetivo: c["objetivo"] as? String, herramienta: c["herramienta"] as? String,
                huella: c["huella"] as? String, expiraMs: (c["expira_ms"] as? NSNumber)?.int64Value,
                firma: (c["firma"] as? [String: Any]).flatMap { firma in
                    guard let accion = firma["accion"] as? String, let huella = firma["huella"] as? String else { return nil }
                    return AccionPorFirmarAsistente(accion: accion, huella: huella)
                }, porLoLeido: c["por_lo_leido"] as? Bool ?? false, porLoOido: c["por_lo_oido"] as? Bool ?? false,
                argumentos: (c["argumentos"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                    .map { String(decoding: $0, as: UTF8.self) })
        }
        return ResultadoHerramientaAsistente(estado: estado, motivo: motivo, confirmacion: confirmacion,
                                             hayQueElegir: (objeto["varios"] as? [String])?.isEmpty == false)
    }
}

/// Una llamada de herramienta del turno en curso, con su resultado cuando llega.
nonisolated struct TrazaHerramientaChat: Equatable, Identifiable, Sendable {
    let id: UUID
    let nombre: String
    let argumentos: String
    let llamada: String?
    private(set) var resultado: ResultadoHerramientaAsistente?
    private(set) var textoResultado: String?

    init(nombre: String, argumentos: String, llamada: String? = nil) {
        self.id = UUID()
        self.nombre = nombre
        self.argumentos = argumentos
        self.llamada = llamada
    }

    /// Cómo acabó, o nada si aún no ha vuelto. Lo que no contesta el servidor de Brida es omp, que no encontró la herramienta o no
    /// aceptó sus datos: no se hizo.
    var estadoFinal: EstadoHerramientaAsistente? { resultado.map { $0.estado ?? .error } }

    /// Es la misma llamada, otra vez, después de pedir permiso: lleva su id o, si no lo admite, los mismos datos. Con el id no hace
    /// falta comparar los datos: el Asistente puede haber llamado al modelo de otra manera.
    func repite(_ pedida: TrazaHerramientaChat) -> Bool {
        guard nombre == pedida.nombre else { return false }
        var suyos = datos, deEntonces = pedida.datos
        if let permiso = suyos?.removeValue(forKey: Self.permiso) as? String {
            return permiso == pedida.resultado?.confirmacion?.id
        }
        deEntonces?[Self.permiso] = nil
        return suyos as NSDictionary? == deEntonces as NSDictionary?
    }

    private static let permiso = "confirmacion_id"
    private var datos: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(argumentos.utf8))) as? [String: Any] }

    mutating func registrarResultado(_ texto: String) {
        textoResultado = texto
        resultado = ResultadoHerramientaAsistente.interpretar(texto)
    }
}
