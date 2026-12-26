//
//  HazBordeTramado.swift — tramo de luz que recorre el borde del campo mientras hay trabajo
//
//  Efecto propio de Brida; su dibujo está en HazBordeTramado.metal.
//

import AppKit
import GestorModelosCore
import Metal
import MetalKit
import QuartzCore
import SwiftUI

extension EstadoTrabajo {
    var hazBordeActivo: Bool { [.aceptado, .ejecutando, .cancelando].contains(self) }
}

/// Señales agregadas de la propia operación. No recoge ni infiere conducta
/// personal; solo traduce latencia y resultados técnicos en una intensidad.
struct SenalesEstadoHaz: Equatable, Sendable {
    var latencia: TimeInterval = 0
    var reintentosConsecutivos = 0
    var erroresConsecutivos = 0
    var cancelacionesMismaSolicitud = 0
    var aplazado = false
    var ocupado = false
    var truncado = false
    var ultimaSenal: TimeInterval?

    var estado: EstadoHazBorde { estado(en: Date.timeIntervalSinceReferenceDate) }

    func estado(en instante: TimeInterval) -> EstadoHazBorde {
        let reciente = ultimaSenal.map { instante - $0 < 10 } ?? true
        let reintentos = reciente ? reintentosConsecutivos : 0
        let errores = reciente ? erroresConsecutivos : 0
        let cancelaciones = reciente ? cancelacionesMismaSolicitud : 0
        if reintentos >= 2 || errores >= 3 || cancelaciones >= 2 {
            return .frustrado
        }
        if latencia > 8 || aplazado || ocupado || truncado { return .confuso }
        return .calmado
    }
}

enum EstadoHazBorde: Sendable, Equatable {
    case calmado
    case confuso
    case frustrado

    var duracion: TimeInterval {
        switch self {
        case .calmado: 5.2
        case .confuso: 4.2
        case .frustrado: 3.5
        }
    }
    var longitud: CGFloat {
        switch self {
        case .calmado: 0.14
        case .confuso: 0.16
        case .frustrado: 0.20
        }
    }
    /// La cabeza sale casi entera y la cola se deshace en la trama. Por debajo de 0,8 ni la cabeza llegaba
    /// a cerrar y el haz se quedaba en unos puntos sueltos que no se veían.
    var intensidad: CGFloat {
        switch self {
        case .calmado: 0.88
        case .confuso: 0.94
        case .frustrado: 0.98
        }
    }
    var nivelesTramado: CGFloat { self == .frustrado ? 5 : 6 }
    /// Como el aro de foco: se ve sobre el borde de 1 pt del campo.
    var grosor: CGFloat { 2 }

    /// Metal usa `Float`: reduce el reloj a una vuelta para no perder la fase
    /// espacial al convertir segundos absolutos de varios años a precisión simple.
    func faseShader(en instante: TimeInterval) -> Float {
        valores.faseShader(en: instante)
    }

    fileprivate var valores: ValoresHazBorde {
        ValoresHazBorde(duracion: duracion, longitud: longitud, intensidad: intensidad,
                        niveles: nivelesTramado, grosor: grosor)
    }
}

fileprivate struct ValoresHazBorde {
    var duracion: TimeInterval
    var longitud: CGFloat
    var intensidad: CGFloat
    var niveles: CGFloat
    var grosor: CGFloat

    func faseShader(en instante: TimeInterval) -> Float {
        let periodo = max(duracion, 0.1)
        let resto = instante.truncatingRemainder(dividingBy: periodo)
        return Float(resto < 0 ? resto + periodo : resto)
    }

    func interpolar(hacia otro: Self, progreso: CGFloat) -> Self {
        func mezcla(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progreso }
        return Self(duracion: TimeInterval(mezcla(CGFloat(duracion), CGFloat(otro.duracion))),
                    longitud: mezcla(longitud, otro.longitud),
                    intensidad: mezcla(intensidad, otro.intensidad),
                    niveles: mezcla(niveles, otro.niveles),
                    grosor: mezcla(grosor, otro.grosor))
    }
}

