import Testing
@testable import GestorModelos

/// El detalle de un evento de Actividad presenta el motor con su nombre de presentación.
@Suite("Motor en el detalle de Actividad", .estadoDePruebaPropio)
struct ActividadMotorTests {
    @Test("El primer segmento del detalle usa el nombre del motor conocido")
    func primerSegmentoMotorConocido() {
        #expect(PresentacionEvento.nombrandoMotorInicial("comfyui, wan22-14b-t2v, 0 salidas")
            == "ComfyUI, wan22-14b-t2v, 0 salidas")
        #expect(PresentacionEvento.nombrandoMotorInicial("mflux, flux, 3 salidas") == "MFLUX, flux, 3 salidas")
    }

    @Test("Un primer segmento que no es motor conocido no cambia")
    func primerSegmentoNoMotor() {
        #expect(PresentacionEvento.nombrandoMotorInicial("Benchmark, qwen3.8-flash-next")
            == "Benchmark, qwen3.8-flash-next")
    }

    @Test("Un detalle que es solo el motor se presenta con su nombre")
    func motorSinSegmentos() {
        #expect(PresentacionEvento.nombrandoMotorInicial("comfyui") == "ComfyUI")
    }
}
