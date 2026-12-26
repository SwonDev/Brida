//
//  VentanaTrabajo.swift — Chat, Galería, Comparador y Estudio en ventana propia
//
//  Cada ventana es una escena `WindowGroup(for: IdVentanaTrabajo)` con el mismo
//  entorno que la ventana principal. Cada chat tiene su propio almacén (`AlmacenChatVLM.paraVentana`),
//  así que escribir en una no altera las demás; el estado global (bandeja del comparador) sigue
//  siendo uno solo. La lista de ventanas abiertas vive en `RestauracionBrida` y se restaura al abrir la app.
//

import AppKit
import GestorModelosCore
import SwiftUI

enum VentanaTrabajoScene {
    static let id = "trabajo"
}

struct VentanaTrabajo: View {
    let id: IdVentanaTrabajo
    @Environment(EstadoSecciones.self) private var estado
    /// Foco del filtro de la Galería: se pide cuando la ventana ya es clave.
    @State private var buscarGaleria = false

    var body: some View {
        contenido
            .navigationTitle(titulo)
            .onAppear {
                RestauracionBrida.compartida.registrarTrabajo(id)
                if id.superficie == .galeria {
                    buscarGaleria = true
                }
            }
            .onDisappear { RestauracionBrida.compartida.cerrarTrabajo(id) }
            .safeAreaInset(edge: .top) {
                if let aviso = RestauracionBrida.compartida.avisoTopeTrabajo {
                    AvisoTopeVentanasTrabajo(texto: aviso)
                }
            }
            .background(ActivarVentanaTrabajo(foco: focoInicial, id: id))
    }

    /// Las ventanas de Chat y de Trabajar se numeran para distinguirlas en el menú Ventana y en su barra.
    private var titulo: String {
        guard [.chat, .trabajar].contains(id.superficie) else { return id.titulo }
        let iguales = RestauracionBrida.compartida.trabajoAbierto.filter { $0.superficie == id.superficie }
        let numero = "\((iguales.firstIndex(of: id) ?? iguales.count) + 1)"
        return id.superficie == .chat ? TextosZona02c.t("ventana-trabajo.chat-titulo", numero) : "\(id.titulo) \(numero)"
    }

    /// Campo que recibe el foco al abrir la ventana: el compositor del chat o el filtro de la Galería.
    private var focoInicial: FocoInicialVentana {
        switch id.superficie {
        case .chat: return .compositor
        case .galeria: return .busquedaGaleria
        case .comparador, .estudio, .trabajar: return .ninguno
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch id.superficie {
        case .chat:
            VentanaChatTrabajo(id: id)
        case .galeria:
            VistaGaleria(estado: estado, sesionVentana: true, focoBusqueda: $buscarGaleria).recibeSoltarBrida(.galeria)
        case .comparador:
            VistaComparadorVentana()
        case .estudio:
            SeccionEstudio().recibeSoltarBrida(.estudio)
        case .trabajar:
            if let almacen = AlmacenTrabajar.compartido {
                MarcoSeccion(titulo: id.titulo) { EmptyView() } contenido: { VentanaSoloTrabajar(almacen: almacen) }
                    .modifier(EscenaTrabajar(almacen: almacen, aparte: true))
            }
        }
    }
}

/// Hace clave la ventana recién abierta por una orden del usuario y lleva el foco de teclado a su
/// campo principal. Cada ventana reintenta sobre su propio NSWindow hasta que el campo existe.
enum FocoInicialVentana { case ninguno, compositor, busquedaGaleria }

struct ActivarVentanaTrabajo: NSViewRepresentable {
    let foco: FocoInicialVentana
    /// Identidad sin traducir de la ventana: la reconoce como Chat sin mirar el título.
    let id: IdVentanaTrabajo

    func makeNSView(context: Context) -> VistaClaveVentana {
        VistaClaveVentana(foco: foco, id: id)
    }

    func updateNSView(_ nsView: VistaClaveVentana, context: Context) {}
}


final class VistaClaveVentana: NSView {
    private let foco: FocoInicialVentana
    /// Superficie e instancia de la ventana, sin traducir: identifica los chats al colocarlos.
    private let id: IdVentanaTrabajo
    private var intentos = 0
    /// Tras perder la clave (el usuario activa otra ventana) no se reintenta ni se vuelve a activar.
    private var cancelado = false
    /// El foco inicial ya se entregó: un clic posterior del usuario nunca lo vuelve a mover.
    private var hecho = false
    /// Lo leen `deinit` y las notificaciones (no aisladas): solo se escriben en el hilo principal.
    nonisolated(unsafe) private var observadores: [NSObjectProtocol] = []

