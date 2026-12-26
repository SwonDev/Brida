//
//  VistaEstudioVoz+Resultado.swift — resultado y reproductor de voz
//
//  La forma de onda se calcula del WAV real con `FormaOndaVoz`, nunca se
//  dibuja una onda decorativa. Reproducir, pausar y mover la posición funcionan
//  con teclado y con VoiceOver. Las transcripciones se leen de los archivos
//  privados de salida y no se escriben en el estado del trabajo.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct ResultadoVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    /// La voz del Mac no pasa por la cola: su espera es la del envío. Un envío que falla deja el resultado de antes.
    private var momento: MomentoCreacion {
        MomentoCreacion(enMarcha: almacen.enviando || almacen.trabajo?.terminado == false,
                        acabada: almacen.errorEnvio == nil && almacen.trabajo?.estado == "completado")
    }

    var body: some View {
        LienzoCreacion(modalidad: .voz, avance: avance, fallo: fallo, vacio: vacio, momento: momento,
                       parar: { Task { await almacen.cancelar() } }, reintentar: { Task { await almacen.generar() } }) {
            VacioLienzoEstudio(
                icono: .generarVoz, texto: TextosZona02c.t(["tts", "clonacion"].contains(almacen.modo) ? "estudio.voz-vacio" : "estudio.voz-vacio-audio"),
                nota: almacen.modo == "tts" ? ModalidadEstudio.voz.descripcion : nil,
                pregunta: BarraAccionVoz.pregunta(almacen.modo),
                ejemplos: almacen.modo == "tts" ? EjemplosEstudio.voz : []) { almacen.prompt = $0 }
        } resultado: {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { contenido }
        }
    }

    /// Aún no hay nada que enseñar: ni una voz, ni una en marcha, ni una que no ha salido.
    var enBlanco: Bool { vacio && avance == nil && fallo == nil }

    private var avance: AvanceCreacion? {
        if let t = almacen.trabajo, !t.terminado, t.aplazado == nil {
            return AvanceCreacion(frase: AvanceCreacion.frase(hechos: t.hechos, total: t.total, paso: t.paso),
                                  fraccion: t.total.flatMap { total in total > 0 ? Double(t.hechos ?? 0) / Double(total) : nil },
                                  parando: t.estado == "cancelando", puedeParar: t.cancelable, nota: almacen.errorEnvio)
        }
        return almacen.enviando ? AvanceCreacion(frase: TextosZona02d.t("voz.preparando-la-voz"), puedeParar: false) : nil
    }

    private var fallo: FalloCreacion? {
        if let error = almacen.errorEnvio { return FalloCreacion(causa: error) }
        // Con una creación de antes elegida, es esa la que se está mirando.
        guard let t = almacen.trabajo, t.terminado, t.aplazado == nil, almacen.entradaGaleriaSeleccionada == nil else { return nil }
        return t.error.map { FalloCreacion(causa: $0) }
    }

    private var vacio: Bool {
        guard almacen.entradaGaleriaSeleccionada == nil else { return false }
        guard let trabajo = almacen.trabajo else { return true }
        return trabajo.terminado && trabajo.aplazado == nil && (trabajo.estado != "completado" || trabajo.salidas.isEmpty)
    }

    @ViewBuilder
    private var contenido: some View {
        if let trabajo = almacen.trabajo, let motivo = trabajo.aplazado {
            EstadoSinDatos(titulo: TextosZona02c.t("estudio.fallo.aplazado"), causa: motivo, esError: false,
                           accion: TextosZona02c.t("estudio.fallo.reintentar")) {
                Task { await almacen.generar() }
            }
            .centrado()
        } else if let entrada = almacen.entradaGaleriaSeleccionada {
            if almacen.trabajo?.jobId != entrada.id {
                InsigniaBrida(TextosZona02d.t("voz.guardada"), tono: .activo)
            }
            resultado(entrada: entrada)
        } else if let trabajo = almacen.trabajo, trabajo.estado == "completado",
                  let ruta = trabajo.salidas.first {
            if almacen.modo == "stt" {
                resultadoSTT(trabajo: trabajo)
            } else {
                resultado(ruta: ruta, metricas: trabajo.metricas, jobId: trabajo.jobId)
            }
        }
    }

    private func resultado(entrada: EntradaVozGaleria) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(entrada.modoTexto).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(entrada.fechaTexto)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            if let audio = entrada.audio {
                ReproductorOndaAudio(url: audio, etiqueta: TextosZona02d.t("onda.voz"))
            }
            if let texto = entrada.transcripcion.flatMap({ PlanVoz.textoTranscripcion($0) }) {
                BloqueTranscripcion(texto: texto)
            }
            if let duracion = entrada.duracionTexto {
                Text(TextosZona02d.t("voz.duracion", "\(duracion)")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            }
            BotonesSalidaVoz(almacen: almacen, rutas: [entrada.audio?.path, entrada.transcripcion?.path].compactMap { $0 })
        }
    }

    private func resultado(ruta: String, metricas: MetricasVoz?, jobId: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(almacen.modo == "stt" ? TextosZona02d.t("comun.transcripcion") : TextosZona02d.t("voz.resultado.voz-generada"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(TextosZona02d.t("voz.terminado")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            if ruta.hasSuffix(".wav") {
                ReproductorOndaAudio(url: URL(fileURLWithPath: ruta), etiqueta: TextosZona02d.t("onda.voz"))
            } else if let texto = PlanVoz.textoTranscripcion(URL(fileURLWithPath: ruta)) {
                BloqueTranscripcion(texto: texto)
            }
            if let metricas { MetricasVozVista(metricas: metricas) }
            BotonesSalidaVoz(almacen: almacen, rutas: [ruta])
        }
    }

    @ViewBuilder
    private func resultadoSTT(trabajo: TrabajoVozState) -> some View {
        let ruta = trabajo.salidas.first { $0.hasSuffix(".txt") || $0.hasSuffix(".json") }
            ?? trabajo.salidas.first
        if let ruta, let transcripcion = TranscripcionSTT.leer(URL(fileURLWithPath: ruta)) {
            let audio = trabajo.salidas.first { $0.hasSuffix(".wav") }.map { URL(fileURLWithPath: $0) }
                ?? almacen.archivo.map { URL(fileURLWithPath: $0.ruta) }
            RevisionTranscripcion(
                transcripcion: transcripcion,
                audio: audio,
                transcripcionUrl: URL(fileURLWithPath: ruta)
            )
        } else {
            EstadoSinDatos(titulo: TextosZona02d.t("voz.no-se-encontro-la-transcripcion"),
                           causa: TextosZona02d.t("voz.el-trabajo-termino-sin-transcripcion"),
                           esError: false)
        }
    }
}

struct BloqueTranscripcion: View {
    let texto: String

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02d.t("comun.transcripcion")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            Text(verbatim: texto)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("comun.transcripcion"))
    }
}

