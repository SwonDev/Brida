import Testing
@testable import GestorModelos

@Suite("Modelos actuales en la semilla de favoritos", .estadoDePruebaPropio)
@MainActor
struct ModelosActualesFavoritosTests {
    @Test("Los favoritos de ejemplo usan referencias actuales verificadas")
    func favoritosActuales() {
        let estado = AlmacenFavoritos.semilla()
        let ids = estado.favoritos.map(\.modeloId)

        #expect(ids == [
            "Qwen/Qwen4-35B-A3B",
            "krea/Krea-2-Turbo",
            "Qwen/Qwen3-ASR-1.7B-hf",
        ])

        let semillaCruda = AlmacenFavoritos.semilla(conIdCrudo: true)
        #expect(semillaCruda.favoritos.last?.modeloId == "Qwen/Qwen3-TTS-12Hz-1.7B-Base")
        #expect(semillaCruda.favoritos.last?.titulo == "Qwen/Qwen3-TTS-12Hz-1.7B-Base")
    }
}