extension View {
    /// Añade el haz al borde existente. El ciclo se limita al ciclo vital de
    /// la caja; en reposo solo queda un Canvas estático sin reloj.
    func hazBordeTramado(actividad: Bool, senales: SenalesEstadoHaz = .init()) -> some View {
        overlay {
            HazBordeTramado(actividad: actividad, senales: senales)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct HazBordeTramado: View {
    @Environment(\.reducirMovimientoBrida) private var reduce
    @State private var ciclo = ControladorCicloEfecto(programador: ProgramadorDisplayLinkEfecto())
    @State private var motor = MotorHazBorde()
    // Reloj y perfil sin Observation: 60 ticks solo actualizan Metal; no
    // invalidan todo el árbol SwiftUI del chat o del Estudio.
    @State private var perfil = PerfilVisualHazBorde()
    @State private var cajaVisible = false

    let actividad: Bool
    let senales: SenalesEstadoHaz

    var body: some View {
        Group {
            switch ciclo.modo {
            case .animado, .estatico:
                LienzoHazBorde(motor: motor, ciclo: ciclo)
            case .detenido:
                EmptyView()
            }
        }
        .onAppear {
            let ahora = Date.timeIntervalSinceReferenceDate
            perfil.actualizar(actividad: actividad, senales: senales, reduce: reduce, en: ahora)
            ciclo.configurar(ritmoHz: 60) { [perfil, motor] in
                let instante = Date.timeIntervalSinceReferenceDate
                motor.dibujar(fase: instante, valores: perfil.valores(en: instante))
            }
            ciclo.aparecer()
            ciclo.actualizar(actividad: actividad)
            ciclo.actualizar(reduceMovimiento: reduce)
        }
        .onDisappear { ciclo.desaparecer() }
        .background { DetectorVisibilidadHaz(visible: $cajaVisible).allowsHitTesting(false) }
        .onChange(of: cajaVisible) { _, visible in ciclo.actualizar(visible: visible) }
        .onChange(of: actividad) { _, nueva in
            perfil.actualizar(actividad: nueva, senales: senales, reduce: reduce,
                             en: Date.timeIntervalSinceReferenceDate)
            ciclo.actualizar(actividad: nueva)
        }
        .onChange(of: senales) { _, nuevas in
            perfil.actualizar(actividad: actividad, senales: nuevas, reduce: reduce,
                             en: Date.timeIntervalSinceReferenceDate)
        }
        .onChange(of: reduce) { _, nuevo in
            perfil.actualizar(actividad: actividad, senales: senales, reduce: nuevo,
                             en: Date.timeIntervalSinceReferenceDate)
            ciclo.actualizar(reduceMovimiento: nuevo)
        }
    }

}

/// Perfil mutable fuera de Observation. La actividad, las señales y la fase
/// se muestrean en el único bucle del anfitrión; los cambios de estilo se
/// interpolan en Metal sin publicar 60 actualizaciones de estado por segundo.
@MainActor
private final class PerfilVisualHazBorde {
    private var actividad = false
    private var senales = SenalesEstadoHaz()
    private var inicioActividad: TimeInterval?
    private var reduceMovimiento = false
    private var estadoObjetivo = EstadoHazBorde.calmado
    private var valoresDesde = EstadoHazBorde.calmado.valores
    private var valoresHasta = EstadoHazBorde.calmado.valores
    private var inicioTransicion: TimeInterval?

    func actualizar(actividad nuevaActividad: Bool, senales nuevasSenales: SenalesEstadoHaz,
                    reduce nuevoReduce: Bool, en instante: TimeInterval) {
        if actividad != nuevaActividad {
            actividad = nuevaActividad
            inicioActividad = nuevaActividad ? instante : nil
        }
        senales = nuevasSenales
        reduceMovimiento = nuevoReduce
        actualizarObjetivo(en: instante)
    }

    func valores(en instante: TimeInterval) -> ValoresHazBorde {
        actualizarObjetivo(en: instante)
        guard let inicioTransicion else { return valoresHasta }
        let progreso = CGFloat(min(1, max(0, (instante - inicioTransicion) / 1.5)))
        return valoresDesde.interpolar(hacia: valoresHasta, progreso: progreso)
    }

    private func estado(en instante: TimeInterval) -> EstadoHazBorde {
        var actuales = senales
        if let inicioActividad, actividad {
            actuales.latencia = max(actuales.latencia, instante - inicioActividad)
        }
        return actuales.estado(en: instante)
    }

    private func actualizarObjetivo(en instante: TimeInterval) {
        let nuevo = estado(en: instante)
        guard nuevo != estadoObjetivo else { return }
        let valoresActuales: ValoresHazBorde
        if let inicioTransicion {
            let progreso = CGFloat(min(1, max(0, (instante - inicioTransicion) / 1.5)))
            valoresActuales = valoresDesde.interpolar(hacia: valoresHasta, progreso: progreso)
        } else {
            valoresActuales = valoresHasta
        }
        estadoObjetivo = nuevo
        if reduceMovimiento {
            valoresDesde = nuevo.valores
            valoresHasta = nuevo.valores
            inicioTransicion = nil
        } else {
            valoresDesde = valoresActuales
            valoresHasta = nuevo.valores
            inicioTransicion = instante
        }
    }
}

/// Sigue el recorte real de la caja en su NSClipView y el estado de su ventana.
/// Así el temporizador no sigue trabajando cuando el campo queda fuera de área.
private struct DetectorVisibilidadHaz: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> SondaVisibilidadHaz {
        let vista = SondaVisibilidadHaz()
        vista.alCambiar = { nuevo in
            if visible != nuevo { visible = nuevo }
        }
        return vista
    }

    func updateNSView(_ nsView: SondaVisibilidadHaz, context: Context) {}

    @MainActor
    final class SondaVisibilidadHaz: NSView {
        var alCambiar: ((Bool) -> Void)?
        private weak var clipView: NSClipView?
        private weak var ventanaObservada: NSWindow?
        private var publicabaBounds = false

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            instalarObservacionDeRecorte()
            actualizarVisibilidad()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let ventanaObservada {
                for nombre in [NSWindow.didChangeOcclusionStateNotification,
                               NSWindow.didMiniaturizeNotification,
                               NSWindow.didDeminiaturizeNotification,
                               NSWindow.didBecomeKeyNotification,
                               NSWindow.didResignKeyNotification] {
                    NotificationCenter.default.removeObserver(self, name: nombre, object: ventanaObservada)
                }
            }
            for nombre in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                           NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                NotificationCenter.default.removeObserver(self, name: nombre, object: NSApp)
            }
            ventanaObservada = window
            if let ventana = window {
                for nombre in [NSWindow.didChangeOcclusionStateNotification,
                               NSWindow.didMiniaturizeNotification,
                               NSWindow.didDeminiaturizeNotification,
                               NSWindow.didBecomeKeyNotification,
                               NSWindow.didResignKeyNotification] {
                    NotificationCenter.default.addObserver(
                        self, selector: #selector(cambioDeVentana(_:)), name: nombre, object: ventana)
                }
                for nombre in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    NotificationCenter.default.addObserver(
                        self, selector: #selector(cambioDeVentana(_:)), name: nombre, object: NSApp)
                }
                for nombre in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                    NotificationCenter.default.addObserver(
                        self, selector: #selector(cambioDeVentana(_:)), name: nombre, object: NSApp)
                }
            }
            actualizarVisibilidad()
        }

        override func layout() {
            super.layout()
            actualizarVisibilidad()
        }

        @objc private func cambioDeRecorte(_ notificacion: Notification) {
            actualizarVisibilidad()
        }

        @objc private func cambioDeVentana(_ notificacion: Notification) {
            actualizarVisibilidad()
        }

        private func instalarObservacionDeRecorte() {
            var ancestro = superview
            while let actual = ancestro, !(actual is NSClipView) { ancestro = actual.superview }
            let nuevoClip = ancestro as? NSClipView
            guard clipView !== nuevoClip else { return }
            retirarObservacionDeRecorte()
            clipView = nuevoClip
            guard let nuevoClip else { return }
            publicabaBounds = nuevoClip.postsBoundsChangedNotifications
            nuevoClip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(cambioDeRecorte(_:)),
                name: NSView.boundsDidChangeNotification, object: nuevoClip
            )
        }

        private func retirarObservacionDeRecorte() {
            if let clipView {
                NotificationCenter.default.removeObserver(
                    self, name: NSView.boundsDidChangeNotification, object: clipView
                )
                clipView.postsBoundsChangedNotifications = publicabaBounds
            }
            clipView = nil
        }

        private func actualizarVisibilidad() {
            let nuevo = window.map {
                !$0.isMiniaturized && $0.occlusionState.contains(.visible) && $0.isKeyWindow
                    && NSApp.isActive && !NSApp.isHidden
            } == true && !visibleRect.isEmpty
            alCambiar?(nuevo)
        }

    }
}