// MARK: - Revisión y exportación de la transcripción STT

enum FormatoTranscripcion {
    case txt, srt, vtt

    var extensionArchivo: String {
        switch self {
        case .txt: "txt"
        case .srt: "srt"
        case .vtt: "vtt"
        }
    }

    func contenido(transcripcion: TranscripcionSTT, texto: String) -> String {
        switch self {
        case .txt:
            return texto
        case .srt:
            return transcripcion.exportarSrt() ?? texto
        case .vtt:
            return transcripcion.exportarVtt() ?? texto
        }
    }
}

/// Revisión y exportación de una transcripción STT.
///
/// El texto editable es una copia de trabajo: no se escribe al archivo original
/// hasta que la persona pulsa «Guardar» (sobrescribe el original) o «Exportar»
/// (crea un archivo nuevo en el destino elegido). Al elegir un segmento se
/// posiciona el reproductor sin iniciar otro trabajo. No se pide el micrófono al
/// abrir ni se guarda nada automáticamente.
struct RevisionTranscripcion: View {
    let transcripcion: TranscripcionSTT
    let audio: URL?
    let transcripcionUrl: URL

    @StateObject private var motor = MotorAudioLocal()
    @State private var texto: String
    @State private var formato: FormatoTranscripcion = .txt
    @State private var error: String?
    /// El último texto guardado con el botón: mientras coincida con lo escrito, se dice que está guardado.
    @State private var guardado: String?

