//
//  CoincidenciaConsultaTests.swift — la lista solo responde a lo que se pidió
//
//  Cubre la regla que separa consulta y ranking: un repo id se compara por
//  identidad y el texto exige todas sus palabras en el id, el nombre o las
//  etiquetas. Sin red: el tipo es puro.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Coincidencia de la consulta con cada resultado", .estadoDePruebaPropio)
struct CoincidenciaConsultaTests {
    @Test("Un repo id exige el mismo identificador, no un parecido")
    func repoIdExacto() {
        #expect(CoincidenciaConsulta.esRepoId("Qwen/Qwen3.5-0.8B"))
        #expect(CoincidenciaConsulta.esRepoId("bartowski/Qwen_Qwen3.5-0.8B-GGUF"))
        #expect(!CoincidenciaConsulta.esRepoId("qwen 3.5"))
        #expect(!CoincidenciaConsulta.esRepoId("Qwen/"))
        #expect(CoincidenciaConsulta.coincide(
            id: "Qwen/Qwen3.5-0.8B", nombre: nil, tags: [],
            consulta: "qwen/qwen3.5-0.8b"))
        #expect(!CoincidenciaConsulta.coincide(
            id: "Qwen/Qwen3.5-0.8B-Base", nombre: nil, tags: [],
            consulta: "Qwen/Qwen3.5-0.8B"))
        #expect(!CoincidenciaConsulta.coincide(
            id: "thinkingmachines/Inkling-2-Mini", nombre: nil, tags: ["multimodal"],
            consulta: "Qwen/Qwen3.5-0.8B"))
    }

    @Test("El texto exige todas sus palabras, sin tildes ni mayúsculas")
    func texto() {
        #expect(CoincidenciaConsulta.coincide(
            id: "1864281", nombre: "Qwen-Image", tags: [], consulta: "qwen"))
        #expect(CoincidenciaConsulta.coincide(
            id: "118441", nombre: "Mysterious", tags: ["qwen"], consulta: "QWEN"))
        #expect(CoincidenciaConsulta.coincide(
            id: "1", nombre: "Café con leche", tags: [], consulta: "CAFÉ"))
        #expect(!CoincidenciaConsulta.coincide(
            id: "2", nombre: "Realistic Vision V6.0 B1", tags: ["sd 1.5"], consulta: "qwen"))
        #expect(!CoincidenciaConsulta.coincide(
            id: "3", nombre: "Qwen Image Edit", tags: [], consulta: "qwen video"))
    }

    @Test("Una consulta de un solo carácter se compara como subcadena")
    func consultaCorta() {
        #expect(CoincidenciaConsulta.coincide(
            id: "7", nombre: "Modelo 7", tags: [], consulta: "7"))
        #expect(!CoincidenciaConsulta.coincide(
            id: "8", nombre: "Otro modelo", tags: [], consulta: "7"))
    }

    @Test("Sin consulta no se descarta nada")
    func sinConsulta() {
        #expect(CoincidenciaConsulta.coincide(id: "x/y", nombre: nil, tags: [], consulta: "  "))
        #expect(CoincidenciaConsulta.filtrar([], consulta: "").isEmpty)
    }
}
