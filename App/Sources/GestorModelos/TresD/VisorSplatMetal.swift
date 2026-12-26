//
//  VisorSplatMetal.swift — rasterizador de Gaussian Splat para macOS
//
//  Proyecta la covarianza 3D de cada gaussiano sobre la pantalla, ordena de
//  atrás hacia delante y dibuja elípticas gaussianas con alpha premultiplicado.
//

import AppKit
import GestorModelosCore
import Metal
import MetalKit
import OSLog
import QuartzCore
import SwiftUI
import simd

nonisolated private enum SignpostsVisorSplat {
    static let log = OSLog(subsystem: IdentidadBrida.aplicacion, category: "VisorSplatMetal")
}

#if DEBUG || BRIDA_PRUEBAS
nonisolated private final class MedidorCuadrosSplat: @unchecked Sendable {
    private struct Captura: Sendable {
        let ruta: URL
        let duracionSegundos: Double
        let fpsObjetivo: Int
        let intervalos: [Double]
        let duracionesCallback: [Double]
    }

    private let bloqueo = NSLock()
    private var ruta: URL?
    private var inicio: UInt64?
    private var ultimaMuestra: UInt64?
    private var intervalos: [Double] = []
    private var duracionesCallback: [Double] = []
    private var yaIniciado = false
    private var fpsObjetivo = 60
    private let duracionObjetivoNanosegundos: UInt64 = 10_000_000_000

    var estaMidiendo: Bool {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return inicio != nil
    }

    func iniciar(ruta: URL, fpsObjetivo: Int) {
        let temporal = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .standardizedFileURL.path + "/"
        let destino = ruta.standardizedFileURL.path
        guard ruta.isFileURL, destino.hasPrefix(temporal) else { return }
        bloqueo.lock()
        defer { bloqueo.unlock() }
        guard !yaIniciado else { return }
        yaIniciado = true
        self.ruta = ruta
        inicio = DispatchTime.now().uptimeNanoseconds
        self.fpsObjetivo = fpsObjetivo
    }

    func registrar(inicioCuadro: UInt64, finCallback: UInt64) -> Bool {
        bloqueo.lock()
        guard let inicio else {
            bloqueo.unlock()
            return false
        }
        if let ultimaMuestra, inicioCuadro >= ultimaMuestra {
            intervalos.append(Double(inicioCuadro - ultimaMuestra) / 1_000_000)
        }
        ultimaMuestra = inicioCuadro
        duracionesCallback.append(Double(max(0, finCallback - inicioCuadro)) / 1_000_000)
        guard finCallback >= inicio,
              finCallback - inicio >= duracionObjetivoNanosegundos,
              let ruta else {
            bloqueo.unlock()
            return false
        }
        let captura = Captura(
            ruta: ruta,
            duracionSegundos: Double(finCallback - inicio) / 1_000_000_000,
            fpsObjetivo: fpsObjetivo,
            intervalos: intervalos,
            duracionesCallback: duracionesCallback
        )
        self.inicio = nil
        self.ruta = nil
        bloqueo.unlock()
        DispatchQueue.global(qos: .utility).async {
            Self.escribir(captura)
        }
        return true
    }

    private static func escribir(_ captura: Captura) {
        let intervalos = captura.intervalos.sorted()
        let callbacks = captura.duracionesCallback.sorted()
        func percentil(_ valores: [Double], _ cuantila: Double) -> Double {
            guard !valores.isEmpty else { return 0 }
            let indice = min(valores.count - 1, max(0, Int(ceil(Double(valores.count) * cuantila) - 1)))
            return valores[indice]
        }
        let informe: [String: Any] = [
            "esquema": "o3h-mtk-frame-time-v1",
            "fuente": "MTKViewDelegate.draw(in:)",
            "configuracion": "\(Self.configuracion)",
            "duracion_s": captura.duracionSegundos,
            "cuadros": captura.duracionesCallback.count,
            "fps_objetivo": captura.fpsObjetivo,
            "fps_media": captura.duracionSegundos > 0
                ? Double(max(0, captura.duracionesCallback.count - 1)) / captura.duracionSegundos : 0,
            "p50_ms": percentil(intervalos, 0.50),
            "p95_ms": percentil(intervalos, 0.95),
            "p99_ms": percentil(intervalos, 0.99),
            "cuadros_sobre_20_ms": intervalos.filter { $0 > 20 }.count,
            "callback_p50_ms": percentil(callbacks, 0.50),
            "callback_p95_ms": percentil(callbacks, 0.95),
            "callback_p99_ms": percentil(callbacks, 0.99),
            "intervalos_cuadro_ms": captura.intervalos,
            "duraciones_callback_ms": captura.duracionesCallback,
        ]
        do {
            let datos = try JSONSerialization.data(withJSONObject: informe, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: captura.ruta.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
            try datos.write(to: captura.ruta, options: .atomic)
        } catch {
            os_log("No se pudo escribir el perfil temporal del visor: %{public}@",
                   log: SignpostsVisorSplat.log, type: .error, error.localizedDescription)
        }
    }

    private static var configuracion: String {
        #if BRIDA_PRUEBAS
        "BRIDA_PRUEBAS"
        #else
        "DEBUG"
        #endif
    }
}
#endif

nonisolated private struct UniformesMetal {
    var gradoSH: UInt32
    var ancho: Float
    var alto: Float
}

nonisolated private struct RegistroOrdenSplat: Sendable {
    let profundidad: Float
    let indice: UInt32
}

nonisolated enum CalidadSplat: Sendable, Equatable {
    case completa
    case interactiva
}

nonisolated private struct CamaraProyeccionSplat: Sendable {
    let objetivo: SIMD3<Float>
    let direccion: SIMD3<Float>
    let roll: Float
    let distancia: Float
    let fovGrados: Float
    let ancho: Float
    let alto: Float
    let generacion: UInt64
}

nonisolated private struct SolicitudProyeccionSplat: Sendable {
    let nube: NubeSplat
    let camara: CamaraProyeccionSplat
    let calidad: CalidadSplat
}

nonisolated private final class DispositivoMetalCompartido: @unchecked Sendable {
    let valor: MTLDevice
    init(_ valor: MTLDevice) { self.valor = valor }
}

nonisolated private final class ReferenciaDebilCoordinadorSplat: @unchecked Sendable {
    weak var valor: VisorSplatMetal.Coordinator?
    init(_ valor: VisorSplatMetal.Coordinator) { self.valor = valor }
}

nonisolated private final class ReferenciaDebilVistaSplat: @unchecked Sendable {
    weak var valor: VisorMTKView?
    init(_ valor: VisorMTKView) { self.valor = valor }
}

nonisolated private final class CapaMetalCompartidaSplat: @unchecked Sendable {
    let valor: CAMetalLayer
    init(_ valor: CAMetalLayer) { self.valor = valor }
}

nonisolated private final class DrawableCompartidoSplat: @unchecked Sendable {
    let valor: any CAMetalDrawable
    init(_ valor: any CAMetalDrawable) { self.valor = valor }
}

nonisolated private final class ColaProyeccionSplat: @unchecked Sendable {
    let cola = DispatchQueue(label: "brida.galeria.proyeccion-splat", qos: .userInitiated)
    let bloqueo = NSLock()
    var solicitud: SolicitudProyeccionSplat?
    var procesando = false
    var generacion: UInt64 = 0
    var almacen: AlmacenBuffersSplat?
    let orden = BufferOrdenSplat()

    func siguienteGeneracion() -> UInt64 {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        generacion &+= 1
        return generacion
    }

    func sigueVigente(_ identificador: UInt64) -> Bool {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return generacion == identificador
    }
}

nonisolated struct MetricasSplat: Sendable {
    let gaussianos: Int
    let gaussianosProyectados: Int
    let visibles: Int
    let calidad: CalidadSplat
    let mayoresDe64Px: Int
    let visiblesMayoresDe64Px: Int
    let proyeccionEnHiloPrincipal: Bool
    let preparacionMilisegundos: Double
    let proyeccionMilisegundos: Double
    let ordenacionMilisegundos: Double
    let buffersCreados: Int
    var gpuMilisegundos: Double?
}

nonisolated private enum ErrorPreparacionSplat: LocalizedError, Sendable {
    case memoria, nubeInvalida, fallo(String)

    var errorDescription: String? {
        switch self {
        case .memoria: TextosZona02c.t("visor3d.error.memoria")
        case .nubeInvalida: TextosZona02c.t("visor3d.error.nube-invalida")
        case .fallo(let detalle): detalle
        }
    }
}

nonisolated private final class BufferOrdenSplat: @unchecked Sendable {
    // Solo se usa desde la cola serial de proyección.
    var registros: [RegistroOrdenSplat] = []
    var indicesOrdenados: [UInt32] = []
    var visibilidad: [UInt8] = []
    var framesDesdeOrdenacion = 0
    var identificadorNube: UUID?
}

nonisolated private final class RanuraBuffersSplat {
    var dinamicos: MTLBuffer?
    var orden: MTLBuffer?
    var bytesDinamicos = 0
    var bytesOrden = 0
    var preparando = false
    var enVuelo = false
}

nonisolated private struct ReservaBuffersSplat: @unchecked Sendable {
    let indice: Int
    let dinamicos: MTLBuffer
    let orden: MTLBuffer
}

nonisolated private final class AlmacenBuffersSplat: @unchecked Sendable {
    private let dispositivo: DispositivoMetalCompartido
    private let bloqueo = NSLock()
    private var identificadorNube: UUID?
    private var estaticosCompletos: MTLBuffer?
    private var ranuras: [RanuraBuffersSplat] = []
    private var actual: Int?
    private var buffersCreados = 0
    private let maximoRanuras = 3

    init(dispositivo: DispositivoMetalCompartido) { self.dispositivo = dispositivo }

    func obtenerEstaticos(_ nube: NubeSplat, estado: ColaProyeccionSplat? = nil,
                          generacion: UInt64? = nil) throws -> (MTLBuffer, Double) {
        let inicio = DispatchTime.now().uptimeNanoseconds
        bloqueo.lock()
        if identificadorNube != nube.id {
            identificadorNube = nube.id
            estaticosCompletos = nil
        }
        let cantidad = nube.cantidad
        let almacenado = estaticosCompletos
        bloqueo.unlock()
        if let almacenado { return (almacenado, 0) }

        let cantidadValores = cantidad.multipliedReportingOverflow(by: 49)
        let bytes = cantidadValores.partialValue.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
        guard !cantidadValores.overflow, !bytes.overflow,
              bytes.partialValue <= dispositivo.valor.maxBufferLength,
              let buffer = dispositivo.valor.makeBuffer(length: bytes.partialValue,
                                                          options: .storageModeShared) else {
            throw ErrorPreparacionSplat.memoria
        }
        let salida = buffer.contents().assumingMemoryBound(to: Float.self)
        for posicion in 0..<cantidad {
            if posicion.isMultiple(of: 8192), let estado, let generacion {
                estado.bloqueo.lock()
                let cancelada = estado.generacion != generacion
                estado.bloqueo.unlock()
                if cancelada { throw CancellationError() }
            }
            let fuente = posicion
            let destino = posicion * 49
            let baseColor = fuente * 3
            salida[destino] = nube.colores[baseColor]
            salida[destino + 1] = nube.colores[baseColor + 1]
            salida[destino + 2] = nube.colores[baseColor + 2]
            salida[destino + 3] = nube.opacidad[fuente]
            let baseSH = fuente * 45
            for coeficiente in 0..<45 {
                let fuente = baseSH + coeficiente
                salida[destino + 4 + coeficiente] = fuente < nube.coeficientesSH.count
                    ? nube.coeficientesSH[fuente] : 0
            }
        }
        if let estado, let generacion {
            estado.bloqueo.lock()
            let cancelada = estado.generacion != generacion
            estado.bloqueo.unlock()
            if cancelada { throw CancellationError() }
        }
        bloqueo.lock()
        guard identificadorNube == nube.id else {
            bloqueo.unlock()
            throw CancellationError()
        }
        if estaticosCompletos == nil {
            estaticosCompletos = buffer
            buffersCreados += 1
        }
        let publicado = estaticosCompletos
        bloqueo.unlock()
        let milisegundos = Double(DispatchTime.now().uptimeNanoseconds - inicio) / 1_000_000
        return (publicado ?? buffer, milisegundos)
    }

    func reservar(cantidad: Int) throws -> ReservaBuffersSplat {
        let bytesDinamicos = cantidad.multipliedReportingOverflow(by: 9 * MemoryLayout<Float>.size)
        let bytesOrden = cantidad.multipliedReportingOverflow(by: MemoryLayout<UInt32>.size)
        guard !bytesDinamicos.overflow, !bytesOrden.overflow,
              bytesDinamicos.partialValue <= dispositivo.valor.maxBufferLength,
              bytesOrden.partialValue <= dispositivo.valor.maxBufferLength else {
            throw ErrorPreparacionSplat.memoria
        }

        bloqueo.lock()
        defer { bloqueo.unlock() }
        var indice = ranuras.indices.first {
            $0 != actual && !ranuras[$0].preparando && !ranuras[$0].enVuelo
        }
        if indice == nil, ranuras.count < maximoRanuras {
            ranuras.append(RanuraBuffersSplat())
            indice = ranuras.count - 1
        }
        guard let indice else { throw ErrorPreparacionSplat.memoria }
        let ranura = ranuras[indice]
        ranura.preparando = true

        let necesitaDinamicos = ranura.dinamicos == nil || ranura.bytesDinamicos < bytesDinamicos.partialValue
        let necesitaOrden = ranura.orden == nil || ranura.bytesOrden < bytesOrden.partialValue
        let dinamicos = necesitaDinamicos
            ? dispositivo.valor.makeBuffer(length: bytesDinamicos.partialValue, options: .storageModeShared)
            : ranura.dinamicos
        let orden = necesitaOrden
            ? dispositivo.valor.makeBuffer(length: max(MemoryLayout<UInt32>.size, bytesOrden.partialValue),
                                           options: .storageModeShared)
            : ranura.orden
        guard let dinamicos, let orden else {
            ranura.preparando = false
            throw ErrorPreparacionSplat.memoria
        }
        if necesitaDinamicos {
            ranura.dinamicos = dinamicos
            ranura.bytesDinamicos = bytesDinamicos.partialValue
            buffersCreados += 1
        }
        if necesitaOrden {
            ranura.orden = orden
            ranura.bytesOrden = max(MemoryLayout<UInt32>.size, bytesOrden.partialValue)
            buffersCreados += 1
        }
        return ReservaBuffersSplat(indice: indice, dinamicos: dinamicos, orden: orden)
    }

    func publicar(_ indice: Int) {
        bloqueo.lock()
        if ranuras.indices.contains(indice) {
            ranuras[indice].preparando = false
            actual = indice
        }
        bloqueo.unlock()
    }

    func cancelarPreparacion(_ indice: Int) {
        bloqueo.lock()
        if ranuras.indices.contains(indice) { ranuras[indice].preparando = false }
        bloqueo.unlock()
    }

    func invalidarActual() {
        bloqueo.lock()
        actual = nil
        bloqueo.unlock()
    }

    func marcarEnVuelo(_ indice: Int) {
        bloqueo.lock()
        if ranuras.indices.contains(indice) { ranuras[indice].enVuelo = true }
        bloqueo.unlock()
    }

    func liberarEnVuelo(_ indice: Int) {
        bloqueo.lock()
        if ranuras.indices.contains(indice) { ranuras[indice].enVuelo = false }
        bloqueo.unlock()
    }

    func cantidadBuffersCreados() -> Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return buffersCreados
    }
}

