import AppKit
import SwiftUI

struct RepresentacionAccesibleLista: NSViewRepresentable {
    let filas: [RepresentacionAccesibleComprobacion]

    func makeNSView(context: Context) -> VistaAccesibleListaComprobaciones {
        crearVista()
    }

    func updateNSView(_ nsView: VistaAccesibleListaComprobaciones, context: Context) {
        nsView.actualizar(filas: filas)
    }

    @MainActor
    func crearVista() -> VistaAccesibleListaComprobaciones {
        VistaAccesibleListaComprobaciones(filas: filas)
    }
}

@MainActor
final class VistaAccesibleListaComprobaciones: NSView {
    private var filas: [VistaAccesibleComprobacion] = []

    init(filas: [RepresentacionAccesibleComprobacion]) {
        super.init(frame: .zero)
        actualizar(filas: filas)
    }

    required init?(coder: NSCoder) { nil }

    func actualizar(filas: [RepresentacionAccesibleComprobacion]) {
        self.filas.forEach { $0.removeFromSuperview() }
        self.filas = filas.map { $0.crearVista() }
        for fila in self.filas {
            fila.padreLista = self
            addSubview(fila)
        }
        colocarFilas()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { TextosZona02a.t("zona02a.accesibilidadprimeraejecucionswi.002") }
    override func accessibilityChildren() -> [Any]? { filas }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        colocarFilas()
    }

    override func layout() {
        super.layout()
        colocarFilas()
    }

    private func colocarFilas() {
        guard !filas.isEmpty else { return }
        let alto = bounds.height / CGFloat(filas.count)
        for (indice, fila) in filas.enumerated() {
            fila.frame = NSRect(x: 0, y: bounds.height - CGFloat(indice + 1) * alto,
                                width: bounds.width, height: alto)
        }
    }
}

struct RepresentacionAccesibleComprobacion: NSViewRepresentable {
    let titulo: String
    let explicacion: String
    let estado: String
    let etiquetaAccion: String
    let pistaAccion: String
    /// `nil`: la fila no ofrece ayuda.
    let accion: (() -> Void)?

    func makeNSView(context: Context) -> VistaAccesibleComprobacion {
        crearVista()
    }

    func updateNSView(_ nsView: VistaAccesibleComprobacion, context: Context) {
        nsView.actualizar(titulo: titulo, explicacion: explicacion, estado: estado,
                          etiquetaAccion: etiquetaAccion, pistaAccion: pistaAccion, accion: accion)
    }

    /// La misma vista de AppKit que se usa como representación SwiftUI; las pruebas
    /// recorren sus hijos con NSAccessibility sin abrir el bundle de Brida.
    @MainActor
    func crearVista() -> VistaAccesibleComprobacion {
        VistaAccesibleComprobacion(titulo: titulo, explicacion: explicacion, estado: estado,
                                   etiquetaAccion: etiquetaAccion, pistaAccion: pistaAccion, accion: accion)
    }
}

@MainActor
final class VistaAccesibleComprobacion: NSView {
    private var titulo: String
    private var explicacion: String
    private var estado: String
    private var etiquetaAccion: String
    private var pistaAccion: String
    private var accion: (() -> Void)?
    private var elementos: [ElementoAccesibleComprobacion] = []
    weak var padreLista: VistaAccesibleListaComprobaciones?

    init(titulo: String, explicacion: String, estado: String, etiquetaAccion: String,
         pistaAccion: String, accion: (() -> Void)?) {
        self.titulo = titulo
        self.explicacion = explicacion
        self.estado = estado
        self.etiquetaAccion = etiquetaAccion
        self.pistaAccion = pistaAccion
        self.accion = accion
        super.init(frame: .zero)
        reconstruirElementos()
    }

    required init?(coder: NSCoder) { nil }

    func actualizar(titulo: String, explicacion: String, estado: String, etiquetaAccion: String,
                    pistaAccion: String, accion: (() -> Void)?) {
        self.titulo = titulo
        self.explicacion = explicacion
        self.estado = estado
        self.etiquetaAccion = etiquetaAccion
        self.pistaAccion = pistaAccion
        self.accion = accion
        reconstruirElementos()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { titulo }
    override func accessibilityParent() -> Any? { padreLista }
    override func accessibilityChildren() -> [Any]? { elementos }

    func pulsarAccion() {
        accion?()
    }

    func marcoAccesible(esAccion: Bool) -> NSRect {
        let alto = bounds.height
        let ancho = bounds.width
        let rect: NSRect
        if ancho >= 600 {
            let zona = ancho * (esAccion ? 0.28 : 0.72)
            rect = NSRect(x: esAccion ? ancho - zona : 0, y: 0, width: zona, height: alto)
        } else {
            let zona = alto * (esAccion ? 0.32 : 0.68)
            rect = NSRect(x: 0, y: esAccion ? 0 : alto - zona, width: ancho, height: zona)
        }
        let enVentana = convert(rect, to: nil)
        return window?.convertToScreen(enVentana) ?? enVentana
    }

    private func reconstruirElementos() {
        elementos = [
            ElementoAccesibleComprobacion(
                tipo: .texto, etiqueta: TextosZona02a.t("zona02a.accesibilidadprimeraejecucionswi.001", String(describing: (estado)), String(describing: (explicacion))),
                valor: nil, ayuda: nil, padre: self
            ),
        ]
        if accion != nil {
            elementos.append(ElementoAccesibleComprobacion(
                tipo: .boton, etiqueta: etiquetaAccion, valor: nil,
                ayuda: pistaAccion, padre: self
            ))
        }
    }
}

nonisolated final class ElementoAccesibleComprobacion: NSAccessibilityElement {
    enum Tipo: Sendable { case texto, boton }

    let tipo: Tipo
    let etiqueta: String
    let valor: String?
    let ayuda: String?
    nonisolated(unsafe) weak var padre: VistaAccesibleComprobacion?

    init(tipo: Tipo, etiqueta: String, valor: String?, ayuda: String?, padre: VistaAccesibleComprobacion) {
        self.tipo = tipo
        self.etiqueta = etiqueta
        self.valor = valor
        self.ayuda = ayuda
        self.padre = padre
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? {
        tipo == .boton ? .button : .staticText
    }
    override func accessibilityLabel() -> String? { etiqueta }
    override func accessibilityValue() -> Any? { valor }
    override func accessibilityHelp() -> String? { ayuda }
    override func accessibilityParent() -> Any? { padre }
    override func accessibilityFrame() -> NSRect {
        let esAccion = tipo == .boton
        let padre = padre
        return MainActor.assumeIsolated { padre?.marcoAccesible(esAccion: esAccion) ?? .zero }
    }
    override func accessibilityPerformPress() -> Bool {
        guard tipo == .boton else { return false }
        let padre = padre
        return MainActor.assumeIsolated {
            guard let padre else { return false }
            padre.pulsarAccion()
            return true
        }
    }
}
