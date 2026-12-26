//
//  XMarcadorPublicoTests.swift — API pública del marcador de Brida usada desde fuera del módulo
//
//  Sin `@testable`: solo lo que el módulo expone. Si el inicializador o `marcar` dejan de ser
//  públicos, esta prueba no compila.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("X · API pública del marcador", .serialized, .estadoDePruebaPropio)
struct XMarcadorPublicoTests {
    @Test("Un consumidor externo crea un marcador con su inicializador público y lo guarda con marcar")
    func creaYGuardaSinTestable() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-marcador-publico-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let idElemento = "6F1C2E4A-1B2C-4D5E-8F90-123456789ABC"
        try Data(#"""
        {"version":1,"elementos":[{"id":"\#(idElemento)","clave":"https://x.com/usuario/status/42","coleccion":"Guardados","raiz":{"usuario":"usuario","identificador":"42","urlCanonica":"https://x.com/usuario/status/42","texto":"Probando Gemma","medios":[],"enlaces":[]},"respuestas":[],"procedencia":{"origen":"botonBrida","capturadaEn":1795000000,"paginaOrigen":"https://x.com/usuario/status/42","versionSelectores":"x-dom-1"}}]}
        """#.utf8).write(to: archivo)
        let momento = Date(timeIntervalSince1970: 1_795_000_000)
        let marcador = MarcadorBridaX(etiquetas: ["modelo"], creado: momento, actualizado: momento, investigacion: .completa)

        try await AlmacenColeccionesX(archivo: archivo).marcar(UUID(uuidString: idElemento)!, marcador)

        let leido = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(leido.first?.marcador == marcador)
        #expect(leido.first?.marcador?.integracion == .noPropuesta)
    }
}
