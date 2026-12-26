#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaFlujos.swift — estados sembrados del flujo «Chatear» para las capturas
//
//  Solo en DEBUG, en una ranura de pruebas y con `--flujo-captura=<estado>` (ver `ArgumentosCaptura`).
//  Los textos salen de las mismas funciones que usa la app (`AlmacenDescargas.motivoFallo`) aplicadas a
//  respuestas reales del contrato guardadas en `Resources/CapturasPlanes`; solo se cambia el repo del plan
//  para que sea el del modelo abierto. No lanza órdenes, no confirma planes y no consulta el servicio.
//

#if DEBUG
import Foundation
import GestorModelosCore

@MainActor
enum SemillaCapturaFlujos {
    private static var aplicada = false

    static func aplicar(item: ItemCatalogo, descargas: AlmacenDescargas) {
        guard !aplicada, let estado = ArgumentosCaptura.flujoCaptura() else { return }
        aplicada = true
        let flujo = FlujoChatearModelo.compartido
        switch estado {
        case "licencia":
            // El paso del backend dice 403 y el origen es Hugging Face: la causa y el enlace salen del código real.
            guard let motivo = motivoDelTrabajo(paso: nil) else { return }
            flujo.sembrarCaptura(fase: .fallido(motivo), objetivo: .chatear, item: item)
        case "fallo":
            // Otro fallo de descarga (sin 403): causa genérica verdadera y sin enlace.
            guard let motivo = motivoDelTrabajo(paso: "Error de red al leer el archivo") else { return }
            flujo.sembrarCaptura(fase: .fallido(motivo), objetivo: .chatear, item: item)
        case "confirmando":
            guard let plan = planPendiente(para: item) else { return }
            descargas.registrarPlan(plan, entrada: AlmacenDescargas.entrada(desde: plan),
                                    titulo: item.nombre ?? item.id)
            guard let planId = plan.planId else { return }
            flujo.sembrarCaptura(fase: .confirmando(.chatear, planId: planId), objetivo: .chatear, item: item)
        default:
            return
        }
    }

    private static func recurso(_ nombre: String) -> Data? {
        guard let url = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "CapturasPlanes")
                ?? Bundle.module.url(forResource: nombre, withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Motivo visible de un trabajo de descarga fallido del repo de Hugging Face, por la vía real de la app.
    private static func motivoDelTrabajo(paso: String?) -> String? {
        guard var objeto = recurso("trabajo-estado-descarga-fallido")
                .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return nil }
        if let paso { objeto["paso"] = paso }
        guard let datos = try? JSONSerialization.data(withJSONObject: objeto),
              let salida = try? JSONDecoder().decode(RespuestaEjecucion.self, from: datos) else { return nil }
        return AlmacenDescargas.motivoFallo(salida, origen: "hf")
    }

    /// Plan de `planificar` real del contrato, con el repo y el archivo del modelo abierto para que la hoja sea coherente
    /// con la ficha.
    private static func planPendiente(para item: ItemCatalogo) -> RespuestaPlan? {
        guard var objeto = recurso("planificar-hf")
                .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return nil }
        let archivo = "\(item.id.split(separator: "/").last.map(String.init) ?? item.id)-Q8_0.gguf"
        let bytes = 8_709_518_848
        objeto["plan_id"] = "plan-captura-r6-02"
        objeto["entrada"] = ["origen": "hf", "valor": item.id]
        if var referencia = objeto["referencia"] as? [String: Any], var hf = referencia["hf"] as? [String: Any] {
            hf["repo"] = item.id
            referencia["hf"] = hf
            objeto["referencia"] = referencia
        }
        if var archivos = objeto["archivos"] as? [[String: Any]], archivos.count > 1 {
            archivos[1]["nombre"] = archivo
            archivos[1]["ruta"] = archivo
            archivos[1]["bytes"] = bytes
            objeto["archivos"] = archivos
        }
        if var destino = objeto["destino"] as? [String: Any] {
            destino["bytes_necesarios"] = bytes + 10_039
            objeto["destino"] = destino
        }
        guard let datos = try? JSONSerialization.data(withJSONObject: objeto) else { return nil }
        return try? JSONDecoder().decode(RespuestaPlan.self, from: datos)
    }
}
#endif
#endif
