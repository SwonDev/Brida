//
//  BackendCliente.swift — cliente tipado sobre el runner de órdenes cerradas
//
//  El runner se expone como protocolo (`EjecutorBackend`) para poder sustituirlo
//  por un doble en pruebas. `BackendCliente` descodifica las respuestas
//  `estado-app` y `motores` en DTOs y convierte el sobre de error en un error
//  tipado. Solo ejecuta órdenes de lectura: no expone ninguna mutación.
//

import Foundation

/// Parte del `BackendProcessRunner` que necesita el cliente (inyectable en pruebas).
public protocol EjecutorBackend: Sendable {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner
}

public extension EjecutorBackend {
    /// Compatibilidad para ejecutores que no necesitan emitir progreso.
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?,
                  alProgreso: (@Sendable (ProgresoBackend) -> Void)?) async throws -> RespuestaRunner {
        try await ejecutar(orden, jsonStdin: jsonStdin)
    }
}

extension BackendProcessRunner: EjecutorBackend {}

/// Error de alto nivel del cliente: el backend declaró fallo o la respuesta no sirve.
public enum ErrorBackend: Error, Sendable, Equatable {
    case fallo(codigo: String, mensaje: String)
    case datosNoValidos(String)
    /// La confirmación no coincide con el objetivo y los valores que se muestran.
    case confirmacionInvalida
}

extension ErrorBackend {
    /// Código con el que el backend rechaza una confirmación ausente o con otra huella.
    public static let codigoConfirmacion = "confirmacion"
}

/// Cliente de solo lectura para las secciones Inicio e Inventario.
public struct BackendCliente: Sendable {
    /// Acceso interno para las extensiones tipadas de acciones; la capa de UI
    /// nunca recibe el ejecutor crudo, solo los DTO de cada orden.
    let ejecutor: any EjecutorBackend

    /// El de toda la app: cada pantalla crea su cliente, y así dos que piden lo mismo a la vez comparten la consulta.
    private static let deLaApp = LecturasEnVuelo(BackendProcessRunner())

    /// Sin `ejecutor`, el de la app.
    public init(ejecutor: (any EjecutorBackend)? = nil) {
        self.ejecutor = ejecutor.map { $0 as? LecturasEnVuelo ?? LecturasEnVuelo($0) } ?? Self.deLaApp
    }

    /// La navegación de licencia se resuelve en backend a partir de IDs cerrados; la URL del plan
    /// nunca pasa al proceso y la salida no puede contener query ni fragmento.
    @concurrent
    public func prepararLicencia(proveedor: String, recurso: String) async throws -> URL {
        let respuesta = try await ejecutor.ejecutar(
            .licenciaNavegadorAbrir(proveedor: proveedor, recurso: recurso), jsonStdin: nil
        )
        guard respuesta.codigoSalida == 0 else {
            throw respuesta.motivo ?? ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente.no-pudo-preparar-pagina-licencia"))
        }
        let destino = try JSONDecoder().decode(RespuestaDestinoLicencia.self, from: respuesta.datos)
        guard destino.estado == "ok", let url = URL(string: destino.url),
              url.scheme == "https", url.query == nil, url.fragment == nil else {
            throw ErrorBackend.datosNoValidos(destino.error?.mensaje ?? TextosZona02e.t("core.backend-cliente.destino-licencia-no-es-valido"))
        }
        return url
    }

    public func estadoApp() async throws -> RespuestaEstadoApp {
        try await decodificar(.estadoApp)
    }

    /// Registros acotados y redactados. El nombre del servidor nunca viaja en una cadena de shell.
    public func logs(servidor: String, lineas: Int = 80) async throws -> RespuestaLogsServidor {
        try await decodificar(.logs(servidor: servidor, lineas: lineas))
    }

    public func estadoFirma() async throws -> RespuestaEstadoFirmaBrida {
        try await decodificar(.firmaEstado)
    }

    @concurrent
    public func registrarFirma(_ entrada: EntradaRegistrarFirmaBrida) async throws -> RespuestaEstadoFirmaBrida {
        let respuesta = try await ejecutor.ejecutar(.firmaRegistrar, jsonStdin: entrada.datosJSON())
        try respuesta.comprobarSalida()
        let valor = try JSONDecoder().decode(RespuestaEstadoFirmaBrida.self, from: respuesta.datos)
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }

