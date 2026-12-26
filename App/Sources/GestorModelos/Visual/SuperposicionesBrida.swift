//
//  SuperposicionesBrida.swift — hojas, diálogos, popovers y menú contextual
//
//  Sustituyen a .sheet, .alert, .confirmationDialog, .popover y .contextMenu
//  nativos (DESIGN.md); el menú contextual se dibuja con el panel de
//  MenuDesplegableBrida.swift: superficie opaca, borde de 1 pt, esquinas rectas,
//  título mono, botones planos, oscurecimiento sobrio y sombra corta.
//  Las hojas y los diálogos se presentan a nivel de ventana con un único
//  presentador (`SuperposicionesBrida`) que dibuja el armazón. Esc cancela,
//  Retorno confirma lo que no destruye nada, el resto de la ventana queda inerte y oculto a
//  VoiceOver mientras hay una capa abierta. Los paneles del sistema que la
//  app no controla (abrir archivo, permisos) no pasan por aquí.
//

import GestorModelosCore
import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Presentador

@Observable
@MainActor
final class SuperposicionesBrida {
    enum Tipo: Sendable { case hoja, dialogo }

    struct Capa: Identifiable {
        let id: UUID
        let tipo: Tipo
        let titulo: String
        let contenido: AnyView
        let cerrar: @MainActor @Sendable () -> Void
        /// Si devuelve `true`, Esc se consume sin cerrar la capa. Las hojas que
        /// limpian un trabajo pueden cancelar primero y cerrar en el siguiente Esc.
        var alEsc: (@MainActor @Sendable () -> Bool)? = nil
        /// Paletas de uso continuo (⌘K) aparecen sin animación.
        var animar = true
        /// Si al abrir la capa el foco estaba en la ventana raíz (o no había control previo),
        /// se invoca al cerrarla para devolver el foco a su disparador (p. ej. el botón «Buscar»).
        var alRestaurarFocoSiRaiz: (@MainActor @Sendable () -> Void)? = nil
        /// Algunas hojas con tablas necesitan más ancho que una hoja estándar.
        var anchoMaximo: CGFloat? = nil
        /// La hoja trae su propio desplazable y un pie: si no cabe, encoge su zona central y el pie sigue a la vista.
        var pieFijo = false
        /// Cuánto oscurece lo de detrás. Una paleta que se abre y se cierra sin pensar lo deja ver: es de donde se viene.
        var velo = Self.veloNormal

        static let veloNormal = 0.32, veloDePaleta = 0.12
    }

    private(set) var capas: [Capa] = []
    /// Una o varias capas de esta ventana cuentan como un único bloqueo. La pila
    /// compartida sigue bloqueada hasta que desaparece la última hoja o diálogo.
    @ObservationIgnored private var bloqueaPilaDeshacer = false
    @ObservationIgnored private let pilaDeshacer: PilaDeshacer
    @ObservationIgnored private var focoAnterior: [UUID: ReferenciaFoco] = [:]
    @ObservationIgnored private var fallbackFoco: [UUID: @MainActor @Sendable () -> Void] = [:]
    /// Punto de foco de cada capa: si el disparador no es un control con foco de
    /// teclado (un botón pulsado con el ratón no lo toma en macOS), el foco vuelve aquí.
    @ObservationIgnored private var anclas: [UUID: WeakAncla] = [:]
    /// Monitor local de Esc: cierra la capa superior antes de que la vista con foco
    /// reciba la tecla. No depende del control que tenga el foco ni de que SwiftUI
    /// haya vuelto a registrar el atajo de cancelar.
    @ObservationIgnored private var monitorEsc: Any?
    private struct WeakAncla { weak var valor: VistaAnclaFoco? }
    private struct WeakVentana { weak var valor: NSWindow? }
    /// Ventana de cada capa para que Escape sepa si lo que está delante es de la suya.
    @ObservationIgnored private var ventanasPorCapa: [UUID: WeakVentana] = [:]

    /// Presentadores vivos (ventana principal y Ajustes), para cerrar por id
    /// sin guardar cierres en el entorno.
    private static var vivos: [WeakPresentador] = []
    private struct WeakPresentador { weak var valor: SuperposicionesBrida? }

