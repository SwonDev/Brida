//
//  FondoBrida.swift — fondo animado de la ventana, uno por estilo
//
//  Qué transmite cada dibujo está en DESIGN.md («Fondo animado») y cómo se pinta, en FondoBrida.metal.
//  Aquí se generan unos pocos fotogramas y Core Animation los funde en ping-pong: la app no tiene bucle de
//  dibujo ni un MTKView vivo, que retendría unos 190 MiB de superficies gráficas. En reposo no gasta CPU.
//  Se detiene con la ventana tapada o minimizada, la app oculta o la pantalla dormida; con Reducir
//  movimiento, Reducir transparencia o «Estático» queda un único fotograma fijo.
//

import GestorModelosCore
import AppKit
import GestorModelosCore
import Metal
import QuartzCore
import SwiftUI

/// Parámetros y colores de los dibujos del fondo.
enum ShaderBrida {
    /// `default.metallib` que SwiftPM compila con los `.metal` de `Visual`.
    static let urlBiblioteca: URL? = RecursosBrida.url("default.metallib")

    /// Color de partida y el más alejado al que llega el dibujo, en sRGB 0…1. Todos los textos y controles
    /// cumplen su contraste sobre los dos. «Seda» lleva su propio par en el tema Brida. Con «Aumentar contraste»
    /// el dibujo se queda en lo que admiten los textos de esa escala.
    static func colores(oscuro: Bool, dibujo: DibujoFondo, tema: BaseEstilo = .brida, contrasteAlto: Bool = false)
        -> (base: SIMD4<Float>, tono: SIMD4<Float>) {
        func vector(_ c: ColorTema) -> SIMD4<Float> { SIMD4(Float(c.rojo), Float(c.verde), Float(c.azul), 1) }
        let paleta = tema.ficha.paletas[oscuro: oscuro]
        let seda = ColorTema(oscuro ? 0x1C2222 : 0xECF1F1)
        if contrasteAlto {
            return (vector(PaletaAltaContraste.fondo(oscuro: oscuro)),
                    vector(PaletaAltaContraste.tono(paleta.tono, oscuro: oscuro)))
        }
        return (vector(paleta.fondo), vector(tema == .brida && dibujo == .seda ? seda : paleta.tono))
    }
}

/// Cada cuánto cambia un dibujo y cómo pasa de un fotograma a otro.
nonisolated struct RitmoFondo: Equatable {
    /// Segundos que cada fotograma está en pantalla y lo que tarda en fundirse con el siguiente.
    let paso: Double
    let fundido: Double
    let fotogramas: Int
}

extension DibujoFondo {
    nonisolated var ritmo: RitmoFondo {
        switch self {
        case .ondas, .seda, .encofrado, .grafito, .azulejos: RitmoFondo(paso: 4, fundido: 1.2, fotogramas: 6)
        // Agua, luz y viento no se paran nunca: el fundido dura todo el paso.
        case .corriente, .horizonte, .hojas, .polvo, .pliegues: RitmoFondo(paso: 3.2, fundido: 3.2, fotogramas: 8)
        case .trama, .isobatas, .altavoz: RitmoFondo(paso: 2.6, fundido: 1.6, fotogramas: 8)
        // La tinta electrónica, el tubo y el cartucho cambian a golpes.
        case .barrido: RitmoFondo(paso: 0.9, fundido: 0.5, fotogramas: 8)
        case .tramado, .pixeles: RitmoFondo(paso: 5, fundido: 0.3, fotogramas: 6)
        }
    }

    /// Lo que se amplía sin suavizar, para que los cuadros queden nítidos.
    nonisolated var porCuadros: Bool { self == .ondas || self == .tramado || self == .pixeles }

    /// Píxeles por punto. Los dibujos con línea fina van a resolución completa de punto.
    nonisolated var escala: CGFloat {
        switch self {
        case .trama, .isobatas, .altavoz, .grafito, .barrido, .azulejos, .pliegues: 1
        default: 0.5
        }
    }

