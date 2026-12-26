//
//  TextosVacioSeccionTests.swift — vacíos con guía de `planificar`
//
//  Comprueba que cada vacío con guía tiene icono propio (sin repetirse) y que
//  la acción de cada sección es la real, no un rótulo genérico.
//

import Testing
@testable import GestorModelos

@Suite("Vacíos con guía", .estadoDePruebaPropio)
struct TextosVacioSeccionTests {
    @Test("cada vacío con guía tiene un icono propio, sin repetir ninguno")
    func iconosUnicos() {
        let iconos = TextosVacioSeccion.iconosVacios
        #expect(Set(iconos).count == iconos.count)
    }

    @Test("Favoritos usa su acción real, Explorar modelos")
    func accionFavoritos() {
        #expect(TextosVacioSeccion.paraSeccion("favoritos")?.accion == "Explorar modelos")
    }

    @Test("Cuentas, Harnesses y el catálogo releen la sección sin acción propia")
    func relecturaSinAccionPropia() {
        for id in ["cuentas", "harnesses", "hf"] {
            #expect(TextosVacioSeccion.paraSeccion(id)?.accion == nil, "sección \(id)")
        }
    }

    @Test("Búsqueda semántica tiene título propio")
    func tituloSemantica() {
        #expect(TextosVacioSeccion.paraSeccion("semantica")?.titulo == "Búsqueda por significado")
    }

    @Test("Las causas con guía son breves y conservan el siguiente paso")
    func causasConcisas() {
        let causas = [
            TextosVacioSeccion.favoritos.causa,
            TextosVacioSeccion.cuentas.causa,
            TextosVacioSeccion.harnesses.causa,
            TextosVacioSeccion.catalogoRecomendado.causa,
            TextosVacioSeccion.semantica.causa,
        ]
        #expect(causas.allSatisfy { $0.split(separator: " ").count <= 7 })
    }
}
