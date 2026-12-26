//
//  InstantaneaListaBlancaTests.swift — lista blanca por campo de la instantánea
//
//  Los campos de riesgo (rutas de log, socket y pid_archivo; líneas de comando) no deben
//  aparecer en los bytes del archivo escrito. Cada campo lleva un centinela único: si el
//  centinela aparece en el archivo, el campo se ha filtrado. La prueba no depende de cómo
//  está implementado el DTO, solo de lo que llega al disco.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Lista blanca por campo de la instantánea", .estadoDePruebaPropio)
struct InstantaneaListaBlancaTests {

    /// Instancia de harness con centinelas en los campos que nunca deben persistirse.
    private func instanciaConCentinelas() throws -> InstanciaHarness {
        let json = """
        {"id":"omp-1","backend":"omp","puerto":8123,"pid":4242,
         "pid_archivo":"/CENTINELA-PIDARCHIVO-7f3a/pid",
         "socket":"/CENTINELA-SOCKET-7f3a.sock",
         "log":"/CENTINELA-LOG-7f3a.log",
         "estado":"activo","modelo":"qwen-centinela","trabajando":true,
         "slots_activos":1,"conexiones":2,
         "registro_mtime":"2026-11-28T10:00:00Z","ultima_actividad":"2026-11-28T10:00:00Z"}
        """
        return try JSONDecoder().decode(InstanciaHarness.self, from: Data(json.utf8))
    }

    @Test("El centinela de log, socket y pid_archivo llega al modelo pero no al disco")
    func harnessSinRutasEnElArchivo() async throws {
        let instancia = try instanciaConCentinelas()
        // Control: el centinela está en el modelo; si no, la prueba no probaría nada.
        #expect(instancia.log?.contains("CENTINELA-LOG") == true)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("s24-lista-\(UUID().uuidString)", isDirectory: true)
        let escritor = EscritorInstantanea(directorio: dir)
        let dto = InstantaneaHarnessDTO(instancia)
        let datos = try JSONEncoder().encode([dto])

        try await escritor.escribir(datos, en: "harnesses-v1.json", generacion: 1, fecha: Date())

        let enDisco = try #require(AlmacenInstantaneasSQLite.leer(
            "harnesses-v1.json", en: dir, limite: 2 * 1024 * 1024))
        let texto = String(decoding: enDisco, as: UTF8.self)
        #expect(!texto.contains("CENTINELA"))
        #expect(!texto.contains("pid_archivo"))
        #expect(!texto.contains("\"socket\""))
        #expect(!texto.contains("\"log\""))
        // Lo que sí es dato de la vista sigue en el archivo.
        #expect(texto.contains("qwen-centinela") == true)
    }
}
