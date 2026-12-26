//
//  EditorVideoGaleria.swift — reproductor y editor de vídeo en la Galería
//
//  Un lienzo AVKit sin controles del sistema y una barra propia con iconos:
//  fotograma a fotograma, velocidad, bucle A-B, captura de fotograma, recorte
//  sin recodificar cuando se puede, exportación FFmpeg (MP4, GIF o WebM) con
//  progreso y cancelación, y comparación sincronizada de dos vídeos.
//  Todo sale en archivos nuevos; el vídeo original nunca se modifica.
//

import AppKit
import AVFoundation
import AVKit
import Foundation
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct EditorVideoGaleria: View {
    let video: VideoGaleriaEditable
    var otros: [VideoGaleriaEditable] = []
    var altoDisponible: CGFloat = 0
    var modoCaptura: String? = nil
    let alCerrar: () -> Void
    let alRefrescarGaleria: () -> Void

    private enum Modo: String, Equatable { case reproducir, recortar, exportar }

    @State private var motor = MotorVideoEdicion()
    @State private var sesion = SesionExportacionVideo()
    @State private var modo: Modo = .reproducir
    @State private var rangoRecorte: RangoVideo?
    @State private var formatoExport = VideoFormatoExportacion.mp4
    @State private var presetExport = PresetExportacionVideo.predeterminado
    @State private var subtitulos: [SubtituloVideo] = []
    @State private var nombreSubtitulo: String?
    @State private var mostrandoSelectorSubtitulos = false
    @State private var mostrandoSelectorAudio = false
    @State private var mostrandoSelectorSTT = false
    @State private var usarTramo = false
    @State private var mensaje: String?
    @State private var captura: ResultadoCapturaFotograma?
    @State private var eligiendoB = false
    @State private var modoCapturaAplicado = false
    @State private var mostrandoSuavizado = false
    @State private var sesionSuavizado = SesionSuavizadoVideo()
    @FocusState private var focoBotonSuavizado: Bool
    @FocusState private var conFoco: Bool

    private var altoLienzo: CGFloat {
        let disponible = altoDisponible > 0 ? altoDisponible : 620
        // Con un panel abierto el lienzo cede alto. En ventanas bajas cede más:
        // a 1100×800, formato, calidad y Exportar quedan completos incluso con
        // el pie de estado fijo a la vista.
        let cesion: CGFloat = modo == .reproducir ? 0 : min(170, max(0, 760 - disponible))
        return min(520, max(200, disponible * 0.60 - cesion))
    }

    private var rangoPista: RangoVideo? {
        if modo == .recortar { return rangoRecorte ?? RangoVideo(inicio: 0, fin: motor.duracion) }
        if motor.bucleActivo, motor.puntoB > motor.puntoA {
            return RangoVideo(inicio: motor.puntoA, fin: motor.puntoB)
        }
        return nil
    }

    private var pistaEditable: Bool {
        modo == .recortar || (motor.bucleActivo && motor.puntoB > motor.puntoA)
    }

    private var tiposArchivoSubtitulos: [UTType] {
        [.plainText] + ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        MarcoEditorVideo {
            cuerpoEditor
        } pie: {
            PieEstadoEditor(sesion: sesion, errorAudio: motor.errorAudio,
                            mensaje: mensaje, captura: captura)
        }
        .padding(.top, Estilo.espacioGrupo)
        .padding(.bottom, Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .receptorFocoBrida($conFoco)
        .background(Estilo.fondo)
        .onAppear { conFoco = true }
        .onDisappear {
            sesion.cancelar()
            motor.soltar()
        }
        .task(id: video.id) {
            await motor.cargarA(video.ruta)
            if !modoCapturaAplicado {
                modoCapturaAplicado = true
                aplicarModoCaptura()
            }
        }
        .task(id: AlmacenPiezasBase.compartido.fases[PiezaBase.ffmpeg] == .lista) { await sesion.resolverFFmpeg() }
        .onChange(of: motor.comparando) { _, activo in
            if !activo { eligiendoB = false }
        }
        // El aviso de audio se muestra una vez y se retira: el mensaje que
        // llegue después (subtítulos, captura o exportación) no queda tapado.
        .onChange(of: motor.errorAudio) { _, nuevo in
            guard let nuevo else { return }
            mensaje = nuevo
            motor.descartarErrorAudio()
        }
        .fileImporter(isPresented: $mostrandoSelectorSubtitulos, allowedContentTypes: tiposArchivoSubtitulos) { resultado in
            do {
                let url = try resultado.get()
                let cargados = try SubtituloVideo.leer(url)
                subtitulos = cargados
                nombreSubtitulo = url.lastPathComponent
                mensaje = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.001", [String(describing: (cargados.count))])
            } catch {
                asignarMensajeErrorVideo(error, en: .subtitulos) { mensaje = $0 }
            }
        }
        .fileImporter(isPresented: $mostrandoSelectorAudio, allowedContentTypes: [.audio]) { resultado in
            do {
                let url = try resultado.get()
                // Reintentar sustituye el aviso anterior: la causa ya cambió.
                mensaje = nil
                Task { await motor.sustituirAudio(url) }
            } catch {
                asignarMensajeErrorVideo(error, en: .audio) { mensaje = $0 }
            }
        }
        .hojaBrida(isPresented: $mostrandoSuavizado, titulo: TextosZona02b.texto("zona02b.galeriasuavizado.titulo"),
                   alRestaurarFocoSiRaiz: { focoBotonSuavizado = true },
                   alEsc: { sesionSuavizado.gestionarEscape() }) {
            HojaSuavizadoVideo(
                video: video,
                duracion: motor.duracion,
                fps: motor.fps > 0 ? motor.fps : VideoEdicionNucleo.fpsRespaldo,
                alRefrescar: alRefrescarGaleria,
                sesion: sesionSuavizado,
                modoCaptura: modoCaptura)
        }
        .fileImporter(isPresented: $mostrandoSelectorSTT, allowedContentTypes: [.json]) { resultado in
            do {
                let url = try resultado.get()
                guard let transcripcion = TranscripcionSTT.leer(url), transcripcion.tieneTiempos else {
                    mensaje = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.003")
                    return
                }
                subtitulos = transcripcion.segmentos.map {
                    SubtituloVideo(inicio: $0.inicio, fin: $0.fin, texto: $0.texto)
                }
                nombreSubtitulo = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.004", [String(describing: (url.deletingPathExtension().lastPathComponent))])
                mensaje = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.005", [String(describing: (subtitulos.count))])
            } catch {
                asignarMensajeErrorVideo(error, en: .transcripcion) { mensaje = $0 }
            }
        }
    }

    /// Todo lo que se desplaza: cabecera, lienzos, transporte, audio y
    /// subtítulos, y los paneles de recorte y exportación.
    private var cuerpoEditor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            cabecera
            lienzos
            if eligiendoB, !motor.comparando { panelElegirB }
            PistaVideoGaleria(
                duracion: motor.duracion,
                tiempo: motor.tiempo,
                rango: rangoPista,
                rangoEditable: pistaEditable,
                siglas: modo == .recortar ? ("I", "F") : ("A", "B"),
                alBuscar: { motor.buscar($0) },
                alCambiarRango: { nuevo in
                    if modo == .recortar {
                        rangoRecorte = nuevo
                    } else {
                        motor.fijarRangoBucle(nuevo)
                    }
                })
            transporte
            controlesAudioSubtitulos
            if motor.bucleActivo { filaBucle }
            if modo == .recortar { panelRecorte }
            if modo == .exportar { panelExportacion }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - Cabecera

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Button(action: alCerrar) {
                IconoPixel(.cerrar)
                    .frame(width: 26, height: 26)
                    .background { CaraControl() }
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .tooltipBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.007"))
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.008"))
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.009")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(video.titulo)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
                .truncationMode(.middle)
                .tooltipBrida(video.ruta.lastPathComponent)
            Spacer(minLength: 8)
            if motor.comparando, let urlB = motor.urlB {
                chipComparacion(urlB)
            }
            Text(datosCabecera)
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.textoSecundario)
        }
    }

    private var datosCabecera: String {
        let fps = motor.fps > 0 ? String(format: "%.0f fps", motor.fps) : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.010")
        return TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.011", [String(describing: (VideoEdicionNucleo.textoTiempo(motor.duracion))), String(describing: (fps))])
    }

    private func chipComparacion(_ url: URL) -> some View {
        HStack(spacing: 4) {
            Text("B").font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
            Text("\(url.deletingLastPathComponent().lastPathComponent) · \(url.lastPathComponent)")
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoEnfasis)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
            Button { motor.quitarB() } label: {
                IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario)
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.012"))
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 22)
        .background { FondoInsignia(color: Estilo.bordeControl, neutra: true) }
    }

    // MARK: - Lienzos

    private var lienzos: some View {
        HStack(spacing: 1) {
            lienzo(jugador: motor.jugador, sigla: "A")
            if motor.comparando {
                if let urlB = motor.urlB {
                    lienzo(jugador: motor.jugadorB, sigla: "B").id(urlB)
                } else {
                    lienzoBVacio
                }
            }
        }
        .frame(height: altoLienzo)
        .frame(maxWidth: .infinity)
        .background(Estilo.fondoVisorNeutro, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .overlay {
            if motor.cargando {
                estadoCargando
            } else if let error = motor.error {
                estadoError(error)
            }
        }
    }

    private var estadoCargando: some View {
        VStack(spacing: Estilo.espacioControl) {
            BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 4)
                .frame(maxWidth: 200)
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.013"))
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
        }
        .padding(Estilo.espacioTarjeta)
        .background(Estilo.fondo.opacity(0.9))
        .marcoBrida()
    }

    private func estadoError(_ texto: String) -> some View {
        VStack(spacing: Estilo.espacioControl) {
            IconoPixel(.error, tamano: .grande).foregroundStyle(Estilo.estadoError)
            Text(texto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 420)
            Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.014")) { Task { await motor.cargarA(video.ruta) } }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.015"))
        }
        .padding(Estilo.espacioTarjeta)
        .background(Estilo.fondo.opacity(0.94))
        .marcoBrida()
    }

    private func lienzo(jugador: AVPlayer, sigla: String) -> some View {
        ZStack(alignment: .topLeading) {
            LienzoVideoGaleria(jugador: jugador)
            if sigla == "A", let subtituloActivo {
                VStack { Spacer(minLength: 0); Text(subtituloActivo)
                    .font(Estilo.descripcion).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(3)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.78))
                    .frame(maxWidth: 620)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 18)
            }
            Text(sigla)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoSecundario)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Estilo.fondo.opacity(0.86))
                .padding(6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var lienzoBVacio: some View {
        VStack(spacing: 8) {
            IconoPixel(.compararVideo, tamano: .grande).foregroundStyle(Estilo.iconoTerciario)
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.016")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.017")) { elegirSegundoVideo() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.018"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Transporte

    private var subtituloActivo: String? {
        subtitulos.first(where: { motor.tiempo >= $0.inicio && motor.tiempo < $0.fin })?.texto
    }

    private var controlesAudioSubtitulos: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button { mostrandoSelectorSubtitulos = true } label: {
                Text(nombreSubtitulo ?? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.019"))
            }.buttonStyle(.bridaSecundario).accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.020"))
            Button { mostrandoSelectorSTT = true } label: {
                Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.021"))
            }.buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.022"))
            if nombreSubtitulo != nil {
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.023")) { subtitulos = []; nombreSubtitulo = nil }
                    .buttonStyle(.bridaSecundario).accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.024"))
            }
            Button {
                motor.silenciarAudio(!motor.audioSilenciado)
            } label: {
                Text(motor.audioSilenciado ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.025") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.026"))
            }.buttonStyle(.bridaSecundario)
                .accessibilityLabel(motor.audioSilenciado ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.027") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.028"))
            Button { mostrandoSelectorAudio = true } label: {
                Text(motor.cargandoAudio ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.029") : (motor.urlAudio?.lastPathComponent ?? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.030")))
            }.buttonStyle(.bridaSecundario).lineLimit(1).accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.031"))
            if motor.urlAudio != nil {
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.032")) {
                    mensaje = nil
                    Task { await motor.sustituirAudio(nil) }
                }
                    .buttonStyle(.bridaSecundario).accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.033"))
            }
            Spacer(minLength: 0)
        }
    }

    private var transporte: some View {
        HStack(spacing: 6) {
            botonIcono(.fotogramaAnterior, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.034"), habilitado: motor.duracion > 0) {
                motor.paso(-1)
            }
            .keyboardShortcut(",", modifiers: [])
            botonIcono(motor.reproduciendo ? .pausa : .reproducirVideo,
                       ayuda: motor.reproduciendo ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.035") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.036"),
                       habilitado: motor.duracion > 0) {
                motor.alternar()
            }
            .keyboardShortcut(.space, modifiers: [])
            botonIcono(.fotogramaSiguiente, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.037"), habilitado: motor.duracion > 0) {
                motor.paso(1)
            }
            .keyboardShortcut(".", modifiers: [])
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.038", [String(describing: (VideoEdicionNucleo.textoTiempo(motor.tiempo))), String(describing: (VideoEdicionNucleo.textoTiempo(motor.duracion)))]))
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.texto)
                .padding(.leading, 4)
            Spacer(minLength: 8)
            MenuBrida(
                TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.039"),
                opciones: VideoEdicionNucleo.velocidades.map { ($0, textoVelocidad($0)) },
                seleccion: Binding(get: { motor.velocidad },
                                   set: { motor.cambiarVelocidad($0) }),
                mostrarEtiqueta: false)
            botonIcono(.bucleVideo, ayuda: motor.bucleActivo ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.040") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.041"),
                       activo: motor.bucleActivo, habilitado: motor.duracion > 0) {
                motor.alternarBucle()
            }
            if motor.bucleActivo {
                botonTexto("A", ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.042")) {
                    motor.fijarInicioBucle(motor.tiempo)
                }
                botonTexto("B", ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.043")) {
                    motor.fijarFinBucle(motor.tiempo)
                }
            }
            botonIcono(.capturarFotograma, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.044"),
                       habilitado: motor.duracion > 0) {
                capturarFotograma()
            }
            botonIcono(.recortarVideo, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.045"), activo: modo == .recortar,
                       habilitado: motor.duracion > 0) {
                alternarModo(.recortar)
            }
            botonIcono(.exportarVideo, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.046"), activo: modo == .exportar,
                       habilitado: motor.duracion > 0) {
                alternarModo(.exportar)
            }
            botonIcono(.compararVideo, ayuda: TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.047"),
                       activo: motor.comparando, habilitado: motor.duracion > 0) {
                alternarComparacion()
            }
            botonIcono(.suavizarMovimiento, ayuda: TextosZona02b.texto("zona02b.galeriasuavizado.ayuda"),
                       habilitado: motor.duracion > 0) {
                mostrandoSuavizado = true
            }
            .focused($focoBotonSuavizado)
        }
    }

    private func textoVelocidad(_ valor: Double) -> String {
        FormatoNumeros.decimal(valor, fraccion: 0...2) + "×"
    }

    private func alternarModo(_ nuevo: Modo) {
        if modo == nuevo {
            modo = .reproducir
            return
        }
        modo = nuevo
        mensaje = nil
        captura = nil
        sesion.limpiar()
        if nuevo == .recortar {
            if rangoRecorte == nil {
                rangoRecorte = RangoVideo(inicio: motor.puntoA, fin: motor.puntoB)
            }
        }
        if nuevo == .exportar {
            usarTramo = rangoRecorte != nil
        }
    }

    // MARK: - Bucle

    private var filaBucle: some View {
        HStack(spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.041"))
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.048", [String(describing: (VideoEdicionNucleo.textoTiempo(motor.puntoA))), String(describing: (VideoEdicionNucleo.textoTiempo(motor.puntoB)))]))
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.textoEnfasis)
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.049", [String(describing: (FormatoNumeros.decimal(max(0, motor.puntoB - motor.puntoA), fraccion: 2...2)))]))
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
            Spacer()
            Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.023")) { motor.bucleActivo = false }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.040"))
        }
        .frame(minHeight: 26)
    }

    // MARK: - Recorte

    private var panelRecorte: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.050"))
                if let rango = rangoRecorte ?? RangoVideo(inicio: 0, fin: motor.duracion) as RangoVideo? {
                    Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.051", [String(describing: (VideoEdicionNucleo.textoTiempo(rango.inicio))), String(describing: (VideoEdicionNucleo.textoTiempo(rango.fin)))]))
                        .font(Estilo.mono(11))
                        .monospacedDigit()
                        .foregroundStyle(Estilo.texto)
                    Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.052", [String(describing: (FormatoNumeros.decimal(rango.duracion, fraccion: 2...2)))]))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
                Spacer()
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.053")) { marcarInicioRecorte() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.054"))
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.055")) { marcarFinRecorte() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.056"))
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.057")) { rangoRecorte = RangoVideo(inicio: 0, fin: motor.duracion) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.058"))
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.059")) { recortar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(rangoValidoRecorte == nil || sesion.ocupada)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.060"))
            }
            Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.061"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        }
    }

    private var rangoValidoRecorte: RangoVideo? {
        guard let rango = rangoRecorte else { return nil }
        return VideoEdicionNucleo.rangoRecorte(
            inicio: rango.inicio, fin: rango.fin, duracion: motor.duracion)
    }

    private func marcarInicioRecorte() {
        let base = rangoRecorte ?? RangoVideo(inicio: 0, fin: motor.duracion)
        let inicio = min(motor.tiempo, base.fin - VideoEdicionNucleo.duracionMinimaRango)
        rangoRecorte = RangoVideo(inicio: max(0, inicio), fin: base.fin)
    }

    private func marcarFinRecorte() {
        let base = rangoRecorte ?? RangoVideo(inicio: 0, fin: motor.duracion)
        let fin = max(motor.tiempo, base.inicio + VideoEdicionNucleo.duracionMinimaRango)
        rangoRecorte = RangoVideo(inicio: base.inicio, fin: min(motor.duracion, fin))
    }

    private func recortar() {
        guard let rango = rangoValidoRecorte else { return }
        let nombre = VideoEdicionNucleo.nombreSalida(
            origen: video.ruta, formato: .mp4, sufijo: "recorte")
        let destino = ArchivosVideoGaleria.destinoUnico(
            carpeta: ArchivosVideoGaleria.carpetaSalida(para: video), nombre: nombre)
        sesion.recortar(entrada: video.ruta, rango: rango, destino: destino)
    }

    // MARK: - Exportación

    private var panelExportacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.062"))
                ForEach(VideoFormatoExportacion.allCases) { formato in
                    botonSegmento(formato)
                }
                if rangoValidoRecorte != nil {
                    Button(usarTramo ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.063") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.064")) { usarTramo.toggle() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.065", [String(describing: (usarTramo ? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.087") : TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.088")))]))
                }
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.066")) { exportar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(sesion.ocupada || sesion.comprobandoFFmpeg || sesion.ffmpeg == nil)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.067"))
            }
            FilaCalidadExportacion(preset: $presetExport, formato: formatoExport)
            if !sesion.ocupada, sesion.salida == nil,
               let mensaje = sesion.mensajeNoDisponibleFFmpeg {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                    Text(mensaje).font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoCuerpo)
                }
            }
        }
    }

    private func botonSegmento(_ formato: VideoFormatoExportacion) -> some View {
        let activo = formatoExport == formato
        return Button {
            formatoExport = formato
            sesion.limpiar()
        } label: {
            Text(formato.titulo)
                .font(Estilo.fuente(.boton))
                .foregroundStyle(activo ? Estilo.textoElegido() : Estilo.texto)
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
                .background { if activo { MarcaElegida() } else { CaraControl() } }
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.069", [String(describing: (formato.titulo))]))
        .accessibilityAddTraits(activo ? .isSelected : [])
    }

    private func exportar() {
        let rango = usarTramo ? rangoValidoRecorte : nil
        let nombre = VideoEdicionNucleo.nombreSalida(
            origen: video.ruta, formato: formatoExport, sufijo: "export")
        let destino = ArchivosVideoGaleria.destinoUnico(
            carpeta: ArchivosVideoGaleria.carpetaSalida(para: video), nombre: nombre)
        let ajustes = AjustesExportacionVideo(formato: formatoExport, rango: rango,
                                              crf: presetExport.crf,
                                              audioSustituto: motor.urlAudio,
                                              duracionTotal: motor.duracion,
                                              silenciarAudio: motor.audioSilenciado)
        sesion.exportar(entrada: video.ruta, salida: destino, ajustes: ajustes,
                        duracionTotal: motor.duracion)
    }

    // MARK: - Captura

    private func capturarFotograma() {
        Task {
            do {
                let (imagen, instante) = try await motor.fotogramaActual()
                let ancho = imagen.width
                let alto = imagen.height
                let videoActual = video
                // La codificación PNG de un fotograma completo es pesada: fuera
                // del MainActor, como la escritura. El resultado vuelve aquí.
                let resultado = try await Task.detached(priority: .userInitiated) {
                    guard let datos = ArchivosVideoGaleria.datosPNG(imagen) else {
                        throw ErrorCapturaVideo.codificacion
                    }
                    return try ArchivosVideoGaleria.capturarFotograma(
                        datos: datos, ancho: ancho, alto: alto,
                        instante: instante, video: videoActual)
                }.value
                captura = resultado
                mensaje = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.070")
                alRefrescarGaleria()
            } catch {
                asignarMensajeErrorVideo(error, en: .captura) { mensaje = $0 }
            }
        }
    }

    // MARK: - Comparación

    private func alternarComparacion() {
        if motor.comparando {
            motor.quitarB()
            return
        }
        elegirSegundoVideo()
    }

    private var candidatosB: [VideoGaleriaEditable] {
        otros.filter { $0.id != video.id && $0.ruta != video.ruta }
    }

    private func elegirSegundoVideo() {
        eligiendoB = true
        if candidatosB.isEmpty { abrirPanelArchivoB() }
    }

    private var panelElegirB: some View {
        HStack(spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.072"))
            if candidatosB.isEmpty {
                Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.073"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                MenuAccionesBrida(
                    TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.017"),
                    acciones: candidatosB.map { candidato in
                        AccionMenuBrida(titulo: candidato.etiquetaLista) {
                            Task { await motor.cargarB(candidato.ruta) }
                            eligiendoB = false
                        }
                    })
            }
            Spacer()
            Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.074")) { abrirPanelArchivoB() }
                .buttonStyle(.bridaSecundario)
            Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.075")) { eligiendoB = false }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.076"))
        }
        .frame(minHeight: 26)
    }

    private func abrirPanelArchivoB() {
        let panel = NSOpenPanel()
        panel.title = TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.077")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        guard panel.runModal() == .OK, let url = panel.url else {
            eligiendoB = false
            return
        }
        Task { await motor.cargarB(url) }
        eligiendoB = false
    }

    // MARK: - Captura dirigida

    private func aplicarModoCaptura() {
        guard let modoCaptura else { return }
        switch modoCaptura {
        case "recorte":
            modo = .recortar
            rangoRecorte = RangoVideo(inicio: 0, fin: motor.duracion)
        case "exportacion":
            modo = .exportar
        case "comparar":
            if let otro = candidatosB.first {
                Task { await motor.cargarB(otro.ruta) }
            } else {
                elegirSegundoVideo()
            }
        case "suavizado", "suavizado-vacio", "suavizado-trabajando", "suavizado-cancelada",
             "suavizado-error", "suavizado-hecho":
            mostrandoSuavizado = true
        default:
            break
        }
    }

    // MARK: - Piezas

    private func botonIcono(_ icono: IconoBrida, ayuda: String, activo: Bool = false,
                            habilitado: Bool = true, accion: @escaping () -> Void) -> some View {
        BotonIconoEditor(icono: icono, ayuda: ayuda, activo: activo,
                         habilitado: habilitado, accion: accion)
    }

    private func botonTexto(_ texto: String, ayuda: String, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Text(texto)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.texto)
                .frame(width: 24, height: 28)
                .background { CaraControl() }
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .tooltipBrida(ayuda)
        .accessibilityLabel(ayuda)
    }
}

