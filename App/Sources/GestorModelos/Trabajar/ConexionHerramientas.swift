//
//  ConexionHerramientas.swift — una sesión de OMP usando las herramientas de Brida
//
//  Brida lanza el servidor de herramientas del Asistente y se queda en medio: lo que pide el agente pasa tal cual, y cuando el
//  servidor contesta que hace falta permiso, la respuesta no vuelve hasta que la persona decide. Lo que se le enseña llega por la
//  tubería de un proceso que ha lanzado Brida. Por un archivo no valdría: este agente tiene terminal y podría cambiarlo antes.
//

import Foundation
import GestorModelosCore

/// Lo que ha pasado con algo que necesitaba permiso.
nonisolated enum DecisionDePermiso: Equatable, Sendable {
    /// Aprobado y firmado: la llamada se puede repetir.
    case permitido
    case rechazado
    /// Nadie ha contestado a tiempo.
    case caducado
    /// Brida no tiene delante a quien preguntar, o no ha podido firmar.
    case imposible

    /// Para el modelo.
    var motivo: String {
        switch self {
        case .permitido: ""
        case .rechazado: TextosZona02c.t("trabajar.herramienta.rechazado")
        case .caducado: TextosZona02c.t("trabajar.herramienta.caducado")
        case .imposible: TextosZona02c.t("trabajar.herramienta.imposible")
        }
    }
}

nonisolated enum MensajeHerramientas {
    /// Lo único que hace falta para usarlas.
    static let metodos: Set<String> = ["initialize", "notifications/initialized", "ping", "tools/list", "tools/call"]

    /// Nada si no es un mensaje: quien habla por aquí puede ser cualquiera.
    static func leer(_ linea: String) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: Data(linea.utf8)) as? [String: Any]
        } catch {
            return nil
        }
    }

    static func escribir(_ mensaje: [String: Any]) -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: mensaje, options: [.sortedKeys, .withoutEscapingSlashes]) + Data([0x0A])
        } catch {
            assertionFailure("Lo que se ha leído se puede escribir: \(error)")
            return Data()
        }
    }

    static func texto(de respuesta: [String: Any]) -> String? {
        let contenido = (respuesta["result"] as? [String: Any])?["content"] as? [[String: Any]]
        return contenido?.first?["text"] as? String
    }

    static func negativa(_ id: Int, _ motivo: String) -> [String: Any] {
        let dicho = String(decoding: escribir(["estado": EstadoHerramientaAsistente.denegada.rawValue, "motivo": motivo]).dropLast(), as: UTF8.self)
        return ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": dicho]], "isError": true]]
    }
}

