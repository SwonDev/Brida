//
//  IdiomasModeloTests.swift — lo que se dice de un modelo cuyo autor no declara el idioma de la app
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Idiomas que declara un modelo", .estadoDePruebaPropio)
struct IdiomasModeloTests {
    private func aviso(_ idiomas: [String]?, _ idioma: String = "es") -> String? {
        IdiomasModelo.aviso(idiomas, locale: Locale(identifier: idioma))
    }

    @Test("Cada idioma de la app se busca a sí mismo", arguments: [
        ("es", "Su autor no declara español"), ("en", "Its author doesn’t list English"), ("zh-Hans", "作者未声明支持中文"),
    ])
    func noDeclarado(idioma: String, texto: String) {
        #expect(aviso(["fr", "de"], idioma) == texto)
        #expect(aviso(["fr", String(idioma.prefix(2))], idioma) == nil)
    }

    @Test("Sin ninguno se dice que no se sabe; multilingüe o sin mirar, nada")
    func sinDato() {
        #expect(aviso([]) == "Su autor no dice qué idiomas habla")
        #expect(aviso(["multilingual"]) == nil)
        #expect(aviso(nil) == nil)
    }

    @Test("La ficha y la recomendación leen los idiomas que manda el servicio")
    func contrato() throws {
        var ficha = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            ItemCatalogo(repositorio: "org/modelo", nombre: "Modelo"))) as? [String: Any] ?? [:]
        ficha["idiomas"] = ["en"]
        let leida = try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: ficha))
        #expect(leida.idiomas == ["en"])
        #expect(ItemCatalogo(repositorio: "org/modelo", nombre: "Modelo").idiomas == nil)
    }
}
