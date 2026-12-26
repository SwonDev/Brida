//
//  AnunciosChatVLM.swift — qué anuncia VoiceOver cuando cambia el estado del chat
//
//  Solo los cambios que la persona necesita conocer sin mirar: empezar, terminar,
//  detener, truncar, aplazar o fallar. La carga inicial no anuncia nada.
//

enum AnunciosChatVLM {
    static func texto(anterior: EstadoInteraccionChatVLM, actual: EstadoInteraccionChatVLM) -> String? {
        guard anterior != actual else { return nil }
        switch (anterior, actual) {
        case (_, .enviando): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.006")
        case (.enviando, .listo): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.001")
        case (.enviando, .detenido): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.002")
        case (.enviando, .truncado): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.003")
        case let (_, .aplazado(motivo)): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.007", motivo.texto)
        case let (_, .error(mensaje)): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.004", mensaje.texto)
        case let (_, .denegado(motivo)): return TextosZona02a.t("zona02a.chatvlmanuncioschatvlmswift.005", motivo.texto)
        default: return nil
        }
    }
}
