//
//  NavegacionTecladoFilas.swift — recorrido de filas con el teclado
//
//  Una sola pieza para Inventario, Galería y Descargas. El foco es el mismo
//  patrón de `VistaDescargas` (`@FocusState` con el id de la fila): la fila
//  enfocada se compara con ese id y no se duplica estado por pantalla.
//  Las flechas mueven el foco, Return abre el elemento y Escape vuelve.
//  El aro es el de DESIGN.md (borde rectangular de 2 pt) en el acento del tema: nunca el
//  halo nativo de AppKit.
//
//  Rendimiento: leer un `@FocusState` en el cuerpo de una fila o de la lista recalculaba
//  toda la lista con cada flecha (≈25 ms con 10.000 filas). Por eso el aro no lee el
//  `FocusState`: lo pinta `AroFocoFilaBrida` a partir de `FocoVisualFilas`, un modelo
//  observable que se escribe al mover el foco (`enfocar`) y que un único
//  `PuenteFocoFilasBrida` mantiene al día cuando el foco cambia por otra vía (Tab, clic).
//

import GestorModelosCore
import Observation
import QuartzCore
import SwiftUI

/// Dirección del recorrido entre filas.
nonisolated enum DireccionNavegacionFilas: Sendable, Equatable {
    case arriba, abajo, izquierda, derecha
}

extension DireccionNavegacionFilas {
    static let flechas: Set<KeyEquivalent> = [.upArrow, .downArrow, .leftArrow, .rightArrow]

    /// Solo la flecha sola: con ⌘, ⌥, ⌃ o ⇧ es otra orden y sigue su camino.
    @MainActor init?(_ tecla: KeyPress) {
        self.init(tecla.key, modificadores: tecla.modifiers)
    }

    init?(_ tecla: KeyEquivalent, modificadores: EventModifiers) {
        guard modificadores.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch tecla {
        case .upArrow: self = .arriba
        case .downArrow: self = .abajo
        case .leftArrow: self = .izquierda
        case .rightArrow: self = .derecha
        default: return nil
        }
    }
}

