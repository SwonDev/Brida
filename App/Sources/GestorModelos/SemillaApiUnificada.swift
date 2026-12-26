#if !BRIDA_SIN_CAPTURAS
//
//  SemillaApiUnificada.swift — estado fijo del interruptor «API local» para capturas
//
//  Solo se activa con `--api-unificada=…`. Responde con salidas del mismo contrato que el
//  backend, sin lanzar nada ni tocar ficheros. Modos:
//  - encendida: en marcha con métricas y modelo.
//  - apagada: parada.
//  - error: la API tiene proceso, pero no responde a la consulta de estado.
//  - vacio: en marcha, sin peticiones ni modelos publicados.
//  - cargando: la lectura no termina (se ve el estado de carga).
//  - explicacion: encendida, y el arranque al iniciar sesión ya está preparado (se ve la explicación).
//

import Foundation
import GestorModelosCore

nonisolated struct SemillaApiUnificada: EjecutorBackend, Sendable {
    let modo: String

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if modo == "cargando", orden == .unificadaEstado {
            try await Task.sleep(for: .seconds(3600))
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(salida(para: orden).utf8))
    }

    private func salida(para orden: OrdenBackend) -> String {
        let enMarcha = """
        {"version_contrato":1,"estado":"en_marcha","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":4242,\
        "gestor":"http://127.0.0.1:8790","origen":"manual","peticiones":128,"tok_por_s":24.6,\
        "tokens":{"prompt":9120,"completion":4410},"modelos":["qwen3.6-27b"],"arranque_al_iniciar":false,"error":null}
        """
        let vacio = """
        {"version_contrato":1,"estado":"en_marcha","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":4242,\
        "gestor":"http://127.0.0.1:8790","origen":"manual","peticiones":0,"tok_por_s":null,"tokens":null,\
        "modelos":[],"arranque_al_iniciar":false,"error":null}
        """
        let parada = """
        {"version_contrato":1,"estado":"parada","url":null,"puerto":null,"pid":null,"gestor":null,"origen":null,\
        "peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],"arranque_al_iniciar":false,"error":null}
        """
        let error = """
        {"version_contrato":1,"estado":"error","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":4242,\
        "gestor":null,"origen":"manual","peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],\
        "arranque_al_iniciar":false,\
        "error":{"codigo":"escucha","mensaje":"la API está abierta, pero no responde a la consulta de estado"}}
        """
        let puertoOcupado = """
        {"version_contrato":1,"estado":"error","url":"http://127.0.0.1:8920/v1","puerto":8920,"pid":null,\
        "gestor":null,"origen":"manual","peticiones":null,"tok_por_s":null,"tokens":null,"modelos":[],\
        "arranque_al_iniciar":false,\
        "error":{"codigo":"puerto_ocupado","mensaje":"el puerto 8920 ya está en uso por otro proceso local"}}
        """
        switch orden {
        case .unificadaArranque:
            return """
            {"version_contrato":1,"accion":"preparar","activar":true,\
            "ruta":"~/Library/LaunchAgents/dev.brida.unificada.plist","puerto":8920,\
            "explicacion":"Crea el LaunchAgent ~/Library/LaunchAgents/dev.brida.unificada.plist. Al iniciar sesión, macOS abrirá la API local unificada (OpenAI, Anthropic y Ollama) en 127.0.0.1:8920, solo para este equipo, y la dejará abierta sin cerrarla por inactividad. Mientras esté activa ocupa memoria y el puerto 8920 aunque no la uses. No guarda modelos ni claves en el archivo. Para quitarla, apaga esta opción y confírmala.",\
            "huella":"semilla","arranque_al_iniciar":false,"error":null}
            """
        default:
            switch modo {
            case "error": return error
            case "puerto-ocupado": return puertoOcupado
            case "apagada": return parada
            case "vacio": return vacio
            case "encendida", "explicacion", "cargando": return enMarcha
            default: return parada
            }
        }
    }
}
#endif
