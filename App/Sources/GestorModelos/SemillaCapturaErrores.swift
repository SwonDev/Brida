#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaErrores.swift — errores reales sembrados solo en capturas
//
//  `--error-simulado=decodificacion` (y solo con `--seccion`) produce un
//  `DecodingError` auténtico, decodificando una respuesta cuyo campo
//  `clasificacion` llega con un tipo distinto, y lo hace pasar por el mismo
//  camino que el cliente real: `ErrorCatalogo.datosInvalidos` en el
//  Explorador y `ErrorBackend.datosNoValidos` en Capacidad. Sirve para
//  fotografiar el estado de error sin tocar el backend ni los datos.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaErrores {
    /// Respuesta mínima con `clasificacion` numérica donde se espera texto.
    private struct RespuestaConClasificacion: Decodable {
        let clasificacion: String
    }

    static var activa: Bool {
        ArgumentosCaptura.esCaptura
            && ArgumentosCaptura.valor("error-simulado")?.lowercased() == "decodificacion"
    }

    /// El mismo `DecodingError.typeMismatch` que provoca un DTO desalineado.
    static func errorDecodificacion() -> Error {
        do {
            _ = try JSONDecoder().decode(RespuestaConClasificacion.self, from: Data(#"{"clasificacion":1}"#.utf8))
            return ErrorCatalogo.datosInvalidos("respuesta sin error de decodificación")
        } catch {
            return error
        }
    }

    /// Explorador: el error llega como lo envuelve `ClienteCatalogo.explorar`.
    @MainActor
    static func aplicarExplorador(proveedor: ProveedorCatalogo, en almacen: AlmacenExplorador) -> Bool {
        guard activa else { return false }
        let error = ErrorCatalogo.datosInvalidos(String(describing: errorDecodificacion()))
        var lista = almacen.estado(proveedor)
        lista.consulta = "qwen"
        lista.items = []
        lista.cursor = nil
        lista.fase = AlmacenExplorador.fase(para: error)
        switch proveedor {
        case .hf: almacen.hf = lista
        case .civitai: almacen.civitai = lista
        }
        return true
    }

    /// Capacidad: el error llega como lo envuelve `BackendCliente.decodificar`.
    @MainActor
    static func aplicarCapacidad(_ almacen: AlmacenApp) -> Bool {
        guard activa else { return false }
        let error = ErrorBackend.datosNoValidos(String(describing: errorDecodificacion()))
        almacen.capacidad.valor = nil
        almacen.capacidad.marca = nil
        almacen.capacidad.detalle = ErrorLegible.detalleTecnico(error)
        almacen.capacidad.fase = .error(AlmacenApp.texto(error))
        return true
    }
}
#endif