/// Geometría del recorrido. Una lista es una rejilla de una columna y la
/// Galería, una rejilla de `columnas`. En un extremo no hay destino: se
/// devuelve `nil` y el foco se queda donde estaba, como en una lista nativa.
nonisolated enum NavegacionFilasBrida {
    @MainActor private static var secuenciaEnfoque: UInt64 = 0
    /// Fila a la que ya se ordenó el foco pero que aún no existe en una lista
    /// perezosa. Las flechas siguientes parten de ella: sin esto, con la fila
    /// destino sin crear, `FocusState` seguía en la anterior y cada flecha
    /// volvía a pedir la misma fila (el foco se quedaba parado).
    @MainActor private static var destinoPendiente: String?
    /// La fila pendiente es de una lista reciclada, que ya la ha llevado a su sitio. La vista que recibe el foco puede venir
    /// de otra fila y conservar un momento la posición de aquella: quien la siguiera devolvería la página atrás.
    @MainActor private static var destinoColocado = false
    @MainActor static var colocaElFoco: Bool { destinoPendiente != nil && destinoColocado }
    /// Columnas que caben con el ancho disponible. Función pura: la usa la
    /// Galería para saber cuántas columnas tiene su rejilla adaptable.
    static func columnas(ancho: CGFloat, minimo: CGFloat, espacio: CGFloat) -> Int {
        guard ancho.isFinite, ancho > 0, minimo > 0 else { return 1 }
        return max(1, Int(((ancho + espacio) / (minimo + espacio)).rounded(.down)))
    }

    /// Índice de la fila siguiente en la dirección pedida, o `nil` si no la hay.
    static func indiceSiguiente(desde indice: Int, total: Int, columnas: Int,
                                direccion: DireccionNavegacionFilas) -> Int? {
        let columnas = max(1, columnas)
        guard total > 0, (0..<total).contains(indice) else { return nil }
        switch direccion {
        case .arriba:
            let destino = indice - columnas
            return destino >= 0 ? destino : nil
        case .abajo:
            let destino = indice + columnas
            return destino < total ? destino : nil
        case .izquierda:
            guard columnas > 1, indice % columnas != 0 else { return nil }
            return indice - 1
        case .derecha:
            let destino = indice + 1
            guard columnas > 1, destino < total, destino % columnas != 0 else { return nil }
            return destino
        }
    }

    /// Índice al que lleva una flecha. Con `actual` nulo (aún sin foco) se
    /// entra por la primera fila en cualquier dirección: la primera pulsación
    /// no debe saltarse la fila 1. Pura para poder probarla sin UI.
    static func indiceDestino(desde actual: String?,
                              ids: [String],
                              indicesPorID: [String: Int]? = nil,
                              columnas: Int,
                              direccion: DireccionNavegacionFilas) -> Int? {
        guard !ids.isEmpty else { return nil }
        let indiceActual: Int
        if let actual, let indice = indicesPorID?[actual] {
            indiceActual = indice
        } else if let actual, let indice = ids.firstIndex(of: actual) {
            indiceActual = indice
        } else {
            return 0
        }
        return indiceSiguiente(desde: indiceActual, total: ids.count,
                               columnas: columnas, direccion: direccion)
    }

    /// Mueve el foco una fila en la dirección pedida. Devuelve si hubo destino.
    /// `ids` ya está ordenado como se ve; el desplazamiento deja la fila visible
    /// antes de asignar el foco para que una lista perezosa la haya creado.
    @MainActor
    @discardableResult
    static func mover(_ direccion: DireccionNavegacionFilas,
                      desde actual: String?,
                      ids: [String],
                      indicesPorID: [String: Int]? = nil,
                      columnas: Int,
                      foco: FocusState<String?>.Binding,
                      activa: inout String?,
                      desplazador: DesplazadorFocoFilasBrida?,
                      visual: FocoVisualFilas? = nil) -> Bool {
        // El destino pendiente es estado global (lo comparten las tres listas): solo
        // vale si la lista visible lo contiene; si no, viene de otra sección.
        let pendiente = destinoPendiente.flatMap { ids.contains($0) ? $0 : nil }
        guard let destino = indiceDestino(desde: pendiente ?? actual, ids: ids, indicesPorID: indicesPorID,
                                          columnas: columnas, direccion: direccion) else { return false }
        // Con la flecha vertical se pide que la fila destino quede entera y con una
        // fila de margen: el vecino siguiente en esa dirección también debe estar a
        // la vista. Si no, se desplaza dejando el destino a ~70 % (abajo) o ~30 %
        // (arriba) del alto visible: las flechas siguientes caen en filas ya
        // creadas y el desplazamiento (lo caro en una lista perezosa) se reparte
        // en saltos de varias filas en vez de uno por pulsación.
        var vecino: String?
        var ancla: UnitPoint?
        switch direccion {
        case .abajo:
            if destino + max(1, columnas) < ids.count { vecino = ids[destino + max(1, columnas)] }
            // Borde inferior: la fila nueva entra al pie y solo se desplaza lo que falta.
            ancla = UnitPoint(x: 0, y: 1)
        case .arriba:
            if destino - max(1, columnas) >= 0 { vecino = ids[destino - max(1, columnas)] }
            // Borde superior: la fila nueva entra arriba y solo se desplaza lo que falta.
            ancla = UnitPoint(x: 0, y: 0)
        case .izquierda, .derecha:
            ancla = nil
        }
        enfocar(ids[destino], foco: foco, activa: &activa, desplazador: desplazador,
                anclaDesplazamiento: ancla, vecino: vecino, visual: visual)
        return true
    }

    /// Deja el foco en una fila concreta. Primero se desplaza (la lista
    /// perezosa crea la fila) y después se asigna el foco. Si la fila nace en un
    /// turno posterior al desplazamiento, el foco se reafirma en cada turno hasta
    /// que existe (máximo ~0,6 s); no se suelta a `nil` (eso hacía parpadear).
    /// Una orden nueva anula la reafirmación de la anterior.
    @MainActor
    static func enfocar(_ id: String,
                        foco: FocusState<String?>.Binding,
                        activa: inout String?,
                        desplazador: DesplazadorFocoFilasBrida?,
                        anclaDesplazamiento: UnitPoint? = .center,
                        vecino: String? = nil,
                        visual: FocoVisualFilas? = nil) {
        activa = id
        destinoPendiente = id
        // El aro se mueve ya, sin esperar al `FocusState` (lo lee el puente al terminar).
        if visual?.id != id { visual?.id = id }
        desplazador?.desplazar(id, vecino: vecino, a: anclaDesplazamiento)
        destinoColocado = desplazador?.marco(id) != nil
        foco.wrappedValue = id
        secuenciaEnfoque &+= 1
        let secuencia = secuenciaEnfoque
        Task { @MainActor in
            for vuelta in 0..<60 {
                await Task.yield()
                guard secuencia == secuenciaEnfoque else { return }
                if foco.wrappedValue == id {
                    // Una fila que no estaba puesta se mide al llegar: si es más alta de lo supuesto, falta un poco.
                    await FotogramaPintado.esperar()
                    if secuencia == secuenciaEnfoque { desplazador?.desplazar(id, a: anclaDesplazamiento) }
                    break
                }
                // Sin la fila creada todavía: repetir el desplazamiento por si la
                // geometría de la lista no estaba lista en la primera orden.
                if vuelta % 6 == 5 { desplazador?.desplazar(id, vecino: vecino, a: anclaDesplazamiento) }
                foco.wrappedValue = id
                try? await Task.sleep(for: .milliseconds(8))
                guard secuencia == secuenciaEnfoque else { return }
            }
            if secuencia == secuenciaEnfoque { destinoPendiente = nil }
        }
    }
}