private struct LienzoHazBorde: NSViewRepresentable {
    let motor: MotorHazBorde
    let ciclo: ControladorCicloEfecto

    func makeNSView(context: Context) -> MTKView {
        let vista = VistaHazBorde(frame: .zero, device: MTLCreateSystemDefaultDevice())
        // El haz ocupa un borde de 1 pt. Un texel por punto conserva ese
        // grosor al componer la vista y reduce a una cuarta parte el drawable
        // Retina (sin rasterizar el interior gracias al scissor).
        vista.autoResizeDrawable = false
        vista.colorPixelFormat = .bgra8Unorm
        vista.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        vista.framebufferOnly = true
        vista.enableSetNeedsDisplay = false
        // Patrón de dibujo explícito: el anfitrión avanza el reloj con CADisplayLink y llama a draw(). La configuración actual (isPaused + enableSetNeedsDisplay=false) es la que la documentación exige para ese patrón; con enableSetNeedsDisplay=true el dibujo manual no es eficaz y el haz no llegaría a la pantalla.
        vista.isPaused = true
        vista.wantsLayer = true
        vista.layer?.isOpaque = false
        vista.layer?.backgroundColor = NSColor.clear.cgColor
        vista.delegate = motor
        OrdenConexionVistaEfecto.instalar(
            prepararMotor: { motor.conectar(vista) },
            precalentarMotor: {
                if ciclo.modo == .animado { motor.precalentar() }
            },
            diferir: { accion in
                // Deja que SwiftUI, AppKit y la primera composición de la ventana
                // terminen antes de enganchar el reloj de animación.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { accion() }
            },
            esperarPresentacion: { accion in
                // El drawable invisible prepara Metal fuera del bucle; deja una
                // presentación completa antes del primer fotograma animado.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(32)) { accion() }
            },
            conectarCiclo: { ciclo.conectar(vista) }
        )
        if ciclo.modo == .estatico {
            DispatchQueue.main.async { [weak vista] in vista?.draw() }
        }
        return vista
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        motor.conectar(nsView)
        motor.actualizarAcento()
    }
}

