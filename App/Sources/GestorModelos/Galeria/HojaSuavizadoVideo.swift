//
//  HojaSuavizadoVideo.swift — hoja «Suavizar movimiento» (2×/4×) del editor de vídeo
//
//  El original no se toca: el vídeo suavizado se guarda como generación nueva de la
//  Galería. La hoja muestra el progreso con cancelación, el error con reintento y el
//  resultado con «Abrir» y «Mostrar en Finder».
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class SesionSuavizadoVideo {
    typealias Suavizado = @Sendable (
        VideoGaleriaEditable, AjustesInterpolacionVideo, @escaping @Sendable (Double) -> Void
    ) async throws -> ResultadoInterpolacionVideo

    enum Fase: Equatable {
        case inactiva
        case trabajando
        case completada(URL)
        case cancelada
        case fallida(String)
    }

    var factor: AjustesInterpolacionVideo.Factor = .x2
    var calidad: AjustesInterpolacionVideo.Calidad = .equilibrada
    @ObservationIgnored private let suavizar: Suavizado
    private(set) var fase: Fase = .inactiva
    private(set) var fraccion: Double = 0
    private(set) var resultado: ResultadoInterpolacionVideo?
    /// Aviso previo sobre el color del origen (10 bits u HDR). Se lee del clip
    /// antes de empezar y no bloquea: informa de que la salida será 8 bits SDR.
    private(set) var avisoColor: String?

    private var tarea: Task<Void, Never>?
    private var generacion = 0
    /// Generación cuya tarea se canceló y aún puede cerrar como «cancelada».
    private var generacionCancelada = -1

    init(suavizar: @escaping Suavizado = { video, ajustes, progreso in
        try await InterpoladorVideo().suavizar(
            video: video.ruta, origenJobId: video.id, carpeta: video.carpeta,
            ajustes: ajustes, progreso: progreso)
    }) {
        self.suavizar = suavizar
    }

    var ocupada: Bool {
        if case .trabajando = fase { return true }
        return false
    }

    /// Hay un resultado o un fallo: en esos estados la acción primaria de la
    /// hoja ya no es «Suavizar» (o hay un resultado listo o hay que reintentar).
    var tieneRespuesta: Bool {
        switch fase {
        case .completada, .fallida: return true
        default: return false
        }
    }

    /// Avisa del color antes de empezar. Si el clip no se puede leer no hay aviso: el
    /// error aparecerá al empezar, con su causa.
    func preparar(entrada: URL) async {
        guard avisoColor == nil else { return }
        do {
            avisoColor = try await InterpoladorVideo.avisoColor(de: entrada)
        } catch {
            avisoColor = nil
        }
    }

    func empezar(_ video: VideoGaleriaEditable) {
        cancelar()
        generacion += 1
        let miGeneracion = generacion
        fase = .trabajando
        fraccion = 0
        resultado = nil
        let ajustes = AjustesInterpolacionVideo(factor: factor, calidad: calidad, plazo: 1800)
        let (flujo, continuacion) = AsyncStream<Double>.makeStream()
        let progreso = Task { @MainActor [weak self] in
            for await valor in flujo {
                guard let self, self.generacion == miGeneracion else { return }
                self.fraccion = valor
            }
        }
        tarea = Task { @MainActor [weak self] in
            defer {
                continuacion.finish()
                progreso.cancel()
            }
            guard let self else { return }
            do {
                let nuevo = try await self.suavizar(video, ajustes, { valor in continuacion.yield(valor) })
                guard self.generacion == miGeneracion else { return }
                // Una cancelación que llega con el vídeo ya publicado no lo deshace.
                self.resultado = nuevo
                self.avisoColor = nuevo.avisoColor
                self.fraccion = 1
                self.fase = .completada(nuevo.salida)
            } catch {
                guard self.generacion == miGeneracion else { return }
                if Task.isCancelled || self.generacionCancelada == miGeneracion {
                    self.cerrarCancelada(miGeneracion)
                    return
                }
                self.fase = .fallida(ErrorLegible.causa(
                    error, respaldo: TextosZona02b.texto("zona02b.galeriasuavizado.fallo")))
                self.fraccion = 0
            }
        }
    }

    /// «Cancelada» solo se muestra cuando el temporal ya se ha borrado: al pulsar Cancelar
    /// todavía queda limpieza pendiente.
    private func cerrarCancelada(_ terminada: Int) {
        guard terminada == generacionCancelada, generacion == terminada else { return }
        fase = .cancelada
        fraccion = 0
        tarea = nil
    }

    func cancelar() {
        if ocupada {
            generacionCancelada = generacion
        } else {
            // Sin tarea activa que cerrar, invalida los avisos de progreso ya encolados.
            generacion += 1
        }
        tarea?.cancel()
    }

    /// Con trabajo en curso, Esc cancela y la hoja sigue abierta; en reposo la cierra.
    func gestionarEscape() -> Bool {
        guard ocupada else { return false }
        cancelar()
        return true
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo capturas: fija una fase sin ejecutar la interpolación real.
    func aplicarCaptura(_ modo: String?, salida: URL) {
        switch modo {
        case "suavizado-trabajando":
            fase = .trabajando
            fraccion = 0.42
        case "suavizado-cancelada":
            fase = .cancelada
            fraccion = 0
        case "suavizado-error":
            fase = .fallida(ErrorInterpolacionVideo.entradaIlegible.localizedDescription)
        case "suavizado-hecho":
            fase = .completada(salida)
            fraccion = 1
        default:
            fase = .inactiva
            fraccion = 0
        }
    }
#endif
}

struct HojaSuavizadoVideo: View {
    let video: VideoGaleriaEditable
    let duracion: Double
    let fps: Double
    let alRefrescar: () -> Void
    @Bindable var sesion: SesionSuavizadoVideo
    var modoCaptura: String? = nil

    @Environment(\.cerrarBrida) private var cerrarHoja

    private var fotogramasSalida: Int {
        Int((duracion * fps).rounded()) * sesion.factor.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            cabecera
            eleccion
            if let aviso = sesion.avisoColor {
                avisoPrevioColor(aviso)
            }
            estado
            pie
        }
        .frame(minWidth: 420, idealWidth: 520)
        .onDisappear { sesion.cancelar() }
        .onChange(of: sesion.fase) { _, nueva in
            if case .completada = nueva { alRefrescar() }
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let modoCaptura {
                sesion.aplicarCaptura(modoCaptura, salida: video.ruta)
                return
            }
#endif
            await sesion.preparar(entrada: video.ruta)
        }
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02b.texto("zona02b.galeriasuavizado.titulo"))
                .font(Estilo.encabezado)
                .foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(TextosZona02b.texto("zona02b.galeriasuavizado.explicacion"))
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var eleccion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriasuavizado.factor"))
                    .frame(width: Estilo.escalado(72), alignment: .leading)
                SelectorSegmentadoBrida(
                    opciones: AjustesInterpolacionVideo.Factor.allCases.map { ($0, $0.titulo) },
                    seleccion: $sesion.factor,
                    etiquetaAccesible: TextosZona02b.texto("zona02b.galeriasuavizado.factorAccesible"))
            }
            HStack(spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriasuavizado.calidad"))
                    .frame(width: Estilo.escalado(72), alignment: .leading)
                SelectorSegmentadoBrida(
                    opciones: AjustesInterpolacionVideo.Calidad.allCases.map { ($0, $0.titulo) },
                    seleccion: $sesion.calidad,
                    etiquetaAccesible: TextosZona02b.texto("zona02b.galeriasuavizado.calidadAccesible"))
            }
            Text(TextosZona02b.texto("zona02b.galeriasuavizado.resumen", [
                VideoEdicionNucleo.textoTiempo(duracion), "\(Int(fps.rounded()))",
                "\(Int((fps * Double(sesion.factor.rawValue)).rounded()))", "\(fotogramasSalida)",
            ]))
            .font(Estilo.procedencia)
            .monospacedDigit()
            .foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(sesion.ocupada)
    }

    private func avisoPrevioColor(_ texto: String) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
            Text(texto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var estado: some View {
        switch sesion.fase {
        case .inactiva, .cancelada:
            EmptyView()
        case .trabajando:
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02b.texto("zona02b.galeriasuavizado.enCurso"))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 8)
                    BarraProgreso(fraccion: sesion.fraccion, tinte: Estilo.acento,
                                    etiqueta: TextosZona02b.texto("zona02b.galeriasuavizado.progreso"))
                }
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.cancelar")) { sesion.cancelar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.cancelarAccesible"))
            }
        case .completada(let url):
            resultado(url)
        case .fallida(let causa):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    Text(causa).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.reintentar")) { sesion.empezar(video) }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.reintentarAccesible"))
            }
        }
    }

    private func resultado(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                Text(TextosZona02b.texto("zona02b.galeriasuavizado.hecho"))
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(url.path)
                Spacer(minLength: 8)
                if let resultado = sesion.resultado {
                    Text(TextosZona02b.texto("zona02b.galeriasuavizado.hechoDetalle", [
                        "\(resultado.fotogramas)", VideoEdicionNucleo.textoTiempo(resultado.duracion),
                    ]))
                        .font(Estilo.mono(11))
                        .monospacedDigit()
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.abrir")) { NSWorkspace.shared.open(url) }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.abrirAccesible"))
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.finderAccesible"))
                Spacer()
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.otraVez")) { sesion.empezar(video) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.otraVezAccesible"))
            }
        }
    }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            if case .cancelada = sesion.fase {
                Text(TextosZona02b.texto("zona02b.galeriasuavizado.cancelada"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            }
            Spacer()
            Button(TextosZona02b.texto("zona02b.galeriasuavizado.cerrar")) { cerrarHoja() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.cerrarAccesible"))
            // Una acción primaria por estado: en error es Reintentar y con resultado, Abrir.
            if !sesion.tieneRespuesta && !sesion.ocupada {
                Button(TextosZona02b.texto("zona02b.galeriasuavizado.suavizar")) { sesion.empezar(video) }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
                    .disabled(duracion <= 0)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriasuavizado.suavizarAccesible", ["\(sesion.factor.rawValue)"]))
            }
        }
    }
}
