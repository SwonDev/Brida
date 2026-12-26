//
//  VistaTerminal.swift — un terminal de Brida: recibe teclado, ratón y tamaño, y presta su capa Metal al motor
//

import AppKit
import Observation
import CBridaTerminal
import GestorModelosCore
import QuartzCore

/// Lo que el terminal cuenta a la pantalla que lo contiene.
@MainActor
public protocol TerminalDelegado: AnyObject {
    func terminal(_ vista: VistaTerminal, titulo: String)
    /// Qué dice el programa que está haciendo; nada si no lo dice o ya acabó. `novedad`: ha cambiado de estado ahora. Es lo que
    /// merece un aviso; sin ella solo cambia el detalle, o es lo que ya decía una sesión a la que se vuelve.
    func terminal(_ vista: VistaTerminal, estado: EstadoPrograma?, novedad: Bool)
    func terminalLista(_ vista: VistaTerminal)
    func terminal(_ vista: VistaTerminal, terminoCon codigo: Int32)
    /// El terminal ya no enseña la sesión, y su programa sigue. Ha pasado `motivo`.
    func terminalCortada(_ vista: VistaTerminal, por motivo: CorteTerminal)
    /// Un programa quiere cambiar el portapapeles. La persona no ha pedido nada: preguntar antes de `NSPasteboard`.
    func terminal(_ vista: VistaTerminal, programaQuiereCopiar texto: String)
    /// La persona pulsó un enlace que no es de una web.
    func terminal(_ vista: VistaTerminal, noAbre destino: String)
}

/// Por qué un terminal deja de enseñar una sesión que sigue en marcha.
public enum CorteTerminal: String, Sendable {
    /// Se perdió la conexión, o el motor falló. Se puede volver a abrir.
    case conexion = ""
    /// Se ha abierto en otra ventana o en otra Brida: solo la enseña la última.
    case abiertaEnOtro = "abierta-en-otro"
    /// La dejó abierta otra versión de Brida con la que esta no se entiende. Acabará cuando acabe su programa, o al terminarla.
    case otraVersion = "otra-version"
    /// La sesión no reconoce a esta Brida: va firmada de otra forma que la que la abrió.
    case ajena
}

/// Llega desde cualquier hilo, así que no puede ser un cierre de la vista: heredaría su aislamiento y Swift pararía la app.
private func despertarTerminal(_ contexto: UnsafeMutableRawPointer?) {
    let direccion = UInt(bitPattern: contexto)
    DispatchQueue.main.async { VistaTerminal.despertar(direccion) }
}

/// Siempre en el hilo principal, durante una llamada de la vista al motor: la vista lo atiende cuando esa llamada vuelve.
private func contarTerminal(_ contexto: UnsafeMutableRawPointer?, _ tipo: Int32, _ texto: UnsafePointer<UInt8>?, _ largo: Int) {
    let cadena = texto.map { String(decoding: UnsafeBufferPointer(start: $0, count: largo), as: UTF8.self) } ?? ""
    let direccion = UInt(bitPattern: contexto)
    MainActor.assumeIsolated { VistaTerminal.contar(direccion, tipo, cadena) }
}

/// Los nombres de las órdenes del menú contextual, en el idioma de la app.
public struct TextosTerminal: Sendable {
    let copiar: String
    let pegar: String
    let seleccionarTodo: String

    public init(copiar: String, pegar: String, seleccionarTodo: String) {
        self.copiar = copiar
        self.pegar = pegar
        self.seleccionarTodo = seleccionarTodo
    }
}

/// Lo que vaya encima, como la barra de buscar, se pone a su lado y no dentro: los hijos que VoiceOver encuentra en esta vista son los
/// de la pantalla del terminal, y una subvista se vería sin que nadie pudiera leerla.
public final class VistaTerminal: NSView {
    public enum Fallo: Error {
        case sinSesion
    }