/// MTKView crea por defecto un drawable al backing scale (2x en Retina), aunque
/// este efecto solo necesita un texel por punto para dibujar un borde de 1 pt.
/// Recalcula al cambiar el tamaño de la caja sin volver a crear el enlace.
enum ResolucionDrawableHaz {
    static func para(_ limites: CGSize) -> CGSize {
        CGSize(width: ceil(limites.width), height: ceil(limites.height))
    }
}

@MainActor
private final class VistaHazBorde: MTKView {
    override func layout() {
        super.layout()
        let tamano = ResolucionDrawableHaz.para(bounds.size)
        guard tamano.width > 0, tamano.height > 0, drawableSize != tamano else { return }
        drawableSize = tamano
        // El modo estático no conserva un bucle: al cambiar el tamaño solo
        // solicita el fotograma necesario para recomponer el contorno.
        setNeedsDisplay(bounds)
    }
}

/// Métricas puras del callback del display link, habilitadas solo cuando se
/// pide una ruta de salida explícita para una sesión de perfilado.
struct ResumenCadenciaHaz: Codable, Equatable, Sendable {
    let frecuenciaSolicitadaHz: Double
    let umbralTironMs: Double
    let fotogramas: Int
    let duracionSegundos: Double
    let fps: Double
    let tirones: Int
    let intervaloMedioMs: Double
    let intervaloP95Ms: Double
    let intervaloMaximoMs: Double
}