    init(pilaDeshacer: PilaDeshacer = .compartida) {
        self.pilaDeshacer = pilaDeshacer
        Self.vivos.append(WeakPresentador(valor: self))
        OcupacionBrida.compartida.registrar(self) { $0.capas.isEmpty ? nil : .dialogo }
    }

    static func cerrar(_ id: UUID) {
        vivos.removeAll { $0.valor == nil }
        for presentador in vivos.compactMap(\.valor) {
            presentador.capas.first { $0.id == id }?.cerrar()
        }
    }

    /// Si alguna ventana tiene una hoja o un diálogo abierto.
    static var hayCapaAbierta: Bool {
        vivos.removeAll { $0.valor == nil }
        return vivos.contains { $0.valor?.capas.isEmpty == false }
    }

    /// Si esta ventana tiene una hoja o un diálogo abierto (Escape es suyo).
    static func hayCapaAbierta(en ventana: NSWindow) -> Bool {
        vivos.removeAll { $0.valor == nil }
        return vivos.contains { $0.valor?.tieneCapa(en: ventana) == true }
    }

    func tieneCapa(en ventana: NSWindow) -> Bool {
        capas.contains { capa in
            ventanasPorCapa[capa.id]?.valor === ventana || anclas[capa.id]?.valor?.window === ventana
        }
    }

    static func esRespondedorRaiz(_ respondedor: NSResponder?, en ventana: NSWindow) -> Bool {
        guard let respondedor else { return true }
        return respondedor === ventana || respondedor === ventana.contentView
    }

    func mostrar(_ capa: Capa, en ventana: NSWindow? = NSApp.keyWindow) {
        let hayCapaDebajo = capas.contains { $0.id != capa.id }
        if focoAnterior[capa.id] == nil, let ventana {
            focoAnterior[capa.id] = ReferenciaFoco(ventana: ventana, respondedor: ventana.firstResponder)
        }
        if let ventana { ventanasPorCapa[capa.id] = WeakVentana(valor: ventana) }
        if let fallback = capa.alRestaurarFocoSiRaiz {
            fallbackFoco[capa.id] = fallback
        }
        capas.removeAll { $0.id == capa.id }
        capas.append(capa)
        sincronizarBloqueoDeshacer()
        sincronizarMonitorEsc()
        // Encima de otra capa, el foco sale de la de abajo (queda inerte) y
        // vuelve a su disparador cuando se cierra esta.
        if hayCapaDebajo, let ventana { ventana.makeFirstResponder(nil) }
    }

    func quitar(_ id: UUID) {
        // Cada `hojaBrida` cerrada lo llama al aparecer y al irse. Sin nada que quitar no se toca `capas`: escribirlo,
        // aunque quede igual, volvía a evaluar la ventana entera una vez por hoja en cada cambio de sección.
        guard capas.contains(where: { $0.id == id }) || focoAnterior[id] != nil || fallbackFoco[id] != nil
            || anclas[id] != nil || ventanasPorCapa[id] != nil else { return }
        let eraSuperior = capas.last?.id == id
        capas.removeAll { $0.id == id }
        ventanasPorCapa.removeValue(forKey: id)
        let foco = focoAnterior.removeValue(forKey: id)
        let fallback = fallbackFoco.removeValue(forKey: id)
        anclas.removeValue(forKey: id)
        sincronizarBloqueoDeshacer()
        sincronizarMonitorEsc()
        guard eraSuperior else { return }
        // Si el disparador ya no sirve, el foco vuelve al punto de la capa de debajo.
        let ancla = capas.last.flatMap { anclas[$0.id]?.valor }
        DispatchQueue.main.async {
            Self.restaurarFoco(foco, ancla: ancla, fallback: fallback, intentos: 0)
        }
    }

    /// Lo llama el punto de foco de cada capa al montarse.
    func registrarAncla(_ id: UUID, _ vista: VistaAnclaFoco) {
        anclas[id] = WeakAncla(valor: vista)
    }

    /// Esc cierra la capa superior si la tecla llega a la ventana que la aloja.
    /// Devuelve `true` si la consumió.
    @discardableResult
    func cerrarSuperiorConEsc(en ventana: NSWindow?) -> Bool {
        guard let superior = capas.last, let ventana,
              anclas[superior.id]?.valor?.window === ventana else { return false }
        if superior.alEsc?() == true { return true }
        superior.cerrar()
        return true
    }

