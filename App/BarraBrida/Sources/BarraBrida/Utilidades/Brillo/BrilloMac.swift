//
//  BrilloMac.swift — lo que la utilidad Brillo le pide a macOS
//
//  La tabla gamma de Core Graphics atenúa cualquier pantalla y es de la conexión: si el proceso desaparece, macOS devuelve
//  sola la tabla que tenía. Las teclas de brillo del sistema mueven las pantallas de Apple; para el brillo real de cada
//  pantalla haría falta API privada. Por eso en las demás solo se puede atenuar.
//

import AppKit
import CoreGraphics
import IOKit.hidsystem

struct PantallaBrillo: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    let nombre: String
    let esApple: Bool
    let esIntegrada: Bool
}

enum DireccionBrillo: Equatable, Sendable {
    case subir
    case bajar
}

/// Lo que puede dejar una pantalla sin su atenuación, o con la de un color que ya no es el suyo.
enum CambioPantallas: Equatable, Sendable {
    /// Se conecta, se desconecta o cambia de resolución o de rango.
    case disposicion
    /// Tiene otro perfil de color, o vuelve del reposo.
    case color
    /// Otra cuenta del Mac pasa delante: no tiene por qué ver su pantalla atenuada.
    case seVaLaSesion
    case vuelveLaSesion
}

enum MotivoRepaso: Equatable, Sendable {
    /// La pasada de la barra: si otra app ha cambiado la tabla, se atenúa la suya.
    case pasada
    case disposicion
    case color
}

@MainActor
protocol BrilloMac: AnyObject {
    var pantallas: [PantallaBrillo] { get }
    /// `nil` deja de avisar.
    func observarPantallas(_ alCambiar: (@MainActor (CambioPantallas) -> Void)?)
    /// Escala la tabla gamma de la pantalla. `false` si macOS no deja escribirla o no hace caso.
    func atenuar(_ pantalla: CGDirectDisplayID, a nivel: Double) -> Bool
    /// Vuelve a atenuar lo que macOS u otra app hayan cambiado. Devuelve las pantallas en las que ya no se puede.
    func repasar(_ motivo: MotivoRepaso) -> Set<CGDirectDisplayID>
    /// Devuelve la pantalla a la tabla que tendría sin Brida.
    func soltar(_ pantalla: CGDirectDisplayID)
    func soltarTodas()
    /// Manda una pulsación de las teclas de brillo del sistema. Las pantallas de Apple la obedecen.
    func teclaDeBrillo(_ direccion: DireccionBrillo) -> Bool
}

@MainActor
final class BrilloSistema: BrilloMac {
    /// El fabricante que las pantallas de Apple ponen en su EDID («APP»).
    private static let fabricanteApple: UInt32 = 0x0610

    private struct Atenuada {
        let original: TablaGamma
        /// Lo que se lee después de escribir: así se sabe si alguien la ha cambiado.
        let puesta: TablaGamma
        let nivel: Double
    }

    private let tablas: any TablasGamma
    private var atenuadas: [CGDirectDisplayID: Atenuada] = [:]
    private var observadores: [(centro: NotificationCenter, observador: NSObjectProtocol)] = []

    init(tablas: any TablasGamma = TablasGammaMac()) { self.tablas = tablas }

