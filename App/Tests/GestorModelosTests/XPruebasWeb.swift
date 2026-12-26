//
//  XPruebasWeb.swift — ayudas de las pruebas WebKit de X: HTML de muestra, espera y gesto del ratón
//
//  Sin red: las páginas se cargan con HTML en línea y los dominios que aparecen en las pruebas
//  son reservados (`example`), así que nada sale de la máquina.
//

import AppKit
import Foundation
import WebKit
@testable import GestorModelos

struct TiempoAgotadoPruebaX: Error, CustomStringConvertible {
    let paso: String
    init(paso: String = "esperar") { self.paso = paso }
    var description: String { "TiempoAgotadoPruebaX(\(paso))" }
}

@MainActor
enum PruebasWebX {
    /// Contenido de una muestra de `Fixtures/`, leído desde el código fuente de la prueba.
    static func fixture(_ nombre: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(nombre).html")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Carga HTML con una URL base y espera por condición a que WebKit termine de cargarlo y
    /// tenga el DOM listo, sin esperas fijas que fallen bajo carga.
    static func cargar(_ web: WKWebView, html: String, base: String, tiempoLimite: Double = 120) async throws {
        web.loadHTMLString(html, baseURL: URL(string: base))
        let requiereContenido = !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        try await esperarAsync(tiempoLimite) {
            guard !web.isLoading else { return false }
            let listo = try? await web.evaluateJavaScript("""
                (() => {
                  if (\(requiereContenido ? "true" : "false")) {
                    const nBody = document.body ? document.body.childNodes.length : 0;
                    const nHead = document.head ? document.head.childNodes.length : 0;
                    return (nBody + nHead) > 0;
                  }
                  return document.readyState === 'complete';
                })()
                """) as? Bool
            return listo == true
        }
    }

    /// Ventana de asentamiento para una aserción negativa. Un segundo es la
    /// duración original de la suite: no hay un suceso positivo que esperar y
    /// el suceso que debe NO ocurrir puede llegar tarde. Solo se sustituye por
    /// una barrera positiva cuando el sistema expone una (por ejemplo, la
    /// decisión de navegación o el propio clic ya procesado por el filtro).
    static func dejarPasar(_ segundos: Double = 1) async throws {
        try await Task.sleep(for: .milliseconds(Int(segundos * 1000)))
    }

    /// Resultado de un clic disparado por script, leído por una barrera que se
    /// registra después de los listeners del script de producción.
    struct ResultadoClicSintetico {
        /// El documento recibió el clic: el filtro de producción ya lo evaluó.
        let observado: Bool
        /// El filtro de producción llamó a `preventDefault` antes de nuestra
        /// barrera (fase de burbuja).
        let cancelado: Bool
    }

    /// Dispara un clic por script y espera a que el documento lo haya
    /// observado. El filtro de producción escucha en la fase de captura y
    /// nuestra barrera en la de burbuja, así que cuando corre la barrera el
    /// filtro ya tomó su decisión. Esto convierte una aserción negativa en una
    /// positiva: primero se demuestra que el evento llegó al filtro y después
    /// se comprueba que no tuvo efecto.
    static func clicSintetico(_ web: WKWebView, selector: String) async throws -> ResultadoClicSintetico {
        let valor = try await web.evaluateJavaScript("""
            (() => {
              const el = document.querySelector(\(selector));
              if (!el) return null;
              let observado = false;
              let cancelado = false;
              const oyente = (evento) => {
                observado = true;
                cancelado = evento.defaultPrevented;
              };
              // Burbuja: corre después de los listeners de captura de producción.
              document.addEventListener("click", oyente, false);
              try {
                el.click();
              } finally {
                document.removeEventListener("click", oyente, false);
              }
              return [observado ? 1 : 0, cancelado ? 1 : 0];
            })()
            """)
        guard let valores = valor as? [Double], valores.count == 2 else {
            return ResultadoClicSintetico(observado: false, cancelado: false)
        }
        return ResultadoClicSintetico(observado: valores[0] == 1, cancelado: valores[1] == 1)
    }

    static func esperar(_ segundos: Double = 120, paso: String = "esperar", _ condicion: () -> Bool) async throws {
        let inicio = Date.now
        var intentos = 0
        while !condicion() {
            intentos += 1
            // Exige tanto tiempo real agotado como intentos efectivos: evita falsos timeouts si
            // el hilo principal estuvo ocupado por otras suites paralelas durante `swift test`.
            if intentos >= 40, Date.now.timeIntervalSince(inicio) >= segundos {
                throw TiempoAgotadoPruebaX(paso: paso)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func esperarAsync(_ segundos: Double = 120, paso: String = "esperarAsync", _ condicion: () async -> Bool) async throws {
        let inicio = Date.now
        var intentos = 0
        while !(await condicion()) {
            intentos += 1
            if intentos >= 40, Date.now.timeIntervalSince(inicio) >= segundos {
                throw TiempoAgotadoPruebaX(paso: paso)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Pulsa con el ratón el primer elemento que coincide con `selector`. Los eventos llegan a WebKit
    /// como entrada nativa (`isTrusted` true), igual que un clic del usuario. La ventana devuelta
    /// debe seguir abierta mientras la prueba espera el resultado.
    static func pulsarConRaton(_ web: WKWebView, selector: String, tiempoLimite: Double = 120) async throws -> NSWindow {
        let ventana = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        // Swift gestiona la ventana: sin esto, cerrarla la libera dos veces.
        ventana.isReleasedWhenClosed = false
        ventana.contentView = web
        ventana.orderFront(nil)
        web.layoutSubtreeIfNeeded()

        var coordenadas: [Double] = []
        try await esperarAsync(tiempoLimite) {
            guard web.bounds.width > 0, web.bounds.height > 0 else { return false }
            let valor = try? await web.evaluateJavaScript("""
                (() => {
                  const el = document.querySelector(\(selector));
                  if (!el) return null;
                  const r = el.getBoundingClientRect();
                  if (!r || r.width <= 0 || r.height <= 0) return null;
                  return [r.left + r.width / 2, r.top + r.height / 2];
                })()
                """)
            if let punto = valor as? [Double], punto.count == 2 {
                coordenadas = punto
                return true
            }
            return false
        }

        // Fuerza el cálculo de geometría y pintado de la ventana antes de enviar el clic nativo,
        // sin depender de `requestAnimationFrame` (que puede suspenderse si la ventana queda oculta).
        _ = try? await web.evaluateJavaScript("void (document.body && document.body.offsetHeight)")
        web.layoutSubtreeIfNeeded()
        ventana.displayIfNeeded()

        let local = NSPoint(x: coordenadas[0], y: web.isFlipped ? coordenadas[1] : web.bounds.height - coordenadas[1])
        let enVentana = web.convert(local, to: nil)
        for tipo in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let evento = NSEvent.mouseEvent(
                with: tipo, location: enVentana, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: ventana.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { throw TiempoAgotadoPruebaX() }
            if tipo == .leftMouseDown {
                web.mouseDown(with: evento)
            } else {
                web.mouseUp(with: evento)
            }
        }
        return ventana
    }
}

/// Delegado de navegación que registra cada decisión de la política real de `SesionWebX` y la aplica.
/// Así la prueba ve qué navegaciones se intentaron y cuáles se permitieron, sin tocar la red.
@MainActor
final class EspiaNavegacionPrueba: NSObject, WKNavigationDelegate {
    struct Decision: Equatable {
        let url: URL?
        let permitida: Bool
    }

    private let sesion: SesionWebX
    private(set) var decisiones: [Decision] = []

    init(sesion: SesionWebX) {
        self.sesion = sesion
    }

    nonisolated func webView(
        _ web: WKWebView,
        decidePolicyFor accion: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            let url = accion.request.url
            sesion.webView(web, decidePolicyFor: accion) { politica in
                self.decisiones.append(Decision(url: url, permitida: politica == .allow))
                decisionHandler(politica)
            }
        }
    }
}

/// Recibe las capturas que la sesión entrega al modelo.
@MainActor
final class BuzonCapturasPrueba {
    private(set) var datos: [Data] = []

    func recibir(_ dato: Data) {
        datos.append(dato)
    }
}