nonisolated private final class FrameSplatPreparado: @unchecked Sendable {
    let estaticos: MTLBuffer
    let dinamicos: MTLBuffer
    let orden: MTLBuffer
    let ranura: Int
    let cantidad: Int
    let metricas: MetricasSplat
    let generacion: UInt64

    init(estaticos: MTLBuffer, dinamicos: MTLBuffer, orden: MTLBuffer, ranura: Int, cantidad: Int,
         metricas: MetricasSplat, generacion: UInt64) {
        self.estaticos = estaticos
        self.dinamicos = dinamicos
        self.orden = orden
        self.ranura = ranura
        self.cantidad = cantidad
        self.metricas = metricas
        self.generacion = generacion
    }
}

nonisolated private struct SplatCalculado {
    let indice: Int
    let profundidad: Float
    let x: Float
    let y: Float
    let radioPixeles: Float
    let inversa: SIMD3<Float>
    let direccion: SIMD3<Float>
}

nonisolated private func ejesCamaraSplat(
    direccion: SIMD3<Float>,
    roll: Float
) -> (horizontal: SIMD3<Float>, vertical: SIMD3<Float>) {
    let horizontalBase = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), direccion))
    let verticalBase = simd_cross(direccion, horizontalBase)
    let seno = sin(roll)
    let coseno = cos(roll)
    return (horizontalBase * coseno + verticalBase * seno,
            verticalBase * coseno - horizontalBase * seno)
}

enum ResolutorFondoMetal {
    @MainActor
    static func clearColor(_ color: Color, apariencia: NSAppearance) -> MTLClearColor {
        var convertido: NSColor?
        apariencia.performAsCurrentDrawingAppearance {
            convertido = NSColor(color).usingColorSpace(.sRGB)
        }
        let rgb = convertido ?? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.16, alpha: 1)
        return MTLClearColor(red: Double(rgb.redComponent), green: Double(rgb.greenComponent),
                             blue: Double(rgb.blueComponent), alpha: 1)
    }
}

enum ErrorRenderizado3DOffscreen: LocalizedError {
    case dimensiones, metalNoDisponible, pipeline, textura, comando

