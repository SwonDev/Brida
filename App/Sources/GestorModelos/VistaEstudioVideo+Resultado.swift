//
//  VistaEstudioVideo+Resultado.swift — reproductor, métricas y estados del vídeo
//
//  AVFoundation solo dibuja el fotograma en una capa: los controles son
//  botones de Brida. La vista previa del trabajo en curso es el primer
//  fotograma que publica el backend, nunca un vídeo descargado.
//

import AVFoundation
import AppKit
import GestorModelosCore
import SwiftUI

@MainActor
final class ReproductorVideoLocal: ObservableObject {
    @Published var reproduciendo = false
    @Published var tiempo: Double = 0
    @Published var duracion: Double = 0
    let jugador = AVPlayer()
    private var observador: Any?
    private var item: AVPlayerItem?

    init() { OcupacionBrida.compartida.registrar(self) { $0.jugador.timeControlStatus == .paused ? nil : .reproduccion } }

    func cargar(_ url: URL) {
        soltar()
        let nuevo = AVPlayerItem(url: url)
        item = nuevo
        jugador.replaceCurrentItem(with: nuevo)
        observador = jugador.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] tiempo in
            Task { @MainActor in self?.tiempo = tiempo.seconds }
        }
        Task {
            guard let duracion = try? await nuevo.asset.load(.duration), duracion.isNumeric else { return }
            self.duracion = duracion.seconds
        }
    }

    func alternar() {
        if reproduciendo { jugador.pause() } else {
            if jugador.currentItem != nil { jugador.play() }
        }
        reproduciendo = jugador.timeControlStatus == .playing
    }

    func reiniciar() {
        jugador.seek(to: .zero)
        tiempo = 0
        jugador.play()
        reproduciendo = true
    }

    func soltar() {
        if let observador { jugador.removeTimeObserver(observador) }
        self.observador = nil
        jugador.pause()
        jugador.replaceCurrentItem(with: nil)
        item = nil
        reproduciendo = false
        tiempo = 0
        duracion = 0
    }
}

private struct CapaVideoLocal: NSViewRepresentable {
    let jugador: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let vista = NSView()
        vista.wantsLayer = true
        let capa = AVPlayerLayer(player: jugador)
        capa.videoGravity = .resizeAspect
        capa.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        vista.layer = capa
        return vista
    }

    func updateNSView(_ vista: NSView, context: Context) {
        (vista.layer as? AVPlayerLayer)?.player = jugador
    }
}

/// El vídeo con sus mandos: reproducir, volver al principio y el tiempo.
struct ReproductorVideoEstudio: View {
    @ObservedObject var reproductor: ReproductorVideoLocal
    var conAudio = false
    /// La que midió el backend, mientras el archivo no diga la suya.
    var duracionDeclarada: Double?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CapaVideoLocal(jugador: reproductor.jugador)
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity, minHeight: 240)
                .background(Color.black)
            HStack(spacing: Estilo.espacioControl) {
                Button {
                    reproductor.alternar()
                } label: {
                    IconoPixel(reproductor.reproduciendo ? .pausa : .reproducirVideo)
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(reproductor.reproduciendo ? TextosZona02d.t("estudio.video.pausar") : TextosZona02d.t("estudio.video.reproducir"))
                .tooltipBrida(reproductor.reproduciendo ? TextosZona02d.t("estudio.video.pausar") : (conAudio ? TextosZona02d.t("estudio.video.reproducir-con-audio") : TextosZona02d.t("estudio.video.reproducir")))
                Button(TextosZona02d.t("estudio.video.reiniciar")) { reproductor.reiniciar() }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02d.t("estudio.video.vuelve-al-primer-fotograma"))
                Text(tiempoTexto).font(Estilo.mono(11)).monospacedDigit()
                    .foregroundStyle(Estilo.texto)
                    .padding(.horizontal, 6)
            }
            // Sobre el vídeo, los mandos llevan su propio fondo: en claro, el texto es negro y el vídeo puede serlo también.
            .padding(Estilo.espacioMicro)
            .background(Estilo.superficie)
            .padding(Estilo.espacioControl)
        }
        .marcoBrida()
        // Un grupo con nombre: sin él, la etiqueta pasa a cada botón y tapa el suyo.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(conAudio ? TextosZona02d.t("estudio.video.reproductor-de-video-con-audio") : TextosZona02d.t("estudio.video.reproductor-de-video"))
    }

    private var tiempoTexto: String {
        let duracion = reproductor.duracion > 0 ? reproductor.duracion : (duracionDeclarada ?? 0)
        return TextosZona02d.t("comun.par-barra", "\(VideoMuestraCivitai.formato(reproductor.tiempo))", "\(VideoMuestraCivitai.formato(duracion))")
    }
}