    public weak var delegado: (any TerminalDelegado)?
    /// Los fotogramas dibujados y lo que tardaron, para medir.
    public var medidas: BridaTerminalMedidas { motor.map { biblioteca.medidas($0, false) } ?? BridaTerminalMedidas() }
    /// Cuánto agranda la persona la letra; 1, su tamaño normal. Crece todo lo que dibuja el terminal, no solo el texto.
    public var letra: CGFloat { didSet { if letra != oldValue { medir() } } }
    /// Cómo se ve Brida con una apariencia de macOS.
    private let aspecto: (NSAppearance) -> AspectoMotor
    /// La persona quiere buscar (⌘F con el teclado aquí). Quien enseña el terminal pone el campo y llama a `buscar(_:paso:)`.
    public var pideBuscar: (() -> Void)?
    /// Se llama en lugar de escribir en el portapapeles. Es para las pruebas, que no tocan el de la persona.
    public var alCopiar: ((String) -> Void)?
    public private(set) var entradaSegura = false
    /// Lo último que ha dicho el programa que está haciendo.
    public private(set) var estado: EstadoPrograma?

    private let biblioteca: Biblioteca
    private let textos: TextosTerminal
    private let capa = CAMetalLayer()
    private var motor: OpaquePointer?
    private var enlace: CADisplayLink?
    private var reloj: Timer?
    private var textoMarcado = ""
    private var seleccionMarcada = NSRange(location: 0, length: 0)
    private var eventoPasado: NSEvent?
    private var secreto = false
    private var pedido = false
    /// Cuántas llamadas al motor hay a medias, y lo que ha contado durante ellas.
    private var llamadas = 0
    private var porAtender: [(tipo: Int32, texto: String)] = []
    private var vecesAspecto = 0
    private var atendiendo = false

    // MARK: Abrir y cerrar

    public convenience init(sesion: SesionTerminal, piezas: PiezasTerminal, historial: Int, idioma: String, textos: TextosTerminal,
                            aspecto: @escaping (NSAppearance) -> AspectoMotor, marco: NSRect, escala: CGFloat, letra: CGFloat = 1) throws {
        try self.init(sesion: sesion, biblioteca: Biblioteca.cargar(piezas.biblioteca), historial: historial, idioma: idioma,
                      textos: textos, aspecto: aspecto, marco: marco, escala: escala, letra: letra)
    }

    init(sesion: SesionTerminal, biblioteca: Biblioteca, historial: Int, idioma: String, textos: TextosTerminal,
         aspecto: @escaping (NSAppearance) -> AspectoMotor, marco: NSRect, escala: CGFloat, letra: CGFloat = 1) throws {
        self.letra = letra
        self.aspecto = aspecto
        self.textos = textos
        self.biblioteca = biblioteca
        super.init(frame: marco)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        capa.contentsScale = escala
        let contexto = Unmanaged.passUnretained(self).toOpaque()
        let app = BridaTerminalApp(contexto: contexto, despertar: despertarTerminal, suceso: contarTerminal)
        let medida = BridaTerminalMedida(ancho: marco.width, alto: marco.height, escala: escala, letra: letra, historial: historial)
        biblioteca.idioma(idioma)
        let primero = try aspecto(effectiveAppearance).json
        motor = biblioteca.abrir(Unmanaged.passUnretained(capa).toOpaque(), sesion.socket.path, medida, primero, app)
        guard let motor else { throw Fallo.sinSesion }
        Self.vivas.insert(UInt(bitPattern: contexto))
        biblioteca.accesibilidad(motor, contexto)
        registerForDraggedTypes([.fileURL])
        ponerAspecto()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("se crea con una sesión") }

    /// Alguno de los terminales abiertos tiene un programa con algo a medias.
    public static var algunoAMedias: Bool {
        vivas.contains { direccion in
            UnsafeRawPointer(bitPattern: direccion).map {
                Unmanaged<VistaTerminal>.fromOpaque($0).takeUnretainedValue().estado?.aMedias == true
            } ?? false
        }
    }