/// Reaplica el foco de captura tras la activación de la ventana. Al abrir la
/// app, AppKit lleva el foco al primer control (la barra lateral) y SwiftUI pone
/// a `nil` el `@FocusState` de la fila; sin esto la captura muestra el foco de
/// la barra y no el aro de la fila. Solo actúa con `--enfocar-fila` de captura.
@MainActor
enum FocoCapturaBrida {
    static func reaplicar(_ accion: @escaping @MainActor () -> Void) {
        guard ArgumentosCaptura.esCaptura, ArgumentosCaptura.filaEnfocada() != nil else { return }
        accion()
        // Con la máquina cargada AppKit tarda en activar la ventana y devolver el
        // foco a la barra lateral (lo que apaga el aro): se reaplica cada 0,5 s hasta
        // los 14 s, cubriendo cualquier momento en que el capturador haga la foto.
        for espera in stride(from: 0.25, through: 14, by: 0.5) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(espera))
                accion()
            }
        }
    }
}

/// Canal por el que una fila pide a su scroll que la deje visible. Lo registra
/// `DesplazableBrida` (y la rejilla de Galería) desde su `ScrollViewReader`; la
/// fila no guarda el proxy ni conoce el contenedor.
@MainActor
final class DesplazadorFocoFilasBrida {
    /// Desplazamientos reales pedidos a la lista (diagnóstico del medidor).
    static var totalDesplazamientos = 0
    /// Marca temporal de cada salto pedido: se rellena junto a
    /// `totalDesplazamientos`, así que ambos cuentan lo mismo; la medición de
    /// teclado usa estos instantes para atribuir cada fotograma tardío a su salto.
    static var tiemposSaltos: [CFTimeInterval] = []
    private var accion: ((String, UnitPoint?) -> Void)?
    private var pendiente: (id: String, ancla: UnitPoint?)?
    private var filasVisibles: Set<String> = []
    /// Desplazamiento pedido que aún no ha creado su fila destino. Mientras está
    /// en vuelo no se piden más: con una ráfaga de flechas cada pulsación
    /// reencontraba filas sin crear y encolaba otro `scrollTo` (lo caro en una
    /// lista perezosa de miles de filas).
    private var enVuelo: (id: String, desde: ContinuousClock.Instant)?
    private static let esperaMaximaEnVuelo: Duration = .milliseconds(400)

    /// Nombre del espacio en que se miden las listas: el contenido del `ScrollView`.
    static let contenido = "contenido-desplazable"

    /// Las listas recicladas de este scroll. Saben dónde está cada dato aunque no esté puesto.
    private var listas: [(reparto: RepartoHuecos, inicio: () -> CGFloat)] = []
    /// Si este scroll se está moviendo.
    let movimiento = MovimientoLista()
    /// Qué tramo del contenido se ve.
    fileprivate(set) var tramoVisible: () -> ClosedRange<CGFloat>? = { nil }
    private weak var scroll: NSScrollView?

