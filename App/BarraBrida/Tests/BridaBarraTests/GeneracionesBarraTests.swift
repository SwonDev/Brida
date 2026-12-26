//
//  GeneracionesBarraTests.swift — generaciones del registro y salud de la barra
//

import Foundation
import Testing
@testable import BarraBrida

@Suite("Generaciones y resumen de la barra", .estadoDePruebaPropio)
struct GeneracionesBarraTests {
    private func trabajo(_ id: String, tipo: String = "generar", estado: String = "completado",
                         actualizado: Double? = 1_000) -> [String: Any] {
        var t: [String: Any] = ["id": id, "tipo": tipo, "estado": estado]
        if let actualizado { t["actualizado"] = actualizado }
        return t
    }

    @Test("Solo cuenta generaciones completadas")
    func soloCompletadas() {
        let g = GeneracionesBarra.desde([
            trabajo("a"),
            trabajo("b", estado: "cancelado"),
            trabajo("c", tipo: "benchmark"),
            trabajo("d", estado: "fallido"),
        ])
        #expect(g.total == 1)
        #expect(g.ultima?.id == "a")
    }

    @Test("Ordena por fecha de actualización y limita las recientes a tres")
    func ordenYLimite() {
        let g = GeneracionesBarra.desde([
            trabajo("viejo", actualizado: 100),
            trabajo("nuevo", actualizado: 400),
            trabajo("medio", actualizado: 250),
            trabajo("tope", actualizado: 50),
        ])
        #expect(g.total == 4)
        #expect(g.recientes.map(\.id) == ["nuevo", "medio", "viejo"])
        #expect(g.ultima?.id == "nuevo")
    }

    @Test("Sin fecha de actualización usa la de creación y descarta filas sin id o sin fecha")
    func fechaAlternativaYFilasInvalidas() {
        let creado: [String: Any] = ["id": "c", "tipo": "generar", "estado": "completado", "creado": 900.0]
        let sinId: [String: Any] = ["tipo": "generar", "estado": "completado", "actualizado": 800.0]
        let g = GeneracionesBarra.desde([creado, sinId, trabajo("x", actualizado: nil)])
        #expect(g.total == 1)
        #expect(g.ultima?.id == "c")
    }

    @Test("Sin trabajos no hay última generación")
    func vacio() {
        #expect(GeneracionesBarra.desde([]) == .vacias)
        #expect(GeneracionesBarra.vacias.ultima == nil)
    }

    @Test("La salud resume avisos en una palabra")
    func salud() {
        #expect(ResumenBarra.textoSalud(avisos: 0, hayErrores: false) == "Correcta")
        #expect(ResumenBarra.textoSalud(avisos: 1, hayErrores: false) == "1 aviso")
        #expect(ResumenBarra.textoSalud(avisos: 3, hayErrores: false) == "3 avisos")
        #expect(ResumenBarra.textoSalud(avisos: 2, hayErrores: true) == "Atención")
    }
}
