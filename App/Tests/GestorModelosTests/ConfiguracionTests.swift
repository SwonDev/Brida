import Testing
@testable import GestorModelos

@Suite("Configuración segura de medidas", .estadoDePruebaPropio)
@MainActor
struct ConfiguracionTests {
    @Test("Los selectores mantienen una opción válida y no aceptan valores fuera del backend")
    func opcionesCerradas() {
        let almacen = AlmacenBenchmarks()
        almacen.alternarMedida("desconocida")
        almacen.alternarLongitudPrompt(7777)
        almacen.alternarProfundidadGeneracion(9999)
        #expect(almacen.medidas == ["ttft", "prefill", "decode", "memoria"])
        #expect(almacen.longitudesPrompt == [1024, 8192])
        #expect(almacen.profundidadesGeneracion == [8192])

        almacen.alternarLongitudPrompt(1024)
        almacen.alternarLongitudPrompt(8192)
        almacen.alternarMedida("ttft")
        #expect(almacen.longitudesPrompt == [8192])
        #expect(almacen.medidas == ["prefill", "decode", "memoria"])
    }

    @Test("Cambiar opciones invalida una huella pendiente y obliga a preparar otra vez")
    func invalidaPreparacion() {
        let almacen = AlmacenBenchmarks()
        almacen.fase = .esperandoConfirmacion
        almacen.longitudesPrompt = [1024]
        #expect(almacen.fase == .inicial)
        #expect(almacen.preparacion == nil)
        #expect(almacen.configuracionPendiente)
    }

    @Test("Contexto y concurrencia forman parte de la configuración y de la huella")
    func contextoYConcurrencia() {
        let almacen = AlmacenBenchmarks()
        #expect(almacen.contexto == nil)
        #expect(!almacen.concurrente)
        almacen.fase = .esperandoConfirmacion
        almacen.contexto = 32768
        #expect(almacen.fase == .inicial)
        #expect(almacen.configuracionPendiente)
        almacen.fase = .esperandoConfirmacion
        almacen.concurrente = true
        #expect(almacen.fase == .inicial)
        #expect(almacen.configuracionPendiente)
    }
}
