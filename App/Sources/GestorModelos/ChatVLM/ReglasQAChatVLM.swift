//
//  ReglasQAChatVLM.swift — reglas puras del Asistente
//
//  Separadas de la vista para que la persistencia, el orden, la insignia del
//  servicio y el copiado tengan prueba de regresión sin abrir la app.
//

import Foundation
import GestorModelosCore

/// Las conversaciones fijadas van primero; el resto conserva la fecha real.
enum OrdenConversacionesChatVLM {
    static func ordenadas(_ conversaciones: [ConversacionVLM]) -> [ConversacionVLM] {
        conversaciones.sorted { izquierda, derecha in
            if izquierda.fijada != derecha.fijada { return izquierda.fijada }
            return izquierda.actualizada > derecha.actualizada
        }
    }
}

/// Texto de la insignia del servicio. Nunca afirma que está cargado si el
/// backend informa de que está parado: se carga bajo demanda al enviar.
enum InsigniaServicioChatVLM {
    static func texto(estadoServicio: String?, interaccion: EstadoInteraccionChatVLM, modeloElegido: Bool) -> String {
        switch interaccion {
        case .aplazado: return TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.006")
        case .error: return TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.001")
        default: break
        }
        switch estadoServicio {
        case "activo": return TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.007")
        case "aplazado": return TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.006")
        case "parado", nil: return modeloElegido ? TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.002") : TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.003")
        default: return TextosZona02a.t("zona02a.chatvlmreglasqachatvlmswift.008", String(describing: (estadoServicio ?? "desconocido")))
        }
    }

    /// `true` si `modelo` tendrá que cargarse al enviar. Se mira el modelo y no solo el servicio del chat: parado, contesta
    /// con el que ya está en memoria; en marcha, puede estar sirviendo otro. `cargados` es lo que Brida ve encendido.
    static func esNoCargado(modelo: String?, estadoServicio: String?, servido: String?,
                            interaccion: EstadoInteraccionChatVLM, cargados: Set<String>) -> Bool {
        switch interaccion {
        case .aplazado, .error: return false
        default: break
        }
        guard let modelo, !cargados.contains(modelo) else { return false }
        switch estadoServicio {
        case "parado", nil: return true
        case "activo": return servido != nil && servido != modelo
        default: return false
        }
    }
}

/// El botón «Copiar» entrega el texto exacto del mensaje, con el código y sus
/// saltos de línea. No añade el razonamiento ni la marca de truncado.
enum ContenidoCopiableChatVLM {
    static func texto(_ mensaje: MensajeConversacionVLM) -> String { mensaje.texto }
}
