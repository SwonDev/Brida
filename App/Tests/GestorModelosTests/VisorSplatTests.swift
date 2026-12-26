import Foundation
import GestorModelosCore
@testable import GestorModelos
import Synchronization
import Testing

@Suite("Carga acotada del visor Gaussian Splat", .estadoDePruebaPropio)
@MainActor
struct VisorSplatTests {
    private func fixture() throws -> URL {
        guard let url = Bundle.module.url(forResource: "idol_muestra", withExtension: "ply") else {
            throw FixtureError.faltaFixture("idol_muestra.ply")
        }
        return url
    }

    @Test("La carga del fixture no vacío termina con una nube lista")
    func cargaFixtureConocido() async throws {
        let cargador = CargadorVisorSplat()
        // El plazo de producción (30 s) se mide en tiempo real: bajo carga de la
        // suite completa la lectura puede tardar mucho más. Este test verifica el
        // resultado de una carga que termina; el límite se prueba aparte con un
        // lector controlado en `tiempoLimiteAccionable`.
        await cargador.cargar(url: try fixture(), tiempoLimite: .seconds(300))

        guard case .listo(let nube) = cargador.estado else {
            Issue.record("El fixture debe pasar a listo, no quedarse cargando ni fallar.")
            return
        }
        #expect(nube.cantidad == 256)
        #expect(nube.cantidadArchivo == 256)
    }

    @Test("Un PLY inválido expone el motivo y una recuperación")
    func archivoInvalidoAccionable() async {
        let cargador = CargadorVisorSplat()
        await cargador.cargar(url: URL(fileURLWithPath: "/tmp/p13-archivo-invalido.ply"), lector: { _, _ in
            throw LectorPLY.ErrorPLY.formato
        })

        guard case .error(let mensaje) = cargador.estado else {
            Issue.record("Un PLY inválido debe publicar un error, no quedarse leyendo.")
            return
        }
        #expect(mensaje.contains("formato o unos valores no admitidos"))
        #expect(mensaje.localizedCaseInsensitiveContains("comprueba"))
        #expect(mensaje.localizedCaseInsensitiveContains("vuelve a intentarlo"))
    }

    @Test("El lector publica progreso monotónico por fase")
    func progresoDelLector() throws {
        let url = try fixture()
        let capturador = CapturadorProgreso()
        let nube = try LectorPLY.leerParaVisor(url) { capturador.agregar($0) }
        let muestras = capturador.valores

        #expect(nube.cantidad == 256)
        #expect(muestras.contains { $0.fase == .archivo })
        #expect(muestras.contains { $0.fase == .vertices })
        #expect(muestras.contains { $0.fase == .conversion })
        #expect(muestras.last?.fraccion == 1)
        #expect(zip(muestras, muestras.dropFirst()).allSatisfy { $0.fraccion <= $1.fraccion })
    }

    @Test("El límite de tiempo termina en un error que permite reintentar")
    func tiempoLimiteAccionable() async throws {
        let cargador = CargadorVisorSplat()
        let url = URL(fileURLWithPath: "/tmp/p13-lectura-lenta.ply")
        let lectorIniciado = DispatchSemaphore(value: 0)
        let liberarLector = DispatchSemaphore(value: 0)
        let lectura = Task {
            await cargador.cargar(url: url, tiempoLimite: .milliseconds(250), lector: { _, _ in
                lectorIniciado.signal()
                liberarLector.wait()
                return try Self.nubeValida()
            })
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                lectorIniciado.wait()
                continuation.resume()
            }
        }
        _ = await esperarConPlazo(cada: .milliseconds(10)) {
            if case .error = cargador.estado { return true }
            return false
        }
        guard case .error(let mensaje) = cargador.estado else {
            Issue.record("La carga lenta debe dejar de mostrar el progreso al vencer el límite.")
            liberarLector.signal()
            await lectura.value
            return
        }
        #expect(mensaje.localizedCaseInsensitiveContains("vuelve a intentarlo"))
        #expect(mensaje.localizedCaseInsensitiveContains("archivo"))
        liberarLector.signal()
        await lectura.value
        if case .leyendo = cargador.estado {
            Issue.record("La finalización tardía no debe sustituir el error de tiempo límite.")
        }
    }

    @Test("La cancelación mientras la vista sigue activa tampoco deja una carga perpetua")
    func cancelacionAccionable() async throws {
        let cargador = CargadorVisorSplat()
        let url = URL(fileURLWithPath: "/tmp/p13-lectura-cancelada.ply")
        let lectorIniciado = Mutex(false)
        let lectura = Task {
            await cargador.cargar(url: url, tiempoLimite: .seconds(5), lector: { _, _ in
                lectorIniciado.withLock { $0 = true }
                Thread.sleep(forTimeInterval: 0.15)
                return try Self.nubeValida()
            })
        }

        // Barrera: se cancela cuando el lector ya está dentro, no a 20 ms fijos.
        _ = await esperarConPlazo(cada: .milliseconds(5)) { lectorIniciado.withLock { $0 } }
        #expect(lectorIniciado.withLock { $0 }, "el lector debe haber empezado")
        cargador.cancelar()
        guard case .error(let mensaje) = cargador.estado else {
            Issue.record("La cancelación visible debe publicar una acción de recuperación.")
            await lectura.value
            return
        }
        #expect(mensaje.localizedCaseInsensitiveContains("vuelve a intentarlo"))
        await lectura.value
        if case .leyendo = cargador.estado {
            Issue.record("La finalización tardía no debe restaurar el estado de carga.")
        }
    }

    nonisolated private static func nubeValida() throws -> NubeSplat {
        try NubeSplat(posiciones: [0, 0, 0], colores: [0.2, 0.3, 0.4], opacidad: [1],
                      escalas: [-2, -2, -2], rotaciones: [0, 0, 0, 1])
    }
}

nonisolated private final class CapturadorProgreso: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var muestras: [LectorPLY.Progreso] = []

    func agregar(_ progreso: LectorPLY.Progreso) {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        muestras.append(progreso)
    }

    var valores: [LectorPLY.Progreso] {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return muestras
    }
}