    private func sincronizarMonitorEsc() {
        if capas.isEmpty {
            if let monitorEsc { NSEvent.removeMonitor(monitorEsc) }
            monitorEsc = nil
        } else if monitorEsc == nil {
            monitorEsc = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] evento in
                guard evento.keyCode == 53 else { return evento }
                // Con texto en composición (IME), Esc lo gestiona el editor.
                if let editor = evento.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return evento
                }
                let consumido = MainActor.assumeIsolated {
                    self?.cerrarSuperiorConEsc(en: evento.window) ?? false
                }
                return consumido ? nil : evento
            }
        }
    }

    /// Devuelve el foco al control que abrió la capa. Si la capa de debajo
    /// todavía está inerte (hasta el siguiente reparto), se reintenta un par de
    /// veces antes de dar el foco por perdido. Sin disparador utilizable, el foco
    /// va al punto de foco de la capa de debajo y, si no hay, al respaldo.
    private static func restaurarFoco(_ foco: ReferenciaFoco?,
                                     ancla: VistaAnclaFoco?,
                                     fallback: (@MainActor @Sendable () -> Void)?,
                                     intentos: Int) {
        if let foco, let ventana = foco.ventana, ventana.isVisible,
           let respondedor = foco.respondedor, !esRespondedorRaiz(respondedor, en: ventana) {
            if ventana.firstResponder === respondedor { return }
            if ventana.makeFirstResponder(respondedor) { return }
            if intentos < 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) {
                    restaurarFoco(foco, ancla: ancla, fallback: fallback, intentos: intentos + 1)
                }
                return
            }
        }
        if let ancla, let ventana = ancla.window, ventana.makeFirstResponder(ancla) { return }
        fallback?()
    }

    private func sincronizarBloqueoDeshacer() {
        let debeBloquear = !capas.isEmpty
        guard debeBloquear != bloqueaPilaDeshacer else { return }
        bloqueaPilaDeshacer = debeBloquear
        if debeBloquear { pilaDeshacer.abrirDialogo() }
        else { pilaDeshacer.cerrarDialogo() }
    }
}

/// Punto de foco de cada hoja o diálogo: sin dibujo ni accesibilidad.
final class VistaAnclaFoco: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
}

/// Puente hacia `VistaAnclaFoco`: registra el punto de foco de la capa en su presentador.
private struct AnclaFoco: NSViewRepresentable {
    let registrar: (VistaAnclaFoco) -> Void
    func makeNSView(context: Context) -> VistaAnclaFoco {
        let vista = VistaAnclaFoco(frame: .zero)
        registrar(vista)
        return vista
    }
    func updateNSView(_ vista: VistaAnclaFoco, context: Context) {}
}

@MainActor
private final class ReferenciaFoco {
    weak var ventana: NSWindow?
    weak var respondedor: NSResponder?

    init(ventana: NSWindow, respondedor: NSResponder?) {
        self.ventana = ventana
        self.respondedor = respondedor
    }
}

/// Cierre de la capa actual; se llama como `dismiss()`. Es un valor (el id
/// de la capa), no un cierre guardado en el entorno.
struct CerrarBrida: Equatable, Sendable {
    let capa: UUID?
    @MainActor func callAsFunction() {
        if let capa { SuperposicionesBrida.cerrar(capa) }
    }
}

extension EnvironmentValues {
    @Entry var cerrarBrida = CerrarBrida(capa: nil)
}

/// Dibuja la pila de capas por encima de todo el contenido de la ventana.
///
/// Se dibujan todas las capas, no solo la superior: la hoja que abre un diálogo
/// sigue montada (conserva su estado y sus disparadores) y queda inerte, como la
/// ventana de detrás, hasta que se cierra la capa de encima. Dibujar solo la
/// superior la desmontaba: el `onDisappear` de sus disparadores retiraba el
/// diálogo y la hoja se recreaba sin estado.
struct CapaSuperposiciones: View {
    @Environment(SuperposicionesBrida.self) private var superposiciones
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @Environment(\.accessibilityReduceTransparency) private var reducirTransparencia