    fileprivate func apuntar(_ scroll: NSScrollView, tramo: @escaping () -> ClosedRange<CGFloat>?) {
        self.scroll = scroll
        tramoVisible = tramo
        movimiento.ventana = scroll.window
    }

    /// El `NSScrollView` acaba de moverse y aún no se ha dibujado: las filas que entran se ponen en este mismo fotograma.
    fileprivate func seMueve() {
        movimiento.pulso()
        guard let tramo = tramoVisible() else { return }
        for lista in listas {
            let inicio = lista.inicio()
            lista.reparto.seVe(desde: tramo.lowerBound - inicio, hasta: tramo.upperBound - inicio)
        }
    }

    /// Mueve la lista esos puntos, sin pasar de sus extremos. Lo usa también una lista cuando sus filas de más arriba no miden
    /// lo que se suponía: así lo que se ve se queda en su sitio.
    func correr(_ puntos: CGFloat) {
        guard let scroll, let documento = scroll.documentView else { return }
        let recorte = scroll.contentView, margenes = scroll.contentInsets
        let arriba = -margenes.top, abajo = max(arriba, documento.frame.maxY + margenes.bottom - recorte.bounds.height)
        recorte.scroll(to: NSPoint(x: recorte.bounds.minX, y: min(max(arriba, recorte.bounds.minY + puntos), abajo)))
        scroll.reflectScrolledClipView(recorte)
    }

    /// Deja en lo alto ese punto del contenido.
    private func mover(a y: CGFloat) -> Bool {
        guard scroll != nil, let tramo = tramoVisible() else { return false }
        correr(y - tramo.lowerBound)
        return true
    }

    func apuntar(_ reparto: RepartoHuecos, inicio: @escaping () -> CGFloat) {
        olvidar(reparto)
        listas.append((reparto, inicio))
        if let pendiente, marco(pendiente.id) != nil {
            self.pendiente = nil
            Task { desplazar(pendiente.id, a: pendiente.ancla) }
        }
    }

    func olvidar(_ reparto: RepartoHuecos) { listas.removeAll { $0.reparto === reparto } }

    /// El sitio de una fila reciclada en el contenido.
    func marco(_ id: String) -> CGRect? {
        for lista in listas {
            if let marco = lista.reparto.marco(id) { return marco.offsetBy(dx: 0, dy: lista.inicio()) }
        }
        return nil
    }

    /// Hasta dónde hay que bajar para dejar esa fila en `ancla`; sin ancla, lo justo para que se vea. `aire`: lo que se deja
    /// entre ella y el borde.
    func destino(_ id: String, ancla: UnitPoint?, aire: CGFloat = 0) -> CGFloat? {
        guard let marco = marco(id), let tramo = tramoVisible() else { return nil }
        let alto = tramo.upperBound - tramo.lowerBound
        let y = if let ancla { marco.minY + marco.height * ancla.y - alto * ancla.y + aire * (2 * ancla.y - 1) }
            else if marco.minY < tramo.lowerBound { marco.minY }
            else if marco.maxY > tramo.upperBound { marco.maxY - alto }
            else { tramo.lowerBound }
        return max(0, y)
    }

    private func seVe(_ id: String) -> Bool {
        guard let marco = marco(id), let tramo = tramoVisible() else { return filasVisibles.contains(id) }
        return marco.maxY > tramo.lowerBound && marco.minY < tramo.upperBound
    }

    /// Entera, o llenando la ventana si no cabe.
    private func seVeEntera(_ id: String) -> Bool {
        guard let marco = marco(id), let tramo = tramoVisible() else { return filasVisibles.contains(id) }
        return marco.minY >= tramo.lowerBound - 1 && marco.maxY <= tramo.upperBound + 1
            || marco.minY <= tramo.lowerBound && marco.maxY >= tramo.upperBound
    }

    func registrar(_ accion: @escaping (String, UnitPoint?) -> Void) {
        self.accion = accion
        if let pendiente {
            accion(pendiente.id, pendiente.ancla)
            self.pendiente = nil
        }
    }