    @concurrent
    public func registrarClavePruebas(_ entrada: EntradaRegistrarPruebasBrida) async throws
        -> RespuestaEstadoFirmaBrida {
        let respuesta = try await ejecutor.ejecutar(.firmaPruebasRegistrar, jsonStdin: entrada.datosJSON())
        try respuesta.comprobarSalida()
        let valor = try JSONDecoder().decode(RespuestaEstadoFirmaBrida.self, from: respuesta.datos)
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }

    @concurrent
    public func revocarOperador(firma: DatosFirmaBrida) async throws -> RespuestaRevocarOperadorBrida {
        let entrada = EntradaRevocarOperadorBrida(firma: firma)
        let respuesta = try await ejecutor.ejecutar(.firmaOperadorRevocar, jsonStdin: entrada.datosJSON())
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaRevocarOperadorBrida.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    @concurrent
    public func registrarOperador(clavePublica: String, firma: DatosFirmaBrida? = nil) async throws
        -> RespuestaRegistrarOperadorBrida {
        let entrada = EntradaRegistrarOperadorBrida(clavePublica: clavePublica, firma: firma)
        let respuesta = try await ejecutor.ejecutar(.firmaOperadorRegistrar, jsonStdin: entrada.datosJSON())
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaRegistrarOperadorBrida.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// ACE Music: la persona acepta explícitamente la licencia local de los pesos de un motor.
    /// Brida nunca la acepta por su cuenta; este método solo envía la confirmación de la persona
    /// (`aceptado: true`) al verbo `licencia-modelo aceptar`. El backend la guarda y la descarga
    /// puede replanificarse después.
    @concurrent
    public func aceptarLicenciaLocal(repo: String, nota: String = "") async throws {
        let json = try JSONSerialization.data(withJSONObject: ["aceptado": true, "nota": nota])
        let respuesta = try await ejecutor.ejecutar(.licenciaModeloAceptar(repo), jsonStdin: json)
        try respuesta.comprobarSalida()
    }

    public func motores() async throws -> RespuestaMotores {
        try await decodificar(.motores)
    }

    public func harnesses() async throws -> RespuestaHarnesses {
        try await decodificar(.harnesses)
    }

    public func actividad() async throws -> RespuestaActividad {
        try await decodificar(.actividad)
    }

    /// Desglose de la biblioteca. Solo lectura: la propuesta de limpieza que trae
    /// es informativa y la app nunca la ejecuta.
    public func almacenamiento() async throws -> RespuestaAlmacenamiento {
        try await decodificar(.almacenamiento)
    }

    /// Peticiones en curso. No hay sondeo aquí: lo decide la capa de UI.
    public func peticiones() async throws -> RespuestaPeticiones {
        try await decodificar(.peticiones)
    }

    /// Cancela una sola petición, por instancia e ID. Exige la confirmación
    /// ligada a esa instancia y ese ID; sin ella la orden nunca se lanza.
    public func abortarPeticion(
        instancia: String, id: String, confirmacion: ConfirmacionMutacion
    ) async throws -> RespuestaAbortarPeticion {
        guard confirmacion.corresponde(objetivo: instancia, valores: [id]) else {
            throw ErrorBackend.confirmacionInvalida
        }
        return try await decodificar(.abortarPeticion(instancia: instancia, id: id))
    }

    /// Benchmarks publicados por el backend. Respuesta sin sobre de contrato.
    @concurrent
    public func medidas() async throws -> RespuestaMedidas {
        let respuesta = try await ejecutor.ejecutar(.medidas, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaMedidas.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    @concurrent
    private func decodificar<T: Decodable>(_ orden: OrdenBackend) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(T.self, from: respuesta.datos)
            try comprobarError(valor)
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Variante `busqueda_semantica` y `uso` con stdin: comparte la
    /// comprobación del sobre de error.
    @concurrent
    func decodificarB12<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data? = nil) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(T.self, from: respuesta.datos)
            try comprobarError(valor)
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// El contrato declara `error:null` en éxito; un objeto exige fallo visible.
    private func comprobarError(_ valor: Any) throws {
        let espejo = Mirror(reflecting: valor)
        guard let error = espejo.children.first(where: { $0.label == "error" })?.value as? ErrorContrato,
              case let .fallo(codigo, mensaje) = error else { return }
        throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
    }
}

private struct RespuestaDestinoLicencia: Decodable {
    struct Error: Decodable { let mensaje: String }
    let estado: String
    let url: String
    let error: Error?
}