    /// Abrir, un paso; cerrar, más corto. Lo que se abre o se cierra con una tecla no se anima.
    private var animacion: Animation? {
        guard !MovimientoBrida.desdeTeclado, superposiciones.capas.last?.animar != false else { return nil }
        return MovimientoBrida.movimiento(superposiciones.capas.isEmpty ? .salida : .estandar, reducir: reducirMovimiento)
    }

    /// El de la capa que más oscurece. Sin transparencias no hay cristal que separe la hoja: el velo ayuda un poco más, sin borrar lo de detrás.
    private var velo: Double {
        let pedido = superposiciones.capas.map(\.velo).max() ?? SuperposicionesBrida.Capa.veloNormal
        guard reducirTransparencia else { return pedido }
        return pedido < SuperposicionesBrida.Capa.veloNormal ? 0.24 : 0.5
    }

    var body: some View {
        ZStack {
            // Un único velo bajo todas las capas: la ventana de detrás se oscurece
            // una sola vez, y las hojas apiladas no quedan grisadas dos veces.
            if !superposiciones.capas.isEmpty {
                Color.black.opacity(velo)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let superior = superposiciones.capas.last, superior.tipo == .hoja {
                            superior.cerrar()
                        }
                    }
                    .accessibilityHidden(true)
                    .transition(reducirMovimiento ? .identity : .opacity)
            }
            ForEach(superposiciones.capas) { capa in
                let esSuperior = superposiciones.capas.last?.id == capa.id
                MarcoCapa(capa: capa, esSuperior: esSuperior,
                          registrarAncla: { superposiciones.registrarAncla(capa.id, $0) })
                    .id(capa.id)
                    .transition(reducirMovimiento ? .identity : AnyTransition(CreceAlAparecer()))
                    // La de debajo sigue viva, pero inerte: sin clics, sin
                    // atajos ni foco, y oculta a VoiceOver.
                    .allowsHitTesting(esSuperior)
                    .accessibilityHidden(!esSuperior)
                    .disabled(!esSuperior)
            }
        }
        .animation(animacion, value: superposiciones.capas.map(\.id))
    }
}

/// Ancho de una hoja: ocupa hasta su máximo, y más si el contenido no puede medir menos. Con
/// `.frame(maxWidth:)` una tabla ancha se salía del fondo y el borde la cruzaba.
struct AnchoCapa: Layout {
    let maximo: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ancho = min(proposal.width ?? maximo, maximo)
        let medida = subviews.first?.sizeThatFits(ProposedViewSize(width: ancho, height: proposal.height)) ?? .zero
        return CGSize(width: max(ancho, medida.width), height: medida.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(bounds.size))
    }
}

private struct MarcoCapa: View {
    let capa: SuperposicionesBrida.Capa
    /// Solo la capa superior recibe Esc; las de debajo quedan inertes.
    var esSuperior = true
    let registrarAncla: (VistaAnclaFoco) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reducirTransparencia

    var body: some View {
        GeometryReader { area in
            AnchoCapa(maximo: capa.tipo == .dialogo ? 460 : (capa.anchoMaximo ?? 680)) {
                if capa.pieFijo {
                    capa.contenido.padding(Estilo.espacioSeccion)
                } else {
                    ViewThatFits(in: .vertical) {
                        capa.contenido.padding(Estilo.espacioSeccion)
                        ScrollView { capa.contenido.padding(Estilo.espacioSeccion) }.barrasBrida()
                    }
                }
            }
            .frame(maxHeight: area.size.height * 0.86)
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(Estilo.forma(.panel))
            .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
            // El grupo compuesto deja la sombra corta de la hoja entera; sin él se
            // proyectaba también por cada control dentro de la hoja.
            .compositingGroup()
            .shadow(color: reducirTransparencia ? .clear : .black.opacity(capa.velo < SuperposicionesBrida.Capa.veloNormal ? 0.34 : 0.22),
                    radius: capa.velo < SuperposicionesBrida.Capa.veloNormal ? 34 : 18, x: 0, y: capa.velo < SuperposicionesBrida.Capa.veloNormal ? 16 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Estilo.espacioSeccion)
        }
        .environment(\.cerrarBrida, CerrarBrida(capa: capa.id))
        .buttonStyle(.bridaSecundario)
        .font(Estilo.cuerpo)
        .foregroundStyle(Estilo.texto, Estilo.textoSecundario, Estilo.iconoTerciario)
        .background {
            // Punto de foco de la capa: Esc lo cierra el monitor del presentador.
            AnclaFoco(registrar: registrarAncla)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(capa.titulo)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if capa.alEsc?() != true { capa.cerrar() }
        }
    }
}