// MARK: - Marco y pie fijo

/// Composición del editor: el cuerpo se desplaza y el pie queda fuera del
/// scroll. Así, a 1100×800, el progreso, Cancelar, el resultado y los mensajes
/// no dependen del desplazamiento ni caen por debajo del borde.
struct MarcoEditorVideo<Cuerpo: View, Pie: View>: View {
    private let cuerpo: () -> Cuerpo
    private let pie: () -> Pie

    init(@ViewBuilder cuerpo: @escaping () -> Cuerpo, @ViewBuilder pie: @escaping () -> Pie) {
        self.cuerpo = cuerpo
        self.pie = pie
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ScrollView(.vertical, showsIndicators: true) {
                cuerpo()
            }
            .barrasEnMargenBrida()
            pie()
        }
    }
}

/// Pie fijo del editor: estado de la operación y línea de mensaje. No se
/// desplaza con el cuerpo, así que a 1100×800 siempre está a la vista.
struct PieEstadoEditor: View {
    let sesion: SesionExportacionVideo
    let errorAudio: String?
    let mensaje: String?
    let captura: ResultadoCapturaFotograma?

    var body: some View {
        let avisoFFmpeg = avisoVisible
        if hayEstadoSesion || sesion.comprobandoFFmpeg || errorAudio != nil || mensaje != nil
            || avisoFFmpeg != nil {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if hayEstadoSesion { estadoSesion }
                if sesion.comprobandoFFmpeg {
                    HStack(spacing: Estilo.espacioControl) {
                        BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 3).frame(width: 120)
                        Text(TextosZona02e.t("core.video.ffmpeg.comprobando"))
                            .font(Estilo.descripcion)
                            .foregroundStyle(Estilo.textoCuerpo)
                    }
                } else if let aviso = avisoFFmpeg {
                    HStack(spacing: Estilo.espacioTarjeta) {
                        lineaAviso(aviso)
                        if sesion.puedeInstalarFFmpeg {
                            PiezaFaltanteVista(pieza: PiezaBase.ffmpeg, explica: false)
                        }
                    }
                }
                if let texto = errorAudio ?? mensaje { lineaMensaje(texto) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Estilo.espacioControl)
            .overlay(alignment: .top) {
                Rectangle().fill(Estilo.linea).frame(height: 1)
            }
        }
    }

    private var hayEstadoSesion: Bool {
        if case .inactiva = sesion.fase { return false }
        return true
    }

    var avisoVisible: String? {
        guard !sesion.comprobandoFFmpeg else { return nil }
        return sesion.mensajeNoDisponibleFFmpeg ?? sesion.avisoSeguridadFFmpeg
    }

    /// Progreso, cancelación y resultado de la operación en curso (recorte o
    /// exportación): la misma fila para las dos, sin duplicar estados.
    @ViewBuilder
    private var estadoSesion: some View {
        if sesion.ocupada {
            HStack(spacing: Estilo.espacioControl) {
                Text(sesion.mensajeFase ?? TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.078"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                BarraProgreso(fraccion: sesion.fraccion, tinte: Estilo.acento)
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.075")) { sesion.cancelar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.079"))
            }
        } else if let salida = sesion.salida {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                Text(sesion.mensajeFase ?? "")
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let modo = sesion.modo {
                    Text("· \(modo)").font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer()
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.080")) {
                    NSWorkspace.shared.activateFileViewerSelecting([salida])
                }
                .buttonStyle(.bridaSecundario)
            }
        } else if case .cancelada = sesion.fase {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.081"))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(1)
                Spacer()
            }
        } else if case .fallido(let texto) = sesion.fase {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError).lineLimit(3)
                Spacer()
            }
        }
    }

    private func lineaMensaje(_ texto: String) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(captura != nil ? .aplicado : .informacion)
                .foregroundStyle(captura != nil ? Estilo.estadoActivo : Estilo.textoSecundario)
            Text(texto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let captura {
                Spacer()
                Button(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.082")) {
                    NSWorkspace.shared.activateFileViewerSelecting([captura.png])
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.083"))
            }
        }
    }

    private func lineaAviso(_ texto: String) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
            Text(texto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(texto)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Calidad de exportación

/// Fila de calidad del panel de exportación. El preset activo se marca como el
/// formato —fondo de texto y letra invertida— y en GIF los tres se deshabilitan.
struct FilaCalidadExportacion: View {
    @Binding var preset: PresetExportacionVideo
    let formato: VideoFormatoExportacion

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.084"))
            ForEach(PresetExportacionVideo.allCases) { valor in
                boton(valor)
            }
            if formato == .gif {
                Text(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.085"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private func boton(_ valor: PresetExportacionVideo) -> some View {
        let habilitado = formato != .gif
        let marcado = preset == valor && habilitado
        return Button {
            preset = valor
        } label: {
            Text(valor.titulo)
                .font(Estilo.fuente(.boton))
                .foregroundStyle(habilitado ? (marcado ? Estilo.textoElegido() : Estilo.texto)
                                            : Estilo.textoDesactivado)
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
                .background { if marcado { MarcaElegida() } else { CaraControl(activo: habilitado) } }
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .disabled(!habilitado)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaeditorvideogaleriaswift.086", [String(describing: (valor.titulo))]))
        .accessibilityAddTraits(preset == valor ? .isSelected : [])
    }
}

// MARK: - Lienzo

private struct LienzoVideoGaleria: NSViewRepresentable {
    let jugador: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let vista = AVPlayerView()
        vista.controlsStyle = .none
        vista.videoGravity = .resizeAspect
        vista.player = jugador
        vista.allowsPictureInPicturePlayback = false
        vista.showsFullScreenToggleButton = false
        return vista
    }

    func updateNSView(_ vista: AVPlayerView, context: Context) {
        if vista.player !== jugador { vista.player = jugador }
    }

    /// Suelta el jugador al desmontar el lienzo: ningún AVPlayerView conserva
    /// una referencia al vídeo cerrado.
    static func dismantleNSView(_ vista: AVPlayerView, coordinator: ()) {
        vista.player = nil
    }
}

// MARK: - Botón de icono

private struct BotonIconoEditor: View {
    let icono: IconoBrida
    let ayuda: String
    var activo = false
    var habilitado = true
    let accion: () -> Void
    @State private var encima = false
    @FocusState private var enfocado: Bool

    var body: some View {
        Button(action: accion) {
            IconoPixel(icono)
                .foregroundStyle(colorIcono)
                .frame(width: 28, height: 28)
                .background(fondo)
                .overlay {
                    Estilo.forma(.control).strokeBorder(
                        activo ? Estilo.texto : Estilo.bordeControl, lineWidth: 1)
                }
                .anilloFocoBrida(enfocado, margen: -2)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(mostrarFoco: false))
        .focused($enfocado)
        .disabled(!habilitado)
        .onHover { encima = $0 }
        .tooltipBrida(ayuda)
        .accessibilityLabel(ayuda)
    }

    private var colorIcono: Color {
        if !habilitado { return Estilo.textoSecundario }
        if activo { return Estilo.fondo }
        return encima ? Estilo.texto : Estilo.textoEnfasis
    }

    private var fondo: Color {
        if !habilitado { return Estilo.relleno }
        if activo { return Estilo.texto }
        return encima ? Estilo.rellenoHover : Color.clear
    }
}