struct MedidorCadenciaHaz: Sendable {
    private let intervaloEsperado: TimeInterval
    private let duracionObjetivo: TimeInterval
    private var primerInstante: TimeInterval?
    private var ultimoInstante: TimeInterval?
    private var intervalos: [TimeInterval] = []

    init(ritmoHz: Double, duracionObjetivo: TimeInterval = 10) {
        intervaloEsperado = 1 / max(1, ritmoHz)
        self.duracionObjetivo = max(1, duracionObjetivo)
    }

    mutating func registrar(instante: TimeInterval) -> Bool {
        if primerInstante == nil { primerInstante = instante }
        if let ultimoInstante, instante > ultimoInstante {
            intervalos.append(instante - ultimoInstante)
        }
        ultimoInstante = instante
        return instante - (primerInstante ?? instante) >= duracionObjetivo
    }

    func resumen() -> ResumenCadenciaHaz? {
        guard let primerInstante, let ultimoInstante, ultimoInstante > primerInstante,
              !intervalos.isEmpty else { return nil }
        let ordenados = intervalos.sorted()
        let duracion = ultimoInstante - primerInstante
        let media = intervalos.reduce(0, +) / Double(intervalos.count)
        let indiceP95 = min(ordenados.count - 1, Int(ceil(Double(ordenados.count) * 0.95)) - 1)
        return ResumenCadenciaHaz(
            frecuenciaSolicitadaHz: 1 / intervaloEsperado,
            umbralTironMs: intervaloEsperado * 1.5 * 1_000,
            fotogramas: intervalos.count + 1,
            duracionSegundos: duracion,
            fps: Double(intervalos.count) / duracion,
            tirones: intervalos.filter { $0 > intervaloEsperado * 1.5 }.count,
            intervaloMedioMs: media * 1_000,
            intervaloP95Ms: ordenados[max(0, indiceP95)] * 1_000,
            intervaloMaximoMs: ordenados.last! * 1_000
        )
    }
}

/// Nombres de los archivos de medición que pide `--medir-haz`. Una corrida
/// concreta conserva la extensión pedida; no se fija en el código.
enum MedicionHazArchivo {
    static func destinoCorrida(_ salida: URL, numero: Int) -> URL {
        let nombre = salida.deletingPathExtension().lastPathComponent
        return salida.deletingLastPathComponent()
            .appendingPathComponent("\(nombre)-corrida-\(numero)")
            .appendingPathExtension(salida.pathExtension)
    }
}

/// Programa cada pasada en el refresco real de la pantalla de la caja. AppKit
/// suspende el enlace cuando la vista deja de estar en un monitor; el ciclo
/// compartido lo invalida además al parar, ocultarse o activar Reducir movimiento.
@MainActor
final class ProgramadorDisplayLinkEfecto: NSObject, ProgramadorFotogramasEfecto {
    private(set) var enMarcha = false
    private weak var vista: NSView?
    private var enlace: CADisplayLink?
    private var paso: (@MainActor () -> Void)?
    private var ritmoHz = 60
    private var medidor: MedidorCadenciaHaz?
    private var corridasMedidas = 0
    private let salidaMedicion = ProgramadorDisplayLinkEfecto.rutaMedicionPedida()
    private let corridasObjetivo = ProgramadorDisplayLinkEfecto.cantidadCorridasPedida()

    func conectar(_ vista: NSView) {
        if self.vista !== vista {
            enlace?.invalidate()
            enlace = nil
            self.vista = vista
        }
        iniciarSiListo()
    }