// MARK: - Hoja

private struct ModificadorHoja<Contenido: View>: ViewModifier {
    @Binding var presentada: Bool
    let titulo: String
    let animar: Bool
    let alRestaurarFocoSiRaiz: (@MainActor @Sendable () -> Void)?
    let alEsc: (@MainActor @Sendable () -> Bool)?
    let anchoMaximo: CGFloat?
    let pieFijo: Bool
    let velo: Double
    let contenido: () -> Contenido
    @Environment(SuperposicionesBrida.self) private var superposiciones
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: presentada, initial: true) { _, mostrar in
                if mostrar {
                    let enlace = $presentada
                    superposiciones.mostrar(.init(
                        id: id, tipo: .hoja, titulo: titulo, contenido: AnyView(contenido()),
                        cerrar: { enlace.wrappedValue = false }, alEsc: alEsc, animar: animar,
                        alRestaurarFocoSiRaiz: alRestaurarFocoSiRaiz,
                        anchoMaximo: anchoMaximo, pieFijo: pieFijo, velo: velo))
                } else {
                    superposiciones.quitar(id)
                }
            }
            .onDisappear { superposiciones.quitar(id) }
    }
}

private struct ModificadorHojaElemento<Elemento: Identifiable, Contenido: View>: ViewModifier {
    @Binding var elemento: Elemento?
    let titulo: String
    let anchoMaximo: CGFloat?
    let pieFijo: Bool
    let contenido: (Elemento) -> Contenido
    @Environment(SuperposicionesBrida.self) private var superposiciones
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: elemento.map { AnyHashable($0.id) }, initial: true) { _, _ in
                if let actual = elemento {
                    let enlace = $elemento
                    superposiciones.mostrar(.init(
                        id: id, tipo: .hoja, titulo: titulo, contenido: AnyView(contenido(actual)),
                        cerrar: { enlace.wrappedValue = nil }, anchoMaximo: anchoMaximo, pieFijo: pieFijo))
                } else {
                    superposiciones.quitar(id)
                }
            }
            .onDisappear { superposiciones.quitar(id) }
    }
}

/// `.hojaBrida` guarda el contenido tal como estaba al abrir. Evaluarlo en este `body` hace
/// que la hoja siga los cambios de los almacenes observables mientras está abierta. El `@State`
/// de quien la abre no se sigue desde aquí: lo que cambie dentro de la hoja va en un observable.
struct ContenidoVivoHoja<Contenido: View>: View {
    @ViewBuilder let contenido: () -> Contenido

    var body: some View { contenido() }
}

// MARK: - Diálogo de confirmación

extension View {
    /// Retorno pulsa este botón, salvo que borre, sustituya o corte algo: eso se elige a propósito.
    func retornoConfirma(salvoSi destructiva: Bool) -> some View {
        keyboardShortcut(destructiva ? nil : KeyboardShortcut.defaultAction)
    }
}

/// Botón de confirmación del diálogo.
struct AccionDialogoBrida {
    let titulo: String
    /// Borra, sustituye, revoca o corta algo. Sin valor por defecto: cada diálogo lo decide, porque
    /// también decide si Retorno lo confirma.
    let destructiva: Bool
    let accion: () -> Void
}

/// Contenido del diálogo: título mono, mensaje, secundario y primario.
struct DialogoBrida: View {
    let titulo: String
    let mensaje: String
    let confirmar: AccionDialogoBrida
    var cancelar = TextosZona02d.t("comun.cancelar")
    /// Contenido propio entre el mensaje y los botones (p. ej. la lista exacta
    /// de preferencias que se pierden). Sin detalle, el diálogo no cambia.
    var detalle: AnyView? = nil
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(titulo)
                .font(Estilo.encabezado)
                .foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(mensaje)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let detalle { detalle }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(cancelar) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(confirmar.titulo) {
                    confirmar.accion()
                    cerrar()
                }
                .buttonStyle(EstiloBotonBrida(tipo: confirmar.destructiva ? .destructivo : .primario))
                .retornoConfirma(salvoSi: confirmar.destructiva)
            }
            .padding(.top, Estilo.espacioMicro)
        }
        .frame(minWidth: 360, alignment: .leading)
    }
}