    func registrarVisible(_ id: String) {
        filasVisibles.insert(id)
        if enVuelo?.id == id { enVuelo = nil }
    }

    func retirarVisible(_ id: String) {
        filasVisibles.remove(id)
    }

    func desplazar(_ id: String, vecino: String? = nil, a ancla: UnitPoint? = .center) {
        // ScrollViewReader.scrollTo recalcula la geometría de la pila incluso
        // cuando la fila ya está materializada. En ráfagas sobre listas grandes
        // basta el FocusState; desplazar solo si LazyVStack aún no muestra la
        // fila (y, si se indica, su vecino de margen).
        guard !(seVeEntera(id) && (vecino.map(seVe) ?? true)) else { return }
        // El sitio de una fila reciclada se sabe aunque no esté puesta: se va en el acto, sin esperar a que exista.
        if let y = destino(id, ancla: ancla, aire: FocoALaVista.margen), mover(a: y) {
            anotarSalto()
            return
        }
        guard let accion else {
            pendiente = (id, ancla)
            return
        }
        let ahora = ContinuousClock.now
        if let enVuelo, ahora - enVuelo.desde < Self.esperaMaximaEnVuelo { return }
        enVuelo = (id, ahora)
        anotarSalto()
        accion(id, ancla)
    }

    private func anotarSalto() {
        Self.totalDesplazamientos += 1
        Self.tiemposSaltos.append(CACurrentMediaTime())
    }
}

extension View {
    /// Va en el contenido de un `ScrollView`: dice a sus listas recicladas qué tramo se ve y en qué coordenadas se miden.
    func contenidoDesplazable(_ desplazador: DesplazadorFocoFilasBrida) -> some View {
        coordinateSpace(.named(DesplazadorFocoFilasBrida.contenido))
            .background { SondaDesplazamiento(desplazador: desplazador) }
    }
}

/// Escucha al `NSScrollView` del contenido, que avisa antes de dibujar; `onGeometryChange` lo hace después de colocar, y con
/// el Mac ocupado se veía un fotograma con filas de menos. Va dentro del contenido: así no confunde el desplazable de la
/// sección con el de una fila de filtros, ni con el del esqueleto que se va cuando llegan los datos.
private struct SondaDesplazamiento: NSViewRepresentable {
    let desplazador: DesplazadorFocoFilasBrida

    func makeNSView(context: Context) -> Sonda { Sonda(desplazador) }
    func updateNSView(_ sonda: Sonda, context: Context) {}

    final class Sonda: NSView {
        private let desplazador: DesplazadorFocoFilasBrida
        private weak var recorte: NSClipView?
        private var altura: CGFloat = 0

        init(_ desplazador: DesplazadorFocoFilasBrida) {
            self.desplazador = desplazador
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("solo se crea desde SwiftUI") }

        override var isFlipped: Bool { true }
        override func hitTest(_ punto: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView else { return }
            recorte = scroll.contentView
            altura = scroll.contentView.bounds.minY
            desplazador.apuntar(scroll) { [weak self] in
                guard let self, let recorte else { return nil }
                let visto = convert(recorte.bounds, from: recorte)
                return visto.minY...visto.maxY
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(seMueve), name: NSView.boundsDidChangeNotification,
                                                   object: scroll.contentView)
        }

        @objc private func seMueve() {
            // Cambiar de tamaño también avisa, y no es moverse.
            guard let recorte, recorte.bounds.minY != altura else { return }
            altura = recorte.bounds.minY
            desplazador.seMueve()
        }
    }
}

extension EnvironmentValues {
    @Entry var desplazadorFocoFilas: DesplazadorFocoFilasBrida? = nil
    /// Foco de la lista que contiene la tarjeta. `nil` cuando la tarjeta se crea
    /// aislada (pruebas de composición): en ese caso no añade una parada de Tab.
    @Entry var focoFilasBrida: FocusState<String?>.Binding? = nil
    @Entry var estadoFocoInventarioBrida: EstadoFocoInventarioBrida? = nil
    @Entry var focoVisualFilasBrida: FocoVisualFilas? = nil
}

/// El `FocusState` del Inventario vive en un host pequeño, fuera del cuerpo que
/// construye la tabla de 10.000 filas. El valor se expone a los controles hijos;
/// así cambiar una flecha no invalida `VistaInventario`.
@MainActor
final class EstadoFocoInventarioBrida {
    var binding: FocusState<String?>.Binding?

