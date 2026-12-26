//
//  EnergiaMac.swift — lo que se le pide a macOS para que no se duerma
//
//  Un aviso de energía (`IOPMAssertion`) con su propio límite: aunque Brida se cierre o se cuelgue, macOS lo retira solo.
//

import Foundation
import IOKit.ps
import IOKit.pwr_mgt

@MainActor
protocol EnergiaMac: AnyObject {
    /// `false` si macOS no lo acepta. Sin `segundos`, hasta que se suelte.
    func mantener(pantalla: Bool, segundos: TimeInterval?, motivo: String) -> Bool
    func soltar()
    /// Lo que queda de batería mientras el Mac tira de ella; `nil` con corriente o sin batería.
    var bateria: Int? { get }
    var tieneBateria: Bool { get }
    /// Avisa cuando cambia la batería o se enchufa. `nil` deja de avisar.
    func vigilarBateria(_ alCambiar: (@MainActor () -> Void)?)
}

@MainActor
final class EnergiaSistema: EnergiaMac {
    private var aviso: IOPMAssertionID?
    private var fuente: CFRunLoopSource?
    private var alCambiar: (@MainActor () -> Void)?

    func mantener(pantalla: Bool, segundos: TimeInterval?, motivo: String) -> Bool {
        soltar()
        let tipo = pantalla ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        var id = IOPMAssertionID(0)
        let estado = IOPMAssertionCreateWithDescription(
            tipo as CFString, "Brida" as CFString, nil, motivo as CFString, nil,
            segundos ?? 0, kIOPMAssertionTimeoutActionRelease as CFString, &id)
        guard estado == kIOReturnSuccess else { return false }
        aviso = id
        return true
    }

    func soltar() {
        // Si ya venció, macOS lo soltó y esto no hace nada.
        if let aviso { IOPMAssertionRelease(aviso) }
        aviso = nil
    }

    var tieneBateria: Bool { Self.interna() != nil }

    var bateria: Int? {
        guard let interna = Self.interna(), interna[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
              let queda = interna[kIOPSCurrentCapacityKey] as? Int, let maxima = interna[kIOPSMaxCapacityKey] as? Int, maxima > 0
        else { return nil }
        return queda * 100 / maxima
    }

    static func interna() -> [String: Any]? {
        guard let foto = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let fuentes = IOPSCopyPowerSourcesList(foto)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        return fuentes.lazy
            .compactMap { IOPSGetPowerSourceDescription(foto, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
    }

    func vigilarBateria(_ alCambiar: (@MainActor () -> Void)?) {
        if let fuente { CFRunLoopRemoveSource(CFRunLoopGetMain(), fuente, .defaultMode) }
        fuente = nil
        self.alCambiar = alCambiar
        guard alCambiar != nil else { return }
        fuente = IOPSNotificationCreateRunLoopSource({ contexto in
            guard let contexto else { return }
            // La fuente está en el bucle principal.
            MainActor.assumeIsolated {
                Unmanaged<EnergiaSistema>.fromOpaque(contexto).takeUnretainedValue().alCambiar?()
            }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let fuente { CFRunLoopAddSource(CFRunLoopGetMain(), fuente, .defaultMode) }
    }
}
