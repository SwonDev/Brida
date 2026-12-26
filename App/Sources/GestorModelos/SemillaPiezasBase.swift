#if !BRIDA_SIN_CAPTURAS
//
//  SemillaPiezasBase.swift — herramientas que faltan, con un estado fijo para capturas
//
//  Solo con `--piezas=faltan|instalando|error|instalador|retirado|listas`. No descarga ni instala nada.
//

import Foundation
import GestorModelosCore

nonisolated struct SemillaPiezasBase: EjecutorBackend, Sendable {
    let modo: String

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let salida: String
        if case let .baseInstalar(pieza) = orden {
            if modo == "instalando" { try await Task.sleep(for: .seconds(3600)) }
            let nombre = [PiezaBase.tern: "Tern", PiezaBase.omp: "OMP"][pieza] ?? "FFmpeg"
            let error = modo == "error"
                ? #"{"codigo":"red","mensaje":"No se pudo descargar \#(nombre). Comprueba la conexión y vuelve a intentarlo."}"#
                : "null"
            salida = #"{"version_contrato":1,"estado":"ok","pieza":"\#(pieza)","resultado":"instalador_abierto","error":\#(error)}"#
        } else {
            let lista = modo == "listas"
            let bajados = modo == "instalando" ? "58200000" : "null"
            salida = #"{"version_contrato":1,"estado":"ok","error":null,"piezas":[{"id":"ffmpeg","instalada":\#(lista),"bytes":57164381},{"id":"herramientas-apple","instalada":\#(lista),"bytes":null},{"id":"tern","instalada":\#(lista),"bytes":140682039,"ocupa":422046117,"bajados":\#(bajados),"retirada":\#(modo == "retirado")},{"id":"omp","instalada":\#(lista || modo == "retirado"),"bytes":362722368,"ocupa":362722368}]}"#
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(salida.utf8))
    }
}
#endif
