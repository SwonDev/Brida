//
//  MartilloTests.swift — martillo de bloqueos
//
//  Muchas conexiones sobre un mismo archivo, como hace la app: dos escritores y
//  varios lectores de solo lectura. Solo se ejecuta con BRIDA_MARTILLO_SQLITE=1,
//  para no ralentizar la suite normal. Sirve para medir, bajo carga, cuántos
//  fallos de escritura aparecen con y sin el arreglo.
//

import Foundation
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Martillo de bloqueos", .serialized, .estadoDePruebaPropio)
struct MartilloTests {
    @Test("muchos escritores y lectores sobre el mismo archivo",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_MARTILLO_SQLITE"] == "1"))
    func martillo() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("martillo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let datos = Data(repeating: 0x41, count: 4096)
        let fallos = ContadorFallos()
        let escrituras = 1_000
        await withTaskGroup(of: Void.self) { grupo in
            for clave in ["a", "b"] {
                grupo.addTask {
                    for i in 0..<escrituras {
                        do {
                            _ = try AlmacenInstantaneasSQLite.escribir(
                                datos, clave: clave, en: carpeta,
                                fecha: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
                        } catch {
                            let firma = (error as? AlmacenInstantaneasSQLite.ErrorAlmacen)?
                                .detalle.firma ?? String(describing: error)
                            fallos.registrar("escribir \(clave) i=\(i) \(firma)")
                        }
                    }
                }
            }
            for _ in 0..<4 {
                grupo.addTask {
                    for _ in 0..<(escrituras * 2) {
                        _ = AlmacenInstantaneasSQLite.leer("a", en: carpeta, limite: 2 * 1024 * 1024)
                    }
                }
            }
        }
        print("MARTILLO escrituras=\(escrituras * 2) fallos=\(fallos.cantidad)")
        for firma in fallos.firmas { print("MARTILLO-FALLO \(firma)") }
        #expect(fallos.cantidad == 0)
    }
}

private final class ContadorFallos: @unchecked Sendable {
    private let estado = Mutex<[String]>([])
    nonisolated var cantidad: Int { estado.withLock { $0.count } }
    nonisolated var firmas: [String] { estado.withLock { $0 } }
    nonisolated func registrar(_ firma: String) { estado.withLock { $0.append(firma) } }
}