private struct ModificadorDialogo: ViewModifier {
    @Binding var presentado: Bool
    let titulo: String
    let mensaje: String
    let confirmar: AccionDialogoBrida
    let cancelar: String
    var detalle: AnyView? = nil
    @Environment(SuperposicionesBrida.self) private var superposiciones
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: presentado, initial: true) { _, mostrar in
                if mostrar {
                    let enlace = $presentado
                    superposiciones.mostrar(.init(
                        id: id, tipo: .dialogo, titulo: titulo,
                        contenido: AnyView(DialogoBrida(titulo: titulo, mensaje: mensaje,
                                                        confirmar: confirmar, cancelar: cancelar,
                                                        detalle: detalle)),
                        cerrar: { enlace.wrappedValue = false }))
                } else {
                    superposiciones.quitar(id)
                }
            }
            .onDisappear { superposiciones.quitar(id) }
    }
}

extension View {
    /// Hoja propia de Brida (en lugar de `.sheet(isPresented:)`).
    func hojaBrida<C: View>(isPresented: Binding<Bool>, titulo: String = TextosZona02d.t("capa.hoja"), animar: Bool = true,
                            alRestaurarFocoSiRaiz: (@MainActor @Sendable () -> Void)? = nil,
                            alEsc: (@MainActor @Sendable () -> Bool)? = nil,
                            anchoMaximo: CGFloat? = nil, pieFijo: Bool = false,
                            velo: Double = SuperposicionesBrida.Capa.veloNormal,
                            @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(ModificadorHoja(presentada: isPresented, titulo: titulo, animar: animar,
                                 alRestaurarFocoSiRaiz: alRestaurarFocoSiRaiz, alEsc: alEsc,
                                 anchoMaximo: anchoMaximo, pieFijo: pieFijo, velo: velo,
                                 contenido: content))
    }

    /// Hoja propia de Brida (en lugar de `.sheet(item:)`).
    func hojaBrida<E: Identifiable, C: View>(item: Binding<E?>, titulo: String = TextosZona02d.t("capa.hoja"),
                                             anchoMaximo: CGFloat? = nil, pieFijo: Bool = false,
                                             @ViewBuilder content: @escaping (E) -> C) -> some View {
        modifier(ModificadorHojaElemento(elemento: item, titulo: titulo, anchoMaximo: anchoMaximo, pieFijo: pieFijo,
                                         contenido: content))
    }

    /// Diálogo de confirmación propio (en lugar de `.alert` y `.confirmationDialog`).
    func dialogoBrida(_ titulo: String, isPresented: Binding<Bool>, mensaje: String,
                      confirmar: AccionDialogoBrida, cancelar: String = TextosZona02d.t("comun.cancelar")) -> some View {
        modifier(ModificadorDialogo(presentado: isPresented, titulo: titulo, mensaje: mensaje,
                                    confirmar: confirmar, cancelar: cancelar))
    }

    /// Igual, con una vista propia entre el mensaje y los botones.
    func dialogoBrida<D: View>(_ titulo: String, isPresented: Binding<Bool>, mensaje: String,
                               confirmar: AccionDialogoBrida, cancelar: String = TextosZona02d.t("comun.cancelar"),
                               @ViewBuilder detalle: () -> D) -> some View {
        modifier(ModificadorDialogo(presentado: isPresented, titulo: titulo, mensaje: mensaje,
                                    confirmar: confirmar, cancelar: cancelar,
                                    detalle: AnyView(detalle())))
    }

    /// Popover propio anclado bajo la vista (en lugar de `.popover`).
    func popoverBrida<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(ModificadorPopover(presentado: isPresented, contenido: content))
    }

    /// Menú contextual propio para el clic derecho (en lugar de `.contextMenu`).
    func menuContextualBrida(_ acciones: [AccionMenuBrida]) -> some View {
        modifier(ModificadorMenuContextual(acciones: acciones))
    }
}

// MARK: - Popover

