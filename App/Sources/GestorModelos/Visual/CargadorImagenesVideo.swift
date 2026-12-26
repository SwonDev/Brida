//
//  CargadorImagenesVideo.swift — muestras de vídeo de Civitai
//
//  Póster estático (miniatura `anim=false`) con icono de reproducción. El
//  vídeo solo se reproduce con hover o clic, en bucle y silenciado. Los bytes
//  los baja el cargador (misma lista de hosts y redirecciones, tope de 12 MiB)
//  y AVPlayer los lee de memoria mediante un esquema propio: AVPlayer nunca
//  abre conexiones por su cuenta. Al parar o salir de pantalla se libera todo.
//

import AVFoundation
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Sirve a AVFoundation un mp4 ya descargado, por rangos.
/// `nonisolated`: AVFoundation lo llama en su propia cola, no en el hilo principal.
nonisolated final class FuenteVideoMemoria: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let esquema = "brida-video"
    private let datos: Data

    init(datos: Data) { self.datos = datos }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource peticion: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = peticion.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = Int64(datos.count)
            info.isByteRangeAccessSupported = true
        }
        if let rango = peticion.dataRequest {
            let inicio = Int(max(0, rango.requestedOffset))
            let largo = rango.requestsAllDataToEndOfResource ? datos.count - inicio : rango.requestedLength
            let fin = min(datos.count, inicio + max(0, largo))
            if inicio < fin { rango.respond(with: datos.subdata(in: inicio..<fin)) }
        }
        peticion.finishLoading()
        return true
    }
}

/// Reproductor en bucle y silenciado. Se crea al activarse y se suelta al parar.
@MainActor
final class ReproductorMuestra {
    let jugador = AVQueuePlayer()
    private var bucle: AVPlayerLooper?
    private var fuente: FuenteVideoMemoria?
    private let cola = DispatchQueue(label: "brida.video.fuente")

    init() {
        jugador.isMuted = true
        jugador.preventsDisplaySleepDuringVideoPlayback = false
    }

    /// Prepara el vídeo y devuelve su duración en segundos, si se puede leer.
    func preparar(_ datos: Data) async -> Double? {
        let fuente = FuenteVideoMemoria(datos: datos)
        self.fuente = fuente
        guard let url = URL(string: "\(FuenteVideoMemoria.esquema)://muestra.mp4") else { return nil }
        let recurso = AVURLAsset(url: url)
        recurso.resourceLoader.setDelegate(fuente, queue: cola)
        let elemento = AVPlayerItem(asset: recurso)
        bucle = AVPlayerLooper(player: jugador, templateItem: elemento)
        jugador.play()
        guard let duracion = try? await recurso.load(.duration), duracion.isNumeric else { return nil }
        return duracion.seconds
    }

    func soltar() {
        jugador.pause()
        bucle?.disableLooping()
        bucle = nil
        jugador.removeAllItems()
        fuente = nil
    }
}

/// Capa de vídeo sin controles del sistema.
private struct CapaVideo: NSViewRepresentable {
    let jugador: AVPlayer
    let relleno: ContentMode

    func makeNSView(context: Context) -> NSView {
        let vista = NSView()
        vista.wantsLayer = true
        let capa = AVPlayerLayer(player: jugador)
        capa.videoGravity = relleno == .fill ? .resizeAspectFill : .resizeAspect
        capa.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        vista.layer = capa
        return vista
    }

    func updateNSView(_ vista: NSView, context: Context) {
        (vista.layer as? AVPlayerLayer)?.videoGravity = relleno == .fill ? .resizeAspectFill : .resizeAspect
    }
}

/// Muestra de vídeo: póster siempre; vídeo encima al pasar el ratón o si se pide.
///
/// Con «Reducir movimiento», o sin imágenes animadas en macOS, pasar el ratón no lo pone en marcha: solo pedirlo.
struct VideoMuestraCivitai: View {
    let muestra: MuestraGaleria
    var relleno: ContentMode = .fill
    var encima = false
    var pedido = false
    var descripcion = TextosZona02d.t("video-muestra.video-de-muestra")

