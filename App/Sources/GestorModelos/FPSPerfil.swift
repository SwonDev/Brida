//
//  FPSPerfil.swift — contador de frames de perfil (solo en captura)
//
//  Solo se activa con `--fps-log=<ruta>` (y `--seccion`, y dentro del bundle de
//  pruebas): un `CADisplayLink` ligado a la pantalla escribe una línea por
//  frame (`<wall_ms> <delta_ms>`) en un fichero de texto. No toca el sistema, no
//  se persiste nada fuera de esa ruta y nunca se escribe nada en la app canónica.
//
//  El contador se queda activo durante toda la sesión: las líneas se escriben
//  mientras la app está abierta, y el análisis fuera de la app (en una carpeta temporal)
//  filtra por la ventana de scroll buscada. Las frecuencias fuera de ventana no
//  son datos de la bajada, así que el analizador exige la ventana.
//

import QuartzCore
import AppKit

/// Contador de frames para perfilar Galería e Inventario en una ranura de pruebas.
@MainActor
final class FPSPerfil: NSObject {
    /// Se activa una sola vez por proceso; la clave se guarda para retenerla.
    private static var compartido: FPSPerfil?

    private let ruta: String
    private var link: CADisplayLink?
    private var handle: FileHandle?
    private var ultimo: TimeInterval?
    private var ultimoFlush: TimeInterval = 0

    /// Arranca el contador si el argumento lo pide. Devuelve `true` si quedó activo.
    /// Idempotente: una segunda llamada no duplica el display link.
    @discardableResult
    static func activarSiPiden(
        en argumentos: [String] = CommandLine.arguments,
        bundle: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard let ruta = ArgumentosCaptura.fpsLogRuta(en: argumentos, bundle: bundle) else { return false }
        if compartido != nil { return true }
        let contador = FPSPerfil(ruta: ruta)
        compartido = contador
        return contador.handle != nil
    }

    private init(ruta: String) {
        self.ruta = ruta
        super.init()
        let url = URL(fileURLWithPath: ruta)
        let cabecera = "# fps-perfil · inicio \(Int(Date().timeIntervalSince1970 * 1000))\n"
        if let cabeceraData = cabecera.data(using: .utf8) {
            try? cabeceraData.write(to: url, options: .atomic)
        }
        handle = try? FileHandle(forWritingTo: url)
        guard handle != nil else { return }
        ultimoFlush = CACurrentMediaTime()
        // macOS no admite CADisplayLink(target:selector) (es una API de iOS);
        // la alternativa documentada es la pantalla del inicio: el link sigue
        // la cadencia de vsync de la pantalla donde está la ventana principal.
        if let pantalla = NSScreen.main ?? NSScreen.screens.first {
            link = pantalla.displayLink(target: self, selector: #selector(alLlegarFrame(_:)))
            link?.add(to: .main, forMode: .common)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(terminar),
            name: NSApplication.willTerminateNotification, object: nil)
    }

    deinit {
        // El link se invalida en `terminar()` (cierre normal); si el proceso
        // muere de otra forma, el OS descarta la cadencia con el proceso.
        try? handle?.close()
    }

    @objc private func alLlegarFrame(_ sender: CADisplayLink) {
        guard let handle else { return }
        let ahora = CACurrentMediaTime()
        let wall = Int(Date().timeIntervalSince1970 * 1000)
        let deltaMs = ultimo.map { (ahora - $0) * 1000 } ?? 0
        ultimo = ahora
        let deltaFormateado = deltaMs > 0 ? String(format: "%.1f", deltaMs) : "0.0"
        let linea = "\(wall) \(deltaFormateado)\n"
        _ = try? handle.write(contentsOf: Data(linea.utf8))
        if ahora - ultimoFlush >= 0.25 {
            ultimoFlush = ahora
            try? handle.synchronize()
        }
    }

    @objc private func terminar() {
        guard handle != nil else { return }
        let fin = "# fps-perfil · fin \(Int(Date().timeIntervalSince1970 * 1000))\n"
        _ = try? handle?.write(contentsOf: Data(fin.utf8))
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        link?.invalidate()
        link = nil
        NotificationCenter.default.removeObserver(self)
    }
}
