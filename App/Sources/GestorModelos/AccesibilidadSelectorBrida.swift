import AppKit
import SwiftUI

struct OpcionAccesibleSelector: Identifiable {
    let id: Int
    let etiqueta: String
    let seleccionada: Bool
    let accion: () -> Void
}

/// Resuelve qué opción del selector tiene el foco de teclado. El foco se
/// identifica por valor (no por posición), así que sobrevive a reordenaciones.
nonisolated enum IndiceFocoSelectorBrida {
    static func indice<Valor: Equatable>(
        de valor: Valor?, en opciones: [(valor: Valor, titulo: String)]
    ) -> Int? {
        guard let valor else { return nil }
        return opciones.firstIndex { $0.valor == valor }
    }
}

struct RepresentacionAccesibleSelector: NSViewRepresentable {
    let etiqueta: String
    let valor: String
    /// Marco real del selector visual en coordenadas de pantalla. La
    /// representación accesible no se dibuja, así que su propio `bounds` no
    /// sirve para colocar las opciones.
    var marco: CGRect = .zero
    /// Marco real de cada opción, medido sobre el botón visual.
    var marcos: [Int: CGRect] = [:]
    let opciones: [OpcionAccesibleSelector]
    /// Opción con el foco de teclado, para que AX pueda informarlo.
    var indiceEnfocado: Int? = nil

    func makeNSView(context: Context) -> VistaAccesibleSelector {
        crearVista()
    }

    func updateNSView(_ nsView: VistaAccesibleSelector, context: Context) {
        nsView.actualizar(etiqueta: etiqueta, valor: valor, marco: marco,
                          marcos: marcos, opciones: opciones, indiceEnfocado: indiceEnfocado)
    }

    @MainActor
    func crearVista() -> VistaAccesibleSelector {
        VistaAccesibleSelector(etiqueta: etiqueta, valor: valor, marco: marco,
                               marcos: marcos, opciones: opciones, indiceEnfocado: indiceEnfocado)
    }
}

/// Mide el marco en pantalla de la vista visual que acompaña al selector.
/// Al vivir en el árbol real (`.background`), su ventana y su `bounds` sí
/// existen: el marco deja de depender de cuándo SwiftUI instancie la
/// representación accesible o de si la ventana acaba de redimensionarse.
struct MedidorMarcoPantalla: NSViewRepresentable {
    let alCambiar: (CGRect) -> Void

    func makeNSView(context: Context) -> VistaMedidoraMarco {
        let vista = VistaMedidoraMarco()
        vista.alCambiar = alCambiar
        return vista
    }

    func updateNSView(_ nsView: VistaMedidoraMarco, context: Context) {
        nsView.alCambiar = alCambiar
        nsView.avisar()
    }
}

final class VistaMedidoraMarco: NSView {
    var alCambiar: ((CGRect) -> Void)?
    private var ultimo: CGRect = .zero

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        avisar()
    }

    override func layout() {
        super.layout()
        avisar()
    }

    func avisar() {
        guard let ventana = window else { return }
        let rect = ventana.convertToScreen(convert(bounds, to: nil))
        guard rect.width > 0, rect.height > 0, rect != ultimo else { return }
        ultimo = rect
        let avisar = alCambiar
        // Fuera del ciclo de maquetación: publicar el marco no debe mutar
        // estado mientras SwiftUI está calculando el cuerpo.
        DispatchQueue.main.async { avisar?(rect) }
    }
}

@MainActor
final class VistaAccesibleSelector: NSView {
    private var etiqueta: String
    private var valor: String
    private var marco: CGRect
    private var marcos: [Int: CGRect]
    private var opciones: [OpcionAccesibleSelector]
    private var elementos: [ElementoAccesibleSelector] = []
    /// Índice enfocado por el teclado; nil cuando el foco está fuera.
    private(set) var indiceEnfocado: Int?
    /// Referencia AX del elemento enfocado, publicada sin aislamiento porque
    /// AppKit consulta `accessibilityFocusedUIElement` fuera del actor principal.
    nonisolated(unsafe) private var elementoEnfocadoAX: ElementoAccesibleSelector?
    /// Último marco válido del grupo: SwiftUI tarda un turno en recolocar la
    /// representación tras redimensionar y, mientras tanto, el marco llega a
    /// cero. Se conserva el anterior para no dejar las opciones sin posición.
    private var ultimoMarco: NSRect = .zero

    init(etiqueta: String, valor: String, marco: CGRect = .zero,
         marcos: [Int: CGRect] = [:], opciones: [OpcionAccesibleSelector],
         indiceEnfocado: Int? = nil) {
        self.etiqueta = etiqueta
        self.valor = valor
        self.marco = marco
        self.marcos = marcos
        self.opciones = opciones
        self.indiceEnfocado = indiceEnfocado
        super.init(frame: .zero)
        reconstruirElementos()
        elementoEnfocadoAX = indiceEnfocado.flatMap { elementos.indices.contains($0) ? elementos[$0] : nil }
    }

    required init?(coder: NSCoder) { nil }