    func iniciar(ritmoHz: Double, paso: @escaping @MainActor () -> Void) {
        enlace?.invalidate()
        enlace = nil
        self.ritmoHz = Int(min(120, max(1, ritmoHz.rounded())))
        self.paso = paso
        corridasMedidas = 0
        medidor = salidaMedicion == nil ? nil : MedidorCadenciaHaz(ritmoHz: Double(self.ritmoHz))
        enMarcha = true
        iniciarSiListo()
    }

    func detener() {
        enMarcha = false
        paso = nil
        guardarResumenMedicion()
        medidor = nil
        enlace?.invalidate()
        enlace = nil
    }

    private func iniciarSiListo() {
        guard enMarcha, enlace == nil, let vista else { return }
        let enlace = vista.displayLink(target: self, selector: #selector(actualizar(_:)))
        let ritmo = Float(ritmoHz)
        enlace.preferredFrameRateRange = CAFrameRateRange(
            minimum: ritmo, maximum: ritmo, preferred: ritmo
        )
        enlace.add(to: .main, forMode: .common)
        self.enlace = enlace
    }

    @objc private func actualizar(_ enlace: CADisplayLink) {
        if var medidor {
            let terminado = medidor.registrar(instante: enlace.timestamp)
            self.medidor = medidor
            if terminado {
                guardarResumenMedicion()
                corridasMedidas += 1
                self.medidor = corridasMedidas < corridasObjetivo
                    ? MedidorCadenciaHaz(ritmoHz: Double(ritmoHz)) : nil
            }
        }
        paso?()
    }

    private func guardarResumenMedicion() {
        guard let salidaMedicion, let resumen = medidor?.resumen() else { return }
        let destino: URL
        if corridasObjetivo == 1 {
            destino = salidaMedicion
        } else {
            destino = MedicionHazArchivo.destinoCorrida(salidaMedicion, numero: corridasMedidas + 1)
        }
        guard !FileManager.default.fileExists(atPath: destino.path),
              let datos = try? JSONEncoder().encode(resumen) else { return }
        try? datos.write(to: destino, options: .atomic)
    }

    private static func cantidadCorridasPedida() -> Int {
        guard let bruto = ArgumentosCaptura.valor("medir-haz-corridas"),
              let cantidad = Int(bruto), (1...5).contains(cantidad) else { return 1 }
        return cantidad
    }

    /// La medición solo escribe bajo `BRIDA_TMP`, y nunca en un volumen de red (un `flock` o una
    /// escritura atómica ahí puede fallar o colgarse). Sin `BRIDA_TMP` ni `--medir-haz` no hay ruta
    /// válida: el argumento se comprueba antes de tocar el sistema de archivos.
    static func rutaMedicionPedida(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        argumentos: [String] = CommandLine.arguments,
        sonda: @Sendable (String) -> Bool? = localidadPorStatfs
    ) -> URL? {
        guard let ruta = ArgumentosCaptura.valor("medir-haz", en: argumentos) else { return nil }
        guard let tmp = entorno["BRIDA_TMP"], !tmp.isEmpty else { return nil }
        let base = URL(fileURLWithPath: tmp, isDirectory: true).standardizedFileURL
        guard esVolumenLocal(base.path, sonda: sonda) else { return nil }
        let salida = URL(fileURLWithPath: ruta).standardizedFileURL
        guard salida.path.hasPrefix(base.path + "/"), salida.pathExtension == "json",
              FileManager.default.fileExists(atPath: salida.deletingLastPathComponent().path) else { return nil }
        return salida
    }

    isolated deinit { enlace?.invalidate() }
}

/// Renderiza un único fotograma cuando lo solicita ControladorCicloEfecto.
/// El MTKView está pausado: solo hay un reloj (el anfitrión compartido) y no
/// se producen redibujos cuando la caja no está generando.
@MainActor
private final class MotorHazBorde: NSObject, MTKViewDelegate {
    private struct Uniformes {
        var tamano: SIMD2<Float> = .zero
        var tiempo: Float = 0
        var duracion: Float = 2.8
        var longitud: Float = 0.1
        var grosor: Float = 1
        var intensidad: Float = 0.68
        var niveles: Float = 6
        var acento: SIMD4<Float> = .zero
    }

