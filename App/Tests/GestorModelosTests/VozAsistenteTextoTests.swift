//
//  VozAsistenteTextoTests.swift — lo que se dice en voz alta, el sí y el no hablados y el protocolo de la voz del Asistente
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite(.estadoDePruebaPropio) struct VozAsistenteTextoTests {
    static let respuesta = """
    ## Qué he encontrado
    Tienes **tres modelos** *muy grandes* cargados 🚀 y `llama.cpp` va bien.

    1. Qwen4, con [su ficha](https://huggingface.co/Qwen/Qwen4).
    2. Mira https://www.ejemplo.com/a/b?c=1 y el archivo mi_modelo.gguf

    ```swift
    let secreto = 1 * 2
    ```
    | Modelo | GB |
    |---|---|
    | Qwen4 | 27 |

    ¿Lo descargo? Son 3 * 4 partes.
    """

    static let hablada = "Qué he encontrado. Tienes tres modelos muy grandes cargados y llama.cpp va bien. Qwen4, con su ficha. "
        + "Mira ejemplo.com y el archivo mi modelo.gguf. ¿Lo descargo? Son 3 * 4 partes."

    @Test func seDiceComoLoDiriaUnaPersona() {
        var voz = TextoHablado()
        #expect(voz.nuevo(Self.respuesta, final: true) == Self.hablada)
    }

    /// Llegue como llegue cortado, se dice lo mismo y nunca hay que retirar nada.
    @Test(arguments: [1, 2, 3, 7, 40]) func aTrozosDaLoMismo(tamano: Int) {
        var voz = TextoHablado(), escrito = "", dicho = ""
        let letras = Array(Self.respuesta)
        for desde in stride(from: 0, to: letras.count, by: tamano) {
            escrito += String(letras[desde..<min(letras.count, desde + tamano)])
            dicho += voz.nuevo(escrito)
        }
        dicho += voz.nuevo(escrito, final: true)
        #expect(dicho == Self.hablada)
    }

    @Test func noDiceMediaPalabraNiLoQueEstaSinCerrar() {
        var voz = TextoHablado()
        #expect(voz.nuevo("Hola, me lla") == "Hola, me")
        #expect(voz.nuevo("Hola, me llamo [Bri") == " llamo")
        #expect(voz.nuevo("Hola, me llamo [Brida](https://x.y/z) y ") == " Brida y")
        #expect(voz.nuevo("Hola, me llamo [Brida](https://x.y/z) y ") == "")
    }

    @Test(arguments: ["Sí.", "sí, hazlo", "Adelante", "¡Confirmo!", "Vale", "Sí, sí.", "Lo confirmo.", "Yes, do it.", "OK", "好的。"])
    func aprueba(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase) == .aprobar) }

    /// También se le dicen a quien está al lado: para borrar no bastan.
    @Test(arguments: ["Vale", "OK", "Claro.", "Dale", "De acuerdo", "好的。"])
    func unaColetillaNoBorraNada(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase, rotunda: true) == nil) }

    @Test(arguments: ["Sí.", "sí, hazlo", "Confirmo", "Vale, hazlo", "Yes, do it.", "确认"])
    func unSiRotundoBorra(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase, rotunda: true) == .aprobar) }

    @Test(arguments: ["No, espera.", "Espera un momento", "No, eso no", "Uy, cancela eso", "Para, para", "Wait, not that", "请取消", "Canela.", "cancelllo"])
    func paraCancelarBastaConEmpezarASi(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase) == .cancelar) }

    @Test(arguments: ["No.", "No, no.", "Cancela", "No lo hagas", "Déjalo", "Don’t do it", "算了"])
    func cancela(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase) == .cancelar) }

    /// Lo que no es un sí o un no rotundo no decide nada.
    @Test(arguments: ["Sí, pero antes dime cuánto ocupa", "No sé", "Si lo borras, ¿qué pasa?", "Hazlo mañana", "", "¿Vale la pena?", "sí no", "Confirmo que no"])
    func loDudosoNoDecide(_ frase: String) { #expect(ConfirmacionHablada.interpretar(frase) == nil) }

    @Test func elProtocoloLlevaElTurno() throws {
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"oido","texto":"Hola","turno":3}"#) == .oido("Hola", turno: 3))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"corta","texto":"Hasta aquí"}"#) == .corta("Hasta aquí"))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"oido","texto":""}"#) == nil)
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"acaba","turno":3,"parte":2,"entera":true}"#) == .acaba(turno: 3, parte: 2, entera: true))
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"acaba","turno":3,"parte":2}"#) == .acaba(turno: 3, parte: 2, entera: false), "sin decirlo, no lo está")
        #expect(ProtocoloRealtimeVoz.evento(texto: #"{"tipo":"acaba","turno":3,"entera":true}"#) == nil, "no se sabe qué ha acabado")
        #expect(ProtocoloRealtimeVoz.eventoDi("«Sí»\n", turno: 2, parte: 5) == #"{"parte":5,"texto":"«Sí»\n","tipo":"di","turno":2}"#)
        #expect(ProtocoloRealtimeVoz.eventoDicho(turno: 2, parte: 5) == #"{"parte":5,"tipo":"dicho","turno":2}"#)
    }

    @Test func losNombresCumplenLoQueAdmiteElServicio() throws {
        let entrada = EntradaVozAsistente(voz: .clara, nombres: ["Qwen4", " Qwen4 ", "", "a\nb", String(repeating: "x", count: 61)]
            + (0..<80).map { "modelo \($0)" })
        #expect(entrada.nombres.count == 60 && entrada.nombres.prefix(2) == ["Qwen4", "modelo 0"])
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        #expect(json["modelo"] as? String == "sherry" && json["voz"] as? String == "clara" && json["version_contrato"] as? Int == 1)
    }
}
