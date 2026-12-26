import Foundation
import Testing
@testable import GestorModelosCore

/// El E2E de la ranura 5 abortaba con `NSFileHandleOperationException` en `EscritorStdin`. Causa:
/// `ProcesoControl.cerrar()` cerraba el extremo de escritura mientras la tarea desacoplada escribía
/// o cerraba ese mismo extremo. La excepción es de Objective-C y ningún `catch` la atrapa.
@Suite("Runner · cierre de stdin sin carreras", .estadoDePruebaPropio)
struct EscritorStdinCierreTests {
    private func control(entrada: Int, binario: String = "/usr/bin/true",
                         argumentos: [String] = []) throws -> ProcesoControl {
        try ProcesoControl(binario: URL(fileURLWithPath: binario), argumentos: argumentos, entorno: [:],
                           entrada: Data(repeating: 0x41, count: entrada), limiteSalida: 1_024)
    }

    @Test("Un hijo que sale al instante y un cierre justo después de iniciar no abortan")
    func cierreInmediatoConHijoQueSale() async throws {
        for ronda in 0..<120 {
            // Alterna una entrada que cabe en la tubería y otra mayor que su búfer (64 KiB).
            let proceso = try control(entrada: ronda.isMultiple(of: 2) ? 512 : 256 * 1024)
            #expect(try proceso.iniciar())
            proceso.cerrar()
            proceso.terminar()
            await proceso.esperarAsync()
        }
    }

    @Test("Cerrar desde varios hilos mientras se escribe es idempotente")
    func cierresConcurrentes() async throws {
        for _ in 0..<30 {
            // Un hijo vivo que no lee: la escritura de 512 KiB llena la tubería y queda pendiente.
            let proceso = try control(entrada: 512 * 1024, binario: "/bin/sleep", argumentos: ["30"])
            #expect(try proceso.iniciar())
            await withTaskGroup(of: Void.self) { grupo in
                for _ in 0..<4 { grupo.addTask { proceso.cerrar() } }
            }
            proceso.terminar()
            await proceso.esperarAsync()
        }
    }

    @Test("Con el hijo vivo, el JSON llega completo y el hijo recibe fin de entrada")
    func entradaCompletaHastaElHijo() async throws {
        let carga = Data((0..<200_000).map { UInt8($0 % 251) })
        let proceso = try ProcesoControl(binario: URL(fileURLWithPath: "/usr/bin/wc"), argumentos: ["-c"],
                                         entorno: [:], entrada: carga, limiteSalida: 4_096)
        #expect(try proceso.iniciar())
        await proceso.esperarAsync()
        let salida = await proceso.salida()
        let texto = String(decoding: salida.datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(texto == "\(carga.count)")
        proceso.cerrar()
    }
}
