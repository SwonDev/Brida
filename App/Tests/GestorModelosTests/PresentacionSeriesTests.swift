//
//  PresentacionSeriesTests — condiciones de las series de
//  `benchmark-multimedia`
//
//  Una lista vacía publicada por el backend se muestra como «Ninguno»; los
//  campos sin dato se pliegan, pero no se convierten en un valor falso.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Condiciones visibles de `benchmark-multimedia`", .estadoDePruebaPropio)
struct PresentacionSeriesTests {

    private func condiciones(_ json: String) throws -> CondicionesMedidaMultimedia {
        try JSONDecoder().decode(CondicionesMedidaMultimedia.self, from: Data(json.utf8))
    }

    @Test("Lista vacía publicada: «Ninguno» como dato, no ausente")
    func listaVaciaPublicada() throws {
        let condiciones = try condiciones("""
        {"loras": [], "motor": "mlx-serve"}
        """)
        let vista = PresentacionSeries.condiciones(condiciones)
        #expect(vista.informadas.first { $0.titulo == "LoRA" }?.texto == "Ninguno")
        #expect(vista.informadas.contains { $0.titulo == "Motor" && $0.texto == "mlx-serve" })
        #expect(!vista.sinDato.contains("LoRA"))
    }

    @Test("Nulo y texto en blanco cuentan como sin dato")
    func ausentesSePliegan() throws {
        let condiciones = try condiciones("""
        {"modelo": null, "revision": "   ", "casos": {}}
        """)
        let vista = PresentacionSeries.condiciones(condiciones)
        #expect(vista.informadas.isEmpty)
        #expect(vista.sinDato.contains("Modelo"))
        #expect(vista.sinDato.contains("Revisión"))
        #expect(vista.sinDato.contains("Casos"))
    }

    @Test("Solo se pliegan los campos sin valor; el orden es fijo")
    func ordenEstable() throws {
        let condiciones = try condiciones("""
        {"motor": "kokoro", "cuantizacion": "Q8_0"}
        """)
        let vista = PresentacionSeries.condiciones(condiciones)
        #expect(vista.informadas.map(\.titulo) == ["Motor", "Cuantización"])
        #expect(vista.sinDato.count == PresentacionSeries.campos.count - 2)
        #expect(vista.sinDato.first == "Versión del motor")
    }
}
