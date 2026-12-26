//
//  InstantaneaSeguraTests.swift — escritura segura de la instantánea
//
//  Comprueba permisos privados (carpeta 0700, base SQLite 0600, también si la carpeta ya
//  existía con 0755) y el orden de las escrituras: una escritura de generación
//  anterior nunca pisa a una más reciente, y un borrado gana a las escrituras previas.
//  Todo se prueba en un directorio temporal propio, nunca en Application Support.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Escritura segura de la instantánea", .estadoDePruebaPropio)
struct InstantaneaSeguraTests {

    /// Directorio temporal propio de cada prueba. Cada prueba lo borra con `limpiar` en un `defer`.
    private func temporal(_ nombre: String) throws -> URL {
        let url = LimpiezaTemporalPruebas.base
            .appendingPathComponent("s24-segura-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func limpiar(_ raiz: URL) {
        LimpiezaTemporalPruebas.vaciarOIndicar(raiz, prefijo: "s24-segura-")
    }

    private func permisos(_ url: URL) throws -> Int {
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        return (atributos[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test("La carpeta queda 0700 aunque existiera con 0755 y SQLite queda en 0600")
    func permisosPrivados() async throws {
        let raiz = try temporal("permisos")
        defer { limpiar(raiz) }
        let dir = raiz.appendingPathComponent("instantanea", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let escritor = EscritorInstantanea(directorio: dir)

        try await escritor.escribir(Data("{}".utf8), en: "estado-v1.json", generacion: 1, fecha: Date())

        #expect(try permisos(dir) & 0o777 == 0o700)
        #expect(try permisos(AlmacenInstantaneasSQLite.url(en: dir)) & 0o777 == 0o600)
    }

    @Test("Una escritura de generación anterior no pisa a la más reciente")
    func escrituraAtrasadaNoPisa() async throws {
        let dir = try temporal("orden")
        defer { limpiar(dir) }
        let escritor = EscritorInstantanea(directorio: dir)

        try await escritor.escribir(Data("nueva".utf8), en: "inicio-v1.json", generacion: 2, fecha: Date())
        let aplicada = try await escritor.escribir(Data("vieja".utf8), en: "inicio-v1.json", generacion: 1, fecha: Date())

        #expect(aplicada == false)
        let contenido = try #require(AlmacenInstantaneasSQLite.leer(
            "inicio-v1.json", en: dir, limite: 1024))
        #expect(String(decoding: contenido, as: UTF8.self) == "nueva")
    }

    @Test("Un borrado gana a las escrituras de generación anterior")
    func borradoGanaAEscriturasPrevias() async throws {
        let dir = try temporal("borrado")
        defer { limpiar(dir) }
        let escritor = EscritorInstantanea(directorio: dir)

        try await escritor.escribir(Data("previa".utf8), en: "galeria-v1.json", generacion: 1, fecha: Date())
        try await escritor.borrarTodo(generacion: 3)
        let aplicada = try await escritor.escribir(Data("tardia".utf8), en: "galeria-v1.json", generacion: 2, fecha: Date().addingTimeInterval(-10))

        #expect(aplicada == false)
        #expect(AlmacenInstantaneasSQLite.leer("galeria-v1.json", en: dir, limite: 1024) == nil)
    }

    @Test("Tras un borrado, una escritura posterior sí se aplica")
    func escrituraPosteriorAlBorradoSeAplica() async throws {
        let dir = try temporal("reescritura")
        defer { limpiar(dir) }
        let escritor = EscritorInstantanea(directorio: dir)

        try await escritor.borrarTodo(generacion: 3)
        let aplicada = try await escritor.escribir(Data("nueva".utf8), en: "perfiles-v1.json", generacion: 4, fecha: Date().addingTimeInterval(1))

        #expect(aplicada == true)
        #expect(AlmacenInstantaneasSQLite.leer("perfiles-v1.json", en: dir, limite: 1024) != nil)
    }

    @Test("La barrera SQLite impide que otra instancia recree una instantánea borrada")
    func barreraCompartidaEntreEscritores() async throws {
        let dir = try temporal("barrera-compartida")
        defer { limpiar(dir) }
        let escritorPrevio = EscritorInstantanea(directorio: dir)
        let escritorIndependiente = EscritorInstantanea(directorio: dir)
        let fechaPrevista = Date()
        try await escritorPrevio.escribir(
            Data("previa".utf8), en: "galeria-v1.json", generacion: 1, fecha: fechaPrevista)
        try await escritorIndependiente.borrarTodo(generacion: 1)

        let tardia = try await escritorPrevio.escribir(
            Data("tardia".utf8), en: "galeria-v1.json", generacion: 2, fecha: fechaPrevista)

        #expect(tardia == false)
        #expect(AlmacenInstantaneasSQLite.leer("galeria-v1.json", en: dir, limite: 1024) == nil)
    }

    @Test("SQLite mantiene la caché por debajo del límite y desaloja la menos usada")
    func limiteYLRU() async throws {
        let dir = try temporal("lru")
        defer { limpiar(dir) }
        let escritor = EscritorInstantanea(directorio: dir)
        let carga = Data(repeating: 0x5A, count: 1_900_000)
        let base = Date(timeIntervalSince1970: 1_000)

        for indice in 0..<3 {
            try await escritor.escribir(
                carga,
                en: "entrada-\(indice).json",
                generacion: indice + 1,
                fecha: base.addingTimeInterval(Double(indice))
            )
        }
        // El primer elemento pasa a ser el más reciente; al agregar el cuarto,
        // el segundo debe ser el primero que se desaloje.
        #expect(AlmacenInstantaneasSQLite.leer("entrada-0.json", en: dir, limite: carga.count) != nil)
        try await escritor.escribir(
            carga,
            en: "entrada-3.json",
            generacion: 4,
            fecha: base.addingTimeInterval(3)
        )

        #expect(AlmacenInstantaneasSQLite.leer("entrada-0.json", en: dir, limite: carga.count) != nil)
        #expect(AlmacenInstantaneasSQLite.leer("entrada-1.json", en: dir, limite: carga.count) == nil)
        #expect(AlmacenInstantaneasSQLite.leer("entrada-2.json", en: dir, limite: carga.count) != nil)
        #expect(AlmacenInstantaneasSQLite.leer("entrada-3.json", en: dir, limite: carga.count) != nil)

        let bytesFisicos = try FileManager.default.attributesOfItem(
            atPath: AlmacenInstantaneasSQLite.url(en: dir).path)[.size] as? NSNumber
        #expect(try #require(bytesFisicos).intValue <= 8 * 1024 * 1024)
    }
}