    @State private var reproductor: ReproductorMuestra?
    @State private var duracion: Double?
    @State private var listo = false
    @State private var fallo = false
    @State private var intento = 0
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @Environment(\.accessibilityPlayAnimatedImages) private var imagenesAnimadas

    private var reproducir: Bool {
        Self.reproduce(encima: encima, pedido: pedido, reducir: reducirMovimiento, animadas: imagenesAnimadas)
    }

    static func reproduce(encima: Bool, pedido: Bool, reducir: Bool, animadas: Bool) -> Bool {
        pedido || (encima && !reducir && animadas)
    }

    var body: some View {
        ZStack {
            ImagenCivitai(url: PoliticaImagenes.url(relleno == .fill ? muestra.miniatura : muestra.grande ?? muestra.miniatura),
                          relleno: relleno, descripcion: TextosZona02d.t("video-muestra.poster-de", "\(descripcion.lowercased())"),
                          seccion: "civitai")
            if let reproductor, listo {
                CapaVideo(jugador: reproductor.jugador, relleno: relleno)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 6) {
                IconoPixel(.reproducirVideo)
                Text(etiqueta).monospacedDigit()
            }
            .font(Estilo.etiqueta)
            .foregroundStyle(Estilo.texto)
            .padding(.horizontal, 6)
            .frame(minHeight: 20)
            .cajaBrida(borde: Estilo.lineaFuerte)
            .padding(Estilo.espacioControl)
            .padding(.bottom, relleno == .fill && reproducir ? 28 : 0)
            .accessibilityHidden(true)
        }
        .task(id: Peticion(reproducir: reproducir, intento: intento)) { await alternar() }
        .onDisappear { soltar() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(etiquetaAccesible)
        .accessibilityAddTraits(.isImage)
        .accessibilityActions {
            if fallo, reproducir { Button(TextosZona02d.t("cargador.reintentar-la-carga-del-video")) { intento += 1 } }
        }
    }

    private struct Peticion: Equatable { let reproducir: Bool, intento: Int }

    private var etiquetaAccesible: String {
        let detalle = fallo ? TextosZona02d.t("video-muestra.video-no-disponible") : duracion.map(Self.formato)
        return detalle.map { TextosZona02d.t("inicio.texto-2", descripcion, $0) } ?? descripcion
    }

    private var etiqueta: String {
        if fallo { return TextosZona02d.t("video-muestra.video-no-disponible") }
        if reproducir && !listo { return TextosZona02d.t("video-muestra.cargando") }
        return duracion.map(Self.formato) ?? TextosZona02d.t("video-muestra.video")
    }

    private func alternar() async {
        guard reproducir else { soltar(); return }
        fallo = false
        guard let url = PoliticaImagenes.url(muestra.video) else { fallo = true; return }
        do {
            let datos = try await CargadorImagenes.compartido.datosVideo(url)
            guard !Task.isCancelled, reproducir else { return }
            let nuevo = ReproductorMuestra()
            reproductor = nuevo
            let segundos = await nuevo.preparar(datos)
            guard !Task.isCancelled else { soltar(); return }
            duracion = segundos ?? duracion
            if ArgumentosCaptura.esCaptura {
                FileHandle.standardError.write(Data("video listo \(datos.count) B, \(segundos ?? -1) s\n".utf8))
            }
            withAnimation(MovimientoBrida.fundido(.rapido, reducir: reducirMovimiento)) { listo = true }
        } catch {
            if !Task.isCancelled { fallo = true }
        }
    }

    private func soltar() {
        if ArgumentosCaptura.esCaptura, reproductor != nil {
            FileHandle.standardError.write(Data("video soltado\n".utf8))
        }
        reproductor?.soltar()
        reproductor = nil
        listo = false
    }

    /// 7,5 s → «0:08»; nunca horas en muestras.
    static func formato(_ segundos: Double) -> String {
        guard let total = Int(plazo: segundos.rounded()) else { return "–" }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