    init(foco: FocoInicialVentana, id: IdVentanaTrabajo) {
        self.foco = foco
        self.id = id
        super.init(frame: .zero)
    }

    deinit {
        observadores.forEach { NotificationCenter.default.removeObserver($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no se usa desde un guion") }

    /// Esta vista solo observa la ventana; no debe quedar entre un clic y el
    /// control que la persona eligió.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let ventana = window, observadores.isEmpty else { return }
        observadores = [
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: ventana, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                // La cola del aviso es .main: se declara para no cruzar aislamiento.
                MainActor.assumeIsolated { self.reintentar() }
            },
            NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: ventana, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                MainActor.assumeIsolated { self.cancelado = true }
            }
        ]
        // La cascada estándar solo desplaza unos puntos; dos chats del mismo
        // tamaño dejan el compositor anterior debajo de la ventana nueva.
        let chatAnterior = NSApp.windows.last {
            $0 !== ventana && $0.isVisible && Self.esVentanaDeChat($0)
        }
        if foco == .compositor, let chatAnterior,
           let pantalla = ventana.screen ?? chatAnterior.screen ?? NSScreen.screens.first {
                let visible = pantalla.visibleFrame
                let marco = ventana.frame
                let margen: CGFloat = 20
                let x = min(max(chatAnterior.frame.minX + 29, visible.minX + margen),
                            visible.maxX - marco.width - margen)
                // El compositor de un chat vive en los últimos ~90 pt de su ventana. La ventana
                // nueva se abre arriba y se acorta lo justo para que el compositor de la anterior
                // quede a la vista: un clic en él debe llegar a su ventana y hacerla clave.
                let arriba = visible.maxY - margen
                let franjaCompositor: CGFloat = 130
                let altoDisponible = arriba - chatAnterior.frame.minY - franjaCompositor
                let alto = max(520, min(marco.height, altoDisponible))
                ventana.setFrame(NSRect(x: x, y: arriba - alto, width: marco.width, height: alto),
                                 display: true)
        } else if let clave = NSApp.keyWindow, clave !== ventana {
            _ = ventana.cascadeTopLeft(from: NSPoint(x: clave.frame.minX, y: clave.frame.maxY))
        }
        // `openWindow` ya activa la ventana solicitada. No la elevamos desde una
        // vista: SwiftUI puede volver a montarla tras un cambio de estado y una
        // orden de primer plano aquí pisaría un clic legítimo en otra ventana.
        reintentar()
    }

    /// El contenido SwiftUI se maqueta después de que la ventana aparece: se reintenta cada 0,1 s,
    /// como mucho 3 s, mientras la ventana no haya perdido la clave; solo entrega el foco al campo.
    private func reintentar() {
        guard !cancelado, !hecho, foco != .ninguno, intentos < 30, let ventana = window else { return }
        intentos += 1
        if ventana.isKeyWindow, let campo = campoObjetivo(en: ventana.contentView),
           ventana.makeFirstResponder(campo) {
            // Una sola entrega: a partir de aquí manda el clic de la persona.
            hecho = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.reintentar() }
    }

    private func campoObjetivo(en vista: NSView?) -> NSView? {
        guard let vista else { return nil }
        switch foco {
        case .ninguno:
            return nil
        case .compositor:
            return Self.primera(en: vista) { $0 is NSTextView }
        case .busquedaGaleria:
            return Self.primera(en: vista) {
                ($0 as? NSTextField)?.identifier?.rawValue == "galeria-busqueda"
            }
        }
    }

    /// true si la ventana es la de un Chat, reconocido por su vista clave (superficie e
    /// instancia sin traducir), nunca por su título ni por un texto de la interfaz.
    static func esVentanaDeChat(_ ventana: NSWindow) -> Bool {
        guard let contenido = ventana.contentView else { return false }
        return primera(en: contenido) { ($0 as? VistaClaveVentana)?.id.superficie == .chat } != nil
    }

