import Foundation
import Testing
@testable import GestorModelos

@Suite("Botones crear · historial de estilos", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearEstilosTests {
    @Test("Quitar una entrada del historial no pregunta y se deshace desde la misma hoja")
    func quitarEntradaSeDeshace() async throws {
        let estilos = AlmacenEstilosEstudio(soloMemoria: true)
        for (segundo, prompt) in [(1_000, "Un zorro con bufanda"), (2_000, "Una garza al alba"), (3_000, "Un faro")] {
            estilos.registrarHistorial(EntradaHistorialEstudio(
                fecha: Date(timeIntervalSince1970: TimeInterval(segundo)), modalidad: .imagen, prompt: prompt))
        }
        let antes = estilos.historial
        let pulsable = VistaPulsable(conCapasDePrueba(HojaHistorialEstudio(estilos: estilos, alRecuperar: { _ in })))
        defer { pulsable.cerrar() }

        try await pulsable.pulsar(TextosZona02a.t("estilo.historial.quitar"))
        try await pulsable.esperar("que falte una entrada") { estilos.historial.count == 2 }
        try await pulsable.pulsar(TextosZona02c.t("diagnostico.deshacer"))
        try await pulsable.esperar("el historial como estaba") { estilos.historial == antes }
        #expect(!pulsable.ofrece(TextosZona02c.t("diagnostico.deshacer")))
    }

    @Test("Reponer dos veces la misma entrada no la duplica")
    func reponerNoDuplica() {
        let estilos = AlmacenEstilosEstudio(soloMemoria: true)
        let entrada = EntradaHistorialEstudio(fecha: Date(timeIntervalSince1970: 1_000), modalidad: .imagen, prompt: "Un zorro")
        #expect(estilos.reponerEntradaHistorial(entrada))
        #expect(estilos.reponerEntradaHistorial(entrada))
        #expect(estilos.historial == [entrada])
    }
}