    init(transcripcion: TranscripcionSTT, audio: URL?, transcripcionUrl: URL) {
        self.transcripcion = transcripcion
        self.audio = audio
        self.transcripcionUrl = transcripcionUrl
        _texto = State(initialValue: transcripcion.texto)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02d.t("comun.transcripcion")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            if let idioma = transcripcion.idioma {
                Text(TextosZona02d.t("voz.idioma", "\(idioma)")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let audio {
                ReproductorOndaAudio(url: audio, etiqueta: TextosZona02d.t("onda.voz"), motor: motor)
            }
            CampoPromptBrida(indicacion: TextosZona02d.t("voz.texto-de-la-transcripcion"), texto: $texto, lineas: 3...12)
            if transcripcion.tieneTiempos { segmentos }
            if let error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                MenuBrida(TextosZona02d.t("voz.formato"), opciones: opcionesFormato, seleccion: $formato)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comun.guardar")) { guardar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.guardar-la-correccion-en-el-archivo"))
                Button(TextosZona02d.t("voz.exportar")) { exportar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.exportar-la-transcripcion-a-un-archivo"))
                if guardado == texto { InsigniaBrida(TextosZona02d.t("voz.guardada"), tono: .activo) }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("voz.revision-y-exportacion-de-la-transcripcion"))
    }

    /// Opciones del formato: SRT y VTT solo cuando hay tiempos de segmentación.
    private var opcionesFormato: [(valor: FormatoTranscripcion, titulo: String)] {
        var opciones: [(valor: FormatoTranscripcion, titulo: String)] = [(.txt, "TXT")]
        if transcripcion.tieneTiempos {
            opciones.append((.srt, "SRT"))
            opciones.append((.vtt, "VTT"))
        }
        return opciones
    }

    @ViewBuilder
    private var segmentos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02d.t("voz.segmentos")).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(transcripcion.segmentos, id: \.inicio) { segmento in
                        Button { motor.buscar(segmento.inicio) } label: {
                            HStack(spacing: Estilo.espacioMicro) {
                                Text(VideoMuestraCivitai.formato(segmento.inicio))
                                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                                Text(segmento.texto)
                                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                                    .lineLimit(1)
                                    .tooltipBrida(segmento.texto)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("voz.ir-a", "\(VideoMuestraCivitai.formato(segmento.inicio))", "\(segmento.texto)"))
                    }
                }
                .padding(Estilo.espacioMicro)
            }
            .barrasEnMargenBrida()
            .frame(maxHeight: 140)
        }
    }

    /// Sobrescribe el archivo original con la corrección (texto o JSON según
    /// el formato del archivo).
    private func guardar() {
        let esJSON = transcripcionUrl.pathExtension.lowercased() == "json"
        let contenido = esJSON
            ? TranscripcionSTT(texto: texto, idioma: transcripcion.idioma, segmentos: transcripcion.segmentos)
              .exportarJson()
            : texto
        do {
            try contenido.write(to: transcripcionUrl, atomically: true, encoding: .utf8)
            error = nil
            guardado = texto
        } catch let caught {
            error = TextosZona02d.t("voz.no-se-pudo-guardar", "\(ErrorLegible.causa(caught))")
        }
    }

    /// Elige un destino con NSSavePanel y crea un archivo nuevo en el formato.
    private func exportar() {
        let panel = NSSavePanel()
        panel.message = TextosZona02d.t("voz.exporta-la-transcripcion-en-el-formato")
        panel.nameFieldStringValue = "transcripcion.\(formato.extensionArchivo)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let contenido = formato.contenido(transcripcion: transcripcion, texto: texto)
        do {
            try contenido.write(to: url, atomically: true, encoding: .utf8)
            error = nil
        } catch let caught {
            error = TextosZona02d.t("voz.no-se-pudo-exportar", "\(ErrorLegible.causa(caught))")
        }
    }
}

