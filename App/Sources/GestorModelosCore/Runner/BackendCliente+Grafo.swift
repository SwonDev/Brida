import Foundation

public struct NodoGrafoConsulta: Codable, Sendable, Equatable {
    /// Lo que se sabe de una medida, un ajuste aprendido, un fallo, un hallazgo o una mejora: cada tipo llena los suyos.
    public struct Datos: Codable, Sendable, Equatable {
        public let fecha, prueba, operacion, clase, archivo, motivo, medida, texto: String?
        public let contexto: Int?
        public let bytes: Int64?
        public let tokS, ttftS, baseGib, kvKibPorToken, picoGib: Double?
        /// De una mejora activada, la velocidad en la misma prueba sin ella y con ella.
        public let antesTokS, ahoraTokS: Double?
        /// En un fallo, si algo posterior ya lo arregló.
        public let enDisco, guardado, resuelta: Bool?
        /// En una mejora: si el modelo ya la usa, si espera a poder probarse y si el motor de ahora no la lee.
        public let aplicada, enEspera, otroMotor: Bool?

        enum CodingKeys: String, CodingKey {
            case fecha, prueba, operacion, clase, archivo, motivo, medida, texto, guardado, resuelta, contexto, bytes, aplicada
            case tokS = "tok_s", ttftS = "ttft_s", baseGib = "base_gib", kvKibPorToken = "kv_kib_por_token"
            case picoGib = "pico_gib", enDisco = "en_disco", enEspera = "en_espera", otroMotor = "otro_motor"
            case antesTokS = "antes_tok_s", ahoraTokS = "ahora_tok_s"
        }
    }

    /// Lo que se puede hacer con una mejora, un hallazgo o un archivo.
    public struct Accion: Codable, Sendable, Equatable {
        public let tipo: String
        public let repo, motor, ruta, url, clase: String?
        public let activar: Bool?
    }

    public let id, tipo: String
    public let etiqueta: String?
    public let bytes: Int64?
    public let datos: Datos?
    public let accion: Accion?
}

public struct RelacionGrafoConsulta: Codable, Sendable, Equatable, Identifiable {
    /// Lo que se sabe de la propia relación. De un programa, si lo usa o lo tiene puesto (`conectado`); de un motor,
    /// si es el elegido, si es el que responde ahora (y por qué, si no es el elegido), si está instalado o se puede
    /// instalar, por qué está bloqueado y a cuánto va aquí con el modelo.
    public struct Uso: Codable, Sendable, Equatable {
        public let enUso, conectado, elegido, instalado, instalable: Bool?
        public let ultima, bloqueo, causaBloqueo, causaRespaldo: String?
        public let peticiones: Int?
        public let tokS: Double?

        enum CodingKeys: String, CodingKey {
            case ultima, peticiones, conectado, elegido, instalado, instalable, bloqueo, enUso = "en_uso", tokS = "tok_s"
            case causaBloqueo = "causa_bloqueo", causaRespaldo = "causa_respaldo"
        }
    }

    public let tipo: String
    public let sentido: String
    public let nodo: NodoGrafoConsulta
    public let estado: String
    public let datos: Uso?

    public var id: String { "\(sentido):\(tipo):\(nodo.id)" }

    enum CodingKeys: String, CodingKey { case tipo, sentido, nodo, estado, datos }
}

public struct RespuestaGrafoConsulta: Codable, Sendable, Equatable {
    public let versionContrato: Int?
    public let estado: String
    public let error: [String: String]?
    public let id: String?
    public let nodo: NodoGrafoConsulta?
    public let relaciones: [RelacionGrafoConsulta]?
    public let siguienteCursor: Int?
    enum CodingKeys: String, CodingKey {
        case estado, error, id, nodo, relaciones
        case versionContrato = "version_contrato"
        case siguienteCursor = "siguiente_cursor"
    }
}

extension BackendCliente {
    @concurrent
    public func consultarGrafo(_ id: String, cursor: Int = 0) async throws -> RespuestaGrafoConsulta {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.unicodeScalars.count <= 1024 else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-grafo.identificador-grafo-no-es-valido"))
        }
        guard cursor >= 0 else { throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-grafo.cursor-relaciones-no-es-valido")) }
        let entrada = try JSONSerialization.data(withJSONObject: ["version_contrato": 1, "id": id, "limite": 500, "cursor": cursor])
        let salida = try await ejecutor.ejecutar(.grafoConsultar, jsonStdin: entrada)
        // Una entidad que Brida no conoce sale con código 1 y lo dice en su respuesta: primero se lee.
        let respuesta: RespuestaGrafoConsulta
        do {
            respuesta = try JSONDecoder().decode(RespuestaGrafoConsulta.self, from: salida.datos)
        } catch where salida.codigoSalida != 0 {
            throw ErrorBackend.datosNoValidos("código de salida \(salida.codigoSalida)")
        }
        guard respuesta.estado == "ok" else {
            throw ErrorBackend.fallo(codigo: respuesta.error?["codigo"] ?? "grafo",
                                     mensaje: respuesta.error?["mensaje"] ?? TextosZona02e.t("core.backend-cliente-grafo.no-pudieron-leer-relaciones"))
        }
        guard salida.codigoSalida == 0, respuesta.versionContrato == 1, respuesta.id == id, respuesta.nodo?.id == id,
              respuesta.relaciones != nil,
              respuesta.siguienteCursor.map({ $0 > cursor }) ?? true else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-grafo.respuesta-grafo-no-cumple-contrato"))
        }
        return respuesta
    }
}