/// Popover propio: un panel flotante (`PopoverFlotanteBrida`) bajo el disparador. El panel es
/// otra ventana hija, así que ningún `ScrollView` ni hermano lo puede tapar.
private struct ModificadorPopover<Contenido: View>: ViewModifier {
    @Binding var presentado: Bool
    let contenido: () -> Contenido
    @State private var controlador = PopoverFlotanteBrida()
    @State private var coordinadorFoco = CoordinadorFocoPopoverBrida()
    @State private var referencia = ReferenciaAncla()
    /// El disparador recupera el foco cuando el popover se cierra con Escape.
    @FocusState private var focoDisparador: Bool

    func body(content: Content) -> some View {
        let vista = AnyView(panel)
        content
            .focused($focoDisparador)
            .background(AnclaMenuBrida(referencia: referencia))
            .background(PuenteControladorPopoverBrida(controlador: controlador, contenido: vista))
            .onChange(of: presentado) { _, abierto in
                if abierto {
                    abrir(vista)
                } else {
                    coordinadorFoco.reiniciar()
                    controlador.cerrar()
                }
            }
            .onAppear {
                configurarControlador()
                if presentado { abrir(vista) }
            }
            .onDisappear {
                coordinadorFoco.reiniciar()
                controlador.cerrar(animar: false)
            }
    }

    private func configurarControlador() {
        controlador.alCerrarPorEntorno = {
            coordinadorFoco.reiniciar()
            presentado = false
        }
        controlador.alCerrarPorTeclado = { focoDisparador = true }
        controlador.alHacerseClave = { coordinadorFoco.enfocarPrimeraSiProcede() }
        controlador.alTabular = { retroceder in coordinadorFoco.moverFoco(retroceder: retroceder) }
    }

    /// Contenido del panel: la superficie de Brida, el foco de opciones con `@FocusState`
    /// y `.defaultFocus`, el cierre con Esc para VoiceOver y el rol de diálogo.
    private var panel: some View {
        PopoverBrida {
            ContenedorFocoPopoverBrida(coordinador: coordinadorFoco) {
                contenido()
            }
        }
        .fixedSize()
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            presentado = false
            focoDisparador = true
        }
    }

    /// Abre bajo el disparador. Si aún no tiene ventana o marco (primer ciclo de maquetación), reintenta.
    /// Abre solo si el disparador se ve. Si no (aún sin marco, recortado por el scroll o con el
    /// desplazamiento de una captura pendiente), reintenta y, si sigue sin verse, deja el popover cerrado.
    private func abrir(_ vista: AnyView, intento: Int = 0) {
        configurarControlador()
        controlador.estadoAncla = { (referencia.marcoPantalla, referencia.areaVisiblePantalla) }
        let marco = referencia.marcoPantalla
        let area = referencia.areaVisiblePantalla
        if let ventana = referencia.ventana, let marco, let area,
           VisibilidadAnclaBrida.decidir(ancla: marco, visible: area, estaAbierto: false) == .abrir {
            // El disparador enfocado es la señal fiable: solo se enfoca con
            // teclado. El evento actual se mira también para capturas y acciones
            // que activan el botón sin pasar por `@FocusState`.
            let porTeclado = focoDisparador
                || OrigemAberturaPopoverBrida.esTeclado(NSApp.currentEvent)
            coordinadorFoco.prepararApertura(porTeclado: porTeclado)
            controlador.abrir(contenido: vista, ancla: marco, ventana: ventana,
                              porTeclado: porTeclado)
        } else if intento < 20 {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                abrir(vista, intento: intento + 1)
            }
        } else {
            presentado = false
        }
    }
}

/// Superficie de popover: la caja del estilo sin cristal, con borde y sombra corta.
struct PopoverBrida<Contenido: View>: View {
    @ViewBuilder let contenido: Contenido
    @Environment(\.accessibilityReduceTransparency) private var reducirTransparencia

    var body: some View {
        contenido
            .padding(Estilo.espacioGrupo)
            .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
            .compositingGroup()
            .shadow(color: reducirTransparencia ? .clear : .black.opacity(0.18), radius: 10, x: 0, y: 4)
            .accessibilityElement(children: .contain)
    }
}

// MARK: - Menú contextual

