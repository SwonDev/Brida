//
//  RechazosTests.swift — valores de entrada de `explorar` rechazados (Swift
//  Testing)
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Valores rechazados en la entrada de `explorar`", .estadoDePruebaPropio)
struct RechazosTests {
    @Test("direction=1 se rechaza")
    func directionUno() throws {
        let datos = try Fixture.datos("entrada_direction_1")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(SolicitudExplorar.self, from: datos)
        }
    }

    @Test("checkpointType=Standard se rechaza")
    func checkpointStandard() throws {
        let datos = try Fixture.datos("entrada_checkpoint_standard")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(SolicitudExplorar.self, from: datos)
        }
    }

    @Test("allow_commercial_use como string se rechaza")
    func comercioString() throws {
        let datos = try Fixture.datos("entrada_comercial_string")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(SolicitudExplorar.self, from: datos)
        }
    }
}
