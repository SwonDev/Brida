//
//  BackendCliente+Componentes.swift — resolución firmada de componentes del Estudio.
//

import Foundation

extension BackendCliente {
    /// Resuelve los componentes de un modelo y prepara un plan de `planificar`
    /// por archivo. La preparación no descarga pesos; la segunda llamada
    /// requiere firma.
    public func resolverComponentes(modelo: String, plantilla: PlantillaGenerar?) async throws
        -> RespuestaComponentes
    {
        let entrada = EntradaResolverComponentes(modelo: modelo, plantilla: plantilla)
        return try await componentes(try JSONEncoder().encode(entrada))
    }

    /// Lo que falta para usar algo que aún no está instalado, con sus condiciones. Si no se puede preparar la descarga
    /// —falta aceptar la licencia o no cabe—, el motivo viene en `error` y las condiciones siguen estando.
    @concurrent
    public func resolverLote(_ lote: String) async throws -> RespuestaComponentes {
        let entrada = try JSONEncoder().encode(EntradaResolverLote(lote: lote))
        let respuesta = try await ejecutor.ejecutar(.generarComponentes, jsonStdin: entrada)
        if let valor = try? JSONDecoder().decode(RespuestaComponentes.self, from: respuesta.datos), !valor.condiciones.isEmpty {
            return valor
        }
        return try Self.comprobada(respuesta)
    }

    /// Firma una vez la huella del grupo devuelto por la primera llamada
    /// `componentes`.
    public func confirmarComponentes(grupoId: String, huella: String, firma: DatosFirmaBrida) async throws
        -> RespuestaComponentes
    {
        guard !grupoId.isEmpty, !huella.isEmpty else {
            throw ErrorBackend.fallo(codigo: ErrorBackend.codigoConfirmacion,
                                     mensaje: TextosZona02e.t("core.backend-cliente-b29.grupo-componentes-no-trae-huella-confirmable"))
        }
        let entrada = EntradaConfirmarComponentes(grupoId: grupoId, huella: huella, firma: firma)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try await componentes(codificador.encode(entrada))
    }

    private func componentes(_ jsonStdin: Data) async throws -> RespuestaComponentes {
        try Self.comprobada(try await ejecutor.ejecutar(.generarComponentes, jsonStdin: jsonStdin))
    }

    private static func comprobada(_ respuesta: RespuestaRunner) throws -> RespuestaComponentes {
        let valor: RespuestaComponentes = try leida(respuesta)
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }

    /// Lee la respuesta de una orden; un error declarado en el sobre manda sobre el código de salida.
    static func leida<Valor: Decodable>(_ respuesta: RespuestaRunner) throws -> Valor {
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(Valor.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
