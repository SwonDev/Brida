//
//  BackendCliente+Transferencia.swift — pausa, reanudación, cancelación y ajustes de descarga
//
//  Todo sale de la allowlist cerrada y pasa por el ejecutor inyectado (doble en
//  pruebas). Un sobre con `estado: error` se convierte en `ErrorBackend.fallo`
//  con el código y el mensaje del backend, para mostrarlos tal cual en su sitio.
//

import Foundation

extension BackendCliente {
    /// Pausa una descarga activa. El backend rechaza con `estado` y motivo si no la admite.
    public func pausarDescarga(id: String) async throws {
        _ = try await accionTransferencia(.trabajoPausar(id))
    }

    /// Reanuda una descarga pausada, conservando los tramos ya descargados.
    public func reanudarDescarga(id: String) async throws {
        _ = try await accionTransferencia(.trabajoReanudar(id))
    }

    /// Saca de la lista una descarga que ya acabó. Los archivos no se tocan.
    public func quitarDescarga(id: String) async throws {
        _ = try await accionTransferencia(.trabajoQuitar(id))
    }

    /// Cancela una descarga de la cola. La confirmación previa es responsabilidad de la app.
    public func cancelarDescargaDeCola(id: String) async throws {
        let respuesta = try await ejecutor.ejecutar(.descargaCancelar(id), jsonStdin: nil)
        try respuesta.comprobarSalida()
    }

    /// Lee los cinco ajustes de transferencia.
    @concurrent
    public func ajustesDescargas() async throws -> AjustesDescargas {
        let respuesta = try await ejecutor.ejecutar(.descargasAjustes, jsonStdin: nil)
        return try Self.ajustesDe(respuesta.datos, salidaCorrecta: respuesta.codigoSalida == 0)
    }

    /// Guarda un único ajuste y devuelve el estado completo que confirma el backend.
    @concurrent
    public func guardarAjusteDescarga(_ cambio: CambioAjusteDescarga) async throws -> AjustesDescargas {
        let cuerpo = try cambio.cuerpoJSON()
        let respuesta = try await ejecutor.ejecutar(.descargasAjustesGuardar, jsonStdin: cuerpo)
        return try Self.ajustesDe(respuesta.datos, salidaCorrecta: respuesta.codigoSalida == 0)
    }

    @concurrent
    private func accionTransferencia(_ orden: OrdenBackend) async throws -> RespuestaAccionDescarga {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        guard let valor = try? JSONDecoder().decode(RespuestaAccionDescarga.self, from: respuesta.datos) else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        if let error = valor.error {
            throw ErrorBackend.fallo(codigo: error.codigo, mensaje: error.mensaje)
        }
        guard valor.estado != "error", respuesta.codigoSalida == 0 else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        return valor
    }

    private static func ajustesDe(_ datos: Data, salidaCorrecta: Bool) throws -> AjustesDescargas {
        if let error = try? JSONDecoder().decode(RespuestaAccionDescarga.self, from: datos), let detalle = error.error {
            throw ErrorBackend.fallo(codigo: detalle.codigo, mensaje: detalle.mensaje)
        }
        guard salidaCorrecta else { throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-transferencia.ajustes-no-disponibles")) }
        do {
            let sobre = try JSONDecoder().decode(AjustesDescargas.Sobre.self, from: datos)
            guard sobre.estado == "ok", let ajustes = sobre.ajustes else {
                throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-transferencia.ajustes-no-disponibles"))
            }
            return ajustes
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
