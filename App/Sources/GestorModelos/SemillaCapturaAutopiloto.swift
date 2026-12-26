#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaAutopiloto.swift — estados forzados solo para capturas del Autopiloto
//
//  Copias compactas de las fixtures reales de `autopiloto diagnosticar/plan` y
//  de un trabajo. Ninguna siembra llama a `reparar` ni a `ejecutar`.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaAutopiloto {
    static func aplicar(_ modo: String?, en almacen: AlmacenApp) {
        guard let modo else { return }
        let deco = JSONDecoder()
        switch modo {
        case "diagnostico":
            if let dato = try? deco.decode(RespuestaDiagnosticoAutopiloto.self,
                                           from: Data(diagnostico.utf8)) {
                almacen.asistente.fase = .listo
                almacen.asistente.faseAutopiloto = .listo
                almacen.asistente.objetivoAutopiloto = dato.objetivo
                almacen.asistente.diagnostico = dato
                almacen.asistente.entrada = dato.objetivo?.id ?? "acestep"
                almacen.asistente.mensajeAutopiloto = nil
            }
        case "plan":
            if let dato = try? deco.decode(PlanAutopiloto.self, from: Data(plan.utf8)) {
                almacen.asistente.fase = .listo
                almacen.asistente.faseAutopiloto = .listo
                almacen.asistente.objetivoAutopiloto = dato.objetivo
                almacen.asistente.planAutopiloto = dato
                almacen.asistente.entrada = dato.objetivo?.id ?? "civitai:28907"
                almacen.asistente.confirmacionPlan = true
                almacen.asistente.mensajeAutopiloto = nil
            }
        case "progreso":
            if let dato = try? deco.decode(PlanAutopiloto.self, from: Data(plan.utf8)),
               let trabajo = try? deco.decode(RespuestaTrabajo.self, from: Data(progreso.utf8)) {
                almacen.asistente.fase = .listo
                almacen.asistente.faseAutopiloto = .enCurso
                almacen.asistente.planAutopiloto = dato
                almacen.asistente.jobAutopiloto = trabajo.jobId ?? "b25-01"
                almacen.asistente.progresoAutopiloto = trabajo
                almacen.asistente.confirmacionPlan = false
                almacen.asistente.entrada = dato.objetivo?.id ?? "civitai:28907"
            }
        default:
            break
        }
    }

    private static let diagnostico = """
    {"version_contrato":1,"estado":"bloqueado","capturado":"2026-11-25T10:16:20Z","objetivo":{"tipo":"runtime_dedicado","id":"acestep"},"causa":{"codigo":"sin_origen_verificado","resumen":"el registro no fija todavía una versión ni un origen verificable"},"evidencias":[{"fuente":"volumen","esperado":"almacén local montado","observado":"montado","fecha":null},{"fuente":"registro","esperado":"conocido","observado":"sin_version","fecha":null},{"fuente":"binario","esperado":null,"observado":"ausente","fecha":null}],"afectados":["acestep"],"reparable":false,"requiere_red":false,"error":null}
    """

    private static let plan = """
    {"version_contrato":1,"estado":"listo","plan_id":"2d7c1f5506df4d15","huella":"sha256:c4cb2f9a5263d72d33f00162c475b5fa9ef0841635dca6f17293ad69d6204617","capturado":"2026-11-25T10:16:23Z","objetivo":{"tipo":"modelo","id":"civitai:28907"},"accion":"preparar","elementos":[{"tipo":"modelo","id":"modelo:civitai:28907","version":"28907","origen":{"proveedor":"civitai","repo":null,"revision":"28907","archivo":"animeoutlineV4_16.safetensors","sha256":"2fcd88e6aa07b2db73befca54b3956131e1decc8e6e719508ce32c28768f9b91"},"destino":"/volumen-simulado/AI/imagen/loras/SD 1.5/animeoutlineV4_16.safetensors","bytes_descarga":18986312,"bytes_instalados":0,"estimado":false,"verificacion":"huella de cada archivo, comparada con la que publica Hugging Face","reutilizado":false,"archivos":[["animeoutlineV4_16.safetensors","2fcd88e6aa07b2db73befca54b3956131e1decc8e6e719508ce32c28768f9b91",18986312]]},{"tipo":"motor","id":"motor:comfyui","version":"v0.46.0","origen":{"proveedor":"github","repo":"Comfy-Org/ComfyUI","revision":null,"archivo":null,"sha256":null},"destino":"/volumen-simulado/AI/runtimes/comfyui","bytes_descarga":0,"bytes_instalados":0,"estimado":false,"verificacion":"commit de la etiqueta estable","reutilizado":true,"archivos":[]}],"dependencias":[{"de":"modelo:civitai:28907","a":"motor:comfyui","relacion":"requiere"}],"pasos":[{"accion":"descargar","via":"B8","elemento":"modelo:civitai:28907","orden":1},{"accion":"comprobar","via":"B25","elemento":"modelo:civitai:28907","orden":2}],"bytes":{"descarga":18986312,"instalacion":0,"temporales_maximos":18986312,"libres":871869771776,"reserva":21476735111,"estimados":false},"efectos":["descarga Civitai 28907 a imagen/loras (no borra nada)"],"precondiciones":[{"codigo":"volumen","cumple":true,"detalle":"almacén local montado"},{"codigo":"espacio","cumple":true,"detalle":"hacen falta 20.0 GB con la reserva"}],"bloqueos":[],"reversible":true,"requiere_confirmacion":true,"error":null}
    """

    private static let progreso = """
    {"version_contrato":1,"job_id":"b25-01","tipo":"verificar_modelo","estado":"ejecutando","progreso":{"hechos":2,"total":5,"unidad":"pasos"},"red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},"lee_llavero":false,"propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},"cancelable":true,"error":null}
    """
}
#endif
