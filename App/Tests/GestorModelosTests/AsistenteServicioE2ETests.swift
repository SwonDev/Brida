//
//  AsistenteServicioE2ETests.swift — aislamiento de las capturas de servicio local
//

#if DEBUG
import Foundation
import Testing
@testable import GestorModelos

@Suite("Asistente · servicio E2E aislado", .estadoDePruebaPropio)
struct AsistenteServicioE2ETests {

    @Test("el modo de servicio directo solo se activa en bundles de pruebas y con valores cerrados")
    func modoDirectoLimitadoAlBundleDePruebas() {
        let argumentosError = ["--e2e-servicio-directo=error"]
        let argumentosIniciando = ["--e2e-servicio-directo=iniciando"]
        let bundlePruebas = "dev.swon.brida.pruebas.5"
        let bundleProduccion = "dev.swon.brida"

        #expect(ModoE2EAsistente.servicioDirecto(bundle: bundlePruebas, argumentos: argumentosError) == .error)
        #expect(ModoE2EAsistente.servicioDirecto(bundle: bundlePruebas, argumentos: argumentosIniciando) == .iniciando)
        #expect(ModoE2EAsistente.servicioDirecto(bundle: bundleProduccion, argumentos: argumentosError) == nil)
        #expect(ModoE2EAsistente.servicioDirecto(bundle: bundlePruebas, argumentos: ["--e2e-servicio-directo=otro"]) == nil)
    }

    @Test("el transporte aislado solo anuncia el modelo pequeño de prueba")
    func modeloDePruebaAcotado() async throws {
        let transporte = TransporteServicioDirectoE2E(modo: .error)
        let estado = try await transporte.estadoServicio()

        #expect(estado.estado == "parado")
        #expect(estado.modelos.map(\.id) == ["qwen3.5-0.8b"])
        #expect(TransporteServicioDirectoE2E.modeloPermitido("qwen3.5-0.8b"))
        #expect(!TransporteServicioDirectoE2E.modeloPermitido("inkling-2-mini"))
    }
}
#endif
