//
//  BackendCliente+DescripcionImagen.swift — costura: «Describir imagen» sin red
//
//  La orden `describir-imagen <ruta> --json` viaja con la ruta por argv (nunca una cadena
//  de shell). Un fallo tipado (motor, modelo, imagen, memoria, plazo, cancelado…) sale con
//  código de salida distinto de cero y su sobre JSON; aquí se lee igualmente, porque la vista
//  necesita el código, el mensaje y la acción («instalar» cuando el motor falta), no un
//  error opaco. La descripción nunca descarga: el motor y los pesos los gestiona Brida.
//

import Foundation

/// Error tipado del contrato. `codigo`: entrada, motor, modelo, imagen, memoria, plazo,
/// cancelado, ejecucion, salida-no-valida u orden (los de `descripcion_imagen.py`).
public struct ErrorDescripcionImagen: Decodable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

/// Acción que la app ejecuta por su flujo firmado: instalar el motor que falta.
public struct AccionDescripcionImagen: Decodable, Sendable, Equatable {
    public let accion: String
    public let motor: String
}

/// Modelo que produjo la descripción: la revisión fijada del registro.
public struct ModeloDescripcionImagen: Decodable, Sendable, Equatable {
    public let repo: String
    public let revision: String
    public let papel: String?
}

/// Sobre de respuesta. El texto solo viene si la descripción es válida; la acción solo si
/// falta el motor. `duracion_s` es lo que tardó la generación en el runtime gestionado.
public struct RespuestaDescripcionImagen: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let texto: String?
    public let modelo: ModeloDescripcionImagen?
    public let duracionS: Double?
    public let accion: AccionDescripcionImagen?
    public let error: ErrorDescripcionImagen?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, texto, modelo, accion, error
        case duracionS = "duracion_s"
    }
}

extension BackendCliente {
    /// Describe una imagen guardada por Brida con el mlx-vlm gestionado, sin red. Devuelve
    /// el sobre aunque el backend salga con código de error: la vista necesita el código,
    /// el mensaje y la acción sugerida.
    @concurrent
    public func describirImagen(_ ruta: String) async throws -> RespuestaDescripcionImagen {
        let respuesta = try await ejecutor.ejecutar(.descripcionImagen(ruta), jsonStdin: nil)
        let valor: RespuestaDescripcionImagen
        do {
            valor = try JSONDecoder().decode(RespuestaDescripcionImagen.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-descripcion-imagen.respuesta-descripcion-no-cumple-contrato"))
        }
        guard valor.versionContrato == 1 else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-descripcion-imagen.respuesta-descripcion-no-cumple-contrato"))
        }
        return valor
    }
}