/// Las llamadas van de una en una: el servidor solo guarda un permiso por sesión, y OMP pide varias cosas a la vez. Así, lo que llega con
/// una tarjeta abierta espera a que se decida en vez de fallar.
actor ConexionHerramientas {
    /// Pregunta a la persona y firma lo que diga. Con la tarea cancelada, lo retira sin enseñarlo.
    typealias Preguntar = @Sendable (ConfirmacionPendienteAsistente) async -> DecisionDePermiso

    /// El identificador del permiso lo pone Brida al repetir la llamada: uno que mande el agente no vale de nada.
    private static let permisoFirmado = "confirmacion_id"

    private let alAgente: @Sendable (Data) -> Void
    private let alServidor: @Sendable (Data) -> Void
    private let preguntar: Preguntar
    /// Lo que lleva cada llamada que el agente sigue esperando. Hace falta para repetirla cuando se apruebe.
    private var llamadas: [Int: Data] = [:]
    /// Las que aún no han ido al servidor.
    private var cola: [Int] = []
    /// La que tiene el servidor o espera a la persona. Sigue aquí aunque el agente deje de esperarla: hay que ver qué contesta, porque
    /// un permiso sin retirar ocuparía el sitio del siguiente.
    private var actual: Int?
    private var permiso: Task<Void, Never>?

    init(alAgente: @escaping @Sendable (Data) -> Void, alServidor: @escaping @Sendable (Data) -> Void, preguntar: @escaping Preguntar) {
        self.alAgente = alAgente
        self.alServidor = alServidor
        self.preguntar = preguntar
    }

    func delAgente(_ linea: String) {
        guard let mensaje = MensajeHerramientas.leer(linea), let metodo = mensaje["method"] as? String else { return }
        var datos = mensaje["params"] as? [String: Any] ?? [:]
        if metodo == "notifications/cancelled" {
            if let id = datos["requestId"] as? Int { olvidar(id) }
            return
        }
        guard MensajeHerramientas.metodos.contains(metodo) else { return }
        guard metodo == "tools/call" else { return alServidor(MensajeHerramientas.escribir(mensaje)) }
        // Las repetidas llevan el mismo número en negativo: uno así del agente se confundiría con ellas.
        guard let id = mensaje["id"] as? Int, id > 0, id != actual, llamadas[id] == nil else { return }
        if var argumentos = datos["arguments"] as? [String: Any] {
            argumentos[Self.permisoFirmado] = nil
            datos["arguments"] = argumentos
        }
        llamadas[id] = MensajeHerramientas.escribir(datos)
        cola.append(id)
        seguir()
    }

    private func seguir() {
        guard actual == nil, let id = cola.first, let datos = llamadas[id].flatMap(Self.leer) else { return }
        cola.removeFirst()
        actual = id
        llamar(id, con: datos)
    }

    private func llamar(_ id: Int, con datos: [String: Any]) {
        alServidor(MensajeHerramientas.escribir(["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": datos]))
    }

    private static func leer(_ datos: Data) -> [String: Any]? { MensajeHerramientas.leer(String(decoding: datos, as: UTF8.self)) }

    func delServidor(_ linea: String) {
        guard var mensaje = MensajeHerramientas.leer(linea) else { return }
        // Una llamada que no ha podido ni leer, por ejemplo por larga, la contesta con un error sin número.
        guard let actual, let id = mensaje["id"] as? Int ?? (mensaje["error"] == nil ? nil : actual), abs(id) == actual else {
            // Lo que no contesta a una llamada, como la lista de herramientas.
            return alAgente(MensajeHerramientas.escribir(mensaje))
        }
        let resultado = MensajeHerramientas.texto(de: mensaje).map(ResultadoHerramientaAsistente.interpretar)
        if id > 0, resultado?.estado == .pendienteConfirmacion {
            permiso = Task { await decidir(actual, resultado?.confirmacion) }
            if llamadas[actual] == nil { permiso?.cancel() }
            return
        }
        if resultado?.estado == .pendienteConfirmacion { mensaje = MensajeHerramientas.negativa(actual, DecisionDePermiso.imposible.motivo) }
        mensaje["id"] = actual
        contestar(actual, mensaje)
    }

    /// Se ha acabado con ella: se le dice al agente, si aún la espera, y va la siguiente.
    private func contestar(_ id: Int, _ mensaje: [String: Any]) {
        if llamadas.removeValue(forKey: id) != nil { alAgente(MensajeHerramientas.escribir(mensaje)) }
        actual = nil
        seguir()
    }

    private func decidir(_ id: Int, _ confirmacion: ConfirmacionPendienteAsistente?) async {
        var decision = DecisionDePermiso.imposible
        if var confirmacion {
            // Sin efecto que contar, el servidor manda el título: la persona tiene que ver sobre qué actúa.
            if let argumentos = confirmacion.argumentos {
                confirmacion.impacto = ConfirmadorAccionAsistente.detallado(confirmacion.impacto, argumentos: argumentos)
            } else if let datos = llamadas[id].flatMap(Self.leer)?["arguments"] as? [String: Any] {
                confirmacion.impacto = ConfirmadorAccionAsistente.conLoQueFalta(confirmacion, de: datos)
            }
            decision = await preguntar(confirmacion)
        }
        permiso = nil
        guard decision == .permitido, var repetida = llamadas[id].flatMap(Self.leer) else {
            return contestar(id, MensajeHerramientas.negativa(id, decision.motivo))
        }
        var argumentos = repetida["arguments"] as? [String: Any] ?? [:]
        argumentos[Self.permisoFirmado] = confirmacion?.id
        repetida["arguments"] = argumentos
        llamar(-id, con: repetida)
    }

    /// El agente ya no la espera: si se estaba preguntando, se deja de preguntar.
    private func olvidar(_ id: Int) {
        llamadas[id] = nil
        cola.removeAll { $0 == id }
        if id == actual { permiso?.cancel() }
    }

    /// La sesión o el servidor se han ido.
    func cerrar() {
        cola = []
        for id in Array(llamadas.keys) { olvidar(id) }
    }
}
