//
//  JSONEstrictoTests.swift — el escáner del manifiesto
//
//  Entradas puras, sin red ni archivos: codificación, gramática, duplicados y
//  profundidad que se rechazan antes de que lea nadie más.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("JSON estricto del manifiesto", .estadoDePruebaPropio)
struct JSONEstrictoTests {
    @Test("JSON estricto: solo UTF-8 sin BOM, sin comas finales y con duplicados cerrados")
    func jsonEstrictoSinEscapesDeCodificacion() throws {
        #expect(try CanonicalizacionJCS.objeto(Data("{\"a\":1}".utf8))["a"] as? Int == 1)
        let apretado = Data("{\"a\":1,\"b\":[2,3]}".utf8)
        #expect(try CanonicalizacionJCS.objeto(apretado).keys.sorted() == ["a", "b"])
        let utf16LE = Data([0x7B, 0x00, 0x22, 0x00, 0x61, 0x00, 0x22, 0x00, 0x3A, 0x00,
                            0x31, 0x00, 0x7D, 0x00])
        #expect(throws: ErrorJSONCanonico.invalido) { try CanonicalizacionJCS.objeto(utf16LE) }
        let texto = "{\"version\":\"1\",\"version\":\"2\"}"
        let utf16 = Data(texto.utf8.flatMap { [$0, 0x00] })
        let utf16Bom = Data([0xFF, 0xFE]) + utf16
        let utf32 = Data([0xFF, 0xFE, 0x00, 0x00] + texto.utf8.flatMap { [$0, 0x00, 0x00, 0x00] })
        for codificado in [utf16, utf16Bom, utf32] {
            #expect(throws: ErrorJSONCanonico.invalido) { try CanonicalizacionJCS.objeto(codificado) }
        }
        let conBom = Data([0xEF, 0xBB, 0xBF]) + Data("{\"a\":1}".utf8)
        #expect(throws: ErrorJSONCanonico.invalido) { try CanonicalizacionJCS.objeto(conBom) }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"build\":1,}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":1,\"b\":[1,]}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{/*comentario*/\"a\":1}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":1} extra".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data())
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":01}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":NaN}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.duplicado("a")) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":1,\"\\u0061\":2}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.duplicado("😀")) {
            try CanonicalizacionJCS.objeto(Data("{\"\\ud83d\\ude00\":1,\"😀\":2}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":\"\\ud83d\"}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.invalido) {
            try CanonicalizacionJCS.objeto(Data("{\"a\":\"\n\"}".utf8))
        }
        #expect(try CanonicalizacionJCS.objeto(Data("{\"a\":\"\\ud83d\\ude00\"}".utf8))["a"] as? String
                == "😀")
    }

    @Test("UTF-8 inválido dentro de una cadena: truncado, sobrelargo, sustituto o ajeno")
    func utf8Invalido() throws {
        for roto: [UInt8] in [[0xC3, 0x28], [0xC0, 0xAF], [0xED, 0xA0, 0x80], [0xFF], [0xE2, 0x82]] {
            let datos = Data(Array("{\"a\":\"".utf8) + roto + Array("\"}".utf8))
            #expect(throws: ErrorJSONCanonico.invalido, "\(roto)") {
                try EscaneoJSON.validarEstricto(datos)
            }
        }
        try EscaneoJSON.validarEstricto(Data("{\"ñ\":\"€ 😀\"}".utf8))
    }

    @Test("La profundidad se corta antes de apilar, sea cual sea el anidamiento")
    func anidamientoAcotado() throws {
        let limite = EscaneoJSON.profundidadMaxima
        let justo = String(repeating: "[", count: limite) + String(repeating: "]", count: limite)
        try EscaneoJSON.validarEstricto(Data(justo.utf8))
        for apertura in ["[", "{\"a\":"] {
            #expect(throws: ErrorJSONCanonico.profundidad) {
                try EscaneoJSON.validarEstricto(Data(String(repeating: apertura, count: 100_000).utf8))
            }
        }
        for roto in ["[1}", "{\"a\":1]", "[1 2]", "{\"a\" 1}", "{1:2}", "[,1]", "1,2", "[", "tru", "-",
                     "[1\u{0C}]", "[\u{0B}1]", "[\u{A0}1]", "['a']"] {
            #expect(throws: ErrorJSONCanonico.invalido, "\(roto)") {
                try EscaneoJSON.validarEstricto(Data(roto.utf8))
            }
        }
        try EscaneoJSON.validarEstricto(Data(" { \"a\" : [ true , false , null , -12 , { } , [ ] ] } ".utf8))
    }
}