    private weak var vista: MTKView?
    private var cola: MTLCommandQueue?
    private var tuberia: MTLRenderPipelineState?
    private var uniformes = Uniformes()

    func conectar(_ vista: MTKView) {
        guard self.vista !== vista else { return }
        self.vista = vista
        guard let dispositivo = vista.device,
              let url = ShaderBrida.urlBiblioteca,
              let biblioteca = try? dispositivo.makeLibrary(URL: url),
              let vertice = biblioteca.makeFunction(name: "verticeHazBorde"),
              let fragmento = biblioteca.makeFunction(name: "fragmentoHazBorde"),
              let cola = dispositivo.makeCommandQueue() else { return }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertice
        descriptor.fragmentFunction = fragmento
        descriptor.colorAttachments[0].pixelFormat = vista.colorPixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let tuberia = try? dispositivo.makeRenderPipelineState(descriptor: descriptor) else { return }
        self.cola = cola
        self.tuberia = tuberia
        actualizarAcento()
    }

    /// Resuelve el token al montar/actualizar la vista, no en cada cuadro.
    /// La conversión de color creaba objetos CoreGraphics 60 veces por segundo.
    func actualizarAcento() {
        guard let color = NSColor(Estilo.acento).usingColorSpace(.deviceRGB),
              let componentes = color.cgColor.components, componentes.count >= 3 else { return }
        uniformes.acento = SIMD4(Float(componentes[0]), Float(componentes[1]), Float(componentes[2]), 1)
    }

    /// Solicita un drawable invisible antes de arrancar el reloj. MTKView
    /// puede tardar un refresco en entregar el primero; aislar esa asignación
    /// del bucle evita que el primer intervalo animado pierda su presupuesto.
    func precalentar() {
        guard let vista, vista.window != nil,
              vista.bounds.width > 0, vista.bounds.height > 0,
              vista.currentDrawable != nil else { return }
        let intensidad = uniformes.intensidad
        uniformes.intensidad = 0
        vista.draw()
        uniformes.intensidad = intensidad
    }

    func dibujar(fase: TimeInterval, valores: ValoresHazBorde) {
        uniformes.tiempo = valores.faseShader(en: fase)
        uniformes.duracion = Float(valores.duracion)
        uniformes.longitud = Float(valores.longitud)
        // El drawable usa un texel por punto en todos los backing scales.
        uniformes.grosor = Float(valores.grosor)
        uniformes.intensidad = Float(valores.intensidad)
        uniformes.niveles = Float(valores.niveles)
        vista?.draw()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pase = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cola,
              let tuberia,
              let buffer = cola.makeCommandBuffer(),
              let codificador = buffer.makeRenderCommandEncoder(descriptor: pase) else { return }
        uniformes.tamano = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        codificador.setRenderPipelineState(tuberia)
        codificador.setFragmentBytes(&uniformes, length: MemoryLayout<Uniformes>.stride, index: 0)
        // El triángulo cubre la caja, pero limitar la rasterización a la banda
        // de borde evita ejecutar el shader en cada píxel del campo de prompt.
        let ancho = max(1, Int(ceil(uniformes.grosor)))
        let tam = view.drawableSize
        let anchoTotal = Int(tam.width)
        let altoTotal = Int(tam.height)
        guard anchoTotal > 0, altoTotal > 0 else { codificador.endEncoding(); return }
        let banda = min(ancho, min(anchoTotal, altoTotal))
        let zonas = [
            MTLScissorRect(x: 0, y: 0, width: anchoTotal, height: banda),
            MTLScissorRect(x: 0, y: altoTotal - banda, width: anchoTotal, height: banda),
            MTLScissorRect(x: 0, y: banda, width: banda, height: max(0, altoTotal - 2 * banda)),
            MTLScissorRect(x: anchoTotal - banda, y: banda, width: banda, height: max(0, altoTotal - 2 * banda))
        ]
        for zona in zonas where zona.width > 0 && zona.height > 0 {
            codificador.setScissorRect(zona)
            codificador.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        codificador.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
