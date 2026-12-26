//
//  FinderTests.swift — «Mostrar en Finder» con abridor inyectado
//
//  El ejecutor es un doble y el abridor registra las URL: estas pruebas nunca
//  lanzan el CLI ni abren Finder. El árbol de pesos vive en un directorio temporal.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Responde `gestion tamano` y `gestion inventario` (la raíz de modelos) sin lanzar el CLI.
private struct EjecutorTamano: EjecutorBackend {
    let tamano: String
    let inventario: String
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let texto = orden.argumentos.contains("inventario") ? inventario : tamano
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(texto.utf8))
    }
}

@MainActor
private final class AbridorRegistrado {
    private(set) var llamadas: [[URL]] = []
    func abrir(_ urls: [URL]) { llamadas.append(urls) }
}

@MainActor
@Suite("Mostrar en Finder", .estadoDePruebaPropio)
struct FinderTests {
    private func arbol() throws -> (raiz: URL, peso: URL) {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("r630-finder-\(UUID().uuidString)", isDirectory: true)
        let carpeta = raiz.appendingPathComponent("models/Foo", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let peso = carpeta.appendingPathComponent("foo.gguf")
        try Data("pesos".utf8).write(to: peso)
        try Data("léeme".utf8).write(to: carpeta.appendingPathComponent("README.md"))
        return (raiz, peso)
    }

    private func tamano(raiz: URL, archivos: [(ruta: String, bytes: Int)], pesos: Int) -> String {
        let lista = archivos.map {
            #"{"ruta":"\#($0.ruta)","unidad":0,"bytes":\#($0.bytes),"rol":"pesos","compartido":false}"#
        }.joined(separator: ",")
        return """
        {"version_contrato":1,"estado":"ok","operacion":"tamano","error":null,"datos":{"id":"foo",
         "bytes_total":\(pesos),"bytes_liberables":\(pesos),"desglose":{"pesos":\(pesos)},"archivos_n":\(archivos.count),
         "unidades":[{"tipo":"archivo","ruta":"\(raiz.path)/models/Foo","revision":null,"exclusiva":true,"archivos_n":\(archivos.count)}],
         "excluidas":[],"archivos":[\(lista)]}}
        """
    }

    private func inventario(raiz: URL) -> String {
        """
        {"version_contrato":1,"estado":"ok","operacion":"inventario","error":null,"datos":{"bytes_total":5,
         "volumen":{"ruta":"\(raiz.path)","total":100,"libre":50},"modelos":[],"nota":null}}
        """
    }

    @Test("Entrega al abridor exactamente el peso del modelo, no el resto de archivos")
    func abreElPeso() async throws {
        let (raiz, peso) = try arbol()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let abridor = AbridorRegistrado()
        let ejecutor = EjecutorTamano(
            tamano: tamano(raiz: raiz, archivos: [("foo.gguf", 5), ("README.md", 7)], pesos: 5), inventario: inventario(raiz: raiz))
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor), abrirEnFinder: { abridor.abrir($0) })
        await gestion.mostrarEnFinder(id: "foo", nombre: "Foo")
        #expect(abridor.llamadas.count == 1)
        #expect(abridor.llamadas.first?.map(\.path) == [peso.standardizedFileURL.path])
        #expect(gestion.resultado?.correcto == true)
        #expect(gestion.resultado?.detalle.contains("Finder abrió") == true)
        #expect(!gestion.ocupado)
    }

    @Test("Una ruta que escapa de la raíz de modelos no se abre")
    func rechazaFueraDeRaiz() async throws {
        let (raiz, _) = try arbol()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let fuera = FileManager.default.temporaryDirectory
            .appendingPathComponent("r630-fuera-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fuera) }
        try Data("x".utf8).write(to: fuera.appendingPathComponent("raro.gguf"))
        let abridor = AbridorRegistrado()
        // El backend (falso) intenta colar un archivo con «..» y otro con ruta absoluta.
        let ejecutor = EjecutorTamano(
            tamano: tamano(
                raiz: raiz,
                archivos: [("../../../\(fuera.lastPathComponent)/raro.gguf", 1), (fuera.appendingPathComponent("raro.gguf").path, 1)],
                pesos: 2),
            inventario: inventario(raiz: raiz))
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor), abrirEnFinder: { abridor.abrir($0) })
        await gestion.mostrarEnFinder(id: "foo", nombre: "Foo")
        #expect(abridor.llamadas.isEmpty)
        #expect(gestion.resultado?.correcto == false)
        #expect(gestion.resultado?.detalle.contains("No se encontró un peso local") == true)
    }

    @Test("Sin pesos locales dice el motivo y no abre nada")
    func sinPesos() async throws {
        let (raiz, _) = try arbol()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let abridor = AbridorRegistrado()
        let ejecutor = EjecutorTamano(
            tamano: tamano(raiz: raiz, archivos: [("README.md", 7)], pesos: 0), inventario: inventario(raiz: raiz))
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: ejecutor), abrirEnFinder: { abridor.abrir($0) })
        await gestion.mostrarEnFinder(id: "foo", nombre: "Foo")
        #expect(abridor.llamadas.isEmpty)
        #expect(gestion.resultado?.correcto == false)
    }
}
