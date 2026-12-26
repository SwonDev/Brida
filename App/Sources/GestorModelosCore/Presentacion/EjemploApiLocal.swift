//
//  EjemploApiLocal.swift — estado visible y ejemplos copiables de la API local
//
//  Reglas puras de presentación sin dependencias de SwiftUI: clasifican el estado
//  real del servidor (en marcha, parado, error o puerto ocupado), resuelven el
//  puerto efectivo y generan ejemplos mínimos válidos en curl y Python con la URL
//  y el modelo reales.
//

import Foundation
import OSLog

/// Estado visible de un servidor API local. Nunca depende solo del color: cada caso
/// aporta etiqueta en español claro y tono semántico.
public enum EstadoVisibleServidorApi: Sendable, Equatable {
    case enMarcha
    case parado
    case puertoOcupado(String)
    case error(String)

    public var etiqueta: String {
        switch self {
        case .enMarcha: TextosZona02e.t("barra.motor.estado.en-marcha")
        case .parado: TextosZona02e.t("core.ejemplo-api-local.parado")
        case .puertoOcupado: TextosZona02e.t("core.ejemplo-api-local.puerto-ocupado")
        case .error: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.error")
        }
    }

    public var mensajeError: String? {
        switch self {
        case .enMarcha, .parado: nil
        case let .puertoOcupado(mensaje), let .error(mensaje): mensaje
        }
    }

    public var esPuertoOcupado: Bool {
        if case .puertoOcupado = self { return true }
        return false
    }

    /// Clasifica el estado que informa el backend, distinguiendo el conflicto de puerto
    /// del resto de errores para que el usuario sepa exactamente qué pasa.
    public static func desde(_ estado: EstadoApiUnificada) -> EstadoVisibleServidorApi {
        switch estado {
        case .enMarcha:
            return .enMarcha
        case .parada:
            return .parado
        case let .error(codigo, mensaje):
            let codigoNorm = codigo.lowercased()
            let mensajeNorm = mensaje.folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "es_ES")
            )
            let esOcupado = codigoNorm == "puerto_ocupado"
                || codigoNorm == "puerto"
                || mensajeNorm.contains("puerto ocupado")
                || mensajeNorm.contains("puerto en uso")
                || mensajeNorm.contains("en uso") && mensajeNorm.contains("puerto")
                || mensajeNorm.contains("address already in use")
                || mensajeNorm.contains("eaddrinuse")
            return esOcupado ? .puertoOcupado(mensaje) : .error(mensaje)
        }
    }
}

/// Lenguaje seleccionable para el bloque de ejemplo mínimo de la API local.
public enum LenguajeEjemploApi: String, CaseIterable, Hashable, Sendable {
    case curl
    case python

    public var titulo: String {
        switch self {
        case .curl: "curl"
        case .python: "Python"
        }
    }
}

/// Generador puro de ejemplos mínimos y puerto efectivo para la API compatible con OpenAI.
public enum EjemploApiLocal {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "api-local")

    /// Resuelve el puerto a partir del entero del contrato o, en su defecto, de la URL base.
    public static func puertoEfectivo(puerto: Int?, baseUrl: String?) -> Int? {
        if let puerto, puerto > 0, puerto <= 65535 { return puerto }
        guard let baseUrl, let url = URL(string: baseUrl), let puertoUrl = url.port,
              puertoUrl > 0, puertoUrl <= 65535 else { return nil }
        return puertoUrl
    }

    /// Comando `curl` mínimo compatible con OpenAI. Sin claves: el endpoint es local.
    /// El modelo viaja codificado con `JSONEncoder` y escapado para comillas simples de shell.
    public static func curl(baseUrl: String, modelo: String) -> String {
        struct Cuerpo: Encodable {
            let model: String
            let messages: [[String: String]]
        }
        let cuerpo = Cuerpo(model: modelo, messages: [["role": "user", "content": TextosZona02e.t("core.ejemplo-api-local.hola")]])
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let datos = datosJson(cuerpo, con: codificador)
        let json = String(decoding: datos, as: UTF8.self)
        return "curl \(baseUrl)/chat/completions -H 'Content-Type: application/json' -d '\(escaparShell(json))'"
    }

    /// Cuerpo JSON del ejemplo. Si la codificación fallara, se registra y el ejemplo lleva `{}` como hasta
    /// ahora: el texto copiable sigue existiendo y el fallo queda en el registro con su causa.
    static func datosJson(_ cuerpo: some Encodable, con codificador: JSONEncoder) -> Data {
        do {
            return try codificador.encode(cuerpo)
        } catch {
            registro.error("No se pudo codificar el cuerpo del ejemplo curl: \(error.localizedDescription, privacy: .public)")
            return Data("{}".utf8)
        }
    }

    /// Ejemplo mínimo en Python usando el cliente oficial compatible con OpenAI.
    public static func python(baseUrl: String, modelo: String) -> String {
        let urlSegura = escaparPython(baseUrl)
        let modeloSeguro = escaparPython(modelo)
        return """
        from openai import OpenAI

        cliente = OpenAI(base_url="\(urlSegura)", api_key="local")
        respuesta = cliente.chat.completions.create(
            model="\(modeloSeguro)",
            messages=[{"role": "user", "content": "Hola"}],
        )
        print(respuesta.choices[0].message.content)
        """
    }

    /// Variables de entorno mínimas para conectar un cliente compatible con OpenAI.
    public static func configOpenAI(baseUrl: String, modelo: String) -> String {
        "OPENAI_BASE_URL=\(baseUrl)\nOPENAI_API_KEY=local\nOPENAI_MODEL=\(modelo)"
    }

    public static func ejemplo(_ lenguaje: LenguajeEjemploApi, baseUrl: String, modelo: String) -> String {
        switch lenguaje {
        case .curl: curl(baseUrl: baseUrl, modelo: modelo)
        case .python: python(baseUrl: baseUrl, modelo: modelo)
        }
    }

    /// Resumen de modelos para la fila de métricas de la API unificada.
    /// Devuelve `nil` con 0 o 1 modelo porque ese valor ya figura en «Modelo servido».
    public static func resumenModelosAdicionales(
        _ modelos: [String],
        presentar: (String) -> String = { $0 }
    ) -> String? {
        guard modelos.count > 1 else { return nil }
        return modelos.map(presentar).joined(separator: ", ")
    }

    private static func escaparShell(_ texto: String) -> String {
        texto.replacingOccurrences(of: "'", with: "'\\''")
    }

    private static func escaparPython(_ texto: String) -> String {
        texto
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}