    var valor: String? {
        get { binding?.wrappedValue }
        set { binding?.wrappedValue = newValue }
    }
}

struct HostFocoInventarioBrida<Contenido: View>: View {
    @FocusState private var foco: String?
    let estado: EstadoFocoInventarioBrida
    let primeraFila: String?
    let visual: FocoVisualFilas
    let contenido: Contenido

    init(estado: EstadoFocoInventarioBrida, primeraFila: String?,
         visual: FocoVisualFilas,
         @ViewBuilder contenido: () -> Contenido) {
        self.estado = estado
        self.primeraFila = primeraFila
        self.visual = visual
        self.contenido = contenido()
    }

    var body: some View {
        contenido
            .environment(\.estadoFocoInventarioBrida, estado)
            // Las tarjetas reciben el objeto observable estable. Solo cambia
            // su propiedad binding al aparecer el host; la vista raíz no lee
            // `$foco` ni se invalida con cada flecha.
            .environment(\.focoVisualFilasBrida, visual)
            .onAppear {
                visual.binding = $foco
                estado.binding = $foco
                fijarFocoDeCaptura()
            }
            .onChange(of: primeraFila) { _, _ in fijarFocoDeCaptura() }
            .onChange(of: foco) { _, nuevo in
                if let nuevo {
                    if visual.id != nuevo { visual.id = nuevo }
                } else if !ArgumentosCaptura.esCaptura, visual.id != nil {
                    visual.id = nil
                }
            }
    }

    private func fijarFocoDeCaptura() {
        guard ArgumentosCaptura.filaEnfocada() != nil, let primeraFila else { return }
        if visual.id != primeraFila { visual.id = primeraFila }
        foco = primeraFila
    }
}

extension View {
    /// Fila de una lista o rejilla navegable con el teclado.
    ///
    /// Se aplica sobre la vista que ya es enfocable (el botón de la fila o la
    /// tarjeta): el foco real sigue siendo el del control, así que Return y las
    /// acciones del sistema conservan su comportamiento. El aro propio se pinta
    /// aquí y el halo nativo se apaga con `focusEffectDisabled`.
    func filaNavegableBrida(foco: FocusState<String?>.Binding,
                            id: String,
                            activa: Bool = true,
                            abrir: @escaping () -> Void,
                            volver: @escaping () -> Void,
                            mover: @escaping (DireccionNavegacionFilas) -> Bool,
                            espacio: (() -> Void)? = nil,
                            enfocable: Bool = true) -> some View {
        modifier(FilaNavegableBrida(foco: foco, id: id, activa: activa, abrir: abrir,
                                    volver: volver, mover: mover, espacio: espacio,
                                    enfocable: enfocable))
    }

    /// Aro de foco de fila ya decidido: 2 pt, rectangular, del acento del tema
    /// (DESIGN.md, «Foco visible»). Para vistas que no son una lista grande: quien
    /// lo llama debe recalcularse cuando cambie `enfocado`.
    func anilloFocoFilaBrida(_ enfocado: Bool) -> some View {
        overlay {
            if enfocado {
                ContornoFocoFilaBrida()
            }
        }
    }

    /// Aro de foco de una fila de lista: la subvista lee `FocoVisualFilas`, de modo que
    /// mover el foco solo vuelve a evaluar esos aros y no la lista ni las filas. El
    /// modelo se pasa como parámetro y no por el entorno: leerlo del entorno hacía que
    /// cada flecha costara de nuevo ~16 ms.
    func anilloFocoFilaBrida(id: String, visual: FocoVisualFilas) -> some View {
        overlay { AroFocoFilaBrida(id: id, visual: visual) }
    }

    /// Mantiene `visual` al día con el `FocusState` de la lista. Es el único lector
    /// del foco: va como fondo de la lista y no pinta nada.
    func puenteFocoFilasBrida(foco: FocusState<String?>.Binding, visual: FocoVisualFilas) -> some View {
        background(PuenteFocoFilasBrida(foco: foco, visual: visual))
    }
}

