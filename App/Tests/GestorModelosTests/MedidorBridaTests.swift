//
//  MedidorBridaTests — el medidor falla en claro si la geometría no se asienta.
//

import SwiftUI
import Testing
@testable import GestorModelos

@Suite("MedidorBrida — asentamiento de la geometría", .estadoDePruebaPropio)
@MainActor
struct MedidorBridaTests {
    @Test("Un techo agotado sin tres lecturas estables falla con un error explícito")
    func techoSinGeometria() {
        // Una vista sin tamaño reporta 0×0 y nunca alcanza tres lecturas no
        // nulas iguales: el medidor debe lanzar el error, no devolver una
        // medida a medias.
        #expect(throws: MedidorBrida.ErrorSinEstabilizar.self) {
            try MedidorBrida.medir(EmptyView(), ancho: 0, alto: 0, techo: .milliseconds(50))
        }
    }

    @Test("Un cambio de geometría posterior al primer reparto no se da por establecido")
    func cambioTardioDeGeometria() throws {
        // Control: la misma vista sin temporizador mide 20, así que el 60 de
        // abajo solo puede venir del cambio tardío.
        let inicial = try MedidorBrida.medir(
            VistaQueCambiaTarde(cambiarTarde: false).fixedSize(),
            ancho: 120, alto: 200, interior: true, ordenar: true
        )
        #expect(inicial.height == 20)

        // La ventana se ordena para que SwiftUI propague el cambio de estado:
        // sin mostrar, el cambio tardío no llega y la sonda no probaría nada.
        // El cambio llega a los 40 ms, después de que una ventana de tres
        // lecturas a 5 ms (unos 15 ms) ya habría devuelto la geometría inicial.
        let medida = try MedidorBrida.medir(
            VistaQueCambiaTarde(cambiarTarde: true).fixedSize(),
            ancho: 120, alto: 200, interior: true, ordenar: true
        )
        #expect(medida.width == 120)
        #expect(medida.height == 60, "El medidor devolvió la geometría anterior al cambio tardío")
    }
}

/// Vista AppKit que cambia su alto 40 ms después de aparecer: la primera
/// geometría (20) ya no es la final (60). El temporizador corre en el run loop
/// que el medidor bombea, así que el cambio no depende de que el ejecutor
/// cooperativo programe una tarea durante la medición síncrona.
@MainActor
private final class VistaTardia: NSView {
    var alto: CGFloat = 20 {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 120, height: alto) }
}

@MainActor
private final class CoordinadorTardio: NSObject {
    weak var vista: VistaTardia?
    private var temporizador: Timer?

    func programar() {
        let temporizador = Timer(
            timeInterval: 0.04, target: self, selector: #selector(cambiar(_:)), userInfo: nil, repeats: false
        )
        RunLoop.main.add(temporizador, forMode: .common)
        self.temporizador = temporizador
    }

    @objc private func cambiar(_ temporizador: Timer) {
        vista?.alto = 60
    }

    func cancelar() {
        temporizador?.invalidate()
        temporizador = nil
    }
}

@MainActor
private struct VistaQueCambiaTarde: NSViewRepresentable {
    var cambiarTarde = true

    func makeCoordinator() -> CoordinadorTardio { CoordinadorTardio() }

    func makeNSView(context: Context) -> VistaTardia {
        let vista = VistaTardia()
        context.coordinator.vista = vista
        if cambiarTarde { context.coordinator.programar() }
        return vista
    }

    func updateNSView(_ nsView: VistaTardia, context: Context) {}

    static func dismantleNSView(_ nsView: VistaTardia, coordinator: CoordinadorTardio) {
        coordinator.cancelar()
    }
}