    func actualizar(etiqueta: String, valor: String, marco: CGRect = .zero,
                    marcos: [Int: CGRect] = [:], opciones: [OpcionAccesibleSelector],
                    indiceEnfocado: Int? = nil) {
        self.etiqueta = etiqueta
        self.valor = valor
        if marco.width > 0, marco.height > 0 { self.marco = marco }
        if !marcos.isEmpty { self.marcos = marcos }
        self.opciones = opciones
        let anterior = self.indiceEnfocado
        self.indiceEnfocado = indiceEnfocado
        reconstruirElementos()
        elementoEnfocadoAX = indiceEnfocado.flatMap { elementos.indices.contains($0) ? elementos[$0] : nil }
        if let indiceEnfocado, indiceEnfocado != anterior, elementos.indices.contains(indiceEnfocado) {
            NSAccessibility.post(element: elementos[indiceEnfocado], notification: .focusedUIElementChanged)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func accessibilityLabel() -> String? { etiqueta }
    override func accessibilityValue() -> Any? { valor }
    override func accessibilityChildren() -> [Any]? { elementos }
    override func accessibilitySelectedChildren() -> [Any]? {
        elementos.indices.filter { opciones.indices.contains($0) && opciones[$0].seleccionada }
            .map { elementos[$0] }
    }

    /// El foco de teclado del botón visual se informa en el elemento AX
    /// correspondiente, así Tab ya no cae en una parada sin elemento enfocado.
    nonisolated override var accessibilityFocusedUIElement: Any? { elementoEnfocadoAX }

    func esSeleccionada(_ indice: Int) -> Bool {
        opciones.indices.contains(indice) && opciones[indice].seleccionada
    }

    func activar(_ indice: Int) -> Bool {
        guard opciones.indices.contains(indice) else { return false }
        let opcion = opciones[indice]
        opcion.accion()
        valor = opcion.etiqueta
        opciones = opciones.enumerated().map { indiceActual, existente in
            OpcionAccesibleSelector(id: existente.id, etiqueta: existente.etiqueta,
                                    seleccionada: indiceActual == indice, accion: existente.accion)
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }

    func etiquetaDeOpcion(_ indice: Int) -> String? {
        opciones.indices.contains(indice) ? opciones[indice].etiqueta : nil
    }

    func marcoDeOpcion(_ indice: Int) -> NSRect {
        guard !opciones.isEmpty else { return .zero }
        // 1) El botón visual medido: es el marco exacto (fila o rejilla).
        if let exacto = marcos[indice], exacto.width > 0, exacto.height > 0 { return exacto }
        // 2) La representación accesible no se dibuja: sus `bounds` son cero.
        //    Se usa el marco del grupo y se reparten las opciones en columnas.
        let base = marcoDelGrupo()
        if base.width > 0, base.height > 0 { ultimoMarco = base }
        guard ultimoMarco.width > 0, ultimoMarco.height > 0 else { return .zero }
        let ancho = ultimoMarco.width / CGFloat(opciones.count)
        return NSRect(x: ultimoMarco.minX + CGFloat(indice) * ancho, y: ultimoMarco.minY,
                      width: ancho, height: ultimoMarco.height)
    }

    private func marcoDelGrupo() -> NSRect {
        if marco.width > 0, marco.height > 0 { return marco }
        let heredado = accessibilityFrame()
        if heredado.width > 0, heredado.height > 0 { return heredado }
        guard let ventana = window else { return .zero }
        return ventana.convertToScreen(convert(bounds, to: nil))
    }

    private func reconstruirElementos() {
        elementos = opciones.indices.map { ElementoAccesibleSelector(indice: $0, padre: self) }
    }
}

nonisolated final class ElementoAccesibleSelector: NSAccessibilityElement {
    let indice: Int
    nonisolated(unsafe) weak var padre: VistaAccesibleSelector?

    init(indice: Int, padre: VistaAccesibleSelector) {
        self.indice = indice
        self.padre = padre
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? {
        let indice = indice
        let padre = padre
        return MainActor.assumeIsolated { padre?.etiquetaDeOpcion(indice) }
    }
    override func accessibilityValue() -> Any? {
        isAccessibilitySelected() ? TextosZona02a.t("zona02a.accesibilidadselectorbridaswift.001") : TextosZona02a.t("zona02a.accesibilidadselectorbridaswift.002")
    }
    override func isAccessibilitySelected() -> Bool {
        let indice = indice
        let padre = padre
        return MainActor.assumeIsolated { padre?.esSeleccionada(indice) ?? false }
    }
    override func isAccessibilityFocused() -> Bool {
        let indice = indice
        let padre = padre
        return MainActor.assumeIsolated { padre?.indiceEnfocado == indice }
    }
    override func accessibilityParent() -> Any? { padre }
    override func accessibilityFrame() -> NSRect {
        let indice = indice
        let padre = padre
        return MainActor.assumeIsolated { padre?.marcoDeOpcion(indice) ?? .zero }
    }
    override func accessibilityActionNames() -> [NSAccessibility.Action] { [.press] }
    override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        guard action == .press else { return }
        _ = accessibilityPerformPress()
    }
    override func accessibilityPerformPress() -> Bool {
        let indice = indice
        let padre = padre
        return MainActor.assumeIsolated { padre?.activar(indice) ?? false }
    }
}
