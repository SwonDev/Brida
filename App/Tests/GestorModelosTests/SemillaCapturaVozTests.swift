//
//  SemillaCapturaVozTests — la semilla de inventario de Voz solo actúa en capturas
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Semilla de captura de Voz", .estadoDePruebaPropio)
struct SemillaCapturaVozTests {
    @Test("Con captura de Voz entrega una plantilla y un modelo sintéticos")
    func sembrariaEnCaptura() throws {
        let args = ["app", "--seccion=estudio", "--estudio=voz-tts"]
        let inventario = try #require(SemillaCapturaVoz.recursos(en: args))
        #expect(inventario.plantillas.map(\.id) == ["tts-captura"])
        #expect(inventario.recursos.map(\.id) == ["modelo-captura"])
    }

    @Test("Fuera del modo captura no actúa: el almacén lee el backend")
    func noActuaFueraDeCaptura() {
        #expect(SemillaCapturaVoz.recursos(en: ["app"]) == nil)
        #expect(SemillaCapturaVoz.recursos(en: ["app", "--estudio=voz-tts"]) == nil)
        #expect(SemillaCapturaVoz.recursos(en: ["app", "--seccion=estudio", "--estudio=imagen"]) == nil)
    }

    @Test("Solo voz-cargando retiene la carga")
    func demoraSoloCargando() {
        #expect(SemillaCapturaVoz.demoraCarga(en: ["app", "--seccion=estudio", "--estudio=voz-cargando"]))
        #expect(!SemillaCapturaVoz.demoraCarga(en: ["app", "--seccion=estudio", "--estudio=voz-tts"]))
    }
}
