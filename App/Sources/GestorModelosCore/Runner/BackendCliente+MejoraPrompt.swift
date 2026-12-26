//
//  BackendCliente+MejoraPrompt.swift — costura: mejorar y traducir prompts del Estudio
//
//  La orden `mejora-prompt --json-stdin` viaja con el texto por stdin acotado. Un fallo tipado (ocupado,
//  sin-modelo, salida-no-valida…) sale con código de salida distinto de cero y su sobre JSON: aquí se lee
//  igualmente, porque la vista necesita el código y el mensaje, no un error opaco. La interfaz (vista
//  previa, deshacer, «traducir al generar») llega.
//

import Foundation

/// Operaciones del contrato `mejora-prompt` (versión 1). Los valores son los de `mejora_prompt.py`.
public enum OperacionMejoraPrompt: String, Encodable, Sendable, Equatable {
    case mejorar
    case traducirIngles = "traducir_ingles"
    case modeloEstado = "modelo_estado"
    case prepararModelo = "preparar_modelo"
    case describirModelo = "describir_modelo"
}

/// Modalidades del Estudio que admite la mejora.
public enum ModalidadMejoraPrompt: String, Encodable, Sendable, Equatable {
    case imagen, video, musica
}

/// Entrada del contrato. Los campos opcionales se omiten del JSON cuando son nulos.
public struct EntradaMejoraPrompt: Encodable, Sendable, Equatable {
    public let operacion: OperacionMejoraPrompt
    public let modalidad: ModalidadMejoraPrompt?
    public let texto: String?
    public let variante: Int?
    public let confirmarDescarga: Bool?
    public let idioma: String?
    public let id: String?
    public let nombre: String?
    public let tarjeta: [String: String]?

    public init(operacion: OperacionMejoraPrompt, modalidad: ModalidadMejoraPrompt? = nil,
                texto: String? = nil, variante: Int? = nil, confirmarDescarga: Bool? = nil,
                id: String? = nil, nombre: String? = nil, tarjeta: [String: String]? = nil) {
        self.operacion = operacion
        self.modalidad = modalidad
        self.texto = texto
        self.variante = variante
        self.confirmarDescarga = confirmarDescarga
        self.id = id
        self.nombre = nombre
        self.tarjeta = tarjeta
        if (operacion == .traducirIngles || operacion == .mejorar), let texto {
            self.idioma = DetectorIdiomaPrompt.detectar(texto)?.codigo
        } else {
            self.idioma = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case operacion, modalidad, texto, variante
        case confirmarDescarga = "confirmar_descarga"
        case idioma, id, nombre, tarjeta
    }

    public func encode(to codificador: any Encoder) throws {
        var c = codificador.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .versionContrato)
        try c.encode(operacion, forKey: .operacion)
        try c.encodeIfPresent(modalidad, forKey: .modalidad)
        try c.encodeIfPresent(texto, forKey: .texto)
        try c.encodeIfPresent(variante, forKey: .variante)
        try c.encodeIfPresent(confirmarDescarga, forKey: .confirmarDescarga)
        try c.encodeIfPresent(idioma, forKey: .idioma)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(nombre, forKey: .nombre)
        try c.encodeIfPresent(tarjeta, forKey: .tarjeta)
    }
}

public struct DescripcionGeneradaModelo: Decodable, Sendable, Equatable {
    public let resumen: String?
    public let uso: String?
    public let puntosFuertes: [String]
    public let limites: [String]
    public let arquitectura: String?
    public let licencia: String?
    public let memoria: String?

    enum CodingKeys: String, CodingKey {
        case resumen, uso, limites, arquitectura, licencia, memoria
        case puntosFuertes = "puntos_fuertes"
    }
}

/// Archivo que acompaña a un modelo: el que ve las imágenes o el borrador que lo acelera.
public struct PiezaModelo: Decodable, Sendable, Equatable, Identifiable {
    public let papel: String
    public let nombre: String
    public let repo: String?
    public let instalado: Bool
    public var id: String { "\(papel)-\(nombre)" }

    public init(papel: String, nombre: String, repo: String?, instalado: Bool) {
        self.papel = papel
        self.nombre = nombre
        self.repo = repo
        self.instalado = instalado
    }
}