    var errorDescription: String? {
        switch self {
        case .dimensiones: TextosZona02c.t("visor3d.error.dimensiones")
        case .metalNoDisponible: TextosZona02c.t("visor3d.error.metal-no-disponible")
        case .pipeline: TextosZona02c.t("visor3d.error.pipeline")
        case .textura: TextosZona02c.t("visor3d.error.textura")
        case .comando: TextosZona02c.t("visor3d.error.comando")
        }
    }
}

struct IndicadorCargaCompletaSplat: View {
    var body: some View {
        Text(TextosZona02c.t("visor3d.preparando-vista"))
            .font(Estilo.procedencia)
            .foregroundStyle(Estilo.texto)
        .padding(.horizontal, Estilo.espacioControl)
        .padding(.vertical, Estilo.espacioMicro)
        .background(Estilo.superficie, in: Capsule())
        .overlay { Capsule().strokeBorder(Estilo.linea, lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02c.t("visor3d.preparando-vista-accesible"))
    }
}

/// Orden puntual para el visor: se aplica una sola vez por identificador, así
/// pulsar dos veces seguidas el mismo control vuelve a mover la cámara.
nonisolated struct OrdenVisorSplat: Equatable, Sendable {
    let id: UUID
    let tipo: TipoOrdenVisorSplat

    init(tipo: TipoOrdenVisorSplat) {
        self.id = UUID()
        self.tipo = tipo
    }
}

nonisolated enum TipoOrdenVisorSplat: String, Sendable, CaseIterable {
    case reencuadrar, acercar, alejar, reiniciar
}

struct VisorSplatMetal: NSViewRepresentable {
    let nube: NubeSplat?
    let camara: Camara3D?
    @Binding var error: String?
    @Binding var mostrandoCargaLenta: Bool
    var fondo: Color = Estilo.fondo
    var reinicio = 0
    var orden: OrdenVisorSplat? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(error: $error, mostrandoCargaLenta: $mostrandoCargaLenta)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = VisorMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.focusRingType = .exterior
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = true
        context.coordinator.instalar(view, fondo: fondo)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.actualizar(nube: nube, camara: camara, fondo: fondo, reinicio: reinicio)
        context.coordinator.aplicar(orden: orden)
        view.setNeedsDisplay(view.bounds)
        (view as? VisorMTKView)?.notificarViewportDisponible(reintentar: true)
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) {
        coordinator.detener()
    }

    final class Coordinator: NSObject, @unchecked Sendable {
        private let error: Binding<String?>
        private let mostrandoCargaLenta: Binding<Bool>
        private weak var view: VisorMTKView?
        private var vistaOffscreen: VisorMTKView?
        private var device: MTLDevice?
        private var dispositivoCompartido: DispositivoMetalCompartido?
        private var cola: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var texturaOffscreen: MTLTexture?
        private var frame: FrameSplatPreparado?
        private var metricasActuales: MetricasSplat?
        private let buffersEnVuelo = DispatchSemaphore(value: 1)
        private let colaProyeccion = ColaProyeccionSplat()
        private let colaSolicitudDrawable = DispatchQueue(label: "brida.galeria.drawable-splat", qos: .userInteractive)
        private var solicitudDrawablePendiente = false
        private var redibujoPendiente = false
        private var nube: NubeSplat?
        private var camara: Camara3D?
        private var identificadorNube: UUID?
        private var yaw: Float = 0
        private var pitch: Float = 0
        private var roll: Float = 0
        private var distancia: Float = 4
        private var distanciaEncuadre: Float = 1
        private var factorZoomCamara: Float = 1
        private var objetivoCamara: SIMD3<Float>?
        private var radioNube: Float = 1
        private var fovGrados: Float = 50
        private var objetivo = SIMD3<Float>.zero
        private var camaraAplicada = false
        private var reinicioAplicado = 0
        private var ordenAplicada: UUID?
        private var calidadActual: CalidadSplat = .completa
        private var arrastrePunteroActivo = false
        private var tareaRestauracionCompleta: Task<Void, Never>?
        private var ultimaGeneracionPublicada: UInt64?
        private var proyeccionInicialEnCurso = false
#if DEBUG || BRIDA_PRUEBAS
        private let medidorCuadros = MedidorCuadrosSplat()
#endif
        var ultimaMetricas: MetricasSplat? { metricasActuales }
        var distanciaActual: Float { distancia }
        var calidadSolicitada: CalidadSplat { calidadActual }

        init(error: Binding<String?>, mostrandoCargaLenta: Binding<Bool> = .constant(false)) {
            self.error = error
            self.mostrandoCargaLenta = mostrandoCargaLenta
        }