    private static func primera(en vista: NSView, _ cumple: (NSView) -> Bool) -> NSView? {
        if cumple(vista) { return vista }
        for hijo in vista.subviews {
            if let encontrada = primera(en: hijo, cumple) { return encontrada }
        }
        return nil
    }
}


/// Chat de una ventana propia. Su almacén es suyo y abre en Visión; al restaurar la sesión
/// recupera la conversación que mostraba.
@MainActor
struct VentanaChatTrabajo: View {
    let id: IdVentanaTrabajo
    /// Fábrica del almacén de la ventana. Se inyecta en las pruebas.
    var crearAlmacen: @MainActor () -> AlmacenChatVLM = { AlmacenChatVLM.paraVentana() }
    /// Sesión que vincula la conversación de la ventana. En la app, la compartida.
    var restauracion: RestauracionBrida = .compartida
    /// Contenido cuando el almacén ya existe; las pruebas inyectan uno sin entorno de app.
    var contenido: @MainActor (AlmacenChatVLM) -> AnyView = {
        AnyView(VistaAsistente(almacenChat: $0, modoInicial: .vision))
    }
    @State private var almacen: AlmacenChatVLM?

    var body: some View {
        Group {
            if let almacen {
                contenido(almacen)
            } else {
                // Contenido inicial real: un `Group` vacío no ejecuta `.task`, y sin tarea no se
                // crea el almacén de la ventana. Este paso se sustituye por el chat.
                VistaChatPreparando()
            }
        }
        .task(id: id) {
            let propio = almacen ?? crearAlmacen()
            almacen = propio
            await propio.cargar()
            if let conversacion = restauracion.conversacionChat(de: id) {
                propio.abrir(conversacion)
            }
            restauracion.vincularConversacion(propio.conversacionActivaID, de: id)
        }
        .onChange(of: almacen?.conversacionActivaID) { _, conversacion in
            restauracion.vincularConversacion(conversacion, de: id)
        }
    }
}

/// Mientras se construye el almacén de la ventana de Chat: contenido visible para que la escena
/// ejecute su tarea de arranque.
struct VistaChatPreparando: View {
    var body: some View {
        VStack(spacing: Estilo.separacion) {
            EstadoCargando(seccion: TextosZona02c.t("ventana-trabajo.cargando-chat"), forma: .lineas)
                .frame(maxWidth: 320)
            Text(TextosZona02c.t("ventana-trabajo.preparando-chat")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// El comparador de una ventana propia cabe en su pantalla: el contenido se desplaza en vez de estirar la ventana.
struct VistaComparadorVentana: View {
    var body: some View {
        ScrollView(.vertical) {
            VistaComparadorModelos()
                .padding(Estilo.espacioTarjeta)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }.barrasBrida()
    }
}

/// Abre una ventana de trabajo y la deja registrar al aparecer. Con el tope alcanzado el menú ya la deshabilita.
@MainActor
enum AperturaVentanaTrabajo {
    static func abrir(_ id: IdVentanaTrabajo, con openWindow: OpenWindowAction) {
        let restauracion = RestauracionBrida.compartida
        guard restauracion.trabajoAbierto.contains(id) || restauracion.hayHuecoTrabajo else { return }
        openWindow(id: VentanaTrabajoScene.id, value: id)
    }

    static func restaurar(con openWindow: OpenWindowAction) {
        for id in RestauracionBrida.compartida.trabajoAbierto {
            openWindow(id: VentanaTrabajoScene.id, value: id)
        }
    }
}

/// Entradas del menú Ventana: cada superficie se abre en una ventana propia.
struct ComandosVentanasTrabajo: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            ForEach(IdVentanaTrabajo.Superficie.disponibles, id: \.self) { superficie in
                Button(TextosZona02c.t("ventana-trabajo.en-ventana-nueva", superficie.titulo)) {
                    AperturaVentanaTrabajo.abrir(IdVentanaTrabajo.nueva(superficie), con: openWindow)
                }
                .disabled(!RestauracionBrida.compartida.hayHuecoTrabajo)
            }
        }
    }
}

/// Aviso de la ventana cuando ya hay ocho ventanas de trabajo: dice cómo abrir otra.
struct AvisoTopeVentanasTrabajo: View {
    let texto: String

    var body: some View {
        HStack(spacing: Estilo.separacion) {
            IconoPixel(.aviso)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            Text(texto).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
            Spacer(minLength: 0)
        }
        .margenCaja(Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .combine)
    }
}