public struct RespuestaDescripcionModelo: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let descripcion: DescripcionGeneradaModelo
    public let mensaje: String?
    /// Modelos de los que parte, según la ficha guardada junto a los pesos.
    public var bases: [String]?
    public var piezas: [PiezaModelo]?

    enum CodingKeys: String, CodingKey {
        case estado, descripcion, mensaje, bases, piezas
        case versionContrato = "version_contrato"
    }
}

/// Modelo que produjo el resultado: `origen` es `cargado`, `instalado` o `descarga`.
public struct ModeloMejoraPrompt: Decodable, Sendable, Equatable {
    public let ident: String
    public let origen: String?
}

/// Error tipado del contrato. `codigo`: entrada, ocupado, sin-modelo, salida-no-valida, motor, sin-nvme,
/// destino, descarga u orden.
public struct ErrorMejoraPrompt: Decodable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// Plan de `planificar` de descarga: lo que la app muestra para pedir la confirmación. La huella liga la confirmación
/// a este plan.
public struct PlanDescargaMejora: Decodable, Sendable, Equatable {
    public let ident: String
    public let repo: String
    public let revision: String
    public let tamGib: Double
    public let licencia: String
    public let destino: String
    public let huella: String

    enum CodingKeys: String, CodingKey {
        case ident, repo, revision, licencia, destino, huella
        case tamGib = "tam_gib"
    }
}

/// Acción que la app ejecuta por su flujo firmado, p. ej. cargar un modelo ya instalado.
public struct AccionMejoraPrompt: Decodable, Sendable, Equatable {
    public let accion: String
    public let ident: String
}

/// Sobre de respuesta. El texto original siempre viene de la entrada; el resultado solo si la mejora es válida.
public struct RespuestaMejoraPrompt: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let operacion: String
    public let estado: String
    public let textoOriginal: String?
    public let textoResultado: String?
    public let protegidosConservados: Int?
    public let modelo: ModeloMejoraPrompt?
    public let accionSugerida: AccionMejoraPrompt?
    public let planDescarga: PlanDescargaMejora?
    public let motivo: String?
    public let error: ErrorMejoraPrompt?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case operacion, estado
        case textoOriginal = "texto_original"
        case textoResultado = "texto_resultado"
        case protegidosConservados = "protegidos_conservados"
        case modelo
        case accionSugerida = "accion_sugerida"
        case planDescarga = "plan_descarga"
        case motivo, error
    }
}

extension BackendCliente {
    @concurrent
    public func describirModelo(id: String, nombre: String, tarjeta: [String: String]) async throws
        -> RespuestaDescripcionModelo {
        let entrada = EntradaMejoraPrompt(operacion: .describirModelo, id: id, nombre: nombre, tarjeta: tarjeta)
        let respuesta = try await ejecutor.ejecutar(.mejoraPrompt, jsonStdin: try JSONEncoder().encode(entrada))
        guard let valor = try? JSONDecoder().decode(RespuestaDescripcionModelo.self, from: respuesta.datos),
              valor.versionContrato == 1 else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-mejora-prompt.respuesta-descripcion-no-cumple-contrato"))
        }
        return valor
    }

    /// Mejora o traduce un prompt. Devuelve el sobre aunque el backend salga con código de error.
    public func mejorarPrompt(_ entrada: EntradaMejoraPrompt,
                              alProgreso: (@Sendable (ProgresoBackend) -> Void)? = nil) async throws
        -> RespuestaMejoraPrompt {
        let valor = try await decodificarRespuestaPrompt(entrada, alProgreso: alProgreso)
        if entrada.operacion == .traducirIngles, ["ok", "en_cache"].contains(valor.estado) {
            guard let original = entrada.texto?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let traducido = valor.textoResultado?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !traducido.isEmpty, traducido.caseInsensitiveCompare(original) != .orderedSame else {
                throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-mejora-prompt.traduccion-no-es-salida-valida-ingles"))
            }
            guard DetectorIdiomaPrompt.traduccionValida(traducido) else {
                throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-mejora-prompt.traduccion-no-es-salida-valida-ingles"))
            }
        }
        return valor
    }

    @concurrent
    private func decodificarRespuestaPrompt(_ entrada: EntradaMejoraPrompt,
                                            alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws
        -> RespuestaMejoraPrompt {
        let respuesta = try await ejecutor.ejecutar(.mejoraPrompt, jsonStdin: try JSONEncoder().encode(entrada),
                                                     alProgreso: alProgreso)
        guard let valor = try? JSONDecoder().decode(RespuestaMejoraPrompt.self, from: respuesta.datos) else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        return valor
    }
}