        func instalar(_ view: MTKView, fondo: Color) {
            guard let view = view as? VisorMTKView else { return }
            view.colorPixelFormat = .bgra8Unorm
            (view.layer as? CAMetalLayer)?.allowsNextDrawableTimeout = true
            self.view = view
            device = view.device
            guard let device else {
                comunicarError(TextosZona02c.t("visor3d.sin-metal"))
                return
            }
            dispositivoCompartido = DispositivoMetalCompartido(device)
            if colaProyeccion.almacen == nil {
                colaProyeccion.almacen = AlmacenBuffersSplat(dispositivo: DispositivoMetalCompartido(device))
            }
            guard let cola = device.makeCommandQueue() else {
                comunicarError(TextosZona02c.t("visor3d.sin-cola"))
                return
            }
            self.cola = cola
            view.delegate = self
            view.alPrepararViewport = { [weak self] in self?.prepararProyeccionInicial() ?? false }
            view.alIniciarArrastre = { [weak self] in self?.iniciarArrastrePuntero() }
            view.alFinalizarArrastre = { [weak self] in self?.finalizarArrastrePuntero() }
            view.alDesplazar = { [weak self] delta, paneo in
                if paneo { self?.desplazar(delta.x, delta.y) }
                else { self?.acercar(delta.y) }
            }
            view.alArrastrar = { [weak self] deltaX, deltaY, paneo in
                if paneo { self?.desplazar(deltaX, deltaY) }
                else { self?.orbitar(deltaX, deltaY) }
            }
            view.alReiniciar = { [weak self] in self?.reiniciarVista() }
            view.alReencuadrar = { [weak self] in self?.reencuadrar() }
            view.setAccessibilityLabel(TextosZona02c.t("visor3d.visor-splat"))
            view.setAccessibilityHelp(TextosZona02c.t("visor3d.pista-widget"))

            let fuente = """
            #include <metal_stdlib>
            using namespace metal;

            constant uint STRIDE_ESTATICO = 49;
            constant uint STRIDE_DINAMICO = 9;
            struct Uniformes { uint gradoSH; float ancho; float alto; };
            struct Salida {
                float4 posicion [[position]];
                float3 color;
                float opacidad;
                float3 covarianzaInversa;
                float3 direccion;
                float2 desplazamiento;
            };

            float3 coeficiente(device const float* puntos, uint inicio, uint indice) {
                return float3(puntos[inicio + indice],
                              puntos[inicio + 15 + indice],
                              puntos[inicio + 30 + indice]);
            }

            vertex Salida vert(uint id [[vertex_id]], uint instancia [[instance_id]],
                               device const float* dinamicos [[buffer(0)]],
                               device const float* estaticos [[buffer(1)]],
                               device const uint* orden [[buffer(2)]],
                               constant Uniformes& u [[buffer(3)]]) {
                uint indice = orden[instancia];
                uint i = indice * STRIDE_DINAMICO;
                uint e = indice * STRIDE_ESTATICO;
                float2 esquinas[6] = { float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
                                       float2(-1.0, 1.0), float2(1.0, -1.0), float2(1.0, 1.0) };
                float2 desplazamiento = esquinas[id] * dinamicos[i + 2];
                Salida s;
                s.posicion = float4(dinamicos[i] + desplazamiento.x * 2.0 / u.ancho,
                                    dinamicos[i + 1] - desplazamiento.y * 2.0 / u.alto, 0.5, 1.0);
                s.desplazamiento = desplazamiento;
                s.color = float3(estaticos[e], estaticos[e + 1], estaticos[e + 2]);
                s.opacidad = estaticos[e + 3];
                s.covarianzaInversa = float3(dinamicos[i + 3], dinamicos[i + 4], dinamicos[i + 5]);
                s.direccion = normalize(float3(dinamicos[i + 6], dinamicos[i + 7], dinamicos[i + 8]));

                float x = s.direccion.x;
                float y = s.direccion.y;
                float z = s.direccion.z;
                uint sh = e + 4;
                float3 color = s.color;
                if (u.gradoSH >= 1) {
                    color += coeficiente(estaticos, sh, 0) * (-0.4886025119 * y)
                           + coeficiente(estaticos, sh, 1) * ( 0.4886025119 * z)
                           + coeficiente(estaticos, sh, 2) * (-0.4886025119 * x);
                }
                if (u.gradoSH >= 2) {
                    color += coeficiente(estaticos, sh, 3) * ( 1.0925484306 * x * y)
                           + coeficiente(estaticos, sh, 4) * (-1.0925484306 * y * z)
                           + coeficiente(estaticos, sh, 5) * ( 0.3153915653 * (2.0 * z * z - x * x - y * y))
                           + coeficiente(estaticos, sh, 6) * (-1.0925484306 * x * z)
                           + coeficiente(estaticos, sh, 7) * ( 0.5462742153 * (x * x - y * y));
                }
                if (u.gradoSH >= 3) {
                    color += coeficiente(estaticos, sh, 8)  * (-0.5900435899 * y * (3.0 * x * x - y * y))
                           + coeficiente(estaticos, sh, 9)  * ( 2.8906114426 * x * y * z)
                           + coeficiente(estaticos, sh, 10) * (-0.4570457995 * y * (4.0 * z * z - x * x - y * y))
                           + coeficiente(estaticos, sh, 11) * ( 0.3731763326 * z * (2.0 * z * z - 3.0 * x * x - 3.0 * y * y))
                           + coeficiente(estaticos, sh, 12) * (-0.4570457995 * x * (4.0 * z * z - x * x - y * y))
                           + coeficiente(estaticos, sh, 13) * ( 1.4453057213 * z * (x * x - y * y))
                           + coeficiente(estaticos, sh, 14) * (-0.5900435899 * x * (x * x - 3.0 * y * y));
                }
                s.color = clamp(color, 0.0, 1.0);
                return s;
            }

            fragment float4 frag(Salida s [[stage_in]]) {
                float2 desplazamiento = s.desplazamiento;
                float potencia = s.covarianzaInversa.x * desplazamiento.x * desplazamiento.x
                               + 2.0 * s.covarianzaInversa.y * desplazamiento.x * desplazamiento.y
                               + s.covarianzaInversa.z * desplazamiento.y * desplazamiento.y;
                if (potencia < 0.0 || potencia > 9.0) discard_fragment();
                float alfa = min(0.99, s.opacidad * exp(-0.5 * potencia));
                if (alfa < 0.003) discard_fragment();
                return float4(s.color * alfa, alfa);
            }
            """
            guard let libreria = try? device.makeLibrary(source: fuente, options: nil),
                  let vertex = libreria.makeFunction(name: "vert"),
                  let fragment = libreria.makeFunction(name: "frag") else {
                comunicarError(TextosZona02c.t("visor3d.error.sombreador"))
                return
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            do {
                pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                comunicarError(TextosZona02c.t("visor3d.error.canalizacion", error.localizedDescription))
                return
            }
            aplicarFondo(fondo)
        }

        func actualizar(nube: NubeSplat?, camara: Camara3D?, fondo: Color, reinicio: Int,
                        prepararEnSegundoPlano: Bool = true) {
            aplicarFondo(fondo)
            let cambioCamara = self.camara != camara
            self.camara = camara
            self.nube = nube
            guard let nube, nube.cantidad > 0 else {
                cancelarIndicadores()
                invalidarProyeccion()
                colaProyeccion.almacen?.invalidarActual()
                frame = nil
                metricasActuales = nil
                identificadorNube = nil
                camaraAplicada = false
                proyeccionInicialEnCurso = false
                limpiarError()
                return
            }
            let bytesEstaticos = nube.cantidad.multipliedReportingOverflow(by: 49 * MemoryLayout<Float>.size)
            let bytesDinamicos = nube.cantidad.multipliedReportingOverflow(by: 9 * MemoryLayout<Float>.size)
            guard !bytesEstaticos.overflow, !bytesDinamicos.overflow, let device,
                  bytesEstaticos.partialValue <= device.maxBufferLength,
                  bytesDinamicos.partialValue <= device.maxBufferLength else {
                comunicarError(TextosZona02c.t("visor3d.error.bufferes"))
                return
            }
            let cambioModelo = identificadorNube != nube.id
            if cambioModelo {
                cancelarIndicadores()
                arrastrePunteroActivo = false
                calidadActual = .completa
                identificadorNube = nube.id
                radioNube = max(0.05, nube.cajaEnvolventeRobusta.radio)
                factorZoomCamara = 1
                colaProyeccion.almacen?.invalidarActual()
                frame = nil
                camaraAplicada = false
                proyeccionInicialEnCurso = false
            }
            let reiniciar = !camaraAplicada || cambioCamara || reinicioAplicado != reinicio
            if reiniciar {
                reinicioAplicado = reinicio
                ajustarEncuadre(ancho: view?.drawableSize.width ?? 0,
                                alto: view?.drawableSize.height ?? 0,
                                cargarOrientacion: true)
            }
            guard pipeline != nil else { return }
            limpiarError()
            guard prepararEnSegundoPlano, (cambioModelo || reiniciar),
                  anchoViewport > 1, altoViewport > 1 else { return }
            if frame == nil { _ = prepararProyeccionInicial() }
            else { _ = solicitarProyeccion() }
        }

        func detener() {
            cancelarIndicadores()
            view?.isPaused = true
            view?.delegate = nil
            view?.alPrepararViewport = nil
            view?.alArrastrar = nil
            view?.alDesplazar = nil
            view?.alIniciarArrastre = nil
            view?.alFinalizarArrastre = nil
            view?.alReiniciar = nil
            view?.alReencuadrar = nil
            invalidarProyeccion()
            proyeccionInicialEnCurso = false
            colaProyeccion.almacen?.invalidarActual()
            frame = nil
            nube = nil
            vistaOffscreen = nil
            texturaOffscreen = nil
            cola = nil
        }

        /// Ejecuta el mismo pipeline del visor en una textura CPU-legible.
        /// Se usa para evidencia reproducible y no necesita ventana visible.
        func renderizarOffscreen(
            nube: NubeSplat,
            camara: Camara3D?,
            ancho: Int,
            alto: Int,
            fondo: Color,
            calidad: CalidadSplat = .completa
        ) async throws -> MTLTexture {
            let superficie = try await prepararVistaOffscreen(nube: nube, camara: camara,
                                                               ancho: ancho, alto: alto, fondo: fondo,
                                                               calidad: calidad)
            guard let device = superficie.device else { throw ErrorRenderizado3DOffscreen.metalNoDisponible }

            let textura: MTLTexture
            if let existente = texturaOffscreen, existente.width == ancho, existente.height == alto,
               existente.pixelFormat == superficie.colorPixelFormat {
                textura = existente
            } else {
                let destino = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: superficie.colorPixelFormat,
                    width: ancho,
                    height: alto,
                    mipmapped: false
                )
                destino.storageMode = .shared
                destino.usage = [.renderTarget, .shaderRead]
                guard let creada = device.makeTexture(descriptor: destino) else {
                    throw ErrorRenderizado3DOffscreen.textura
                }
                texturaOffscreen = creada
                textura = creada
            }

            let pase = MTLRenderPassDescriptor()
            pase.colorAttachments[0].texture = textura
            pase.colorAttachments[0].loadAction = .clear
            pase.colorAttachments[0].storeAction = .store
            pase.colorAttachments[0].clearColor = ResolutorFondoMetal.clearColor(
                fondo, apariencia: superficie.effectiveAppearance
            )
            guard renderizar(
                en: pase,
                ancho: Float(ancho),
                alto: Float(alto),
                drawable: nil,
                esperar: true
            ) else {
                throw ErrorRenderizado3DOffscreen.comando
            }
            return textura
        }

        /// Mide proyección y ordenación sin hacer una captura de salida.
        func medirPreparacionOffscreen(
            nube: NubeSplat,
            camara: Camara3D?,
            ancho: Int,
            alto: Int,
            fondo: Color,
            calidad: CalidadSplat = .completa
        ) async throws -> MetricasSplat {
            let superficie = try await prepararVistaOffscreen(nube: nube, camara: camara,
                                                               ancho: ancho, alto: alto, fondo: fondo,
                                                               calidad: calidad)
            guard let metricas = metricasActuales else { throw ErrorRenderizado3DOffscreen.pipeline }
            superficie.delegate = nil
            vistaOffscreen = nil
            view = nil
            texturaOffscreen = nil
            colaProyeccion.almacen?.invalidarActual()
            frame = nil
            self.nube = nil
            return metricas
        }

