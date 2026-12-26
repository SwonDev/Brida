// portabilidad: fixture sintético — rutas y nombres inventados para el visor
import Foundation
import Testing
@testable import GestorModelos

@Suite("Visor de imágenes adjuntas del chat", .estadoDePruebaPropio)
struct VisorImagenesChatVLMTests {
    private func referencia(_ n: Int) -> ReferenciaImagenConversacionVLM {
        ReferenciaImagenConversacionVLM(ruta: "/tmp/adjunta-\(n).png", nombre: "adjunta-\(n).png", mime: "image/png")
    }

    @Test("Las flechas dan la vuelta y con una sola imagen no se mueven")
    func flechas() {
        #expect(NavegacionImagenesChatVLM.siguiente(0, total: 3) == 1)
        #expect(NavegacionImagenesChatVLM.siguiente(2, total: 3) == 0)
        #expect(NavegacionImagenesChatVLM.anterior(0, total: 3) == 2)
        #expect(NavegacionImagenesChatVLM.anterior(1, total: 3) == 0)
        #expect(NavegacionImagenesChatVLM.siguiente(0, total: 1) == 0)
        #expect(NavegacionImagenesChatVLM.anterior(0, total: 1) == 0)
        #expect(NavegacionImagenesChatVLM.indiceValido(9, total: 3) == 2)
        #expect(NavegacionImagenesChatVLM.indiceValido(-4, total: 3) == 0)
        #expect(NavegacionImagenesChatVLM.indiceValido(0, total: 0) == 0)
    }

    @Test("El contador dice en qué imagen está y cuántas hay")
    func contador() {
        #expect(NavegacionImagenesChatVLM.contador(indice: 1, total: 3).contains("2"))
        #expect(NavegacionImagenesChatVLM.contador(indice: 1, total: 3).contains("3"))
    }

    @Test("El visor abre en la imagen pulsada y conserva su lista")
    func visor() {
        let imagenes = [referencia(1), referencia(2), referencia(3)]
        let visor = VisorImagenesChatVLM(imagenes: imagenes, indice: 1)
        #expect(visor.imagenes == imagenes)
        #expect(visor.indice == 1)
        #expect(visor.id != VisorImagenesChatVLM(imagenes: imagenes, indice: 1).id)
    }
}
