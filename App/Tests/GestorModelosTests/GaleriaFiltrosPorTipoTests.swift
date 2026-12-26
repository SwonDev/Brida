import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Galería: filtros según el tipo y nombres que parten por palabras", .estadoDePruebaPropio)
struct GaleriaFiltrosPorTipoTests {
    @Test("Imagen y 3D no ofrecen Duración; vídeo, voz, música y la papelera sí")
    func duracionSoloDondeHayTiempo() {
        #expect(PestanaGaleria.imagen.admiteDuracion == false)
        #expect(PestanaGaleria.tresD.admiteDuracion == false)
        #expect(PestanaGaleria.video.admiteDuracion)
        #expect(PestanaGaleria.voz.admiteDuracion)
        #expect(PestanaGaleria.musica.admiteDuracion)
        #expect(PestanaGaleria.papelera.admiteDuracion)
    }

    @Test("LoRA solo en imagen y vídeo, las únicas generaciones de difusión con LoRA")
    func loraSoloEnDifusion() {
        #expect(PestanaGaleria.imagen.admiteLoRA)
        #expect(PestanaGaleria.video.admiteLoRA)
        #expect(PestanaGaleria.voz.admiteLoRA == false)
        #expect(PestanaGaleria.musica.admiteLoRA == false)
        #expect(PestanaGaleria.tresD.admiteLoRA == false)
        #expect(PestanaGaleria.papelera.admiteLoRA)
    }

    @Test("Un nombre largo parte solo tras un separador, nunca a mitad de palabra")
    func nombresPartenPorPalabras() {
        let cortable = TextosGaleria.conPuntosDeCorte("Qwen3-8B-Instruct.safetensors")
        #expect(cortable.split(separator: "\u{200B}").map(String.init)
                == ["Qwen3-", "8B-", "Instruct.", "safetensors"])
    }

    @Test("Un nombre sin separadores queda como está")
    func sinSeparadoresNoCambia() {
        #expect(TextosGaleria.conPuntosDeCorte("safetensors") == "safetensors")
    }

    @Test("Cambiar a imagen descarta la Duración, que allí no se ofrece")
    @MainActor func duracionNoSobreviveAImagen() {
        let almacen = AlmacenGaleria()
        almacen.pestana = .video
        almacen.filtroDuracionMinima = 10
        almacen.pestana = .imagen
        #expect(almacen.filtroDuracionMinima == nil)
    }
}