struct ResultadoVideo: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @StateObject private var reproductor = ReproductorVideoLocal()
    @Environment(\.reducirMovimientoBrida) private var reducir

    private var trabajo: TrabajoEstudio? { almacen.trabajo(en: .video) }

    private var urlVideo: URL? {
        if let ruta = almacen.videoFixtureRuta, !ruta.isEmpty {
            return URL(fileURLWithPath: ruta)
        }
        if let ruta = almacen.videoGaleriaSeleccionado?.video.path { return URL(fileURLWithPath: ruta) }
        guard let ruta = trabajo?.salidas.first(where: { $0.lowercased().hasSuffix(".mp4") }) else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    private var metricas: MetricasGenerar? {
        trabajo?.metricas ?? almacen.videoGaleriaSeleccionado?.receta.metricas
    }

    var body: some View {
        LienzoCreacion(modalidad: .video, avance: avance, fallo: almacen.fallo(en: .video),
                       vacio: trabajo == nil && urlVideo == nil && almacen.videoGaleriaSeleccionado == nil && almacen.motivoAplazadoVideo == nil,
                       momento: MomentoCreacion(trabajo), previa: previa,
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.reintentar(en: .video) } }) {
            VacioLienzoEstudio(icono: .generarVideo, texto: TextosZona02c.t("estudio.video-vacio"),
                               nota: VistaPreviaVaciaVideo.salida(almacen.plantillaVideo),
                               pregunta: TextosZona02c.t("estudio.pregunta.video"), ejemplos: EjemplosEstudio.video) { almacen.prompt = $0 }
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let motivo = almacen.motivoAplazadoVideo { aviso(motivo, tono: .trabajando, icono: .aviso) }
                if let url = urlVideo, FileManager.default.fileExists(atPath: url.path) {
                    ReproductorVideoEstudio(reproductor: reproductor, conAudio: conAudio, duracionDeclarada: metricas?.duracionClipS)
                    if let metricas { cifras(metricas) }
                } else if let entrada = almacen.videoGaleriaSeleccionado {
                    Text(TextosZona02d.t("estudio.video.video-guardado", entrada.fechaTexto))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(entrada.video.lastPathComponent)
                    if let metricas = entrada.receta.metricas { cifras(metricas) }
                }
            }
        }
        .animation(MovimientoBrida.fundido(.estandar, reducir: reducir),
                   value: almacen.videoSeleccionado)
        .onDisappear { reproductor.soltar() }
        // También al volver a la pestaña: la vista es nueva y el vídeo, el mismo.
        .onChange(of: urlVideo, initial: true) { _, nueva in
            if let nueva { reproductor.cargar(nueva) } else { reproductor.soltar() }
        }
    }

    private var avance: AvanceCreacion? { almacen.avance(en: .video) }

    /// El primer fotograma, en cuanto el motor lo publica.
    private var previa: AnyView? {
        guard let ruta = trabajo?.vistaPrevia, !ruta.isEmpty else { return nil }
        return AnyView(ImagenGeneracion(ruta: ruta, lado: 1280, descripcion: TextosZona02d.t("estudio.video.primer-fotograma-del-video")))
    }

    /// El texto del reproductor solo anuncia audio si la plantilla lo produce.
    private var conAudio: Bool { PlanEstudio.plantillaProduceAudio(almacen.plantillaVideo) }

    private func cifras(_ m: MetricasGenerar) -> some View {
        CifrasEstudio([
            (TextosZona02d.t("estudio.video.duracion-real"),
             m.duracionClipS.map { TextosZona02d.t("estudio.musica.s", PlanEstudio.formatear($0, decimales: 1)) }),
            (TextosZona02d.t("estudio.video.fps-real"), m.fps.map { PlanEstudio.formatear($0, decimales: 0) }),
            (TextosZona02d.t("estudio.video.por-paso-real"),
             m.segundosPorPaso.map { TextosZona02d.t("estudio.musica.s", PlanEstudio.formatear($0, decimales: 2)) }),
            (TextosZona02d.t("estudio.video.por-segundo-real"),
             m.segundosPorSegundoVideo.map { TextosZona02d.t("estudio.musica.s", PlanEstudio.formatear($0, decimales: 1)) }),
        ])
    }

    private func aviso(_ texto: String, tono: InsigniaBrida.Tono, icono: IconoBrida) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono).foregroundStyle(tono == .error ? Estilo.estadoError : Estilo.estadoTrabajando)
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if tono == .error {
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02d.t("estudio.musica.arreglar-con-el-asistente")) { app?.abrirReparacion() }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .accessibilityLabel(TextosZona02d.t("estudio.video.arreglar-con-el-asistente-fallo-de"))
            }
        }
    }

    private func textoEstado(_ t: TrabajoEstudio) -> String {
        switch t.estado {
        case .aceptado: TextosZona02d.t("estudio.musica.en-cola")
        case .ejecutando: TextosZona02d.t("estudio.video.trabajando")
        case .cancelando: TextosZona02d.t("estudio.musica.cancelando")
        case .completado: TextosZona02d.t("estudio.musica.completado")
        case .cancelado: TextosZona02d.t("estudio.musica.cancelado")
        case .fallido, .error: TextosZona02d.t("comun.error")
        }
    }

    private func tono(_ t: TrabajoEstudio) -> InsigniaBrida.Tono {
        switch t.estado {
        case .aceptado, .ejecutando, .cancelando: .trabajando
        case .completado: .activo
        case .fallido, .error: .error
        case .cancelado: .desconocido
        }
    }
}