extension View {
    /// Aro de una fila que lee el foco por sí misma: cada fila observa solo su propio Bool
    /// derivado del `FocusState`. Así una flecha invalida las dos filas afectadas y no el
    /// `body` de la lista (el puente en el body reevaluaba la lista).
    func anilloFocoFilaBrida(id: String, foco: FocusState<String?>.Binding) -> some View {
        overlay { AroFocoLocalFilaBrida(id: id, foco: foco) }
    }

    /// Variante que obtiene FocusState del host y entrega ese binding al
    /// movimiento; el llamador no necesita observar el valor de foco.
    func filaNavegableBrida(id: String,
                            abrir: @escaping () -> Void,
                            volver: @escaping () -> Void,
                            mover: @escaping (DireccionNavegacionFilas, FocusState<String?>.Binding) -> Bool,
                            enfocable: Bool = true) -> some View {
        modifier(FilaNavegableAmbientalBrida(id: id, abrir: abrir, volver: volver,
                                              mover: mover, enfocable: enfocable))
    }
}

/// Dibuja el aro solo si el `FocusState` apunta a esta fila; lo lee en su propio `body`.
struct AroFocoLocalFilaBrida: View {
    let id: String
    let foco: FocusState<String?>.Binding

    var body: some View {
        if foco.wrappedValue == id {
            ContornoFocoFilaBrida()
        }
    }
}

/// Fila que muestra el aro de foco. Observable: solo lo leen los aros de las filas.
@MainActor @Observable
final class FocoVisualFilas {
    @ObservationIgnored private var estados: [String: FocoVisualFilaBrida] = [:]
    private var idActual: String?
    var binding: FocusState<String?>.Binding?

    var id: String? {
        get { idActual }
        set {
            guard idActual != newValue else { return }
            if let anterior = idActual { estado(anterior).enfocada = false }
            idActual = newValue
            if let nuevo = newValue { estado(nuevo).enfocada = true }
        }
    }

    func estado(_ id: String) -> FocoVisualFilaBrida {
        if let existente = estados[id] { return existente }
        let nuevo = FocoVisualFilaBrida(enfocada: idActual == id)
        estados[id] = nuevo
        return nuevo
    }
}

@MainActor @Observable
final class FocoVisualFilaBrida {
    var enfocada: Bool

    init(enfocada: Bool = false) {
        self.enfocada = enfocada
    }
}

/// Id de la fila activa para flechas/capturas. Es mutable y deliberadamente no
/// observable: cambiarlo por cada tecla no debe invalidar la vista propietaria.
@MainActor
final class FilaActivaTecladoBrida {
    var id: String?
}

/// Borde de foco de fila: rectangular, de 2 pt, en el acento del tema.
struct ContornoFocoFilaBrida: View {
    var body: some View {
        AnilloFocoBrida(visible: true)
    }

    /// Grosor de DESIGN.md para el foco visible.
    static let grosor = AnilloFocoBrida.grosor
}

/// Dibuja el aro solo si `FocoVisualFilas` apunta a esta fila.
struct AroFocoFilaBrida: View {
    let id: String
    let visual: FocoVisualFilas

    var body: some View {
        if visual.estado(id).enfocada {
            ContornoFocoFilaBrida()
        }
    }
}

/// Único lector del `FocusState` de una lista: copia su valor al modelo visual.
private struct PuenteFocoFilasBrida: View {
    let foco: FocusState<String?>.Binding
    let visual: FocoVisualFilas

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: foco.wrappedValue) { _, nuevo in
                // Durante una captura macOS puede devolver `nil` al activar la
                // ventana justo después de pedir el foco; no apagar el aro que
                // `FocoCapturaBrida` acaba de fijar. En uso normal, nil sí lo quita.
                if let nuevo {
                    if visual.id != nuevo { visual.id = nuevo }
                } else if !ArgumentosCaptura.esCaptura, visual.id != nil {
                    visual.id = nil
                }
            }
    }
}

/// Botón de fila que recibe el foco de su lista cuando existe. Aislado (pruebas
/// de composición) no añade nada: sigue siendo la misma vista.
struct FocoBotonFilaBrida: ViewModifier {
    let foco: FocusState<String?>.Binding?
    let fila: String
    /// Solo cuenta en vistas propias sin control nativo (`enfocable`).
    var activa = true
    let abrir: () -> Void
    let volver: () -> Void
    let mover: (DireccionNavegacionFilas) -> Bool
    /// `true` en vistas propias sin control nativo (fila de Descargas).
    var enfocable = false
    /// La barra espaciadora, si hace otra cosa que abrir (marcar la fila).
    var espacio: (() -> Void)?

