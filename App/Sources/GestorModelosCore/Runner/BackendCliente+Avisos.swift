//
//  BackendCliente+Avisos.swift — acciones sobre los avisos del vigilante
//
//  Reutiliza los mismos verbos tipados que el panel (`modelos-control avisos
//  reintentar|descartar|recargar`). El caso y el chat se validan aquí con la
//  misma forma que el menú vivo; nunca hay shell ni texto libre.
//

import Foundation

/// Resultado de una acción sobre un aviso: el backend responde texto plano.
public struct ResultadoAvisoBrida: Sendable, Equatable {
    public let correcto: Bool
    public let salida: String

    public init(correcto: Bool, salida: String) {
        self.correcto = correcto
        self.salida = salida
    }
}

public enum ErrorAvisoBrida: Error, Sendable, Equatable {
    case identificadorInvalido
}

extension BackendCliente {
    /// Reintenta una prueba pesada agotada (la próxima ventana ociosa la recoge).
    public func reintentarAviso(caso: String) async throws -> ResultadoAvisoBrida {
        guard let caso = AvisoVigilante.caso(caso) else { throw ErrorAvisoBrida.identificadorInvalido }
        return try await ejecutarAviso(.avisosReintentar(caso))
    }

    /// Descarta el aviso de un caso agotado; su historial se conserva.
    public func descartarAviso(caso: String) async throws -> ResultadoAvisoBrida {
        guard let caso = AvisoVigilante.caso(caso) else { throw ErrorAvisoBrida.identificadorInvalido }
        return try await ejecutarAviso(.avisosDescartar(caso))
    }

    /// Vuelve a cargar un chat que no respondía.
    public func recargarAviso(chat: String) async throws -> ResultadoAvisoBrida {
        guard let chat = AvisoVigilante.chat(chat) else { throw ErrorAvisoBrida.identificadorInvalido }
        return try await ejecutarAviso(.avisosRecargar(chat))
    }

    /// Ejecuta la acción que propone (`reintentar:<caso>`, `recargar:<chat>` o
    /// `reparar-rutas`). La comparten el centro y las notificaciones.
    @discardableResult
    public func ejecutarAccionVigilante(_ accion: String) async throws -> ResultadoAvisoBrida? {
        if accion.hasPrefix("reintentar:") {
            return try await reintentarAviso(caso: String(accion.dropFirst("reintentar:".count)))
        }
        if accion.hasPrefix("recargar:") {
            return try await recargarAviso(chat: String(accion.dropFirst("recargar:".count)))
        }
        if accion == "reparar-rutas" {
            return try await repararRutas()
        }
        return nil
    }

    private func ejecutarAviso(_ orden: OrdenBackend) async throws -> ResultadoAvisoBrida {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        let salida = String(decoding: respuesta.datos, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ResultadoAvisoBrida(correcto: respuesta.codigoSalida == 0, salida: salida)
    }

    /// Repara las rutas muertas que detectó el vigilante. El contrato trae un
    /// `mensaje` legible; se muestra tal cual.
    @concurrent
    public func repararRutas() async throws -> ResultadoAvisoBrida {
        let resultado = try await ejecutarAviso(.repararRutas)
        return ResultadoAvisoBrida(correcto: resultado.correcto,
                                   salida: Self.mensajeDeContrato(resultado.salida) ?? resultado.salida)
    }

    /// El contrato de `reparar-rutas` trae `mensaje`; si no viene, se muestra la salida cruda.
    private static func mensajeDeContrato(_ texto: String) -> String? {
        guard let datos = texto.data(using: .utf8) else { return nil }
        let objeto: [String: Any]
        do {
            guard let decodificado = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
                return nil
            }
            objeto = decodificado
        } catch {
            return nil
        }
        guard let mensaje = objeto["mensaje"] as? String else { return nil }
        return mensaje
    }

}