        private func prepararVistaOffscreen(
            nube: NubeSplat,
            camara: Camara3D?,
            ancho: Int,
            alto: Int,
            fondo: Color,
            calidad: CalidadSplat
        ) async throws -> VisorMTKView {
            let cantidadPixeles = ancho.multipliedReportingOverflow(by: alto)
            guard ancho > 0, alto > 0, ancho <= 4096, alto <= 4096,
                  !cantidadPixeles.overflow, cantidadPixeles.partialValue <= 16_777_216 else {
                throw ErrorRenderizado3DOffscreen.dimensiones
            }
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw ErrorRenderizado3DOffscreen.metalNoDisponible
            }
            let superficie: VisorMTKView
            if let existente = vistaOffscreen,
               existente.device === device,
               existente.drawableSize == CGSize(width: ancho, height: alto) {
                superficie = existente
                view = superficie
                superficie.delegate = self
                aplicarFondo(fondo)
            } else {
                superficie = VisorMTKView(frame: CGRect(x: 0, y: 0, width: ancho, height: alto),
                                           device: device)
                superficie.colorPixelFormat = .bgra8Unorm
                superficie.drawableSize = CGSize(width: ancho, height: alto)
                if pipeline == nil {
                    instalar(superficie, fondo: fondo)
                } else {
                    view = superficie
                    superficie.delegate = self
                    aplicarFondo(fondo)
                }
                vistaOffscreen = superficie
            }
            calidadActual = calidad
            cancelarIndicadores()
            actualizar(nube: nube, camara: camara, fondo: fondo, reinicio: reinicioAplicado,
                       prepararEnSegundoPlano: false)
            try await prepararFueraDelHiloPrincipal(ancho: Float(ancho), alto: Float(alto))
            guard pipeline != nil, frame != nil, cola != nil else {
                throw ErrorRenderizado3DOffscreen.pipeline
            }
            return superficie
        }

        private func prepararFueraDelHiloPrincipal(ancho: Float, alto: Float) async throws {
            guard let nube, let dispositivoCompartido else { throw ErrorPreparacionSplat.nubeInvalida }
            let estado = colaProyeccion
            let generacion = estado.siguienteGeneracion()
            let solicitud = crearSolicitud(nube: nube, ancho: ancho, alto: alto,
                                           generacion: generacion, calidad: calidadActual)
            let preparado = try await Task.detached(priority: .userInitiated) {
                try Self.construirFrame(solicitud, dispositivo: dispositivoCompartido, estado: estado)
            }.value
            guard estado.sigueVigente(generacion) else {
                estado.almacen?.cancelarPreparacion(preparado.ranura)
                throw CancellationError()
            }
            estado.almacen?.publicar(preparado.ranura)
            frame = preparado
            metricasActuales = preparado.metricas
        }

        private func aplicarFondo(_ color: Color) {
            guard let view else { return }
            view.clearColor = ResolutorFondoMetal.clearColor(color, apariencia: view.effectiveAppearance)
        }

        private var anchoViewport: Float { Float(view?.drawableSize.width ?? 0) }
        private var altoViewport: Float { Float(view?.drawableSize.height ?? 0) }

        private func ajustarEncuadre(ancho: CGFloat, alto: CGFloat, cargarOrientacion: Bool) {
            guard let nube else { return }
            if cargarOrientacion {
                if let fov = camara?.fov, fov.isFinite { fovGrados = min(100, max(20, Float(fov))) }
                else { fovGrados = 50 }
                if let yaw = camara?.yaw, yaw.isFinite { self.yaw = Float(yaw) }
                else { self.yaw = .pi }
                if let pitch = camara?.pitch, pitch.isFinite { self.pitch = min(1.45, max(-1.45, Float(pitch))) }
                else { self.pitch = 0 }
                if let roll = camara?.roll, roll.isFinite { self.roll = Float(roll) }
                else { self.roll = 0 }
                if let componentes = camara?.objetivo, componentes.count >= 3,
                   componentes.prefix(3).allSatisfy(\.isFinite) {
                    objetivoCamara = SIMD3<Float>(Float(componentes[0]), Float(componentes[1]), Float(componentes[2]))
                } else {
                    objetivoCamara = nil
                }
            }
            guard ancho.isFinite, alto.isFinite, ancho > 1, alto > 1 else {
                camaraAplicada = false
                return
            }
            let caja = nube.cajaEnvolventeRobusta
            radioNube = max(0.05, caja.radio <= 0.01 ? nube.radio : caja.radio)
            objetivo = caja.centro
            let relacion = Float(ancho / alto)
            let ejeZ = direccionCamara
            let (ejeX, ejeY) = ejesCamaraSplat(direccion: ejeZ, roll: roll)
            distanciaEncuadre = caja.distanciaDeEncuadre(
                objetivo: objetivo, direccion: ejeZ, ejeHorizontal: ejeX, ejeVertical: ejeY,
                fovGrados: fovGrados, aspecto: relacion, ocupacion: 0.70
            )
            if caja.radio <= 0.01 {
                distanciaEncuadre = max(distanciaEncuadre,
                                        nube.radio / max(0.08, sin(fovGrados * .pi / 360) * 0.70))
            }
            if cargarOrientacion {
                factorZoomCamara = 1
            }
            distancia = min(distanciaEncuadre * 8,
                            max(radioNube * 1.05, distanciaEncuadre * factorZoomCamara))
            camaraAplicada = true
        }

        /// Aplica una orden de los controles visibles del visor. Cada orden se
        /// ejecuta una vez: el zoom y el encuadre usan las mismas operaciones
        /// que el teclado y el ratón.
        func aplicar(orden: OrdenVisorSplat?) {
            guard let orden, orden.id != ordenAplicada, view != nil else { return }
            ordenAplicada = orden.id
            switch orden.tipo {
            case .reencuadrar: reencuadrar()
            case .reiniciar: reiniciarVista()
            case .acercar: acercar(-60)
            case .alejar: acercar(60)
            }
        }

        private func orbitar(_ deltaX: CGFloat, _ deltaY: CGFloat) {
            yaw -= Float(deltaX) * 0.008
            pitch = max(-1.48, min(1.48, pitch + Float(deltaY) * 0.008))
            solicitarProyeccion(calidad: .interactiva, restaurarTrasMovimiento: true)
        }

        private func desplazar(_ deltaX: CGFloat, _ deltaY: CGFloat) {
            guard let view else { return }
            let ejeZ = direccionCamara
            let (ejeX, ejeY) = ejesCamaraSplat(direccion: ejeZ, roll: roll)
            let altura = Float(max(1, view.bounds.height))
            let unidadesPorPixel = 2 * distancia * tan(fovGrados * .pi / 360) / altura
            objetivo -= ejeX * Float(deltaX) * unidadesPorPixel
            objetivo += ejeY * Float(deltaY) * unidadesPorPixel
            solicitarProyeccion(calidad: .interactiva, restaurarTrasMovimiento: true)
        }

        private func acercar(_ delta: CGFloat) {
            guard view != nil else { return }
            let factor = exp(-Float(delta) * 0.012)
            distancia = min(distanciaEncuadre * 8, max(radioNube * 1.05, distancia * factor))
            factorZoomCamara = distancia / max(0.05, distanciaEncuadre)
            solicitarProyeccion(calidad: .interactiva, restaurarTrasMovimiento: true)
        }

        private func reiniciarVista() {
            factorZoomCamara = 1
            ajustarEncuadre(ancho: CGFloat(anchoViewport), alto: CGFloat(altoViewport), cargarOrientacion: true)
            if frame == nil { _ = prepararProyeccionInicial() }
            else { _ = solicitarProyeccion(calidad: .completa) }
        }

        private func reencuadrar() {
            factorZoomCamara = 1
            ajustarEncuadre(ancho: CGFloat(anchoViewport), alto: CGFloat(altoViewport), cargarOrientacion: false)
            if frame == nil { _ = prepararProyeccionInicial() }
            else { _ = solicitarProyeccion(calidad: .completa) }
        }

        private func prepararProyeccionInicial() -> Bool {
            if frame != nil || proyeccionInicialEnCurso { return true }
            guard pipeline != nil, nube != nil,
                  anchoViewport > 1, altoViewport > 1 else { return false }
            ajustarEncuadre(ancho: CGFloat(anchoViewport), alto: CGFloat(altoViewport),
                            cargarOrientacion: !camaraAplicada)
            guard solicitarProyeccion(calidad: .completa) else { return false }
            proyeccionInicialEnCurso = true
            return true
        }

        private func iniciarArrastrePuntero() {
            arrastrePunteroActivo = true
#if DEBUG || BRIDA_PRUEBAS
            let rutaConfigurada = ProcessInfo.processInfo.environment["O3H_FRAME_TIMING_PATH"]
                .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            let ruta = rutaConfigurada ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("o3h-frame-times-\(ProcessInfo.processInfo.processIdentifier).json")
            let fpsObjetivo = min(120, max(60, view?.window?.screen?.maximumFramesPerSecond ?? 60))
            view?.preferredFramesPerSecond = fpsObjetivo
            medidorCuadros.iniciar(ruta: ruta, fpsObjetivo: fpsObjetivo)
#endif
            view?.isPaused = false
            tareaRestauracionCompleta?.cancel()
            tareaRestauracionCompleta = nil
            solicitarProyeccion(calidad: .interactiva)
        }

        private func finalizarArrastrePuntero() {
            arrastrePunteroActivo = false
#if DEBUG || BRIDA_PRUEBAS
            let sigueMidiendo = medidorCuadros.estaMidiendo
            if !sigueMidiendo { view?.preferredFramesPerSecond = 60 }
            view?.isPaused = !sigueMidiendo
#else
            view?.isPaused = true
#endif
            tareaRestauracionCompleta?.cancel()
            tareaRestauracionCompleta = nil
            solicitarProyeccion(calidad: .completa)
        }

