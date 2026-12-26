//
//  BackendCliente+BenchmarkYLimpieza.swift — `benchmark-ejecutar`, `motores-descubrir`,
//  `actualizaciones`, `actualizar-modelo` y `limpieza` (lectura + confirmación)
//
//  Lectura: `decodificar()` nunca falla por contenido; el estado y el error del
//  backend se conservan tal cual en el DTO. Tanto `marcar como error` como la
//  confirmación por huella siguen el mismo patrón de `plan ejecutar`: sin
//  huella no se lanza nada (falla «confirmacion»); con la huella correcta se
//  envía por stdin y el DTO conserva el estado del ejecutante.
//
//  Nunca se lanza una acción destructiva ni una actualización sin huella:
//  la app la ofrece como preparación y la persona confirma.
//
import Foundation

extension BackendCliente {
    /// Descubrimiento de motores (lectura; no instala nada).
    public func motoresDescubrir() async throws -> RespuestaMotoresDescubrir {
        try await decodificar(.motoresDescubrir, jsonStdin: nil)
    }

    /// Novedades de X (lectura; no instala nada).
    public func novedadesX() async throws -> RespuestaNovedadesX {
        try await decodificar(.novedadesX, jsonStdin: nil)
    }

    /// Revisión de lo instalado (lectura; nunca descarga).
    public func actualizaciones() async throws -> RespuestaActualizaciones {
        try await decodificar(.actualizaciones, jsonStdin: nil)
    }

    /// Prepara la limpieza (solo lectura; nunca borra).
    public func limpiezaPreparar(tipos: [String]? = nil, diasSinUso: Int? = nil,
                                 incluirHuerfanos: Bool? = nil, seleccion: [String]? = nil, repos: [String]? = nil)
        async throws -> RespuestaLimpiezaPreparar
    {
        let entrada = EntradaLimpieza(tipos: tipos, diasSinUso: diasSinUso,
                                      incluirHuerfanos: incluirHuerfanos, seleccion: seleccion, repos: repos)
        return try await decodificar(.limpiezaPreparar, jsonStdin: try entrada.datosJSON())
    }

    /// Ejecuta la limpieza con la huella de la selección (acción destructiva).
    public func limpiezaEjecutar(tipos: [String]? = nil, diasSinUso: Int? = nil,
                                 incluirHuerfanos: Bool? = nil, seleccion: [String], repos: [String]? = nil,
                                 huella: String, firma: DatosFirmaBrida) async throws -> RespuestaLimpiezaEjecutar
    {
        guard !huella.isEmpty else {
            throw ErrorBackend.fallo(
                codigo: ErrorBackend.codigoConfirmacion,
                mensaje: TextosZona02e.t("core.backend-cliente-b16-b19.limpieza-no-trae-huella-servicio-local"))
        }
        let entrada = EntradaLimpieza(tipos: tipos, diasSinUso: diasSinUso,
                                      incluirHuerfanos: incluirHuerfanos, seleccion: seleccion, repos: repos,
                                      huella: huella, confirmado: true, firma: firma)
        return try await decodificar(.limpiezaEjecutar, jsonStdin: try entrada.datosJSON())
    }

    /// Prepara la actualización (no descarga nada; conserva la huella).
    public func actualizarModeloPreparar(modeloId: String) async throws -> RespuestaActualizarModelo {
        let entrada = EntradaActualizarModelo(modeloId: modeloId)
        return try await decodificar(.actualizarModelo, jsonStdin: try entrada.datosJSON())
    }

    /// Ejecuta la actualización con la huella de la preparación.
    public func actualizarModeloEjecutar(modeloId: String, huella: String, firma: DatosFirmaBrida) async throws -> RespuestaActualizarModelo {
        guard !huella.isEmpty else {
            throw ErrorBackend.fallo(
                codigo: ErrorBackend.codigoConfirmacion,
                mensaje: TextosZona02e.t("core.backend-cliente-b16-b19.actualizacion-no-trae-huella-servicio-local"))
        }
        let entrada = EntradaActualizarModelo(modeloId: modeloId, huella: huella, confirmado: true, firma: firma)
        return try await decodificar(.actualizarModelo, jsonStdin: try entrada.datosJSON())
    }

    /// Activa o quita una mejora. Con una entrada sin confirmación no cambia ni descarga nada.
    public func mejoraModelo(_ entrada: EntradaMejoraModelo) async throws -> RespuestaMejoraModelo {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try await decodificar(.mejoraModelo, jsonStdin: try codificador.encode(entrada))
    }

    /// Decodifica la respuesta del runner a su DTO sin inventar datos: el estado
    /// y el error del backend se conservan (nunca se pierden ni se reescriben).
    @concurrent
    private func decodificar<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
