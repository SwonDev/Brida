//
//  VigiaVentanas.swift — enterarse de que una app ha cerrado una ventana
//
//  Un observador de Accesibilidad por app elegida, sin preguntar cada cierto tiempo. Accesibilidad solo enseña las ventanas del
//  espacio que se ve: cerrar una app con otra ventana en otro espacio sería perderla de vista, así que ante la duda se dice que
//  queda alguna.
//

import AppKit
import ApplicationServices

@MainActor
protocol VigiaVentanas: AnyObject {
    /// Se ha cerrado una ventana de esa app.
    var alCerrar: ((pid_t) -> Void)? { get set }
    /// `false` si la app aún no contesta.
    func vigilar(_ pid: pid_t) -> Bool
    func dejar(_ pid: pid_t)
    /// Se ha cambiado de espacio: puede haber ventanas que antes no se veían.
    func repasar()
    /// `true` si le queda alguna ventana o no se sabe.
    func quedanVentanas(_ pid: pid_t) -> Bool
}

@MainActor
final class VigiaAccesibilidad: VigiaVentanas {
    var alCerrar: ((pid_t) -> Void)?
    private var apps: [pid_t: AppVigilada] = [:]

    private final class AppVigilada {
        let elemento: AXUIElement
        let observador: AXObserver
        /// Las ventanas que se han visto. Una de otro espacio sigue contestando; una cerrada, no.
        var ventanas: Set<AXUIElement> = []
        /// Ventanas que ya estaban en otro espacio al empezar a vigilar y que no se han llegado a ver.
        var dudosas: Set<CGWindowID> = []

        init(_ elemento: AXUIElement, _ observador: AXObserver) {
            self.elemento = elemento
            self.observador = observador
        }
    }

    func vigilar(_ pid: pid_t) -> Bool {
        guard apps[pid] == nil else { return true }
        let elemento = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(elemento, 0.5)
        var nuevo: AXObserver?
        guard AXObserverCreate(pid, { _, elemento, aviso, contexto in
            guard let contexto else { return }
            let abierta = aviso as String == kAXWindowCreatedNotification
            // El observador está en el bucle principal. El elemento solo se usa aquí dentro.
            nonisolated(unsafe) let elemento = elemento
            MainActor.assumeIsolated {
                let vigia = Unmanaged<VigiaAccesibilidad>.fromOpaque(contexto).takeUnretainedValue()
                if abierta { vigia.abierta(elemento) } else { vigia.cerrada(elemento) }
            }
        }, &nuevo) == .success, let observador = nuevo else { return false }
        let app = AppVigilada(elemento, observador)
        guard AXObserverAddNotification(observador, elemento, kAXWindowCreatedNotification as CFString, contexto) == .success else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observador), .defaultMode)
        apps[pid] = app
        for ventana in Self.ventanas(elemento) ?? [] { apuntar(ventana, en: app) }
        app.dudosas = Self.fueraDeLaVista(pid)
        return true
    }

    func dejar(_ pid: pid_t) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(app.observador), .defaultMode)
    }

    func repasar() {
        for (pid, app) in apps {
            for ventana in Self.ventanas(app.elemento) ?? [] { apuntar(ventana, en: app) }
            // Las que ya se han visto en pantalla están apuntadas: dejan de ser una duda.
            if !app.dudosas.isEmpty { app.dudosas.formIntersection(Self.fueraDeLaVista(pid)) }
        }
    }

    func quedanVentanas(_ pid: pid_t) -> Bool {
        guard let app = apps[pid], let aqui = Self.ventanas(app.elemento) else { return true }
        if aqui.contains(where: Self.cuenta) { return true }
        app.ventanas = app.ventanas.filter(Self.sigueViva)
        if app.ventanas.contains(where: Self.cuenta) { return true }
        app.dudosas.formIntersection(Self.fueraDeLaVista(pid))
        return !app.dudosas.isEmpty
    }

    private var contexto: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func apuntar(_ ventana: AXUIElement, en app: AppVigilada) {
        guard app.ventanas.insert(ventana).inserted else { return }
        AXObserverAddNotification(app.observador, ventana, kAXUIElementDestroyedNotification as CFString, contexto)
    }

    private func abierta(_ ventana: AXUIElement) {
        var pid: pid_t = 0
        if AXUIElementGetPid(ventana, &pid) == .success, let app = apps[pid] { apuntar(ventana, en: app) }
    }

    /// Un elemento ya cerrado no dice de quién era: se busca por igualdad.
    private func cerrada(_ ventana: AXUIElement) {
        guard let (pid, app) = apps.first(where: { $0.value.ventanas.contains(ventana) }) else { return }
        app.ventanas.remove(ventana)
        alCerrar?(pid)
    }

    // MARK: Preguntar

    /// `nil` si la app no contesta.
    private static func ventanas(_ app: AXUIElement) -> [AXUIElement]? {
        let (estado, valor) = LecturaAX.leer(app, kAXWindowsAttribute)
        if estado == .noValue || estado == .attributeUnsupported { return [] }
        return valor as? [AXUIElement]
    }

    private static func sigueViva(_ ventana: AXUIElement) -> Bool { LecturaAX.leer(ventana, kAXRoleAttribute).0 != .invalidUIElement }

    /// Las paletas y los avisos flotantes no son ventanas con las que se trabaje.
    private static func cuenta(_ ventana: AXUIElement) -> Bool {
        guard let clase = LecturaAX.leer(ventana, kAXSubroleAttribute).1 as? String else { return true }
        return ![kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole].contains(clase)
    }

    /// Las ventanas de la app que macOS tiene y no están en pantalla: de otro espacio o de las que las apps guardan sin enseñar.
    /// Solo se miran sus números y medidas, que no piden permiso.
    private static func fueraDeLaVista(_ pid: pid_t) -> Set<CGWindowID> {
        let todas = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(todas.compactMap { ventana in
            guard ventana[kCGWindowOwnerPID as String] as? pid_t == pid, ventana[kCGWindowLayer as String] as? Int == 0,
                  ventana[kCGWindowIsOnscreen as String] as? Bool != true, let medidas = ventana[kCGWindowBounds as String] as? NSDictionary,
                  let marco = CGRect(dictionaryRepresentation: medidas), esVentana(marco.size) else { return nil }
            return ventana[kCGWindowNumber as String] as? CGWindowID
        })
    }

    /// AppKit guarda en cada app piezas que nunca enseña: tiras del alto de la barra de menús, cuadros de 64 y uno de 500 × 500.
    static func esVentana(_ tamano: CGSize) -> Bool {
        tamano.width >= 100 && tamano.height >= 100 && tamano != CGSize(width: 500, height: 500)
    }
}
