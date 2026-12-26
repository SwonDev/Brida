#if !BRIDA_SIN_CAPTURAS
//
//  SemillaTareasSegundoPlano.swift — estado fijo de «Tareas en segundo plano» para capturas
//
//  Solo con `--tareas-segundo-plano=ok|pendiente|en_uso|retiradas|ubicacion|error|cargando`.
//  No lanza nada ni toca archivos.
//

import Foundation
import GestorModelosCore

nonisolated struct SemillaTareasSegundoPlano: EjecutorBackend, Sendable {
    let modo: String

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if modo == "cargando" { try await Task.sleep(for: .seconds(3600)) }
        let detalle = modo == "ubicacion"
            ? #""Mueve Brida a Aplicaciones y vuelve a abrirla: desde donde está, macOS no puede ejecutar sus tareas en segundo plano.""#
            : "null"
        let error = modo == "error"
            ? #"{"codigo":"launchd","mensaje":"macOS no aceptó estas tareas en segundo plano: ai.gestor-modelos-app.mcode-servidor. Brida lo intentará otra vez al abrirse."}"#
            : "null"
        let salida = """
        {"version_contrato":1,"estado":"\(modo)","activas":\(modo != "retiradas"),"detalle":\(detalle),\
        "tareas":[],"error":\(error)}
        """
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(salida.utf8))
    }
}
#endif
