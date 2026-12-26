//
//  ClienteCatalogo.swift — `explorar` y `planificar` sobre el runner de órdenes
//  cerradas
//
// Único camino de los exploradores hacia el backend. No hay URLSession, hosts
// ni URLs: el ejecutor recibe una orden de la allowlist y JSON acotado. Los
// estados 401/429 del proveedor llegan como errores tipados y la UI decide qué
// texto y qué acción mostrar.
//

import Foundation

public enum ErrorCatalogo: Error, Sendable, Equatable {
    case cuenta(mensaje: String)
    case limite(reintentarEn: Int?, mensaje: String)
    case noDisponible(String)
    case fallo(codigo: String, mensaje: String)
    case datosInvalidos(String)
}

public struct ClienteCatalogo: Sendable {
    private let ejecutor: any EjecutorBackend

    public init(ejecutor: any EjecutorBackend = BackendProcessRunner()) {
        self.ejecutor = ejecutor
    }

    public func explorar(_ solicitud: SolicitudExplorar) async throws -> RespuestaExplorar {
        let entrada = try Self.entrada(solicitud)
        let respuesta = try await ejecutor.ejecutar(.explorar, jsonStdin: entrada)
        let valor: RespuestaExplorar
        do {
            // Sin conexión, sin cuenta o con el límite agotado sale con código 1 y lo dice en su respuesta.
            valor = try JSONDecoder().decode(RespuestaExplorar.self, from: respuesta.datos)
        } catch {
            guard respuesta.codigoSalida == 0 else { throw Self.fallo(respuesta) }
            throw ErrorCatalogo.datosInvalidos(String(describing: error))
        }
        try comprobar(valor.estado, error: valor.error, reintento: valor.retryAfterS)
        guard respuesta.codigoSalida == 0 else { throw Self.fallo(respuesta) }
        return valor
    }

    /// Solo prepara el plan. Aquí no se descarga, se instala ni se ejecuta.
    public func planificar(_ entrada: EntradaPlanCatalogo) async throws -> RespuestaPlan {
        let valor = try await planificarDetallado(entrada)
        if valor.estado == .noDisponible {
            throw ErrorCatalogo.noDisponible(
                Self.mensaje(valor.error, porDefecto: TextosZona02e.t("core.cliente-catalogo.destino-o-archivo-no-estan-disponibles")))
        }
        return valor
    }

    /// Igual que `planificar`, pero conserva la respuesta de `no_disponible`:
    /// ese plan trae el motor y su motivo, que la ficha muestra con su acción.
    /// Solo lanza en fallos de transporte, cuenta o contrato.
    public func planificarDetallado(_ entrada: EntradaPlanCatalogo) async throws -> RespuestaPlan {
        let respuesta = try await ejecutor.ejecutar(.planificar(entrada: entrada.json), jsonStdin: nil)
        guard let valor = try? JSONDecoder().decode(RespuestaPlan.self, from: respuesta.datos) else {
            if respuesta.codigoSalida != 0 {
                throw Self.fallo(respuesta)
            }
            throw ErrorCatalogo.datosInvalidos("La respuesta del plan no es válida")
        }
        // El CLI sale con 1 cuando el plan no está disponible, pero publica el
        // objeto completo; un `listo` con código distinto de cero sí es un fallo.
        if respuesta.codigoSalida != 0, valor.estado == .listo {
            throw Self.fallo(respuesta)
        }
        switch valor.estado {
        case .requiereCuenta:
            throw ErrorCatalogo.cuenta(mensaje: Self.mensaje(valor.error, porDefecto: TextosZona02e.t("core.cliente-catalogo.cuenta-proveedor-no-esta-vinculada")))
        case .error:
            // Conserva el código del backend (`red`, `hf`, `espacio`…) para que la
            // vista diga «sin conexión» o «sin espacio» sin adivinar por el texto
            // del mensaje.
            let codigo: String
            if case let .fallo(codigoBackend, _) = valor.error, !codigoBackend.isEmpty {
                codigo = codigoBackend
            } else {
                codigo = "plan"
            }
            throw ErrorCatalogo.fallo(codigo: codigo,
                                      mensaje: Self.mensaje(valor.error, porDefecto: TextosZona02e.t("core.cliente-catalogo.no-pudo-preparar-plan")))
        case .listo, .noDisponible, .requiereAceptacion:
            // ACE Music: un plan en `requiere_aceptacion` se devuelve tal cual (con su
            // `licencia_pesos`) para que la cola de descargas muestre la ficha y ofrezca la
            // aceptación; no es un fallo terminal ni se resuelve aquí.
            return valor
        }
    }

