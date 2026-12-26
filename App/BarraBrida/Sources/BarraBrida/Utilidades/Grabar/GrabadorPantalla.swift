//
//  GrabadorPantalla.swift — elegir qué se graba y grabarlo, con ScreenCaptureKit
//
//  Lo que se graba se elige en el selector de macOS: Brida solo recibe esa ventana, esa app o esa pantalla, y no necesita permiso
//  para ver las demás.
//

import AppKit
import AVFoundation
import ScreenCaptureKit

/// Lo que se ha elegido en el selector.
struct FuenteGrabacion: @unchecked Sendable {
    enum Clase: String, Sendable { case pantalla, ventana, app }
    let clase: Clase
    /// Su marco en puntos, en las coordenadas globales de Core Graphics.
    let marco: CGRect
    let escala: CGFloat
    /// `nil` en las pruebas. No cambia una vez creado.
    let filtro: SCContentFilter?
}

struct OpcionesGrabacion: Codable, Equatable, Sendable {
    var sonido = true
    var microfono = false
    var clics = false
}

enum ErrorGrabacion: Error, Equatable { case cancelada, sinImagen, sinSitio, detenida, fallo(String) }

@MainActor
protocol GrabadorPantalla: AnyObject {
    /// Se ha parado sin que nadie lo pidiera: se cerró la ventana, se quitó la pantalla o el disco se llenó.
    var alDetenerse: ((ErrorGrabacion) -> Void)? { get set }
    func elegir() async throws -> FuenteGrabacion
    /// `zona`: la parte que se graba, en las mismas coordenadas que `marco`.
    func empezar(_ fuente: FuenteGrabacion, zona: CGRect?, opciones: OpcionesGrabacion, en url: URL) async throws
    /// Cierra el vídeo. `false` si no hay nada guardado.
    func parar() async -> Bool
    /// Deja de elegir o de grabar sin esperar. Lo escrito se puede abrir.
    func soltar()
}

@MainActor
final class GrabadorSistema: NSObject, GrabadorPantalla {
    var alDetenerse: ((ErrorGrabacion) -> Void)?
    private var espera: CheckedContinuation<FuenteGrabacion, any Error>?
    private var flujo: SCStream?
    private var salida: SalidaGrabacion?

    // MARK: Elegir

    func elegir() async throws -> FuenteGrabacion {
        cancelarEleccion()
        let selector = SCContentSharingPicker.shared
        var ajustes = SCContentSharingPickerConfiguration()
        ajustes.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        ajustes.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap(\.self)
        ajustes.allowsChangingSelectedContent = false
        selector.defaultConfiguration = ajustes
        selector.add(self)
        selector.isActive = true
        return try await withCheckedThrowingContinuation { sigue in
            espera = sigue
            selector.present()
        }
    }

    private func elegido(_ resultado: Result<FuenteGrabacion, any Error>) {
        guard let espera else { return }
        self.espera = nil
        espera.resume(with: resultado)
        if (try? resultado.get()) == nil { guardarSelector() }
    }

    private func cancelarEleccion() { elegido(.failure(ErrorGrabacion.cancelada)) }

    /// Sin esto macOS deja su icono en la barra de menús.
    private func guardarSelector() {
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
    }

    // MARK: Grabar

    func empezar(_ fuente: FuenteGrabacion, zona: CGRect?, opciones: OpcionesGrabacion, en url: URL) async throws {
        guard let filtro = fuente.filtro else { throw ErrorGrabacion.sinImagen }
        let ajustes = Self.ajustes(fuente, zona: zona, opciones: opciones)
        let formato = FormatoVideo(ancho: Double(ajustes.width), alto: Double(ajustes.height), conSonido: opciones.sonido || opciones.microfono)
        let escritor = try EscritorVideo(url: url, formato: formato)
        let salida = SalidaGrabacion(escritor: escritor, origenes: Set((opciones.sonido ? [.mac] : []) + (opciones.microfono ? [.voz] : []))) { [weak self] error in
            Task { @MainActor in self?.detenida(error) }
        }
        let flujo = SCStream(filter: filtro, configuration: ajustes, delegate: salida)
        try flujo.addStreamOutput(salida, type: .screen, sampleHandlerQueue: escritor.cola)
        if opciones.sonido { try flujo.addStreamOutput(salida, type: .audio, sampleHandlerQueue: escritor.cola) }
        if opciones.microfono { try flujo.addStreamOutput(salida, type: .microphone, sampleHandlerQueue: escritor.cola) }
        self.flujo = flujo
        self.salida = salida
        do { try await flujo.startCapture() } catch {
            _ = await cerrar()
            throw ErrorGrabacion.fallo(error.localizedDescription)
        }
        // Si se ha soltado mientras macOS lo ponía en marcha, pararlo entonces no valió: se para ahora, o grabaría sin aviso.
        guard self.flujo === flujo else {
            try? await flujo.stopCapture()
            throw ErrorGrabacion.cancelada
        }
    }

