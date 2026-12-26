//
//  SobreContratoRealTests.swift — regresión: `estado-app` y `motores` reales no
//  emiten `estado`
//
//  El backend real (`modelos-control estado-app/motores/harnesses/actividad
//  --json`) no incluye la clave `estado`. El runner debe aceptar esa forma sin
//  relajar `version_contrato` ni `error`.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Sobre común · forma real de lectura", .estadoDePruebaPropio)
struct SobreContratoRealTests {
    @Test("`estado-app` real sin estado: sobre válida, error nulo")
    func sinEstado() throws {
        let datos = try Fixture.datos("estado_app_exito")
        let sobre = try JSONDecoder().decode(SobreContratoComun.self, from: datos)
        #expect(sobre.versionContrato.valor == 1)
        #expect(sobre.error == .ninguno)
        #expect(sobre.estado == "ok")
    }

    @Test("Versión distinta sigue rechazándose")
    func versionInvalida() throws {
        var objeto = try Fixture.objeto("estado_app_exito")
        objeto["version_contrato"] = 2
        let datos = try Fixture.datos(objeto)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(SobreContratoComun.self, from: datos)
        }
    }
}
