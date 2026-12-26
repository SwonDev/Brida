//
//  BackendCliente+TextoEstudio.swift — costura del Estudio de Texto: texto local
//
//  La orden `texto-estudio --json-stdin` habla con `texto_estudio.py`. Un fallo tipado
//  (sin-modelo, ocupado, salida-vacia, motor…) llega con su sobre JSON y se lee igualmente,
//  porque la vista necesita el código y el mensaje, no un error opaco.
//

import Foundation

extension BackendCliente {
    /// Estado de los LLM locales instalados y sus reglas de parámetros. Solo lectura.
    public func estadoTextoEstudio() async throws -> RespuestaTextoEstudio {
        try await ejecutarTextoEstudio(.estado)
    }

    /// Enciende un modelo local, si no lo estaba, y devuelve cómo ha quedado la lista. Si no se puede, el sobre dice por qué. Con `siCabe`,
    /// solo si cabe en ese momento sin apagar ningún otro.
    public func encenderTextoEstudio(modelo: String, siCabe: Bool = false) async throws -> RespuestaTextoEstudio {
        try await ejecutarTextoEstudio(.encender(modelo: modelo, siCabe: siCabe))
    }

    /// Genera texto con un modelo local; el backend lo enciende si hace falta, salvo con `soloEncendido`. Devuelve el sobre aunque el
    /// backend salga con código distinto de cero: la vista pinta su código y su mensaje.
    public func generarTextoEstudio(modelo: String, prompt: String, sistema: String? = nil,
                                    temperatura: Double, topP: Double, maxTokens: Int,
                                    soloEncendido: Bool = false) async throws
        -> RespuestaTextoEstudio {
        let entrada = EntradaTextoEstudio.generar(
            modelo: modelo, prompt: prompt, sistema: sistema,
            parametros: ParametrosTextoEstudio(temperatura: temperatura, topP: topP, maxTokens: maxTokens),
            soloEncendido: soloEncendido)
        return try await ejecutarTextoEstudio(entrada)
    }

    @concurrent
    private func ejecutarTextoEstudio(_ entrada: EntradaTextoEstudio) async throws -> RespuestaTextoEstudio {
        let respuesta = try await ejecutor.ejecutar(.textoEstudio, jsonStdin: try JSONEncoder().encode(entrada))
        let valor: RespuestaTextoEstudio
        do {
            valor = try JSONDecoder().decode(RespuestaTextoEstudio.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-texto-estudio.respuesta-texto-no-cumple-contrato"))
        }
        guard valor.versionContrato == 1 else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-texto-estudio.respuesta-texto-no-cumple-contrato"))
        }
        return valor
    }
}