    static func ajustes(_ fuente: FuenteGrabacion, zona: CGRect?, opciones: OpcionesGrabacion) -> SCStreamConfiguration {
        let ajustes = SCStreamConfiguration(), marco = zona?.intersection(fuente.marco) ?? fuente.marco
        let formato = FormatoVideo(ancho: marco.width * fuente.escala, alto: marco.height * fuente.escala, conSonido: opciones.sonido)
        ajustes.width = formato.ancho
        ajustes.height = formato.alto
        if zona != nil { ajustes.sourceRect = marco.offsetBy(dx: -fuente.marco.minX, dy: -fuente.marco.minY) }
        ajustes.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        ajustes.queueDepth = 6
        ajustes.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ajustes.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        ajustes.colorSpaceName = CGColorSpace.itur_709
        ajustes.showsCursor = true
        ajustes.showMouseClicks = opciones.clics
        ajustes.capturesAudio = opciones.sonido
        ajustes.excludesCurrentProcessAudio = true
        ajustes.sampleRate = Int(MezclaVoz.frecuencia)
        ajustes.channelCount = 2
        ajustes.captureMicrophone = opciones.microfono
        return ajustes
    }

    func parar() async -> Bool {
        try? await flujo?.stopCapture()
        return await cerrar()
    }

    private func cerrar() async -> Bool {
        flujo = nil
        guardarSelector()
        guard let salida else { return false }
        self.salida = nil
        return await salida.acabar()
    }

    private func detenida(_ error: ErrorGrabacion) { if salida != nil { alDetenerse?(error) } }

    func soltar() {
        cancelarEleccion()
        // También con la fuente ya elegida: si no, su icono se queda en la barra de menús.
        guard flujo != nil || salida != nil else { return guardarSelector() }
        Task { _ = await parar() }
    }
}

extension GrabadorSistema: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let clase: FuenteGrabacion.Clase = switch filter.style {
        case .display: .pantalla
        case .application: .app
        default: .ventana
        }
        let fuente = FuenteGrabacion(clase: clase, marco: filter.contentRect, escala: CGFloat(filter.pointPixelScale), filtro: filter)
        Task { @MainActor in self.elegido(.success(fuente)) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.elegido(.failure(ErrorGrabacion.cancelada)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let texto = error.localizedDescription
        Task { @MainActor in self.elegido(.failure(ErrorGrabacion.fallo(texto))) }
    }
}

/// Lo que llega de ScreenCaptureKit, todo en la cola del escritor.
private final class SalidaGrabacion: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let escritor: EscritorVideo
    private let mezcla: MezclaVoz
    private let alDetenerse: @Sendable (ErrorGrabacion) -> Void

    init(escritor: EscritorVideo, origenes: Set<MezclaVoz.Origen>, alDetenerse: @escaping @Sendable (ErrorGrabacion) -> Void) {
        self.escritor = escritor
        mezcla = MezclaVoz(origenes: origenes)
        self.alDetenerse = alDetenerse
        super.init()
        escritor.alFallar = { error in alDetenerse((error as NSError).code == NSFileWriteOutOfSpaceError ? .sinSitio : .fallo(error.localizedDescription)) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer muestras: CMSampleBuffer, of tipo: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(muestras) else { return }
        switch tipo {
        case .screen:
            // Solo las imágenes nuevas: con la pantalla quieta llegan avisos vacíos.
            let datos = (CMSampleBufferGetSampleAttachmentsArray(muestras, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            guard datos?[.status] as? Int == SCFrameStatus.complete.rawValue, let imagen = CMSampleBufferGetImageBuffer(muestras) else { return }
            escritor.imagen(imagen, cuando: CMSampleBufferGetPresentationTimeStamp(muestras))
        case .audio: mezcla.meter(muestras, de: .mac).forEach(escritor.sonido)
        case .microphone: mezcla.meter(muestras, de: .voz).forEach(escritor.sonido)
        @unknown default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { alDetenerse(.detenida) }

    func acabar() async -> Bool {
        escritor.cola.sync { mezcla.vaciar().forEach(escritor.sonido) }
        return await escritor.acabar(CMClockGetTime(CMClockGetHostTimeClock()))
    }
}
