//
//  LectorLineasProcesoTests.swift — el lector de la salida de omp no toca descriptores ajenos
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Lector de líneas de un proceso", .timeLimit(.minutes(15)), .estadoDePruebaPropio)
nonisolated struct LectorLineasProcesoTests {
    @Test("Entrega líneas partidas, omite las vacías y da la última sin salto")
    func lineas() async throws {
        let tuberia = Pipe()
        let lector = try LectorLineasProceso(salida: tuberia.fileHandleForReading)
        let escritor = tuberia.fileHandleForWriting
        try escritor.write(contentsOf: Data("uno\r\n\nd".utf8))
        try escritor.write(contentsOf: Data("os · ñ\u{2028}x\ntres".utf8))
        try escritor.close()
        var recibidas: [String] = []
        for try await linea in lector.lineas { recibidas.append(linea) }
        #expect(recibidas == ["uno", "dos · ñ\u{2028}x", "tres"])
    }

    @Test("Con otra sesión en silencio, cerrar un lector no se lleva datos de una tubería nueva")
    func cierreNoRobaDatos() async throws {
        let silenciosa = Pipe()
        let otra = try LectorLineasProceso(salida: silenciosa.fileHandleForReading)
        let lecturaOtra = Task { for try await _ in otra.lineas {} }
        for _ in 0..<40 {
            let tuberia = Pipe()
            let lector = try LectorLineasProceso(salida: tuberia.fileHandleForReading)
            let lectura = Task { for try await _ in lector.lineas {} }
            lectura.cancel()
            lector.cancelar()
            await lector.esperarCierre()

            // Las tuberías nuevas reutilizan los números recién liberados.
            let nuevas = (0..<4).map { _ in Pipe() }
            let datos = Data(repeating: 65, count: 5_000)
            for nueva in nuevas {
                try nueva.fileHandleForWriting.write(contentsOf: datos)
                try nueva.fileHandleForWriting.close()
            }
            try silenciosa.fileHandleForWriting.write(contentsOf: Data("x\n".utf8))
            for nueva in nuevas {
                #expect(try nueva.fileHandleForReading.readToEnd()?.count == datos.count)
            }
        }
        otra.cancelar()
        await otra.esperarCierre()
        _ = await lecturaOtra.result
    }

    @Test("Una sesión en silencio no bloquea la lectura de otra")
    func sesionesIndependientes() async throws {
        let silenciosa = Pipe()
        let otra = try LectorLineasProceso(salida: silenciosa.fileHandleForReading)
        let lecturaOtra = Task { for try await _ in otra.lineas {} }
        let activa = Pipe()
        let lector = try LectorLineasProceso(salida: activa.fileHandleForReading)
        try activa.fileHandleForWriting.write(contentsOf: Data("hola\n".utf8))
        var iterador = lector.lineas.makeAsyncIterator()
        #expect(try await iterador.next() == "hola")
        for abierto in [otra, lector] { abierto.cancelar(); await abierto.esperarCierre() }
        _ = await lecturaOtra.result
    }
}