    var pantallas: [PantallaBrillo] {
        var identificadores = [CGDirectDisplayID](repeating: 0, count: 32)
        var cuenta: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(identificadores.count), &identificadores, &cuenta) == .success else { return [] }
        var lista: [PantallaBrillo] = []
        for id in identificadores.prefix(Int(cuenta)) {
            let integrada = CGDisplayIsBuiltin(id) != 0
            let apple = integrada || CGDisplayVendorNumber(id) == Self.fabricanteApple
            lista.append(PantallaBrillo(id: id, nombre: Self.nombre(id, integrada: integrada), esApple: apple, esIntegrada: integrada))
        }
        return lista
    }

    private static func nombre(_ id: CGDirectDisplayID, integrada: Bool) -> String {
        let pantalla = NSScreen.screens.first { pantalla in
            (pantalla.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        if let nombre = pantalla?.localizedName, !nombre.isEmpty { return nombre }
        return TextosBrillo.t(integrada ? "brillo.pantalla.integrada" : "brillo.pantalla.externa")
    }

    // MARK: Atenuar con la tabla gamma

    func atenuar(_ pantalla: CGDirectDisplayID, a nivel: Double) -> Bool {
        guard nivel < 0.9999 else {
            soltar(pantalla)
            return true
        }
        guard let actual = tablas.leer(pantalla) else { return false }
        return poner(pantalla, sinBrida(pantalla, actual), nivel: nivel)
    }

    /// Si lo que hay es lo que puso Brida, la tabla de antes. Si no, alguien la ha cambiado y la buena es la que hay.
    private func sinBrida(_ pantalla: CGDirectDisplayID, _ actual: TablaGamma) -> TablaGamma {
        guard let mia = atenuadas[pantalla], mia.puesta.esCasi(actual) else { return actual }
        return mia.original
    }

    private func poner(_ pantalla: CGDirectDisplayID, _ original: TablaGamma, nivel: Double) -> Bool {
        let pedida = original.por(nivel)
        guard tablas.escribir(pantalla, pedida), let puesta = tablas.leer(pantalla), puesta.esCasi(pedida) else {
            atenuadas[pantalla] = nil
            _ = tablas.escribir(pantalla, original)
            return false
        }
        atenuadas[pantalla] = Atenuada(original: original, puesta: puesta, nivel: nivel)
        return true
    }

    func repasar(_ motivo: MotivoRepaso) -> Set<CGDirectDisplayID> {
        let puestas = atenuadas
        let hayCambiadas = puestas.contains { id, mia in tablas.leer(id).map { !mia.puesta.esCasi($0) } ?? false }
        guard hayCambiadas || (motivo == .color && !puestas.isEmpty) else { return [] }
        // macOS funde a negro al cambiar las pantallas: la tabla de ese momento no vale, y la del perfil sí.
        if motivo != .pasada { tablas.restaurarPerfiles() }
        var perdidas: Set<CGDirectDisplayID> = []
        for (id, mia) in puestas {
            // Una que ahora no se deja leer sigue apuntada: soltarla depende de tener su tabla.
            guard let actual = tablas.leer(id) else { continue }
            if !mia.puesta.esCasi(actual), !poner(id, actual, nivel: mia.nivel) { perdidas.insert(id) }
        }
        return perdidas
    }

    func soltar(_ pantalla: CGDirectDisplayID) {
        guard let mia = atenuadas.removeValue(forKey: pantalla) else { return }
        // Si alguien ya la ha cambiado, la suya es la buena.
        if let actual = tablas.leer(pantalla), !mia.puesta.esCasi(actual) { return }
        _ = tablas.escribir(pantalla, mia.original)
    }

    func soltarTodas() {
        for id in Array(atenuadas.keys) { soltar(id) }
    }

    // MARK: Pantallas y teclas de brillo

    func observarPantallas(_ alCambiar: (@MainActor (CambioPantallas) -> Void)?) {
        for (centro, observador) in observadores { centro.removeObserver(observador) }
        observadores = []
        guard let alCambiar else { return }
        let deLaApp = NotificationCenter.default, delMac = NSWorkspace.shared.notificationCenter
        for (centro, nombre, cambio) in [
            (deLaApp, NSApplication.didChangeScreenParametersNotification, CambioPantallas.disposicion),
            (deLaApp, NSScreen.colorSpaceDidChangeNotification, .color),
            (delMac, NSWorkspace.screensDidWakeNotification, .color),
            (delMac, NSWorkspace.sessionDidResignActiveNotification, .seVaLaSesion),
            (delMac, NSWorkspace.sessionDidBecomeActiveNotification, .vuelveLaSesion),
        ] {
            observadores.append((centro, centro.addObserver(forName: nombre, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { alCambiar(cambio) }
            }))
        }
    }

    func teclaDeBrillo(_ direccion: DireccionBrillo) -> Bool {
        let tipo = direccion == .subir ? NX_KEYTYPE_BRIGHTNESS_UP : NX_KEYTYPE_BRIGHTNESS_DOWN
        let instante = ProcessInfo.processInfo.systemUptime
        guard let abajo = Self.eventoDeBrillo(tipo, abajo: true, instante: instante),
              let arriba = Self.eventoDeBrillo(tipo, abajo: false, instante: instante),
              let eventoAbajo = abajo.cgEvent, let eventoArriba = arriba.cgEvent
        else { return false }
        eventoAbajo.post(tap: .cghidEventTap)
        eventoArriba.post(tap: .cghidEventTap)
        return true
    }

    private static func eventoDeBrillo(_ tipo: Int32, abajo: Bool, instante: TimeInterval) -> NSEvent? {
        // La tecla, si se pulsa o se suelta y cuántas repeticiones: el formato de los eventos de sistema de AppKit.
        let datos = (Int(tipo) << 16) | ((abajo ? 0x0A : 0x0B) << 8)
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: [], timestamp: instante, windowNumber: 0, context: nil,
            subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: datos, data2: -1)
    }
}