    /// Las vistas abiertas. Un aviso que llegue después de cerrar no encuentra la suya y no hace nada.
    private static var vivas: Set<UInt> = []

    fileprivate static func despertar(_ direccion: UInt) {
        guard vivas.contains(direccion), let puntero = UnsafeRawPointer(bitPattern: direccion) else { return }
        Unmanaged<VistaTerminal>.fromOpaque(puntero).takeUnretainedValue().pedirFotograma()
    }

    fileprivate static func contar(_ direccion: UInt, _ tipo: Int32, _ texto: String) {
        guard vivas.contains(direccion), let puntero = UnsafeRawPointer(bitPattern: direccion) else { return }
        Unmanaged<VistaTerminal>.fromOpaque(puntero).takeUnretainedValue().porAtender.append((tipo, texto))
    }

    public func ponerMedidasACero() { motor.map { _ = biblioteca.medidas($0, true) } }

    /// Suelta el panel. El programa sigue en su sesión.
    public func cerrar() {
        guard let motor else { return }
        self.motor = nil
        porAtender = []
        estado = nil
        Self.vivas.remove(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
        enlace?.invalidate()
        reloj?.invalidate()
        ponerEntradaSegura(false)
        NotificationCenter.default.removeObserver(self)
        biblioteca.cerrar(motor)
    }

    /// Termina el programa.
    public func terminarPrograma() {
        motor.map { biblioteca.terminar($0) }
    }

    // MARK: Dibujar

    public override func makeBackingLayer() -> CALayer { capa }
    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { true }

    private var seVe: Bool { window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor }

    /// Pide un fotograma: en el próximo refresco si se ve; si está tapada o minimizada, donde macOS no da refrescos, con un reloj.
    /// Ahí no se dibuja, pero el programa espera que alguien le conteste.
    private func pedirFotograma() {
        guard !pedido else { return }
        pedido = true
        // Tapada, si ya hay un reloj que vence antes, se queda: es que falta salida por leer.
        if !seVe, let reloj, reloj.fireDate.timeIntervalSinceNow < 0.1 { return }
        reloj?.invalidate()
        reloj = nil
        if seVe { enlace?.isPaused = false } else { programar(0.1) }
    }

    private func programar(_ segundos: TimeInterval) {
        let reloj = Timer(timeInterval: segundos, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.vence() }
        }
        RunLoop.main.add(reloj, forMode: .common)
        self.reloj = reloj
    }

    private func vence() {
        reloj = nil
        pedido = true
        if seVe { enlace?.isPaused = false } else { dibujar() }
    }

    @objc private func refresco(_: CADisplayLink) { dibujar() }

    private func dibujar() {
        guard pedido, let motor else {
            enlace?.isPaused = true
            return
        }
        pedido = false
        let espera = llamar { biblioteca.fotograma(motor) }
        // Atender lo que ha contado puede haber cerrado el terminal.
        guard self.motor != nil else { return }
        if espera == BRIDA_TERMINAL_ROTO {
            // El motor ha fallado por dentro y ya no dibuja. El programa sigue en su sesión: se puede volver a abrir.
            cerrar()
            delegado?.terminalCortada(self, por: .conexion)
            return
        }
        if espera == 0 { pedirFotograma() }
        guard !pedido else { return }
        // Sin nada que dibujar no hay refrescos: el terminal quieto no gasta.
        enlace?.isPaused = true
        if espera > 0 { programar(max(0.001, espera / 1000)) }
    }

    private func conMotor(_ hacer: (OpaquePointer) -> Void) {
        guard let motor else { return }
        llamar { hacer(motor) }
        if self.motor != nil { pedirFotograma() }
    }

