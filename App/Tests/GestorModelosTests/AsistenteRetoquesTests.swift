//
//  AsistenteRetoquesTests.swift — mensaje interno y cifras de omp
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Asistente · mensaje interno y cifras", .estadoDePruebaPropio)
struct AsistenteRetoquesTests {
    @Test("el reintento interno tras confirmar no se muestra como mensaje de la persona")
    func mensajeInternoNoSeVe() {
        let interno = MensajeConversacionVLM(rol: .usuario,
                                             texto: "Confirmado en Brida: repite la acción pendiente con confirmacion_id abc.",
                                             interno: true)
        let escrito = MensajeConversacionVLM(rol: .usuario, texto: "Abre Motores")
        #expect(!interno.visibleEnChat)
        #expect(escrito.visibleEnChat)
    }

    @Test("la marca interna sobrevive a guardar y reabrir la conversación")
    func internoSobreviveAGuardar() throws {
        let interno = MensajeConversacionVLM(rol: .usuario, texto: "Confirmado en Brida.", interno: true)
        let leido = try JSONDecoder().decode(MensajeConversacionVLM.self, from: JSONEncoder().encode(interno))
        #expect(!leido.visibleEnChat)
    }

    @Test("un mensaje guardado antes de existir la marca sigue visible")
    func legadoSigueVisible() throws {
        let legado = MensajeConversacionVLM(rol: .usuario, texto: "Hola")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legado)) as? [String: Any] ?? [:]
        json.removeValue(forKey: "interno")
        let datos = try JSONSerialization.data(withJSONObject: json)
        let leido = try JSONDecoder().decode(MensajeConversacionVLM.self, from: datos)
        #expect(leido.visibleEnChat)
    }

    @Test("las cifras de respuesta se muestran en todos los harnesses sin inventar datos ausentes")
    func metricasEnTodosLosHarnesses() {
        #expect(FilasMetricasChatVLM.muestranEn(harness: nil))
        #expect(FilasMetricasChatVLM.muestranEn(harness: .omp))
    }
}
