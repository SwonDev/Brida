//
//  ExploradorCabeceraTests.swift — recuento del Explorador HF
//
//  La leyenda de Hugging Face no decía cuántos resultados había. El nombre
//  accesible del campo y del botón de búsqueda se fija en la suite transversal
//  y se comprueba en la app real con `manejar arbol`, porque SwiftUI no publica
//  su árbol AX en pruebas sin un cliente de accesibilidad.
//

import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Explorador · leyenda", .estadoDePruebaPropio)
struct ExploradorCabeceraTests {
    @Test("Hugging Face cuenta sus resultados visibles junto a la consulta")
    func leyendaConRecuento() {
        #expect(VistaExplorador.leyenda(proveedor: .hf, consulta: "qwen", fase: .listo, visibles: 1)
            == "Resultados para «qwen» · 1 resultado")
        #expect(VistaExplorador.leyenda(proveedor: .hf, consulta: "qwen", fase: .listo, visibles: 26)
            == "Resultados para «qwen» · 26 resultados")
        // Civitai ya lleva el recuento en su barra de modalidad: no se repite.
        #expect(VistaExplorador.leyenda(proveedor: .civitai, consulta: "anime", fase: .listo, visibles: 26)
            == "Resultados para «anime»")
        // Sin consulta se nombra el catálogo por su orden; nunca parece una búsqueda.
        #expect(VistaExplorador.leyenda(proveedor: .hf, consulta: "  ", fase: .listo, visibles: 4)
            == "Lo más popular en Hugging Face")
        // Antes de la primera lectura no hay leyenda que mostrar.
        #expect(VistaExplorador.leyenda(proveedor: .hf, consulta: "qwen", fase: .inicial, visibles: 0) == nil)
        #expect(VistaExplorador.leyenda(proveedor: .civitai, consulta: "anime", fase: .vacio, visibles: 0) == nil)
    }
}