    /// Llama al motor y, cuando ha vuelto, atiende lo que contó. Hacerlo antes sería entrar en él otra vez a mitad de una llamada:
    /// un menú abre otro bucle de sucesos, y quien cierra el terminal al acabar el programa liberaría la memoria que está usando.
    private func llamar<R>(_ hacer: () -> R) -> R {
        llamadas += 1
        let devuelto = hacer()
        llamadas -= 1
        // Atender uno puede volver a llamar al motor: los siguientes esperan su turno, en orden.
        guard llamadas == 0, !atendiendo else { return devuelto }
        atendiendo = true
        while !porAtender.isEmpty {
            let suceso = porAtender.removeFirst()
            atender(suceso.tipo, suceso.texto)
        }
        atendiendo = false
        return devuelto
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        enlace?.invalidate()
        enlace = nil
        NotificationCenter.default.removeObserver(self)
        guard let window else {
            motor.map { biblioteca.visible($0, false) }
            ponerEntradaSegura(false)
            return
        }
        let enlace = displayLink(target: self, selector: #selector(refresco))
        enlace.add(to: .main, forMode: .common)
        self.enlace = enlace
        window.acceptsMouseMovedEvents = true
        let centro = NotificationCenter.default
        for nombre in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            centro.addObserver(self, selector: #selector(cambiaFoco), name: nombre, object: window)
        }
        centro.addObserver(self, selector: #selector(cambiaVisible), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        medir()
        cambiaVisible()
        cambiaFoco()
    }

    public override func setFrameSize(_ tamano: NSSize) {
        super.setFrameSize(tamano)
        medir()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        medir()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        medir()
    }

    private func medir() {
        let escala = window?.backingScaleFactor ?? capa.contentsScale
        capa.contentsScale = escala
        conMotor { biblioteca.medir($0, bounds.width, bounds.height, escala, letra, inLiveResize || fingeArrastre) }
    }

    /// Mide como si la persona arrastrara el borde, para probarlo sin ella: el fotograma sale entonces con la ventana, no aparte.
    public var fingeArrastre = false { didSet { medir() } }

    // MARK: Apariencia, foco y contraseñas

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        ponerAspecto()
    }

    /// Le da al motor el aspecto de ahora, y otra vez en cuanto cambie algo de lo que depende, como el tema que elige la persona.
    private func ponerAspecto() {
        vecesAspecto += 1
        let esta = vecesAspecto
        do {
            let ahora = withObservationTracking { aspecto(effectiveAppearance) } onChange: { [weak self] in
                // Avisa justo antes de cambiar: el valor nuevo se lee después.
                // Solo cuenta la última espera: cada cambio de claro a oscuro deja otra detrás.
                Task { @MainActor in if let self, self.vecesAspecto == esta { self.ponerAspecto() } }
            }
            let json = try ahora.json
            conMotor {
                biblioteca.apariencia($0, ahora.reducirMovimiento, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
                _ = biblioteca.aspecto($0, json)
            }
        } catch {
            assertionFailure("un aspecto son números y dos rutas: se codifica siempre (\(error))")
        }
    }

    public override var acceptsFirstResponder: Bool { true }

    private var conFoco: Bool { window?.isKeyWindow == true && window?.firstResponder === self }
    /// Dibuja como si tuviera el foco, para medir sin quitárselo a nadie. La entrada segura sigue pidiendo el de verdad.
    public var fingeFoco = false { didSet { cambiaFoco() } }

    public override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.cambiaFoco() }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.cambiaFoco() }
        return true
    }

    @objc private func cambiaFoco() {
        conMotor { biblioteca.foco($0, conFoco || fingeFoco) }
        ponerEntradaSegura(secreto && conFoco)
    }

    /// También cuando se oculta algo que la contiene, como una pestaña.
    public override func viewDidHide() {
        super.viewDidHide()
        cambiaVisible()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        cambiaVisible()
    }

    @objc private func cambiaVisible() {
        conMotor { biblioteca.visible($0, seVe) }
        // Lo que esperaba un reloj de fondo pasa al refresco de la pantalla.
        if seVe {
            reloj?.invalidate()
            reloj = nil
            enlace?.isPaused = false
        } else if pedido {
            programar(0.1)
        }
    }

    /// Mientras un programa lee una contraseña, ninguna otra app puede leer el teclado. Se suelta siempre al perder el foco:
    /// si no, deja sin atajos a todo el Mac.
    private func ponerEntradaSegura(_ si: Bool) {
        guard si != entradaSegura else { return }
        entradaSegura = si
        Self.entradaSeguraDelSistema(si)
    }

    /// Es de Carbon, que AppKit ya tiene cargado. Enlazarlo haría más lento cada arranque de Brida, se abra o no un terminal.
    private static func entradaSeguraDelSistema(_ si: Bool) {
        typealias Funcion = @convention(c) () -> OSStatus
        let sistema = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let simbolo = dlsym(sistema, si ? "EnableSecureEventInput" : "DisableSecureEventInput") else { return }
        _ = unsafeBitCast(simbolo, to: Funcion.self)()
    }

    // MARK: Lo que pide el motor

    private func atender(_ tipo: Int32, _ texto: String) {
        switch Int(tipo) {
        case Int(BRIDA_SUCESO_TITULO): delegado?.terminal(self, titulo: texto)
        case BRIDA_SUCESO_ESTADO:
            let leido = EstadoPrograma.leer(texto)
            estado = leido?.estado
            delegado?.terminal(self, estado: estado, novedad: leido?.novedad ?? false)
        case BRIDA_SUCESO_CAMPANA: NSSound.beep()
        case BRIDA_SUCESO_COPIAR: copiarAlPortapapeles(texto)
        case BRIDA_SUCESO_PROGRAMA_COPIA: delegado?.terminal(self, programaQuiereCopiar: texto)
        case BRIDA_SUCESO_ABRIR: abrir(texto)
        case BRIDA_SUCESO_MENU: ensenarMenu(texto)
        case BRIDA_SUCESO_PEDIR_PEGAR: paste(nil)
        case BRIDA_SUCESO_FIN:
            estado = nil
            delegado?.terminal(self, terminoCon: Int32(texto) ?? -1)
        case BRIDA_SUCESO_CORTADA:
            estado = nil
            delegado?.terminalCortada(self, por: CorteTerminal(rawValue: texto) ?? .conexion)
        case BRIDA_SUCESO_SECRETO:
            secreto = texto == "1"
            ponerEntradaSegura(secreto && conFoco)
        case BRIDA_SUCESO_LISTA:
            medir()
            delegado?.terminalLista(self)
        default: break
        }
    }

    public func copiarAlPortapapeles(_ texto: String) {
        if let alCopiar { return alCopiar(texto) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
    }

    /// Solo webs. Un `file:` o el esquema de otra app, escritos por la salida de un programa, podrían abrir cualquier cosa.
    private func abrir(_ destino: String) {
        guard let url = URL(string: destino), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
            delegado?.terminal(self, noAbre: destino)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func ensenarMenu(_ texto: String) {
        let partes = texto.split(separator: " ").compactMap { Double($0) }
        guard partes.count == 3 else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (titulo, accion, activo) in [(textos.copiar, #selector(copy(_:)), partes[2] == 1), (textos.pegar, #selector(paste(_:)), true),
                                         (textos.seleccionarTodo, #selector(selectAll(_:)), true)] {
            let fila = menu.addItem(withTitle: titulo, action: accion, keyEquivalent: "")
            fila.target = self
            fila.isEnabled = activo
        }
        menu.popUp(positioning: nil, at: NSPoint(x: partes[0], y: partes[1]), in: self)
    }

    // MARK: Teclado

    private static func mods(_ evento: NSEvent) -> UInt32 {
        let marcas = evento.modifierFlags
        var mods: UInt32 = 0
        if marcas.contains(.shift) { mods |= UInt32(BRIDA_MOD_MAYUSCULAS) }
        if marcas.contains(.control) { mods |= UInt32(BRIDA_MOD_CONTROL) }
        if marcas.contains(.option) { mods |= UInt32(BRIDA_MOD_OPCION) }
        if marcas.contains(.command) { mods |= UInt32(BRIDA_MOD_COMANDO) }
        if marcas.contains(.option), marcas.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= UInt32(BRIDA_MOD_OPCION_DERECHA) }
        return mods
    }

    private func tecla(_ evento: NSEvent, baja: Bool) -> Bool {
        var tomada = false
        conMotor {
            tomada = biblioteca.tecla($0, evento.keyCode, evento.charactersIgnoringModifiers ?? "",
                                      evento.characters(byApplyingModifiers: []) ?? "", Self.mods(evento), baja, evento.isARepeat)
        }
        return tomada
    }

    public override func performKeyEquivalent(with evento: NSEvent) -> Bool {
        if conFoco, evento.type == .keyDown, let pideBuscar, evento.charactersIgnoringModifiers == "f",
           evento.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            pideBuscar()
            return true
        }
        // Los atajos con ⌘ son de los menús de Brida; con ⌃, del programa.
        guard conFoco, evento.type == .keyDown, evento.modifierFlags.contains(.control),
              !evento.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: evento) }
        if tecla(evento, baja: true) { return true }
        eventoPasado = evento
        return false
    }

    public override func keyDown(with evento: NSEvent) {
        let yaVista = eventoPasado.map { $0.timestamp == evento.timestamp && $0.keyCode == evento.keyCode } ?? false
        eventoPasado = nil
        // Mientras se compone (acento, pinyin) las teclas son del método de entrada: Intro elige, no envía.
        if textoMarcado.isEmpty, !yaVista, tecla(evento, baja: true) { return }
        interpretKeyEvents([evento])
    }

    public override func keyUp(with evento: NSEvent) { _ = tecla(evento, baja: false) }

    // MARK: Ratón

    private func raton(_ que: Int32, _ evento: NSEvent, boton: Int32 = 0) {
        let punto = convert(evento.locationInWindow, from: nil)
        let pulsaciones = que == BRIDA_RATON_PULSA ? UInt32(max(1, evento.clickCount)) : 0
        conMotor {
            biblioteca.raton($0, que, punto.x, punto.y, boton, pulsaciones, Self.mods(evento))
            switch biblioteca.puntero($0) {
            case 1: NSCursor.iBeam.set()
            case 2: NSCursor.pointingHand.set()
            default: NSCursor.arrow.set()
            }
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self))
    }

    public override func mouseDown(with evento: NSEvent) {
        window?.makeFirstResponder(self)
        raton(Int32(BRIDA_RATON_PULSA), evento)
    }

    public override func mouseUp(with evento: NSEvent) { raton(Int32(BRIDA_RATON_SUELTA), evento) }
    public override func mouseDragged(with evento: NSEvent) { raton(Int32(BRIDA_RATON_MUEVE), evento) }
    public override func mouseMoved(with evento: NSEvent) { raton(Int32(BRIDA_RATON_MUEVE), evento) }
    public override func mouseExited(with evento: NSEvent) { raton(Int32(BRIDA_RATON_SALE), evento) }
    public override func rightMouseDown(with evento: NSEvent) { raton(Int32(BRIDA_RATON_PULSA), evento, boton: 1) }
    public override func rightMouseUp(with evento: NSEvent) { raton(Int32(BRIDA_RATON_SUELTA), evento, boton: 1) }
    public override func otherMouseDown(with evento: NSEvent) { raton(Int32(BRIDA_RATON_PULSA), evento, boton: 2) }
    public override func otherMouseUp(with evento: NSEvent) { raton(Int32(BRIDA_RATON_SUELTA), evento, boton: 2) }

    public override func scrollWheel(with evento: NSEvent) {
        func fase(_ fase: NSEvent.Phase) -> Int32 {
            if fase.contains(.began) || fase.contains(.mayBegin) { return 1 }
            if fase.contains(.changed) || fase.contains(.stationary) { return 2 }
            if fase.contains(.ended) { return 3 }
            return fase.contains(.cancelled) ? 4 : 0
        }
        let punto = convert(evento.locationInWindow, from: nil)
        let paso = evento.hasPreciseScrollingDeltas ? 1.0 : 40.0
        conMotor {
            biblioteca.rueda($0, punto.x, punto.y, -evento.scrollingDeltaX * paso, -evento.scrollingDeltaY * paso,
                             evento.hasPreciseScrollingDeltas, fase(evento.phase), fase(evento.momentumPhase), Self.mods(evento))
        }
    }

    // MARK: Edición

    @objc public func copy(_: Any?) { conMotor { _ = biblioteca.copiar($0) } }
    public override func selectAll(_: Any?) { conMotor { biblioteca.seleccionarTodo($0) } }
    @objc public func limpiar(_: Any?) { conMotor { biblioteca.limpiar($0) } }

    @objc public func paste(_: Any?) { pegar(de: .general) }

    /// Archivos, texto o una imagen, en ese orden: quien copia un archivo en el Finder copia también su nombre y su icono.
    @discardableResult
    func pegar(de portapapeles: NSPasteboard) -> Bool {
        switch Self.archivos(en: portapapeles) {
        case let .rutas(rutas):
            pegar(rutas)
        case .rechazados:
            // Su nombre está también como texto: pegarlo sería colar lo que se acaba de rechazar.
            NSSound.beep()
            return false
        case .ninguno:
            if let texto = portapapeles.string(forType: .string) {
                pegar(texto)
            } else if let imagen = Self.imagen(en: portapapeles) {
                return pegar(imagen, tipo: "image/png")
            } else {
                return false
            }
        }
        return true
    }

    enum Archivos: Equatable {
        case ninguno, rechazados
        case rutas(String)
    }

    /// Las rutas de los archivos, como las escribe un terminal de macOS: cada carácter especial con su barra. Se rechazan todos si algún
    /// nombre lleva un salto de línea u otro carácter de control: el intérprete lo tomaría por una orden.
    static func archivos(en portapapeles: NSPasteboard) -> Archivos {
        let archivos = portapapeles.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !archivos.isEmpty else { return .ninguno }
        let rutas = archivos.map { $0.standardizedFileURL.path(percentEncoded: false) }
        guard rutas.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { return .rechazados }
        return .rutas(rutas.map(protegida).joined(separator: " "))
    }

    /// De código en código, no de letra en letra: un `;` seguido de un acento es una sola letra para Swift y sigue siendo un `;` para el
    /// intérprete.
    private static func protegida(_ ruta: String) -> String {
        let especiales = Set(#" \'"()[]{}&;<>|?*!$`#~^="#.unicodeScalars)
        var protegida = String.UnicodeScalarView()
        for codigo in ruta.unicodeScalars {
            if especiales.contains(codigo) { protegida.append("\\") }
            protegida.append(codigo)
        }
        return String(protegida)
    }

    /// La imagen, en PNG, que es lo que entiende OMP.
    private static func imagen(en portapapeles: NSPasteboard) -> Data? {
        if let png = portapapeles.data(forType: .png) { return png }
        guard let tiff = portapapeles.data(forType: .tiff), let mapa = NSBitmapImageRep(data: tiff) else { return nil }
        return mapa.representation(using: .png, properties: [:])
    }

    /// Pega algo que no es texto. Devuelve si el programa lo entiende; si no, no le llega nada y suena el aviso de macOS.
    @discardableResult
    public func pegar(_ datos: Data, tipo: String) -> Bool {
        var entendido = false
        conMotor { motor in
            entendido = datos.withUnsafeBytes { bytes in
                guard let inicio = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
                return biblioteca.pegarComo(motor, tipo, inicio, bytes.count)
            }
        }
        if !entendido { NSSound.beep() }
        return entendido
    }

    // MARK: Buscar

    /// Cuál se está mirando, contando desde 1, y cuántos hay.
    public struct Hallados: Sendable, Equatable {
        public let actual: Int
        public let total: Int

        public static let ninguno = Hallados(actual: 0, total: 0)
    }

    /// Busca en todo lo que hay, sin distinguir mayúsculas, y lleva a uno. Con un texto nuevo, al más reciente; con el mismo, a otro:
    /// `paso` negativo va hacia lo más antiguo. Vacío, quita las marcas.
    public func buscar(_ texto: String, paso: Int = 0) -> Hallados {
        var hallados = BridaTerminalHallados()
        conMotor { hallados = biblioteca.buscar($0, texto, Int32(clamping: paso)) }
        return Hallados(actual: Int(hallados.actual), total: Int(hallados.total))
    }

    // MARK: Soltar archivos

    public override func draggingEntered(_ arrastre: any NSDraggingInfo) -> NSDragOperation {
        if case .rutas = Self.archivos(en: arrastre.draggingPasteboard) { .copy } else { [] }
    }

    /// Escribe sus rutas donde está el cursor y le da el teclado: lo normal es seguir escribiendo.
    public override func performDragOperation(_ arrastre: any NSDraggingInfo) -> Bool {
        guard case let .rutas(rutas) = Self.archivos(en: arrastre.draggingPasteboard) else { return false }
        pegar(rutas + " ")
        window?.makeFirstResponder(self)
        return true
    }

    /// Las líneas llegan juntas: el programa las recibe como un pegado, no como si se hubiera pulsado Intro en cada una.
    public func pegar(_ texto: String) { conMotor { biblioteca.pegar($0, texto) } }
}