/// Elemento de los menús propios (contextual y desplegable).
struct AccionMenuBrida: Identifiable {
    let id = UUID()
    let titulo: String
    var destructiva = false
    /// Una acción que no aplica ahora (Copiar sin selección) se ve atenuada.
    var habilitada = true
    /// Opción elegida en un menú de selección (marca cuadrada).
    var marcada = false
    /// Identificador de accesibilidad estable (no depende del idioma). Sin él, la fila se identifica solo por su título.
    var identificador: String? = nil
    /// Empieza un grupo de opciones que hablan de otra cosa: una regla lo separa de las de arriba.
    var abreGrupo = false
    let accion: () -> Void
}

/// El menú se dibuja en el panel de `PresentadorMenuBrida` (MenuDesplegableBrida.swift).
private struct ModificadorMenuContextual: ViewModifier {
    let acciones: [AccionMenuBrida]
    @State private var id = UUID()
    @Environment(\.zonaMenusBrida) private var zona

    func body(content: Content) -> some View {
        captado(content)
            .accessibilityActions {
                ForEach(acciones.filter(\.habilitada)) { accion in
                    Button(accion.titulo, action: accion.accion)
                }
            }
    }

    @ViewBuilder
    private func captado(_ content: Content) -> some View {
        if let zona {
            content.modifier(FilaEnZonaMenus(zona: zona, acciones: acciones))
        } else {
            content.overlay {
                DetectorClicDerecho { pulsacion in
                    PresentadorMenuBrida.compartido.abrir(
                        dueno: id, titulo: TextosZona02d.t("capa.acciones"), acciones: acciones,
                        ancla: CGRect(origin: pulsacion.pantalla, size: .zero), ventana: pulsacion.ventana)
                }
            }
        }
    }
}

/// Dónde se hizo el clic derecho.
struct PulsacionDerecha {
    let ventana: NSWindow?
    /// Punto en coordenadas de ventana y de pantalla.
    let enVentana: CGPoint
    let pantalla: CGPoint
    /// Rectángulo de la vista que captó el clic, en coordenadas de ventana.
    let zona: CGRect
    /// El mismo punto dentro de esa vista, con el origen arriba a la izquierda.
    let enVista: CGPoint
}

/// Capta solo el clic derecho (y ⌃clic) sobre la vista; el resto de eventos
/// sigue su camino. No acepta ser primer respondedor: no quita el foco ni la
/// selección. `captura` abre el menú al aparecer, solo con
/// `--menu-abierto=<captura>` (capturas de pantalla).
struct DetectorClicDerecho: NSViewRepresentable {
    var captura: String?
    /// Si hay algo que ofrecer en ese punto de la vista; si no, el clic sigue su camino.
    var acepta: ((CGPoint) -> Bool)?
    let alPulsar: (PulsacionDerecha) -> Void

    func makeNSView(context: Context) -> Vista {
        let vista = Vista()
        vista.alPulsar = alPulsar
        vista.acepta = acepta
        vista.abrirAlAparecer = captura.map(PresentadorMenuBrida.debeAbrirParaCaptura) ?? false
        return vista
    }

    func updateNSView(_ nsView: Vista, context: Context) {
        nsView.alPulsar = alPulsar
        nsView.acepta = acepta
    }

    final class Vista: NSView {
        var alPulsar: ((PulsacionDerecha) -> Void)?
        var acepta: ((CGPoint) -> Bool)?
        var abrirAlAparecer = false
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let evento = NSApp.currentEvent else { return nil }
            let derecho = evento.type == .rightMouseDown
                || (evento.type == .leftMouseDown && evento.modifierFlags.contains(.control))
            guard derecho, acepta?(convert(evento.locationInWindow, from: nil)) ?? true else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { pulsar(en: event.locationInWindow) }
        override func mouseDown(with event: NSEvent) { pulsar(en: event.locationInWindow) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard abrirAlAparecer, window != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.window != nil, self.abrirAlAparecer,
                      PresentadorMenuBrida.debeAbrirParaCaptura("seleccion") else { return }
                self.abrirAlAparecer = false
                let marco = self.convert(self.bounds, to: nil)
                self.pulsar(en: CGPoint(x: marco.minX + 24, y: marco.midY))
            }
        }

        private func pulsar(en punto: CGPoint) {
            let pantalla = window?.convertPoint(toScreen: punto) ?? punto
            alPulsar?(PulsacionDerecha(ventana: window, enVentana: punto, pantalla: pantalla,
                                       zona: convert(bounds, to: nil), enVista: convert(punto, from: nil)))
        }
    }
}
