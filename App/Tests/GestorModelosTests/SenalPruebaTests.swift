//
//  SenalPruebaTests — la barrera no puede dejar una espera colgada.
//

import Synchronization
import Testing

@Suite("SeñalPrueba — esperas cancelables", .estadoDePruebaPropio)
nonisolated struct SenalPruebaTests {
    @Test("Una tarea ya cancelada no se queda esperando la señal")
    func tareaCanceladaVuelveDeInmediato() async {
        // Con la tarea ya cancelada, `withTaskCancellationHandler` avisa antes
        // de que la continuación se registre. Sin la comprobación al registrar,
        // esa continuación no se reanuda nunca: la espera se queda colgada
        // hasta que algo marque la señal. El marcador de 10 s lo demuestra sin
        // medir relojes: si la espera vuelve antes de que dispare, la
        // cancelación se atendió; si dispara, la espera quedó retenida.
        let senal = SeñalPrueba()
        let espera = Task { () -> (resultado: Bool, marcadorDisparado: Bool) in
            withUnsafeCurrentTask { $0?.cancel() }
            // El marcador nace dentro de la propia espera y fuera del actor:
            // así su reloj no puede adelantarse a la tarea por culpa de la
            // cola del actor principal, que en la suite va saturada.
            let disparado = Mutex(false)
            let marcador = Task.detached {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                disparado.withLock { $0 = true }
                senal.marcar()
            }
            let resultado = await senal.esperar(techo: 30)
            marcador.cancel()
            _ = await marcador.value
            return (resultado, disparado.withLock { $0 })
        }

        let (resultado, marcadorDisparado) = await espera.value

        #expect(resultado == false)
        #expect(marcadorDisparado == false)
    }

    @Test("Marcar antes de esperar devuelve de inmediato")
    func marcadaAntesDevuelveVerdadero() async {
        let senal = SeñalPrueba()
        senal.marcar()
        #expect(await senal.esperar(techo: 1) == true)
    }

    @Test("Sin señal, el techo devuelve falso")
    func techoDevuelveFalso() async {
        let senal = SeñalPrueba()
        #expect(await senal.esperar(techo: 0.05) == false)
    }
}
