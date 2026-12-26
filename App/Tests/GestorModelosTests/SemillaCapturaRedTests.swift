//
//  SemillaCapturaRedTests — contrato de la latencia y el fallo de red de captura.
//
//  Lo que se protege: que la app NORMAL nunca espere ni falle por estos
//  argumentos (exigen `--seccion`), que la latencia quede acotada y que el
//  fallo solo acepte los tres destinos cerrados con un error tipado del
//  catálogo (el que la vista ya sabe pintar con su acción de reintento).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Capturas · latencia y fallo de red simulados", .estadoDePruebaPropio)
struct SemillaCapturaRedTests {
    @Test("Sin --seccion no espera ni falla: la app normal no cambia")
    func sinCaptura() {
        let argumentos = ["Brida", "--latencia-red=9000", "--fallo-red=hf"]
        #expect(SemillaCapturaRed.latenciaMs(en: argumentos) == nil)
        #expect(SemillaCapturaRed.fallo(en: argumentos) == nil)
        #expect(!SemillaCapturaRed.activa(en: argumentos))
    }

    @Test("La latencia se acota a 15 s y un valor inválido no espera")
    func latencia() {
        let base = ["Brida", "--seccion=civitai"]
        #expect(SemillaCapturaRed.latenciaMs(en: base + ["--latencia-red=9000"]) == 9000)
        #expect(SemillaCapturaRed.latenciaMs(en: base + ["--latencia-red=999999"]) == 15_000)
        #expect(SemillaCapturaRed.latenciaMs(en: base + ["--latencia-red=0"]) == nil)
        #expect(SemillaCapturaRed.latenciaMs(en: base + ["--latencia-red=-40"]) == nil)
        #expect(SemillaCapturaRed.latenciaMs(en: base + ["--latencia-red=pronto"]) == nil)
    }

    @Test("Solo los tres destinos cerrados aceptan un fallo simulado")
    func destinos() {
        let base = ["Brida", "--seccion=descargas"]
        #expect(SemillaCapturaRed.fallo(en: base + ["--fallo-red=hf"]) == .hf)
        #expect(SemillaCapturaRed.fallo(en: base + ["--fallo-red=Civitai"]) == .civitai)
        #expect(SemillaCapturaRed.fallo(en: base + ["--fallo-red=descargas"]) == .descargas)
        #expect(SemillaCapturaRed.fallo(en: base + ["--fallo-red=otro"]) == nil)
    }

    @Test("El fallo llega como error tipado del catálogo, nombrando al proveedor")
    func errores() {
        guard case let .fallo(codigo, mensaje) = SemillaCapturaRed.errorCatalogo(.hf) else {
            Issue.record("el fallo de HF debe ser ErrorCatalogo.fallo")
            return
        }
        #expect(codigo == "red")
        #expect(mensaje.contains("huggingface"))
        guard case let .fallo(_, mensajeCivitai) = SemillaCapturaRed.errorCatalogo(.civitai) else {
            Issue.record("el fallo de Civitai debe ser ErrorCatalogo.fallo")
            return
        }
        #expect(mensajeCivitai.contains("civitai"))
        guard case let .fallo(_, mensajeCola) = SemillaCapturaRed.errorDescargas else {
            Issue.record("el fallo de descargas debe ser ErrorBackend.fallo")
            return
        }
        #expect(mensajeCola.contains("descargas"))
    }
}
