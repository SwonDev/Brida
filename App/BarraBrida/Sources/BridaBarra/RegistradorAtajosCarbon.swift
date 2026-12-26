//
//  RegistradorAtajosCarbon.swift — los atajos que funcionan desde cualquier app
//
//  `RegisterEventHotKey` es la API pública de macOS para esto y no pide permisos: macOS solo avisa de esa combinación, no
//  de lo demás que se escribe. Vive en el ejecutable de la barra para que la app principal no cargue Carbon.
//

import BarraBrida
import Carbon.HIToolbox

@MainActor
final class RegistradorAtajosCarbon: RegistradorAtajos {
    var alPulsar: ((ClaveAtajo) -> Void)?
    private var registrados: [ClaveAtajo: (numero: UInt32, referencia: EventHotKeyRef)] = [:]
    private var siguiente: UInt32 = 1
    private var manejador: EventHandlerRef?
    /// «BRDA», para reconocer los atajos propios.
    private static let firma: OSType = 0x4252_4441

    func registrar(_ atajo: AtajoGlobal, para clave: ClaveAtajo) -> Bool {
        quitar(clave)
        guard ponerManejador() else { return false }
        let numero = siguiente
        var referencia: EventHotKeyRef?
        let estado = RegisterEventHotKey(UInt32(atajo.tecla), Self.modificadores(atajo.modificadores),
                                         EventHotKeyID(signature: Self.firma, id: numero), GetApplicationEventTarget(), 0, &referencia)
        guard estado == noErr, let referencia else {
            retirarManejadorSiSobra()
            return false
        }
        registrados[clave] = (numero, referencia)
        siguiente += 1
        return true
    }

    func quitar(_ clave: ClaveAtajo) {
        if let puesto = registrados.removeValue(forKey: clave) { UnregisterEventHotKey(puesto.referencia) }
        retirarManejadorSiSobra()
    }

    private static func modificadores(_ modificadores: AtajoGlobal.Modificadores) -> UInt32 {
        var suma = 0
        if modificadores.contains(.comando) { suma |= cmdKey }
        if modificadores.contains(.opcion) { suma |= optionKey }
        if modificadores.contains(.control) { suma |= controlKey }
        if modificadores.contains(.mayusculas) { suma |= shiftKey }
        return UInt32(suma)
    }

    /// Un solo manejador, y solo mientras haya algún atajo.
    private func ponerManejador() -> Bool {
        guard manejador == nil else { return true }
        var clase = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let estado = InstallEventHandler(GetApplicationEventTarget(), { _, evento, contexto in
            var pulsado = EventHotKeyID()
            guard let contexto, GetEventParameter(evento, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                  MemoryLayout<EventHotKeyID>.size, nil, &pulsado) == noErr,
                  pulsado.signature == RegistradorAtajosCarbon.firma else { return OSStatus(eventNotHandledErr) }
            let numero = pulsado.id
            // Carbon entrega sus eventos en el hilo principal.
            MainActor.assumeIsolated {
                let registrador = Unmanaged<RegistradorAtajosCarbon>.fromOpaque(contexto).takeUnretainedValue()
                if let clave = registrador.registrados.first(where: { $0.value.numero == numero })?.key { registrador.alPulsar?(clave) }
            }
            return noErr
        }, 1, &clase, Unmanaged.passUnretained(self).toOpaque(), &manejador)
        return estado == noErr
    }

    private func retirarManejadorSiSobra() {
        guard registrados.isEmpty, let puesto = manejador else { return }
        RemoveEventHandler(puesto)
        manejador = nil
    }
}
