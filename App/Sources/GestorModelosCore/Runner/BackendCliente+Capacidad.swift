//
//  BackendCliente+Capacidad.swift — capacidad y calibración de memoria.
//
//  Las estimaciones y los techos proceden del backend. La calibración solo se
//  confirma con la huella preparada y la firma de `memoria.calibrar`.
//

import Foundation

extension BackendCliente {
    public func capacidad(reserva: ReservaCapacidad? = nil) async throws -> RespuestaCapacidad {
        guard let reserva else {
            return try await decodificarB12(.capacidad)
        }
        return try await decodificarB12(
            .capacidadConReserva,
            jsonStdin: try EntradaCapacidad(reserva: reserva).datosJSON()
        )
    }

    /// Preparación de solo lectura: el backend elige contextos y devuelve la huella.
    public func prepararCalibracionMemoria(modelo: String) async throws -> RespuestaCalibracionMemoria {
        try await decodificarB12(
            .memoriaCalibrar,
            jsonStdin: try EntradaCalibracionMemoria(modelo: modelo).datosJSON()
        )
    }

    /// Solo ejecuta el trabajo tras la firma local de la huella que se mostró.
    public func confirmarCalibracionMemoria(
        preparada: RespuestaCalibracionMemoria,
        firma: DatosFirmaBrida
    ) async throws -> RespuestaCalibracionMemoria {
        guard preparada.estado == "preparado",
              preparada.tipo == "calibrar_memoria",
              let modelo = preparada.modelo, !modelo.isEmpty,
              !preparada.contextos.isEmpty,
              let confirmacion = preparada.confirmacion,
              confirmacion.requerida, !confirmacion.confirmado,
              !confirmacion.huella.isEmpty, !firma.valor.isEmpty else {
            throw ErrorBackend.confirmacionInvalida
        }
        let entrada = EntradaCalibracionMemoria(
            modelo: modelo,
            contextos: preparada.contextos,
            confirmacion: EntradaConfirmacionCalibracion(huella: confirmacion.huella, firma: firma)
        )
        return try await decodificarB12(.memoriaCalibrar, jsonStdin: entrada.datosJSON())
    }
}