    nonisolated var indice: Int32 { Int32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// Calendario del fundido: puro y comprobable. La vista lo traduce a `CAKeyframeAnimation`.
///
/// Cada fotograma se funde por encima del anterior, que sigue entero debajo hasta que queda tapado: así el
/// fundido va de un dibujo al otro sin asomar el fondo liso. Una copia del primero, arriba del todo, cierra el
/// ciclo sin salto.
nonisolated enum FondoSecuencia {
    /// 0…n-1 y vuelta (n-1)…1: el último fotograma no salta al primero.
    static func pingPong(_ cantidad: Int) -> [Int] {
        guard cantidad > 1 else { return Array(0..<max(cantidad, 0)) }
        return Array(0..<cantidad) + Array((1..<(cantidad - 1)).reversed())
    }

    /// Opacidades de la capa `indice` y el instante de cada una, de 0 a 1 dentro del ciclo. `pasos` son los
    /// fotogramas del ciclo; la capa `pasos` es la copia del primero.
    static func tramo(indice: Int, pasos: Int, paso: Double, fundido: Double) -> (valores: [Double], claves: [Double]) {
        let total = Double(pasos) * paso
        let entra = Double(indice) * paso
        if indice == 0 { return ([1, 1, 0, 0], [0, paso / total, paso / total, 1]) }
        if indice == pasos { return ([0, 0, 1], [0, (total - fundido) / total, 1]) }
        // El último tramo acaba donde el ciclo; en coma flotante la suma puede pasarse de 1.
        let sale = min(1, (entra + paso) / total)
        return ([0, 0, 1, 1, 0, 0], [0, (entra - fundido) / total, entra / total, sale, sale, 1])
    }

    /// Opacidad de la capa `indice` en el instante `t`, con las mismas rectas que la animación.
    static func opacidad(indice: Int, t: Double, pasos: Int, paso: Double, fundido: Double) -> Double {
        let (valores, claves) = tramo(indice: indice, pasos: pasos, paso: paso, fundido: fundido)
        let total = Double(pasos) * paso
        let lugar = (t / total).truncatingRemainder(dividingBy: 1)
        for i in claves.indices.dropFirst() where lugar < claves[i] {
            let ancho = claves[i] - claves[i - 1]
            guard ancho > 0 else { continue }
            return valores[i - 1] + (valores[i] - valores[i - 1]) * (lugar - claves[i - 1]) / ancho
        }
        return valores.last ?? 0
    }
}

extension EnvironmentValues {
    /// Un color liso en el lugar del dibujo: con él, una prueba encuentra el texto que se lee directamente sobre el fondo.
    @Entry var fondoMarcador: Color?
}

struct FondoBrida: View {
    /// Lo que tapa el dibujo; el resto es el escritorio, a través del cristal.
    var opacidad = 1.0
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @Environment(\.accessibilityReduceTransparency) private var reducirTransparencia
    @Environment(\.colorScheme) private var esquema
    @Environment(\.colorSchemeContrast) private var contraste
    @Environment(\.fondoMarcador) private var marcador
    @State private var ventanaVisible = true

    private var animar: Bool {
        preferencias.fondo == .animado && !reducirMovimiento && !reducirTransparencia
            && (!ArgumentosCaptura.esCaptura || ReduccionMovimientoBrida.pedida() == false)
    }

    private var pausado: Bool {
        !animar || !ventanaVisible
    }

    var body: some View {
        Group {
            if let marcador {
                marcador
            } else if preferencias.fondo == .ninguno || ShaderBrida.urlBiblioteca == nil {
                Estilo.fondo.opacity(opacidad)
            } else {
                LienzoFondo(
                    dibujo: TemaActivo.compartido.ficha.dibujo,
                    tema: TemaActivo.compartido.pintado.base,
                    oscuro: esquema == .dark,
                    opacidad: opacidad,
                    contrasteAlto: contraste == .increased || ArgumentosCaptura.esContrasteElevadoCaptura,
                    animado: animar,
                    pausado: pausado
                )
            }
        }
        .background(ObservadorOclusion(visible: $ventanaVisible))
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension DibujoFondo {
    /// Cuadros, puntos y líneas con el tamaño de una letra: leer encima cansa aunque el contraste cumpla.
    nonisolated var compiteConLaLetra: Bool {
        switch self {
        case .trama, .encofrado, .barrido, .altavoz, .tramado, .pixeles, .azulejos: true
        case .ondas, .seda, .corriente, .isobatas, .grafito, .polvo, .hojas, .horizonte, .pliegues: false
        }
    }
}

extension View {
    /// Retira el dibujo del fondo de detrás de un texto que va sin caja, con el borde difuminado, como hace la cabecera.
    /// Para lo que está quieto en el lienzo: una pregunta, una nota, unos ejemplos. Una lista lleva `planoDeLectura()`.
    /// `hastaElBorde`: una franja fija, que ya acaba en una regla y no difumina lo que tiene encima.
    func sinDibujoDetras(hastaElBorde: Bool = false) -> some View { modifier(SinDibujoDetras(vuelo: hastaElBorde ? 0 : 16)) }
}

private struct SinDibujoDetras: ViewModifier {
    let vuelo: CGFloat
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @Environment(\.colorScheme) private var esquema
    @Environment(\.dentroDeCaja) private var dentroDeCaja
    @Environment(\.sobrePlanoDeLectura) private var sobrePlano

    private var hace: Bool {
        !dentroDeCaja && !sobrePlano && preferencias?.fondo != .ninguno && TemaActivo.compartido.ficha.dibujo.compiteConLaLetra
    }

    func body(content: Content) -> some View {
        content.background {
            if hace {
                let colores = TemaActivo.compartido.colores
                let papel = Estilo.fondo.opacity((esquema == .dark ? colores.cristalOscuro : colores.cristalClaro).velo)
                // El borde es una sombra del color del papel: difumina igual que un filtro y no obliga a pintar aparte.
                RoundedRectangle(cornerRadius: vuelo / 2)
                    .fill(papel.shadow(.drop(color: papel, radius: vuelo / 2)).shadow(.drop(color: papel, radius: vuelo / 2)))
                    .padding(-vuelo / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Lo que se difumina pasa por debajo de lo que tenga al lado, no por encima.
        .zIndex(hace && vuelo > 0 ? -1 : 0)
    }
}

/// Vista del fondo: mantiene los fotogramas y deja que Core Animation haga el
/// fundido. No hay bucle de dibujo ni temporizador en la app.
private struct LienzoFondo: NSViewRepresentable {
    let dibujo: DibujoFondo
    let tema: BaseEstilo
    let oscuro: Bool
    let opacidad: Double
    let contrasteAlto: Bool
    let animado: Bool
    let pausado: Bool

    func makeNSView(context: Context) -> VistaFondoAnimado {
        VistaFondoAnimado(dispositivo: MTLCreateSystemDefaultDevice())
    }

    func updateNSView(_ vista: VistaFondoAnimado, context: Context) {
        vista.opacidad = opacidad
        vista.configurar(dibujo: dibujo, tema: tema, oscuro: oscuro, contrasteAlto: contrasteAlto,
                         animado: animado, pausado: pausado)
    }
}

/// Capas con los fotogramas del fondo. La app solo dibuja cuando cambia el
/// tamaño, el tema o la apariencia; el movimiento lo compone el sistema.
final class VistaFondoAnimado: NSView {
    private struct Configuracion: Equatable {
        var dibujo: DibujoFondo = .ondas
        var tema: BaseEstilo = .brida
        var oscuro = true
        var contrasteAlto = false
        var animado = false
        var pausado = false
    }

    private let dispositivo: MTLDevice?
    private let contenedor = CALayer()
    private var capas: [CALayer] = []
    private var imagenes: [CGImage] = []
    private var firma = ""
    private var configuracion = Configuracion()
    private var configurado = false
    private var trabajoRegeneracion: DispatchWorkItem?

    /// Una sola opacidad para todos los fotogramas, que se superponen al fundirse.
    var opacidad = 1.0 {
        didSet {
            guard opacidad != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contenedor.opacity = Float(opacidad)
            CATransaction.commit()
        }
    }

    private var escala: CGFloat { configuracion.dibujo.escala }
    private var ritmo: RitmoFondo { configuracion.dibujo.ritmo }

    init(dispositivo: MTLDevice?) {
        self.dispositivo = dispositivo
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        contenedor.masksToBounds = true
        contenedor.allowsGroupOpacity = true
        contenedor.contentsGravity = .resize
        layer?.addSublayer(contenedor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    override var isOpaque: Bool { opacidad == 1 }

    func configurar(dibujo: DibujoFondo, tema: BaseEstilo, oscuro: Bool, contrasteAlto: Bool,
                    animado: Bool, pausado: Bool) {
        let nueva = Configuracion(dibujo: dibujo, tema: tema, oscuro: oscuro, contrasteAlto: contrasteAlto,
                                  animado: animado, pausado: pausado)
        if !configurado {
            configurado = true
            configuracion = nueva
            regenerar()
            return
        }
        guard nueva != configuracion else { return }
        let cambiaFotogramas = nueva.dibujo != configuracion.dibujo
            || nueva.tema != configuracion.tema
            || nueva.oscuro != configuracion.oscuro
            || nueva.contrasteAlto != configuracion.contrasteAlto
        configuracion = nueva
        if cambiaFotogramas || imagenes.isEmpty {
            // En el mismo fotograma que las letras y las cajas: un fondo que llega tarde deja leer el estilo nuevo
            // sobre el color del anterior.
            regenerar()
        } else {
            aplicarAnimacion()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contenedor.frame = bounds
        for capa in capas { capa.frame = contenedor.bounds }
        CATransaction.commit()
        programarRegeneracion()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { detener() }
    }

    /// El redimensionado en vivo cambia el tamaño muchas veces por segundo:
    /// se espera a que se estabilice antes de volver a dibujar los fotogramas.
    private func programarRegeneracion() {
        trabajoRegeneracion?.cancel()
        let trabajo = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.regenerar() }
        }
        trabajoRegeneracion = trabajo
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: trabajo)
    }

    private func regenerar() {
        guard bounds.width >= 1, bounds.height >= 1,
              let dispositivo, let url = ShaderBrida.urlBiblioteca,
              let generador = GeneradorFotogramas(dispositivo: dispositivo, biblioteca: url) else { return }
        let ancho = max(1, Int((bounds.width * escala).rounded()))
        let alto = max(1, Int((bounds.height * escala).rounded()))
        let firmaNueva = "\(ancho)x\(alto)-\(configuracion.dibujo)-\(configuracion.tema.rawValue)-\(configuracion.oscuro)-\(configuracion.contrasteAlto)"
        if firmaNueva != firma {
            firma = firmaNueva
            let colores = ShaderBrida.colores(oscuro: configuracion.oscuro,
                                              dibujo: configuracion.dibujo,
                                              tema: configuracion.tema,
                                              contrasteAlto: configuracion.contrasteAlto)
            let fondo = CGColor(srgbRed: CGFloat(colores.base.x), green: CGFloat(colores.base.y),
                                blue: CGFloat(colores.base.z), alpha: 1)
            contenedor.backgroundColor = fondo
            imagenes = (0..<ritmo.fotogramas).compactMap { indice in
                generador.imagen(
                    ancho: ancho, alto: alto,
                    dibujo: configuracion.dibujo, oscuro: configuracion.oscuro,
                    base: colores.base, tono: colores.tono,
                    fase: Float(indice) / Float(ritmo.fotogramas - 1),
                    puntosPorPixel: Float(1 / escala)
                )
            }
            construirCapas()
        }
        aplicarAnimacion()
    }

    /// Secuencia en ping-pong (0…5…1): el último fotograma no salta al primero.
    private func construirCapas() {
        for capa in capas { capa.removeFromSuperlayer() }
        capas = []
        guard !imagenes.isEmpty else { return }
        let vuelta = FondoSecuencia.pingPong(imagenes.count)
        let secuencia = vuelta.count > 1 ? vuelta + vuelta.prefix(1) : vuelta
        for indice in secuencia {
            let capa = CALayer()
            capa.contents = imagenes[indice]
            capa.contentsGravity = .resize
            capa.contentsScale = 1
            if configuracion.dibujo.porCuadros { capa.magnificationFilter = .nearest }
            capa.frame = contenedor.bounds
            capa.opacity = 0
            capa.isOpaque = true
            contenedor.addSublayer(capa)
            capas.append(capa)
        }
    }

    private func aplicarAnimacion() {
        contenedor.speed = 1
        if !configuracion.animado || configuracion.pausado || capas.isEmpty {
            for capa in capas {
                capa.removeAnimation(forKey: "fundido")
                capa.opacity = 0
            }
            capas.first?.opacity = 1
            return
        }
        guard capas.count > 1 else { capas.first?.opacity = 1; return }
        let pasos = capas.count - 1
        let ahora = CACurrentMediaTime()
        for (indice, capa) in capas.enumerated() {
            let tramo = FondoSecuencia.tramo(indice: indice, pasos: pasos, paso: ritmo.paso,
                                             fundido: min(ritmo.fundido, ritmo.paso))
            let animacion = CAKeyframeAnimation(keyPath: "opacity")
            animacion.values = tramo.valores
            animacion.keyTimes = tramo.claves.map { NSNumber(value: $0) }
            animacion.duration = Double(pasos) * ritmo.paso
            animacion.beginTime = ahora
            animacion.repeatCount = .infinity
            animacion.isRemovedOnCompletion = false
            animacion.timingFunction = CAMediaTimingFunction(name: .linear)
            capa.add(animacion, forKey: "fundido")
        }
    }

    func detener() {
        trabajoRegeneracion?.cancel()
        trabajoRegeneracion = nil
        for capa in capas {
            capa.removeAllAnimations()
            capa.removeFromSuperlayer()
        }
        capas = []
        imagenes = []
        firma = ""
    }
}

/// Dibuja un fotograma del shader en una textura y lo devuelve como `CGImage`.
/// Solo se usa al cambiar el tamaño, el tema o la apariencia.
final class GeneradorFotogramas {
    private struct Uniformes {
        var base: SIMD4<Float>
        var tono: SIMD4<Float>
        var tamano: SIMD2<Float>
        var puntosPorPixel: Float
        var fase: Float
        var estilo: Int32
        var oscuro: Int32
    }

    private let dispositivo: MTLDevice
    private let cola: MTLCommandQueue
    private let tuberia: MTLRenderPipelineState

    init?(dispositivo: MTLDevice, biblioteca url: URL) {
        guard let biblioteca = try? dispositivo.makeLibrary(URL: url),
              let vertice = biblioteca.makeFunction(name: "verticeFondo"),
              let fragmento = biblioteca.makeFunction(name: "fragmentoFondo"),
              let cola = dispositivo.makeCommandQueue() else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertice
        descriptor.fragmentFunction = fragmento
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let tuberia = try? dispositivo.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.dispositivo = dispositivo
        self.cola = cola
        self.tuberia = tuberia
    }

    func imagen(ancho: Int, alto: Int, dibujo: DibujoFondo, oscuro: Bool,
                base: SIMD4<Float>, tono: SIMD4<Float>,
                fase: Float, puntosPorPixel: Float) -> CGImage? {
        guard ancho > 0, alto > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: ancho, height: alto, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let textura = dispositivo.makeTexture(descriptor: descriptor) else { return nil }

        let pase = MTLRenderPassDescriptor()
        pase.colorAttachments[0].texture = textura
        pase.colorAttachments[0].loadAction = .clear
        pase.colorAttachments[0].storeAction = .store
        pase.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(base.x), green: Double(base.y), blue: Double(base.z), alpha: 1)
        guard let buffer = cola.makeCommandBuffer(),
              let codificador = buffer.makeRenderCommandEncoder(descriptor: pase) else { return nil }

        var uniformes = Uniformes(
            base: base,
            tono: tono,
            tamano: SIMD2(Float(ancho), Float(alto)) * puntosPorPixel,
            puntosPorPixel: puntosPorPixel,
            fase: fase,
            estilo: dibujo.indice, oscuro: oscuro ? 1 : 0)
        codificador.setRenderPipelineState(tuberia)
        codificador.setFragmentBytes(&uniformes, length: MemoryLayout<Uniformes>.stride, index: 0)
        codificador.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        codificador.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: ancho * alto * 4)
        textura.getBytes(&bytes, bytesPerRow: ancho * 4,
                         from: MTLRegionMake2D(0, 0, ancho, alto), mipmapLevel: 0)
        guard let espacio = CGColorSpace(name: CGColorSpace.sRGB),
              let contexto = CGContext(
                data: &bytes, width: ancho, height: alto,
                bitsPerComponent: 8, bytesPerRow: ancho * 4, space: espacio,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        return contexto.makeImage()
    }
}

/// Observa si la ventana se ve en pantalla: oclusión (tapada, otro escritorio,
/// app oculta), minimizado y pantalla dormida o bloqueada. Sin sondeo: solo
/// notificaciones de AppKit y del espacio de trabajo.
struct ObservadorOclusion: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> VistaObservadora {
        let vista = VistaObservadora()
        vista.alCambiar = { nuevo in
            if visible != nuevo { visible = nuevo }
        }
        return vista
    }

    func updateNSView(_ nsView: VistaObservadora, context: Context) {}

    final class VistaObservadora: NSView {
        var alCambiar: ((Bool) -> Void)?
        private var observadores: [NSObjectProtocol] = []
        private var pantallaDormida = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observador in observadores {
                NotificationCenter.default.removeObserver(observador)
                NSWorkspace.shared.notificationCenter.removeObserver(observador)
                DistributedNotificationCenter.default().removeObserver(observador)
            }
            observadores = []
            guard let window else { return }
            let centro = NotificationCenter.default
            for nombre in [NSWindow.didChangeOcclusionStateNotification,
                           NSWindow.didMiniaturizeNotification,
                           NSWindow.didDeminiaturizeNotification,
                           NSWindow.didBecomeMainNotification,
                           NSWindow.didChangeScreenNotification] {
                observadores.append(centro.addObserver(forName: nombre, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.informar() }
                })
            }
            for nombre in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                           NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.informar() }
                })
            }
            let espacio = NSWorkspace.shared.notificationCenter
            let pantalla: [(Notification.Name, Bool)] = [
                (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                (NSWorkspace.sessionDidResignActiveNotification, true),
                (NSWorkspace.sessionDidBecomeActiveNotification, false),
            ]
            for (nombre, dormida) in pantalla {
                observadores.append(espacio.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.pantallaDormida = dormida
                        self?.informar()
                    }
                })
            }
            let bloqueo = DistributedNotificationCenter.default()
            for (nombre, bloqueada) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
                observadores.append(bloqueo.addObserver(
                    forName: Notification.Name(nombre), object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.pantallaDormida = bloqueada
                        self?.informar()
                    }
                })
            }
            informar()
            // Al montarse la ventana aún no está en pantalla y la notificación
            // de oclusión puede llegar antes que los observadores.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.informar() }
        }

        private func informar() {
            guard let window else { return }
            alCambiar?(window.occlusionState.contains(.visible) && !window.isMiniaturized
                && !NSApp.isHidden && !pantallaDormida)
        }

        isolated deinit {
            for observador in observadores {
                NotificationCenter.default.removeObserver(observador)
                NSWorkspace.shared.notificationCenter.removeObserver(observador)
                DistributedNotificationCenter.default().removeObserver(observador)
            }
        }
    }
}
