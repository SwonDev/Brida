//
//  BackendCliente+PerfilesRendimiento.swift — informe y cambio de perfil de rendimiento
//
//  Todo pasa por `perfil-rendimiento` (`--json` para leer, `--json-stdin` para aplicar o revertir).
//  El error del backend vuelve tal cual, con su código y su mensaje.
//

import Foundation

extension BackendCliente {
    /// Lee los tres perfiles con su plan y su memoria prevista. No cambia nada.
    @concurrent
    public func perfilesRendimiento() async throws -> InformePerfilesRendimiento {
        let respuesta = try await ejecutor.ejecutar(.perfilesRendimiento, jsonStdin: nil)
        return try Self.decodificarInforme(respuesta.datos, salidaCorrecta: respuesta.codigoSalida == 0)
    }

    /// Aplica un perfil o revierte el último cambio. Devuelve el informe que confirma el backend.
    @concurrent
    public func cambiarPerfilRendimiento(_ accion: AccionPerfilRendimiento) async throws -> InformePerfilesRendimiento {
        let cuerpo = try JSONEncoder().encode(accion.cuerpo)
        let respuesta = try await ejecutor.ejecutar(.perfilesRendimientoCambio, jsonStdin: cuerpo)
        return try Self.decodificarInforme(respuesta.datos, salidaCorrecta: respuesta.codigoSalida == 0)
    }

    private static func decodificarInforme(_ datos: Data, salidaCorrecta: Bool) throws -> InformePerfilesRendimiento {
        if let sobre = try? JSONDecoder().decode(SobreErrorPerfilesRendimiento.self, from: datos),
           sobre.estado == "error" {
            let detalle = sobre.error ?? DetalleErrorPerfilesRendimiento(codigo: "desconocido", mensaje: TextosZona02e.t("core.backend-cliente-perfiles-rendimiento.error-sin-detalle"))
            throw ErrorBackend.fallo(codigo: detalle.codigo, mensaje: detalle.mensaje)
        }
        guard salidaCorrecta else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-perfiles-rendimiento.codigo-salida-distinto-cero"))
        }
        return try JSONDecoder().decode(InformePerfilesRendimiento.self, from: datos)
    }
}