    func body(content: Content) -> some View {
        if let foco {
            content.filaNavegableBrida(foco: foco, id: fila, activa: activa,
                                       abrir: abrir, volver: volver, mover: mover,
                                       espacio: espacio, enfocable: enfocable)
        } else {
            content
        }
    }
}

/// Variante para tarjetas que reciben el host observable. Lee el binding dentro
/// de su propio subárbol por fila, así la asignación del host tras aparecer
/// actualiza el control sin invalidar la rejilla que contiene miles de tarjetas.
struct FocoBotonVisualFilaBrida: ViewModifier {
    let visual: FocoVisualFilas?
    let fila: String
    let abrir: () -> Void
    let volver: () -> Void
    let mover: (DireccionNavegacionFilas) -> Bool

    func body(content: Content) -> some View {
        if let visual, let foco = visual.binding {
            content.filaNavegableBrida(foco: foco, id: fila, abrir: abrir,
                                       volver: volver, mover: mover, enfocable: false)
        } else {
            content
        }
    }
}

private struct FilaNavegableBrida: ViewModifier {
    let foco: FocusState<String?>.Binding
    let id: String
    let activa: Bool
    let abrir: () -> Void
    let volver: () -> Void
    let mover: (DireccionNavegacionFilas) -> Bool
    let espacio: (() -> Void)?
    /// `false` cuando la vista ya es un control enfocable (un botón): no se
    /// añade una segunda parada de Tab.
    let enfocable: Bool
    @Environment(\.desplazadorFocoFilas) private var desplazadorFoco

    func body(content: Content) -> some View {
        Group {
            if enfocable {
                // Vista propia (fila o tarjeta sin control): es la única fila
                // que forma la parada de Tab de la lista.
                content.focusable(activa)
            } else {
                // Un `Button` ya es una parada nativa: no se envuelve otra.
                content
            }
        }
        .focused(foco, equals: id)
        .focusEffectDisabled()
        .alCambiarDeDato(id, poner: { desplazadorFoco?.registrarVisible($0) }, quitar: { desplazadorFoco?.retirarVisible($0) })
        // Las flechas van con `onKeyPress`: `onMoveCommand` hace lo mismo y costaba, en cada fila puesta, más que sus textos.
        .onKeyPress(keys: DireccionNavegacionFilas.flechas) { tecla in
            guard let direccion = DireccionNavegacionFilas(tecla) else { return .ignored }
            let inicioManejador = CACurrentMediaTime()
            defer { MedidorTecladoBrida.registrarDuracionManejador(inicio: inicioManejador) }
            MedidorTecladoBrida.registrarFlechaDeTeclado()
            // Experimento 1: sin animaciones implícitas durante la flecha, para que el
            // desplazamiento y el foco no arranquen transiciones por tecla.
            var transaccion = Transaction()
            transaccion.disablesAnimations = true
            withTransaction(transaccion) { _ = mover(direccion) }
            return .handled
        }
        .onKeyPress(.return) {
            abrir()
            return .handled
        }
        .onKeyPress(.escape) {
            volver()
            return .handled
        }
        .onKeyPress(.space) {
            guard let espacio else { return .ignored }
            espacio()
            return .handled
        }
    }
}

private struct FilaNavegableAmbientalBrida: ViewModifier {
    @Environment(\.estadoFocoInventarioBrida) private var estado
    let id: String
    let abrir: () -> Void
    let volver: () -> Void
    let mover: (DireccionNavegacionFilas, FocusState<String?>.Binding) -> Bool
    let enfocable: Bool

    func body(content: Content) -> some View {
        if let foco = estado?.binding {
            content.modifier(FilaNavegableBrida(
                foco: foco, id: id, activa: true, abrir: abrir, volver: volver,
                mover: { direccion in mover(direccion, foco) }, espacio: nil,
                enfocable: enfocable
            ))
        } else {
            content
        }
    }
}