// MARK: - Método de entrada (acentos, chino, dictado, paleta de emojis)

extension VistaTerminal: @preconcurrency NSTextInputClient {
    private static func cadena(_ valor: Any) -> String {
        (valor as? NSAttributedString)?.string ?? (valor as? String) ?? ""
    }

    public func insertText(_ valor: Any, replacementRange: NSRange) {
        textoMarcado = ""
        conMotor { motor in
            biblioteca.marcado(motor, "", 0, 0)
            biblioteca.texto(motor, Self.cadena(valor))
        }
    }

    public func setMarkedText(_ valor: Any, selectedRange: NSRange, replacementRange: NSRange) {
        textoMarcado = Self.cadena(valor)
        seleccionMarcada = selectedRange
        let unidades = textoMarcado.utf16
        func bytes(_ hasta: Int) -> Int {
            let fin = unidades.index(unidades.startIndex, offsetBy: min(max(0, hasta), unidades.count))
            return textoMarcado[..<fin].utf8.count
        }
        let desde = selectedRange.location == NSNotFound ? unidades.count : selectedRange.location
        conMotor { biblioteca.marcado($0, textoMarcado, bytes(desde), bytes(desde + selectedRange.length)) }
    }

    public func unmarkText() {
        guard !textoMarcado.isEmpty else { return }
        insertText(textoMarcado, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    public func hasMarkedText() -> Bool { !textoMarcado.isEmpty }
    public func markedRange() -> NSRange {
        textoMarcado.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: textoMarcado.utf16.count)
    }

    public func selectedRange() -> NSRange { textoMarcado.isEmpty ? NSRange(location: 0, length: 0) : seleccionMarcada }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func attributedSubstring(forProposedRange: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    public func characterIndex(for _: NSPoint) -> Int { NSNotFound }

    public func firstRect(forCharacterRange: NSRange, actualRange: NSRangePointer?) -> NSRect {
        var caja = [Double](repeating: 0, count: 4)
        guard let motor, biblioteca.cursor(motor, &caja), let window else { return .zero }
        let local = NSRect(x: caja[0], y: caja[1], width: caja[2], height: caja[3])
        return window.convertToScreen(convert(local, to: nil))
    }

    /// Las teclas de edición que el motor no tomó ya las tradujo AppKit: en un terminal no hay más que hacer con ellas.
    public override func doCommand(by _: Selector) {}
}