    /// Lo que contó el servicio; si no contó nada, que falló.
    private static func fallo(_ respuesta: RespuestaRunner) -> ErrorCatalogo {
        guard case let .fallo(codigo, mensaje)? = respuesta.motivo else {
            return .fallo(codigo: "runner", mensaje: "código de salida \(respuesta.codigoSalida)")
        }
        return .fallo(codigo: codigo, mensaje: mensaje)
    }

    private func comprobar(
        _ estado: EstadoExplorar, error: ErrorContrato, reintento: Int?
    ) throws {
        switch estado {
        case .ok, .sinResultados:
            if case let .fallo(codigo, mensaje) = error {
                throw ErrorCatalogo.fallo(codigo: codigo, mensaje: mensaje)
            }
        case .requiereCuenta:
            throw ErrorCatalogo.cuenta(
                mensaje: Self.mensaje(error, porDefecto: TextosZona02e.t("core.cliente-catalogo.proveedor-exige-cuenta-o-condiciones-aceptadas"))
            )
        case .rateLimit:
            throw ErrorCatalogo.limite(
                reintentarEn: reintento,
                mensaje: Self.mensaje(error, porDefecto: TextosZona02e.t("core.cliente-catalogo.proveedor-ha-limitado-peticiones"))
            )
        case .noDisponible:
            throw ErrorCatalogo.noDisponible(
                Self.mensaje(error, porDefecto: TextosZona02e.t("core.cliente-catalogo.proveedor-no-esta-disponible-ahora"))
            )
        case .error:
            throw ErrorCatalogo.fallo(
                codigo: "catalogo",
                mensaje: Self.mensaje(error, porDefecto: TextosZona02e.t("core.cliente-catalogo.no-pudo-leer-catalogo"))
            )
        }
    }

    /// El backend rechaza los campos del otro proveedor. Codable emite todas
    /// las claves (con null), así que el objeto no seleccionado se deja vacío.
    private static func entrada(_ solicitud: SolicitudExplorar) throws -> Data {
        let datos = try JSONEncoder().encode(solicitud)
        guard var objeto = (try JSONSerialization.jsonObject(with: datos)) as? [String: Any] else {
            throw ErrorCatalogo.datosInvalidos("La solicitud no tiene el formato esperado")
        }
        switch solicitud.proveedor {
        case .hf: objeto["filtros_civitai"] = [String: Any]()
        case .civitai:
            objeto["filtros_hf"] = [String: Any]()
            // El DTO de lectura expone estos IDs como texto; el backend los
            // exige enteros. Solo se convierten cadenas numéricas ya recibidas
            // de `explorar`.
            if var referencia = objeto["referencia"] as? [String: Any] {
                for clave in ["modelo_id", "version_id", "file_id"] {
                    if let texto = referencia[clave] as? String, let numero = Int(texto) {
                        referencia[clave] = numero
                    }
                }
                objeto["referencia"] = referencia
            }
        }
        return try JSONSerialization.data(withJSONObject: objeto)
    }

    private static func mensaje(_ error: ErrorContrato, porDefecto: String) -> String {
        if case let .fallo(_, texto) = error, !texto.isEmpty { return texto }
        return porDefecto
    }
}
