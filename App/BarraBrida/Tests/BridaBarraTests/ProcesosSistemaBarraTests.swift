import Foundation
import Testing
@testable import BarraBrida

@Suite("Presión de memoria de la barra", .estadoDePruebaPropio)
struct ProcesosSistemaBarraTests {
    private func procesos(entorno: [String: String]) -> ProcesosSistemaBarra {
        ProcesosSistemaBarra(estadoDir: URL(fileURLWithPath: "/Volumes/DiscoExterno/estado-prueba"), entorno: entorno)
    }

    @Test("En una prueba aislada manda BRIDA_PRESION_PRUEBA")
    func presionDePruebaEnAislamiento() {
        for valor in ["1", "2", "4"] {
            let p = procesos(entorno: ["GESTOR_PRUEBA": "/Volumes/DiscoExterno/prueba", "BRIDA_PRESION_PRUEBA": valor])
            #expect(p.presion == Int(valor))
        }
    }

    @Test("Sin prueba aislada o con un valor que no es 1, 2 ni 4 se mide el kernel")
    func presionDePruebaFueraDeAislamiento() {
        let real = procesos(entorno: [:]).presion
        let otro = real == 2 ? "4" : "2"
        #expect(procesos(entorno: ["BRIDA_PRESION_PRUEBA": otro]).presion == real)
        #expect(procesos(entorno: ["GESTOR_PRUEBA": "", "BRIDA_PRESION_PRUEBA": otro]).presion == real)
        #expect(procesos(entorno: ["GESTOR_PRUEBA": "/Volumes/DiscoExterno/prueba", "BRIDA_PRESION_PRUEBA": "3"]).presion == real)
    }
}
