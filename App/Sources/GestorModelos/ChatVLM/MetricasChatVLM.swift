//
//  MetricasChatVLM.swift — cifras de cada respuesta, con su texto visible y accesible
//
//  Una cifra que no llega no se inventa: la vista la marca como «sin dato».
//

import Foundation
import GestorModelosCore

struct FilaMetricaChatVLM: Equatable, Sendable {
    let etiqueta: String
    let valor: String
    /// `true` si la cifra llegó; lo ausente no se compara con el texto «sin dato».
    var tieneDato: Bool = true
}

enum FilasMetricasChatVLM {
    static var sinDato: String { TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.001") }

    /// El bloque permanece visible en cualquier harness; cada valor ausente dice «sin dato».
    static func muestranEn(harness: HarnessChat?) -> Bool { true }

    private static func fila(_ etiqueta: String, valor: String?) -> FilaMetricaChatVLM {
        FilaMetricaChatVLM(etiqueta: etiqueta, valor: valor ?? sinDato, tieneDato: valor != nil)
    }

    /// Las cifras en su orden fijo, medidas o no. Cuando hubo razonamiento, el TTFT se desdobla
    /// en «Primera respuesta (razonamiento)» y «Primera respuesta (contenido)» y se muestra «Tokens de razonamiento».
    static func filas(_ metricas: MetricasRespuestaVLM?) -> [FilaMetricaChatVLM] {
        let m = metricas ?? MetricasRespuestaVLM()
        let incluyeRazonamiento = m.primerTokenRazonamientoS != nil || m.tokensRazonamiento != nil
        var resultado: [FilaMetricaChatVLM] = []
        if incluyeRazonamiento {
            resultado.append(fila(
                TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.011"),
                valor: m.primerTokenRazonamientoS.map(FormatoNumeros.segundos)))
            resultado.append(fila(
                TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.002"),
                valor: m.primerTokenContenidoS.map(FormatoNumeros.segundos)))
            resultado.append(fila(
                TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.003"),
                valor: m.tokensRazonamiento.map { TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.012", String(describing: ($0))) }))
        } else {
            resultado.append(fila(TextosZona02a.t("chatvlm.metrica.primera-respuesta"), valor: m.primerTokenS.map(FormatoNumeros.segundos)))
        }
        resultado.append(contentsOf: [
            fila(TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.010"), valor: m.prefillTokS.map(FormatoNumeros.tokS)),
            fila(m.decodeTokSCalculado == true
                 ? TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.004") : TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.005"),
                 valor: m.decodeTokS.map(FormatoNumeros.tokS)),
            fila(TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.006"), valor: m.tokensEntrada.map { TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.013", String(describing: ($0))) }),
            fila(TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.007"), valor: m.tokensSalida.map { TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.014", String(describing: ($0))) }),
            fila(TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.008"), valor: m.memoriaModeloGib.map(FormatoNumeros.gib)),
            fila(TextosZona02a.t("zona02a.chatvlmmetricaschatvlmswift.009"), valor: m.memoriaPicoGib.map(FormatoNumeros.gib)),
        ])
        return resultado
    }

    /// Valor de TTFT cuando la respuesta no desglosa razonamiento. Se decide
    /// por el dato de la respuesta, nunca buscando el rótulo traducido «TTFT».
    static func valorTTFT(_ metricas: MetricasRespuestaVLM?) -> String? {
        let m = metricas ?? MetricasRespuestaVLM()
        let incluyeRazonamiento = m.primerTokenRazonamientoS != nil || m.tokensRazonamiento != nil
        guard !incluyeRazonamiento else { return nil }
        return m.primerTokenS.map(FormatoNumeros.segundos)
    }

    /// Solo las cifras que el servicio publicó.
    static func medidas(_ metricas: MetricasRespuestaVLM?) -> [FilaMetricaChatVLM] {
        filas(metricas).filter(\.tieneDato)
    }

    /// Nombres de las cifras que no llegaron, para agruparlas en una sola nota.
    static func sinMedir(_ metricas: MetricasRespuestaVLM?) -> [String] {
        filas(metricas).filter { !$0.tieneDato }.map(\.etiqueta)
    }

    /// Una sola frase para VoiceOver: cada cifra con su nombre, en el orden de la vista.
    static func descripcionAccesible(_ filas: [FilaMetricaChatVLM]) -> String {
        filas.map { "\($0.etiqueta): \($0.valor)" }.joined(separator: ". ")
    }
}
