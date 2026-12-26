//
//  MotoresCanalesTests — campos aditivos de `motores` y avatar de
//  actualización
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("`motores` publica canal, verificación y actualizaciones", .estadoDePruebaPropio)
struct MotoresCanalesTests {
    @Test("La respuesta real se decodifica con los campos aditivos")
    func camposReales() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "motores_canales")
        let porId = Dictionary(uniqueKeysWithValues: respuesta.motores.map { ($0.id, $0) })
        #expect(porId["atomic"]?.canal == "experimental")
        #expect(porId["atomic"]?.sha256?.count == 64)
        #expect(porId["splash"]?.canal == "bloqueado")
        #expect(porId["strata"]?.actualizacionPendiente == true)
        #expect(porId["strata"]?.versionDisponible == "0.1.67")
        #expect(porId["omlx"]?.comprobado?.contains("2026-11-24") == true)
    }

    @Test("La insignia de actualización solo aparece donde el backend la declara")
    func insignia() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "motores_canales")
        let filas = MotorDatos.filas(respuesta)
        let pendientes = filas.filter(\.actualizacionDisponible)
        #expect(pendientes.map(\.id) == ["strata"])
        #expect(filas.first { $0.id == "atomic" }?.canal == "experimental")
        #expect(filas.first { $0.id == "omlx" }?.verificacion == nil)
    }

    @Test("El fixture anterior sin estos campos sigue siendo válido")
    func compatible() throws {
        let anterior = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let filas = MotorDatos.filas(anterior)
        #expect(!filas.isEmpty)
        #expect(filas.filter(\.actualizacionDisponible).map(\.id) == ["qwegn"], "sin esos campos, lo dicen sus versiones")
        #expect(filas.allSatisfy { $0.canal == nil })
    }
}