struct MetricasVozVista: View {
    let metricas: MetricasVoz

    private var cifras: [(String, String)] {
        var resultado: [(String, String)] = []
        if let segundos = metricas.duracionAudioS {
            resultado.append((TextosZona02d.t("comun.duracion"), TextosZona02d.t("estudio.musica.s", "\(FormatoNumeros.decimal(segundos, fraccion: 0...2))")))
        }
        if let factor = metricas.factorTiempoReal {
            resultado.append((TextosZona02d.t("voz.tiempo-real"), TextosZona02d.t("voz.texto-3", "\(FormatoNumeros.decimal(factor, fraccion: 0...1))")))
        }
        if let hz = metricas.muestreoHz { resultado.append((TextosZona02d.t("estudio.musica.muestreo"), TextosZona02d.t("voz.khz", "\(hz / 1000)"))) }
        if let gib = metricas.memoriaPicoGib {
            resultado.append((TextosZona02d.t("estudio.musica.memoria-pico"), FormatoNumeros.gib(gib)))
        }
        return resultado
    }

    var body: some View {
        HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
            ForEach(cifras, id: \.0) { titulo, valor in
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(valor).font(Estilo.mono(18)).foregroundStyle(Estilo.texto).monospacedDigit()
                    Text(titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(cifras.map { TextosZona02d.t("voz.texto-2", "\($0.0)", "\($0.1)") }.joined(separator: ", "))
    }
}

struct BotonesSalidaVoz: View {
    @Bindable var almacen: AlmacenEstudioVoz
    let rutas: [String]

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            ForEach(rutas, id: \.self) { ruta in
                Button(TextosZona02d.t("voz.ver-en-finder")) { almacen.abrirEnFinder(ruta) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("voz.ver-archivo-de-voz-en-finder"))
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Galería

struct GaleriaVozVista: View {
    @Bindable var almacen: AlmacenEstudioVoz
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("voz.galeria-de-voz"))
            if almacen.galeria.isEmpty {
                Text(TextosZona02d.t("voz.sin-salidas-de-voz"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .tooltipBrida(TextosZona02d.t("voz.se-guardan", "\(almacenamiento.en)"))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.galeria) { entrada in
                            Button {
                                almacen.seleccionGaleria = entrada.id
                                almacen.transcripcionMostrada = entrada.transcripcion
                                    .flatMap { PlanVoz.textoTranscripcion($0) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    IconoPixel(.generarVoz).foregroundStyle(Estilo.acento)
                                    Text(entrada.modoTexto).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                                    Text(entrada.fechaTexto)
                                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                }
                                .frame(width: 150, alignment: .leading)
                                .padding(Estilo.espacioControl)
                                .background(almacen.seleccionGaleria == entrada.id ? Estilo.rellenoHover : Estilo.relleno, in: Estilo.forma(.control))
                                .overlay {
                                    Estilo.forma(.control).strokeBorder(
                                        almacen.seleccionGaleria == entrada.id ? Estilo.acento : Estilo.linea,
                                        lineWidth: almacen.seleccionGaleria == entrada.id ? 2 : 1)
                                }
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                            .accessibilityLabel(TextosZona02d.t("voz.salida-de-voz-de", "\(entrada.fechaTexto)"))
                        }
                    }
                }
                .barrasBrida()
            }
        }
    }
}