enum VistaPreviaVaciaVideo {
    /// Lo que produce la plantilla: audio y vídeo, o solo vídeo.
    static func salida(_ plantilla: PlantillaRecursoGenerar?) -> String? {
        guard let plantilla else { return nil }
        return PlanEstudio.plantillaProduceAudio(plantilla) ? TextosZona02d.t("estudio.video.video-con-audio") : TextosZona02d.t("estudio.video.video-sin-audio")
    }
}

struct GaleriaVideoVista: View {
    @Bindable var almacen: AlmacenEstudio
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.generarVideo).foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02d.t("estudio.video.videos")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(almacen.videos.isEmpty ? "" : TextosZona02d.t("comun.dos-partes", "\(almacen.videos.count)", "\(almacenamiento.en)"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                SuavizarVideoPropio(almacen: almacen)
            }
            if almacen.videos.isEmpty {
                Text(TextosZona02d.t("estudio.video.sin-videos-guardados", "\(almacenamiento.en)"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                    .tooltipBrida(TextosZona02d.t("estudio.video.sin-videos-guardados", "\(almacenamiento.en)"))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: Estilo.espacioTarjeta)],
                          alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    ForEach(almacen.videos) { entrada in
                        Button {
                            almacen.videoSeleccionado = entrada.id
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                ZStack {
                                    Estilo.relleno
                                    if let poster = entrada.poster {
                                        ImagenGeneracion(ruta: poster.path, lado: 512, descripcion: TextosZona02d.t("estudio.video.primer-fotograma"))
                                    }
                                    IconoPixel(.reproducirVideo, tamano: .grande)
                                        .foregroundStyle(Estilo.texto)
                                }
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .clipped()
                                ReglaBrida()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entrada.fechaTexto).font(Estilo.mono(12))
                                    Text([entrada.resolucion, entrada.duracionTexto].compactMap { $0 }.joined(separator: " · "))
                                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                }
                                .padding(Estilo.espacioControl)
                            }
                            .background(almacen.videoSeleccionado == entrada.id ? Estilo.rellenoHover : Estilo.superficie, in: Estilo.forma(.panel))
                            .overlay {
                                Estilo.forma(.panel).strokeBorder(
                                    almacen.videoSeleccionado == entrada.id ? Estilo.texto : Estilo.linea,
                                    lineWidth: almacen.videoSeleccionado == entrada.id ? 2 : 1)
                            }
                        }
                        .buttonStyle(EstiloBotonPlanoBrida())
                        .tooltipBrida(entrada.fechaTexto)
                    }
                }
            }
        }
    }
}