        private var direccionCamara: SIMD3<Float> {
            SIMD3<Float>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        }

        private func crearSolicitud(nube: NubeSplat, ancho: Float, alto: Float,
                                    generacion: UInt64, calidad: CalidadSplat) -> SolicitudProyeccionSplat {
            SolicitudProyeccionSplat(
                nube: nube,
                camara: CamaraProyeccionSplat(objetivo: objetivo, direccion: direccionCamara, roll: roll,
                                              distancia: distancia, fovGrados: fovGrados,
                                              ancho: ancho, alto: alto, generacion: generacion),
                calidad: calidad
            )
        }

        @discardableResult
        private func solicitarProyeccion(calidad: CalidadSplat? = nil,
                                         restaurarTrasMovimiento: Bool = false) -> Bool {
            if let calidad { calidadActual = calidad }
            if restaurarTrasMovimiento, !arrastrePunteroActivo { programarRestauracionCompleta() }
            guard let nube, view != nil, let dispositivoCompartido,
                  anchoViewport > 1, altoViewport > 1, pipeline != nil else {
                ocultarIndicadorCarga()
                return false
            }
            ocultarIndicadorCarga()
            let estado = colaProyeccion
            estado.bloqueo.lock()
            estado.generacion &+= 1
            estado.solicitud = crearSolicitud(nube: nube, ancho: anchoViewport, alto: altoViewport,
                                              generacion: estado.generacion, calidad: calidadActual)
            let iniciar = !estado.procesando
            estado.procesando = true
            estado.bloqueo.unlock()
            os_signpost(.event, log: SignpostsVisorSplat.log, name: "solicitarProyeccion")
            guard iniciar else { return true }
            let coordinadorDebil = ReferenciaDebilCoordinadorSplat(self)
            estado.cola.async { [coordinadorDebil, estado, dispositivoCompartido] in
                Self.procesarCola(
                    estado,
                    dispositivo: dispositivoCompartido,
                    alIniciarPreparacion: { generacion, calidadCompleta in
                        guard calidadCompleta else { return }
                        Task { @MainActor in
                            coordinadorDebil.valor?.mostrarIndicadorPreparacion(
                                generacion: generacion,
                                calidadCompleta: calidadCompleta
                            )
                        }
                    }
                ) { resultado, generacion in
                    Task { @MainActor in
                        coordinadorDebil.valor?.publicar(resultado, generacion: generacion)
                    }
                }
            }
            return true
        }

        private func publicar(_ resultado: Result<FrameSplatPreparado, ErrorPreparacionSplat>, generacion: UInt64) {
            os_signpost(.event, log: SignpostsVisorSplat.log, name: "publicar")
            let estado = colaProyeccion
            estado.bloqueo.lock()
            let sigueVigente = estado.generacion == generacion
            estado.bloqueo.unlock()
            guard sigueVigente else {
                if case .success(let preparado) = resultado {
                    estado.almacen?.cancelarPreparacion(preparado.ranura)
                }
                return
            }
            ultimaGeneracionPublicada = generacion
            switch resultado {
            case .success(let preparado):
                estado.almacen?.publicar(preparado.ranura)
                frame = preparado
                metricasActuales = preparado.metricas
                proyeccionInicialEnCurso = false
                ocultarIndicadorCarga()
                limpiarError()
                view?.setNeedsDisplay(view?.bounds ?? .zero)
            case .failure(let error):
                proyeccionInicialEnCurso = false
                comunicarError(error.localizedDescription)
            }
        }

        private func invalidarProyeccion() {
            let estado = colaProyeccion
            estado.bloqueo.lock()
            estado.generacion &+= 1
            estado.solicitud = nil
            estado.bloqueo.unlock()
        }

        private func comunicarError(_ detalle: String) {
            ocultarIndicadorCarga()
            Task { @MainActor [weak self] in self?.error.wrappedValue = detalle }
        }

        private func limpiarError() {
            guard error.wrappedValue != nil else { return }
            Task { @MainActor [weak self] in self?.error.wrappedValue = nil }
        }

        private func mostrarIndicadorPreparacion(generacion: UInt64, calidadCompleta: Bool) {
            guard calidadCompleta, calidadActual == .completa,
                  ultimaGeneracionPublicada != generacion,
                  colaProyeccion.sigueVigente(generacion) else { return }
            mostrandoCargaLenta.wrappedValue = true
        }

        private func ocultarIndicadorCarga() {
            if mostrandoCargaLenta.wrappedValue { mostrandoCargaLenta.wrappedValue = false }
        }

