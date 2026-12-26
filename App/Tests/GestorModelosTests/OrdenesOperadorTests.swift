//
//  OrdenesOperadorTests.swift — toda orden que `modelos-control` declara para la app tiene su caso
//  en `OrdenBackend`; las que exigen la firma del operador son de terminal y la app no las
//  construye.
//

import Testing

@testable import GestorModelosCore

@Suite("Órdenes de operador en OrdenBackend", .estadoDePruebaPropio)
struct OrdenesOperadorTests {
    @Test("La app no construye las órdenes que exigen la firma del operador",
          arguments: [
              ["firma", "brida", "revocar", "--json-stdin"],
              ["firma", "brida", "alcance", "asignar", "--json-stdin"],
              ["firma", "brida", "recuperar", "--json-stdin"],
              ["firma", "nonces", "reparar", "--json-stdin"],
          ])
    func operador(forma: [String]) {
        #expect(OrdenBackend(argv: forma) == nil)
    }
}
