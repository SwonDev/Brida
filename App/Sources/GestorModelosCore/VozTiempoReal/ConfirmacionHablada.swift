//
//  ConfirmacionHablada.swift — «sí» y «no» dichos en voz alta
//
//  Aprobar por voz vale lo mismo que pulsar el botón, así que solo cuenta una respuesta que no pueda ser otra cosa: la frase
//  entera tiene que ser una de estas. «Sí, pero antes…» o «no sé» no deciden nada: siguen la conversación. Para cancelar basta
//  con empezar por «no» o «espera».
//

import Foundation

public nonisolated enum ConfirmacionHablada: Equatable, Sendable {
    case aprobar, cancelar

    private static let aprueban: Set<String> = [
        "si", "si hazlo", "si adelante", "si por favor", "si confirmo", "si claro", "hazlo", "adelante", "confirmo", "confirmado",
        "si si", "si si hazlo", "si si por favor", "lo confirmo", "yo confirmo",
        "de acuerdo", "vale", "vale hazlo", "vale adelante", "claro", "dale", "si dale", "apruebo", "lo apruebo",
        "yes", "yes please", "yes do it", "do it", "go ahead", "yes go ahead", "confirm", "i confirm", "confirmed", "approve", "ok", "okay",
        "是", "是的", "好", "好的", "可以", "确认", "同意", "执行", "确定",
    ]
    /// Coletillas que también se le dicen a quien está al lado. Para borrar algo hace falta un sí que no lo sea.
    private static let coletillas: Set<String> = [
        "de acuerdo", "vale", "claro", "dale", "ok", "okay", "好", "好的", "可以",
    ]
    private static let cancelan: Set<String> = [
        "canela", "pa",                    // lo que el oído de Sherry escribe al oír «cancela» y «para»
        "no", "no no", "eso no", "no lo hagas", "no gracias", "cancela", "cancelalo", "cancelar", "dejalo", "no dejalo", "mejor no", "no cancela", "para", "olvidalo",
        "no thanks", "dont", "dont do it", "no dont", "cancel", "cancel it", "no cancel", "stop", "never mind", "nevermind",
        "不", "不要", "不用", "取消", "算了", "别", "不行", "停",
    ]

    /// Con `rotunda`, una coletilla no aprueba.
    public static func interpretar(_ texto: String, rotunda: Bool = false) -> ConfirmacionHablada? {
        let plano = texto.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "es"))
            .replacing(/['’]/, with: "")
        let frase = plano.split { !($0.isLetter || $0.isNumber) }.joined(separator: " ")
        if aprueban.contains(frase) { return rotunda && coletillas.contains(frase) ? nil : .aprobar }
        if cancelan.contains(frase) { return .cancelar }
        // Cancelar es más fácil que aprobar: no cuesta nada volver a pedirlo.
        let palabras = frase.split(separator: " ")
        guard palabras.count <= 3, frena(texto) || plano.contains("cancel") || plano.contains("取消"),
              !texto.contains(where: { "?？".contains($0) }) else { return nil }
        return .cancelar
    }

    /// Empieza por algo que para lo que esté pendiente, aunque después pida otra cosa: «no, mejor borra Glimmer».
    public static func frena(_ texto: String) -> Bool {
        let palabras = texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
            .replacing(/['’]/, with: "").split { !($0.isLetter || $0.isNumber) }.map(String.init)
        return palabras.first.map(frenan.contains) == true && !palabras.starts(with: ["no", "se"])
            && !texto.contains(where: { "?？".contains($0) })
    }

    private static let frenan: Set<String> = ["no", "para", "espera", "dejalo", "quieto", "stop", "wait", "dont"]
}