        private func programarRestauracionCompleta() {
            tareaRestauracionCompleta?.cancel()
            tareaRestauracionCompleta = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 140_000_000) }
                catch { return }
                guard let self, !Task.isCancelled, !self.arrastrePunteroActivo else { return }
                self.solicitarProyeccion(calidad: .completa)
            }
        }

        private func cancelarIndicadores() {
            tareaRestauracionCompleta?.cancel()
            tareaRestauracionCompleta = nil
            if mostrandoCargaLenta.wrappedValue { mostrandoCargaLenta.wrappedValue = false }
        }

        private nonisolated static func procesarCola(
            _ estado: ColaProyeccionSplat,
            dispositivo: DispositivoMetalCompartido,
            alIniciarPreparacion: @escaping @Sendable (UInt64, Bool) -> Void,
            publicar: @escaping @Sendable (Result<FrameSplatPreparado, ErrorPreparacionSplat>, UInt64) -> Void
        ) {
            while true {
                estado.bloqueo.lock()
                guard let solicitud = estado.solicitud else {
                    estado.procesando = false
                    estado.bloqueo.unlock()
                    return
                }
                estado.solicitud = nil
                estado.bloqueo.unlock()

                alIniciarPreparacion(
                    solicitud.camara.generacion,
                    solicitud.calidad == .completa
                )
                let resultado: Result<FrameSplatPreparado, ErrorPreparacionSplat>
                do { resultado = .success(try construirFrame(solicitud, dispositivo: dispositivo, estado: estado)) }
                catch { resultado = .failure(.fallo(error.localizedDescription)) }
                estado.bloqueo.lock()
                let vigente = estado.generacion == solicitud.camara.generacion
                estado.bloqueo.unlock()
                if vigente {
                    publicar(resultado, solicitud.camara.generacion)
                } else if case .success(let preparado) = resultado {
                    estado.almacen?.cancelarPreparacion(preparado.ranura)
                }
            }
        }

        private nonisolated static func construirFrame(
            _ solicitud: SolicitudProyeccionSplat,
            dispositivo: DispositivoMetalCompartido,
            estado: ColaProyeccionSplat? = nil
        ) throws -> FrameSplatPreparado {
            let inicio = DispatchTime.now().uptimeNanoseconds
            let nube = solicitud.nube
            let camara = solicitud.camara
            guard nube.posiciones.count == nube.cantidad * 3,
                  nube.colores.count == nube.cantidad * 3,
                  nube.opacidad.count == nube.cantidad,
                  nube.escalas.count == nube.cantidad * 3,
                  nube.rotaciones.count == nube.cantidad * 4,
                  nube.coeficientesSH.isEmpty || nube.coeficientesSH.count == nube.cantidad * 45,
                  camara.ancho > 1, camara.alto > 1, camara.fovGrados.isFinite,
                  camara.distancia.isFinite, camara.distancia > 0 else {
                throw ErrorPreparacionSplat.nubeInvalida
            }
            let almacen = estado?.almacen ?? AlmacenBuffersSplat(dispositivo: dispositivo)
            let cantidadProyectada = nube.cantidad
            guard cantidadProyectada > 0 else { throw ErrorPreparacionSplat.nubeInvalida }
            let (bufferEstatico, _) = try almacen.obtenerEstaticos(
                nube, estado: estado, generacion: camara.generacion
            )
            let reserva = try almacen.reservar(cantidad: cantidadProyectada)
            let salida = reserva.dinamicos.contents().assumingMemoryBound(to: Float.self)
            let cajaOrden = estado?.orden ?? BufferOrdenSplat()
            if cajaOrden.identificadorNube != nube.id {
                cajaOrden.identificadorNube = nube.id
                cajaOrden.indicesOrdenados.removeAll(keepingCapacity: true)
                cajaOrden.framesDesdeOrdenacion = 0
            }
            cajaOrden.registros.removeAll(keepingCapacity: true)
            if cajaOrden.registros.capacity < cantidadProyectada {
                cajaOrden.registros.reserveCapacity(cantidadProyectada)
            }
            if cajaOrden.visibilidad.count != cantidadProyectada {
                cajaOrden.visibilidad = [UInt8](repeating: 0, count: cantidadProyectada)
            } else {
                for indice in cajaOrden.visibilidad.indices { cajaOrden.visibilidad[indice] = 0 }
            }
            let ejeZ = camara.direccion
            let (ejeX, ejeY) = ejesCamaraSplat(direccion: ejeZ, roll: camara.roll)
            let tangente = tan(camara.fovGrados * .pi / 360)
            let focal = camara.alto / (2 * tangente)
            let camaraPosicion = camara.objetivo + ejeZ * camara.distancia
            let planoCercano = max(0.001, camara.distancia * 0.001)
            let planoLejano = camara.distancia + max(0.05, nube.radio * 4)
            var mayores64 = 0
            var visiblesMayores64 = 0

            do {
                let inicioProyeccion = DispatchTime.now().uptimeNanoseconds
                for posicion in 0..<cantidadProyectada {
                    if posicion.isMultiple(of: 1024), let estado {
                        estado.bloqueo.lock()
                        let cancelada = estado.generacion != camara.generacion
                        estado.bloqueo.unlock()
                        if cancelada { throw CancellationError() }
                    }
                    let indice = posicion
                    let indiceBuffer = posicion
                    let base = indice * 3
                    let centro = SIMD3<Float>(nube.posiciones[base], nube.posiciones[base + 1], nube.posiciones[base + 2])
                    let delta = centro - camara.objetivo
                    let profundidad = camara.distancia - simd_dot(delta, ejeZ)
                    let escalaBase = indice * 3
                    let sx = exp(nube.escalas[escalaBase])
                    let sy = exp(nube.escalas[escalaBase + 1])
                    let sz = exp(nube.escalas[escalaBase + 2])
                    let rotBase = indice * 4
                    let qx = nube.rotaciones[rotBase]
                    let qy = nube.rotaciones[rotBase + 1]
                    let qz = nube.rotaciones[rotBase + 2]
                    let qw = nube.rotaciones[rotBase + 3]
                    let rotX = SIMD3<Float>(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy + qw * qz),
                                            2 * (qx * qz - qw * qy))
                    let rotY = SIMD3<Float>(2 * (qx * qy - qw * qz), 1 - 2 * (qx * qx + qz * qz),
                                            2 * (qy * qz + qw * qx))
                    let rotZ = SIMD3<Float>(2 * (qx * qz + qw * qy), 2 * (qy * qz - qw * qx),
                                            1 - 2 * (qx * qx + qy * qy))
                    let vX = sx * sx
                    let vY = sy * sy
                    let vZ = sz * sz
                    func covarianza(_ vector: SIMD3<Float>) -> SIMD3<Float> {
                        rotX * (simd_dot(rotX, vector) * vX)
                        + rotY * (simd_dot(rotY, vector) * vY)
                        + rotZ * (simd_dot(rotZ, vector) * vZ)
                    }
                    let profundidadSigma = sqrt(max(0, simd_dot(ejeZ, covarianza(ejeZ))))
                    guard profundidadSigma.isFinite else { continue }
                    let radioProfundidad = profundidadSigma * 3
                    guard profundidad + radioProfundidad > planoCercano,
                          profundidad - radioProfundidad < planoLejano else { continue }
                    let profundidadProyectada = min(planoLejano, max(planoCercano, profundidad))
                    let camX = simd_dot(delta, ejeX)
                    let camY = simd_dot(delta, ejeY)
                    let px = camara.ancho * 0.5 + focal * camX / profundidadProyectada
                    let py = camara.alto * 0.5 - focal * camY / profundidadProyectada
                    let jx = ejeX * (focal / profundidadProyectada)
                        + ejeZ * (focal * camX / (profundidadProyectada * profundidadProyectada))
                    let jy = ejeY * (-focal / profundidadProyectada)
                        - ejeZ * (focal * camY / (profundidadProyectada * profundidadProyectada))
                    let covX = covarianza(jx)
                    let covY = covarianza(jy)
                    let a = simd_dot(jx, covX) + 0.3
                    let b = simd_dot(jx, covY)
                    let c = simd_dot(jy, covY) + 0.3
                    let determinante = a * c - b * b
                    guard determinante > 1e-8, determinante.isFinite else { continue }
                    let eigenMayor = max(0.3, (a + c) * 0.5
                                         + sqrt(max(0, (a - c) * (a - c) * 0.25 + b * b)))
                    let radioPixeles = sqrt(eigenMayor) * 3
                    guard radioPixeles.isFinite, px.isFinite, py.isFinite else { continue }
                    let supera64 = radioPixeles * 2 > 64
                    if supera64 { mayores64 += 1 }
                    guard px + radioPixeles > 0, px - radioPixeles < camara.ancho,
                          py + radioPixeles > 0, py - radioPixeles < camara.alto else { continue }
                    if supera64 { visiblesMayores64 += 1 }
                    let inversa = SIMD3<Float>(c / determinante, -b / determinante, a / determinante)
                    let direccion = simd_normalize(centro - camaraPosicion)
                    let inicioSplat = indiceBuffer * 9
                    salida[inicioSplat] = px / camara.ancho * 2 - 1
                    salida[inicioSplat + 1] = 1 - py / camara.alto * 2
                    salida[inicioSplat + 2] = radioPixeles
                    salida[inicioSplat + 3] = inversa.x
                    salida[inicioSplat + 4] = inversa.y
                    salida[inicioSplat + 5] = inversa.z
                    salida[inicioSplat + 6] = direccion.x
                    salida[inicioSplat + 7] = direccion.y
                    salida[inicioSplat + 8] = direccion.z
                    cajaOrden.visibilidad[indiceBuffer] = 1
                    cajaOrden.registros.append(RegistroOrdenSplat(profundidad: profundidad,
                                                                  indice: UInt32(indiceBuffer)))
                }
                let finProyeccion = DispatchTime.now().uptimeNanoseconds
                let ordenVigente = cajaOrden.indicesOrdenados.count == cajaOrden.registros.count
                    && cajaOrden.indicesOrdenados.allSatisfy {
                        Int($0) < cajaOrden.visibilidad.count && cajaOrden.visibilidad[Int($0)] == 1
                    }
                let intervaloOrdenacion = solicitud.calidad == .interactiva ? 3 : 1
                // El gesto conserva la nube entera; solo reutiliza el orden durante dos frames.
                if !ordenVigente || cajaOrden.framesDesdeOrdenacion >= intervaloOrdenacion - 1 {
                    cajaOrden.registros.sort { $0.profundidad > $1.profundidad }
                    cajaOrden.indicesOrdenados = cajaOrden.registros.map(\.indice)
                    cajaOrden.framesDesdeOrdenacion = 0
                } else {
                    cajaOrden.framesDesdeOrdenacion += 1
                }
                let destinos = reserva.orden.contents().assumingMemoryBound(to: UInt32.self)
                for (posicion, indice) in cajaOrden.indicesOrdenados.enumerated() {
                    destinos[posicion] = indice
                }
                let finOrdenacion = DispatchTime.now().uptimeNanoseconds
                let milisegundos = Double(finOrdenacion - inicio) / 1_000_000
                let metricas = MetricasSplat(
                    gaussianos: nube.cantidad,
                    gaussianosProyectados: cantidadProyectada,
                    visibles: cajaOrden.registros.count,
                    calidad: solicitud.calidad,
                    mayoresDe64Px: mayores64,
                    visiblesMayoresDe64Px: visiblesMayores64,
                    proyeccionEnHiloPrincipal: Thread.isMainThread,
                    preparacionMilisegundos: milisegundos,
                    proyeccionMilisegundos: Double(finProyeccion - inicioProyeccion) / 1_000_000,
                    ordenacionMilisegundos: Double(finOrdenacion - finProyeccion) / 1_000_000,
                    buffersCreados: almacen.cantidadBuffersCreados(),
                    gpuMilisegundos: nil
                )
                return FrameSplatPreparado(estaticos: bufferEstatico, dinamicos: reserva.dinamicos,
                                           orden: reserva.orden, ranura: reserva.indice,
                                           cantidad: cajaOrden.registros.count, metricas: metricas,
                                           generacion: camara.generacion)
            } catch {
                almacen.cancelarPreparacion(reserva.indice)
                throw error
            }
        }
    }
}

