//
//  BackendCliente+BusquedaWeb.swift — encender, apagar y usar la búsqueda en Internet
//

import Foundation

extension BackendCliente {
    /// Devuelve el sobre aunque la orden falle: quien llama enseña su mensaje.
    @concurrent
    public func busquedaWeb(_ entrada: EntradaBusquedaWeb) async throws -> RespuestaBusquedaWeb {
        let respuesta = try await ejecutor.ejecutar(.busquedaWeb, jsonStdin: try JSONEncoder().encode(entrada))
        let valor: RespuestaBusquedaWeb?
        do { valor = try JSONDecoder().decode(RespuestaBusquedaWeb.self, from: respuesta.datos) } catch { valor = nil }
        guard let valor, valor.versionContrato == 1 else {
            throw ErrorBackend.datosNoValidos(TextosBrida.texto(
                "busqueda-web.sin-contrato", respaldo: "Brida no ha entendido la respuesta de la búsqueda."))
        }
        return valor
    }
}
