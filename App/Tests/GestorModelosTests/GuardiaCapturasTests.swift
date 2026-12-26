//
//  GuardiaCapturasTests.swift — la guardia de destino acepta la familia «capturas-»
//
//  Las capturas se hacen con dev.swon.brida.capturas-<sufijo> y necesitan que la
//  guardia de UI las maneje. Solo la guardia de destino cambia: el arranque de harness
//  y la exportación de claves siguen limitados a los bundles de pruebas.
//

import Foundation
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

@Suite("Guardia de UI: bundles de capturas", .estadoDePruebaPropio)
struct GuardiaCapturasTests {

    @Test("Acepta dev.swon.brida.capturas-a17-8 como destino de la guardia")
    func aceptaCapturasA17() {
        let id = "dev.swon.brida.capturas-a17-8"
        #expect(GuardiaUI.esBundleDeCapturas(id))
        #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: id,
                                         ejecutable: "Brida", pidPropio: 7).permite)
    }

    @Test("Rechaza el bundle real, el prefijo sin sufijo y otros prefijos")
    func rechazaBundleRealYPrefijosAjenos() {
        let rechazados = [
            "dev.swon.brida",
            "dev.swon.brida.capturas-",
            "dev.swon.brida.capturas",
            "dev.swon.brida.capturasX",
            "dev.swon.brida.otro",
            "dev.swon.brida.barra",
            "dev.swon.brida.capturas-a17 8",
            "dev.swon.brida.capturas-á17",
            "otro.dev.swon.brida.capturas-a17-8",
            "",
        ]
        for id in rechazados {
            #expect(!GuardiaUI.esBundleDeCapturas(id), "\(id)")
            #expect(!GuardiaUI.revisarDestino(pid: 42, bundleID: id,
                                              ejecutable: "Brida", pidPropio: 7).permite,
                    "\(id)")
        }
    }

    @Test("Las capturas no amplían el arranque de harness ni la exportación de claves")
    func noAmpliaLasDemasComprobaciones() {
        let id = "dev.swon.brida.capturas-a17-8"
        #expect(!GuardiaUI.esBundleDePruebas(id))
        #expect(!AlmacenBrida.esBundleDePruebas(id))
    }

    @Test("Con ranura esperada, la guardia exige el bundle exacto y sigue aceptando las ranuras de pruebas")
    func ranuraEsperadaSigueEstricta() {
        let id = "dev.swon.brida.capturas-a17-8"
        #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: id, ejecutable: "Brida",
                                         pidPropio: 7, esperado: id).permite)
        #expect(!GuardiaUI.revisarDestino(pid: 42, bundleID: id, ejecutable: "Brida",
                                          pidPropio: 7, esperado: "dev.swon.brida.pruebas.2").permite)
        #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: "dev.swon.brida.pruebas.2",
                                         ejecutable: "Brida", pidPropio: 7).permite)
    }

    @Test("Las semillas de captura se activan con capturas-<sufijo> y no con el bundle real")
    func semillasDeCapturaSoloEnCapturas() {
        #expect(ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida.capturas-a17-8"))
        #expect(ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida.pruebas.2"))
        #expect(!ArgumentosCaptura.entornoDeRanura(bundle: "dev.swon.brida"))
        #expect(!ArgumentosCaptura.entornoDeRanura(bundle: nil))
    }

    @Test("Un prefijo parecido no activa las semillas: capturasX, capturas- vacío o con espacios")
    func prefijosParecidosNoActivanSemillas() {
        for id in ["dev.swon.brida.capturasX",
                   "dev.swon.brida.capturas-",
                   "dev.swon.brida.capturas-a 17"] {
            #expect(!ArgumentosCaptura.entornoDeRanura(bundle: id), "\(id)")
        }
    }
}