extension VisorSplatMetal.Coordinator: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        ajustarEncuadre(ancho: size.width, alto: size.height, cargarOrientacion: !camaraAplicada)
        if frame == nil { _ = prepararProyeccionInicial() }
        else { _ = solicitarProyeccion() }
        view.setNeedsDisplay(view.bounds)
    }

    func draw(in view: MTKView) {
#if DEBUG || BRIDA_PRUEBAS
        let inicioCuadro = DispatchTime.now().uptimeNanoseconds
        defer {
            let medicionTerminada = medidorCuadros.registrar(
                inicioCuadro: inicioCuadro,
                finCallback: DispatchTime.now().uptimeNanoseconds
            )
            if medicionTerminada {
                view.preferredFramesPerSecond = 60
                if !arrastrePunteroActivo { view.isPaused = true }
            }
        }
#endif
        os_signpost(.event, log: SignpostsVisorSplat.log, name: "draw")
        guard let vistaMetal = view as? VisorMTKView,
              self.view === vistaMetal,
              let capa = vistaMetal.layer as? CAMetalLayer else { return }
        guard !solicitudDrawablePendiente else {
            redibujoPendiente = true
            return
        }
        solicitudDrawablePendiente = true

        let capaCompartida = CapaMetalCompartidaSplat(capa)
        let vistaDebil = ReferenciaDebilVistaSplat(vistaMetal)
        let coordinadorDebil = ReferenciaDebilCoordinadorSplat(self)
        // nextDrawable puede esperar a Core Animation; esta reserva vive fuera del hilo de AppKit.
        colaSolicitudDrawable.async {
            let identificador = OSSignpostID(log: SignpostsVisorSplat.log)
            os_signpost(.begin, log: SignpostsVisorSplat.log,
                        name: "esperaDrawable", signpostID: identificador)
            let drawable = capaCompartida.valor.nextDrawable()
            os_signpost(.end, log: SignpostsVisorSplat.log,
                        name: "esperaDrawable", signpostID: identificador)
            let drawableCompartido = drawable.map(DrawableCompartidoSplat.init)
            Task { @MainActor in
                guard let coordinador = coordinadorDebil.valor,
                      let vista = vistaDebil.valor else { return }
                coordinador.completarDibujo(drawableCompartido, en: vista)
            }
        }
    }

    private func completarDibujo(_ drawable: DrawableCompartidoSplat?, en view: MTKView) {
        defer {
            solicitudDrawablePendiente = false
            let solicitarOtro = redibujoPendiente
            redibujoPendiente = false
            if solicitarOtro { view.setNeedsDisplay(view.bounds) }
        }
        guard let drawable else { return }

        let textura = drawable.valor.texture
        let descriptor = MTLRenderPassDescriptor()
        guard let color = descriptor.colorAttachments[0] else { return }
        if view.sampleCount == 1 {
            color.texture = textura
            color.storeAction = .store
        } else {
            guard let multisample = view.multisampleColorTexture else { return }
            color.texture = multisample
            color.resolveTexture = textura
            color.storeAction = .multisampleResolve
        }
        color.loadAction = .clear
        color.clearColor = view.clearColor
        _ = renderizar(en: descriptor, ancho: Float(textura.width), alto: Float(textura.height),
                       drawable: drawable.valor, esperar: false)
    }

    private func renderizar(
        en descriptor: MTLRenderPassDescriptor,
        ancho: Float,
        alto: Float,
        drawable: CAMetalDrawable?,
        esperar: Bool
    ) -> Bool {
        guard let pipeline, let cola, let nube else { return false }
        if esperar { buffersEnVuelo.wait() }
        else if buffersEnVuelo.wait(timeout: .now()) != .success { return true }
        let frameActivo = frame
        var uniformes = UniformesMetal(gradoSH: UInt32(nube.gradoSH), ancho: ancho, alto: alto)
        guard let comando = cola.makeCommandBuffer(),
              let encoder = comando.makeRenderCommandEncoder(descriptor: descriptor) else {
            buffersEnVuelo.signal()
            return false
        }
        encoder.setRenderPipelineState(pipeline)
        if let frameActivo {
            encoder.setVertexBuffer(frameActivo.dinamicos, offset: 0, index: 0)
            encoder.setVertexBuffer(frameActivo.estaticos, offset: 0, index: 1)
            encoder.setVertexBuffer(frameActivo.orden, offset: 0, index: 2)
        }
        encoder.setVertexBytes(&uniformes, length: MemoryLayout<UniformesMetal>.stride, index: 3)
        if let frameActivo, frameActivo.cantidad > 0 {
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6,
                                   instanceCount: frameActivo.cantidad)
        }
        encoder.endEncoding()
        let generation = frameActivo?.generacion
        let almacén = colaProyeccion.almacen
        if let frameActivo { almacén?.marcarEnVuelo(frameActivo.ranura) }
        comando.addCompletedHandler { [buffersEnVuelo, frameActivo, almacén, weak self] completado in
            _ = frameActivo
            buffersEnVuelo.signal()
            if let frameActivo { almacén?.liberarEnVuelo(frameActivo.ranura) }
            let gpuInicio = completado.gpuStartTime
            let gpuFin = completado.gpuEndTime
            let gpuMilisegundos = (gpuFin - gpuInicio) * 1_000
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let generation, self.frame?.generacion == generation,
                   gpuFin >= gpuInicio, gpuMilisegundos.isFinite {
                    self.metricasActuales?.gpuMilisegundos = gpuMilisegundos
                }
            }
        }
        if let drawable { comando.present(drawable) }
        comando.commit()
        if esperar {
            comando.waitUntilCompleted()
            if comando.gpuEndTime >= comando.gpuStartTime {
                let milisegundos = (comando.gpuEndTime - comando.gpuStartTime) * 1_000
                if milisegundos.isFinite { metricasActuales?.gpuMilisegundos = milisegundos }
            }
            return comando.status == .completed
        }
        return true
    }
}

/// Captura órbita con arrastre izquierdo, paneo con botón derecho y zoom con rueda.
final class VisorMTKView: MTKView {
    var alDesplazar: ((CGPoint, Bool) -> Void)?
    var alArrastrar: ((CGFloat, CGFloat, Bool) -> Void)?
    var alIniciarArrastre: (() -> Void)?
    var alFinalizarArrastre: (() -> Void)?
    var alReiniciar: (() -> Void)?
    var alReencuadrar: (() -> Void)?
    var alPrepararViewport: (() -> Bool)?
    private var arrastreAnterior: NSPoint = .zero
    private var paneoActivo = false
    private var arrastreActivo = false
    private var ultimoViewportNotificado = CGSize.zero
    private var ultimoViewportIntentado = CGSize.zero
    private weak var ultimaVentanaViewport: NSWindow?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window !== ultimaVentanaViewport {
            ultimoViewportIntentado = .zero
            ultimaVentanaViewport = window
        }
        notificarViewportDisponible()
    }

    override func layout() {
        super.layout()
        notificarViewportDisponible()
    }

    func notificarViewportDisponible(reintentar: Bool = false) {
        let tamano = drawableSize
        guard window != nil, bounds.width > 1, bounds.height > 1,
              tamano.width > 1, tamano.height > 1,
              tamano != ultimoViewportNotificado,
              reintentar || tamano != ultimoViewportIntentado else { return }
        ultimoViewportIntentado = tamano
        guard let alPrepararViewport, alPrepararViewport() else { return }
        ultimoViewportNotificado = tamano
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount >= 2 {
            arrastreActivo = false
            paneoActivo = false
            alFinalizarArrastre?()
            alReencuadrar?()
            return
        }
        arrastreActivo = true
        paneoActivo = event.modifierFlags.contains(.option)
        arrastreAnterior = convert(event.locationInWindow, from: nil)
        alIniciarArrastre?()
    }

    override func mouseDragged(with event: NSEvent) { actualizarArrastre(event) }

    override func mouseUp(with event: NSEvent) {
        arrastreActivo = false
        paneoActivo = false
        alFinalizarArrastre?()
    }

    override func rightMouseDown(with event: NSEvent) {
        arrastreActivo = true
        paneoActivo = true
        arrastreAnterior = convert(event.locationInWindow, from: nil)
        alIniciarArrastre?()
    }

    override func rightMouseDragged(with event: NSEvent) { actualizarArrastre(event) }

    override func rightMouseUp(with event: NSEvent) {
        arrastreActivo = false
        paneoActivo = false
        alFinalizarArrastre?()
    }

    override func scrollWheel(with event: NSEvent) {
        let paneo = event.modifierFlags.contains(.shift)
        let delta = CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)
        alDesplazar?(delta, paneo)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            let desplazamiento: CGPoint
            switch event.keyCode {
            case 123: desplazamiento = CGPoint(x: -24, y: 0)
            case 124: desplazamiento = CGPoint(x: 24, y: 0)
            case 125: desplazamiento = CGPoint(x: 0, y: -24)
            case 126: desplazamiento = CGPoint(x: 0, y: 24)
            default: return super.keyDown(with: event)
            }
            alArrastrar?(desplazamiento.x, desplazamiento.y, true)
            return
        }
        switch event.keyCode {
        case 123: alArrastrar?(-18, 0, false)
        case 124: alArrastrar?(18, 0, false)
        case 125: alArrastrar?(0, -18, false)
        case 126: alArrastrar?(0, 18, false)
        case 115: alReiniciar?()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": alReencuadrar?()
            case "0": alReiniciar?()
            case "+", "=": alDesplazar?(CGPoint(x: 0, y: 24), false)
            case "-", "_": alDesplazar?(CGPoint(x: 0, y: -24), false)
            default: return super.keyDown(with: event)
            }
        }
    }

    private func actualizarArrastre(_ event: NSEvent) {
        guard arrastreActivo else { return }
        let punto = convert(event.locationInWindow, from: nil)
        let dx = punto.x - arrastreAnterior.x
        let dy = punto.y - arrastreAnterior.y
        arrastreAnterior = punto
        alArrastrar?(dx, dy, paneoActivo)
    }
}
