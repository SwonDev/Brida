//
//  EnsambladoVideoGaleria.swift — hoja para unir de 2 a N clips
//
//  Elige clips de la Galería, fija su orden, elige MP4 o MOV y ensambla. La
//  hoja no toca los originales: la generación nueva aparece al refrescar la
//  Galería. Estados de vacío, en curso, error y éxito; teclado y VoiceOver.
//

import Foundation
import GestorModelosCore
import SwiftUI

enum FaseEnsambladoGaleria: Equatable {
    case eligiendo
    case ensamblando
    case exito(ResultadoEnsamblado)
    case error(String)
}

@MainActor
protocol EjecutorVideoGaleria: AnyObject {
    func cancelar()
    func ejecutar(
        clips: [ClipEnsamblado],
        formato: FormatoEnsambladoVideo,
        raizGeneraciones: URL,
        alProgreso: @escaping @Sendable (Double) -> Void
    ) async throws -> ResultadoEnsamblado
}

@MainActor
private final class EjecutorVideoGaleriaFFmpeg: EjecutorVideoGaleria {
    private let ensamblador: EnsambladorVideoFFmpeg

    init(ejecutable: URL, ffprobe: URL) {
        ensamblador = EnsambladorVideoFFmpeg(ejecutable: ejecutable, ffprobe: ffprobe)
    }

    func cancelar() {
        ensamblador.cancelar()
    }

    func ejecutar(
        clips: [ClipEnsamblado],
        formato: FormatoEnsambladoVideo,
        raizGeneraciones: URL,
        alProgreso: @escaping @Sendable (Double) -> Void
    ) async throws -> ResultadoEnsamblado {
        try await ensamblador.ensamblar(
            clips: clips,
            formato: formato,
            raizGeneraciones: raizGeneraciones,
            alProgreso: alProgreso
        )
    }
}

@MainActor
final class SalidaEnsambladoGaleria {
    private let asignarEnsamblador: (EjecutorVideoGaleria?) -> Void
    private let cambiarFase: (FaseEnsambladoGaleria) -> Void
    private let cambiarProgreso: (Double) -> Void
    private let terminar: (ResultadoEnsamblado) -> Void

    init(
        alAsignarEnsamblador: @escaping @MainActor (EjecutorVideoGaleria?) -> Void,
        alCambiarFase: @escaping @MainActor (FaseEnsambladoGaleria) -> Void,
        alCambiarProgreso: @escaping @MainActor (Double) -> Void,
        alTerminar: @escaping (ResultadoEnsamblado) -> Void
    ) {
        asignarEnsamblador = alAsignarEnsamblador
        cambiarFase = alCambiarFase
        cambiarProgreso = alCambiarProgreso
        terminar = alTerminar
    }

    func guardar(_ ensamblador: EjecutorVideoGaleria?) { asignarEnsamblador(ensamblador) }
    func establecer(_ fase: FaseEnsambladoGaleria) { cambiarFase(fase) }
    func establecerProgreso(_ valor: Double) { cambiarProgreso(valor) }
    func completar(_ resultado: ResultadoEnsamblado) { terminar(resultado) }
}

@MainActor
final class ControlGeneracionEnsambladoGaleria {
    private(set) var generacionActual = UUID()
    private var tareaResolucion: Task<Void, Never>?

    @discardableResult
    func iniciar(
        alIniciar: @escaping @MainActor (UUID) -> Void = { _ in },
        resolver: @escaping @MainActor () async -> RutasHerramientasEnsamblado,
        alResolver: @escaping @MainActor (UUID, RutasHerramientasEnsamblado) async -> Void
    ) -> (identificador: UUID, tarea: Task<Void, Never>) {
        let identificador = UUID()
        generacionActual = identificador
        alIniciar(identificador)
        let tarea = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.limpiarResolucionSiVigente(identificador) }
            let rutas = await resolver()
            // El cuerpo que consume las rutas aplica la guarda de generación.
            // Mantener esa frontera en un método compartido permite probar la carrera real.
            await alResolver(identificador, rutas)
        }
        tareaResolucion = tarea
        return (identificador, tarea)
    }

    func resolverYEnsamblar(
        identificador: UUID,
        rutas: RutasHerramientasEnsamblado,
        clips: [ClipEnsamblado],
        formato: FormatoEnsambladoVideo,
        raizGeneraciones: URL,
        tareaCancelada: @MainActor () -> Bool,
        crearEnsamblador: @MainActor (URL, URL) -> EjecutorVideoGaleria,
        salida: SalidaEnsambladoGaleria
    ) async {
        defer { finalizar(identificador) }
        guard puedeContinuar(identificador, tareaCancelada: tareaCancelada()) else { return }

        guard let ffmpeg = rutas.ffmpeg else {
            asignarMensajeErrorVideo(ErrorEnsambladoVideo.ffmpegNoDisponible, en: .ensamblado) {
                salida.establecer(.error($0))
            }
            return
        }
        guard let ffprobe = rutas.ffprobe else {
            asignarMensajeErrorVideo(ErrorEnsambladoVideo.ffprobeNoDisponible, en: .ensamblado) {
                salida.establecer(.error($0))
            }
            return
        }

        guard puedeContinuar(identificador, tareaCancelada: tareaCancelada()) else { return }
        let ensamblador = crearEnsamblador(ffmpeg, ffprobe)
        guard puedeContinuar(identificador, tareaCancelada: tareaCancelada()) else {
            ensamblador.cancelar()
            return
        }
        salida.guardar(ensamblador)

        do {
            let resultado = try await ensamblador.ejecutar(
                clips: clips,
                formato: formato,
                raizGeneraciones: raizGeneraciones,
                alProgreso: { valor in
                    Task { @MainActor in
                        guard self.esGeneracionActual(identificador) else { return }
                        salida.establecerProgreso(valor)
                    }
                })
            if esGeneracionActual(identificador) {
                salida.guardar(nil)
                salida.establecerProgreso(0)
                salida.establecer(.exito(resultado))
            }
            // Un resultado exitoso vuelve solo después de mover la carpeta final.
            // Está confirmado aunque la tarea se cancele mientras se notifica.
            salida.completar(resultado)
        } catch let error as ErrorEnsambladoVideo {
            guard esGeneracionActual(identificador) else { return }
            salida.guardar(nil)
            if error == .cancelado || tareaCancelada() {
                salida.establecerProgreso(0)
                salida.establecer(.eligiendo)
            } else {
                asignarMensajeErrorVideo(error, en: .ensamblado) {
                    salida.establecer(.error($0))
                }
            }
        } catch {
            guard esGeneracionActual(identificador) else { return }
            salida.guardar(nil)
            if tareaCancelada() {
                salida.establecerProgreso(0)
                salida.establecer(.eligiendo)
            } else {
                asignarMensajeErrorVideo(error, en: .ensamblado) {
                    salida.establecer(.error($0))
                }
            }
        }
    }

    func esGeneracionActual(_ identificador: UUID) -> Bool {
        generacionActual == identificador
    }

    func puedeContinuar(_ identificador: UUID, tareaCancelada: Bool) -> Bool {
        esGeneracionActual(identificador) && !tareaCancelada
    }

    @discardableResult
    func cancelarResolucion() -> Bool {
        let habiaTarea = tareaResolucion != nil
        generacionActual = UUID()
        tareaResolucion?.cancel()
        tareaResolucion = nil
        return habiaTarea
    }

    func cancelarTareaVigente() {
        tareaResolucion?.cancel()
    }

    func finalizar(_ identificador: UUID) {
        guard esGeneracionActual(identificador) else { return }
        tareaResolucion = nil
        generacionActual = UUID()
    }

    private func limpiarResolucionSiVigente(_ identificador: UUID) {
        guard esGeneracionActual(identificador) else { return }
        tareaResolucion = nil
    }
}

struct EnsambladoVideoGaleria: View {
    let videos: [VideoGaleriaEditable]
    let alCerrar: () -> Void
    let alTerminar: (ResultadoEnsamblado) -> Void

    @State private var orden: [VideoGaleriaEditable] = []
    @State private var formato: FormatoEnsambladoVideo = .mp4
    @State private var fase: FaseEnsambladoGaleria = .eligiendo
    @State private var progreso: Double = 0
    @State private var ensamblador: (any EjecutorVideoGaleria)?
    @State private var controlGeneracion = ControlGeneracionEnsambladoGaleria()
    @FocusState private var foco: String?

    init(videos: [VideoGaleriaEditable], seleccionInicial: Set<String> = [],
         faseInicial: FaseEnsambladoGaleria = .eligiendo, progresoInicial: Double = 0,
         alCerrar: @escaping () -> Void,
         alTerminar: @escaping (ResultadoEnsamblado) -> Void) {
        self.videos = videos
        self.alCerrar = alCerrar
        self.alTerminar = alTerminar
        let iniciales = videos.filter { seleccionInicial.contains($0.id) }
        _orden = State(initialValue: iniciales.count >= 2 ? iniciales : [])
        _fase = State(initialValue: faseInicial)
        _progreso = State(initialValue: progresoInicial)
    }

    private var ensamblando: Bool { fase == .ensamblando }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            cabecera
            if videos.count < 2 {
                vacio
            } else {
                switch fase {
                case .eligiendo:
                    selector
                case .ensamblando:
                    enCurso
                case .exito(let resultado):
                    exito(resultado)
                case .error(let mensaje):
                    fallo(mensaje)
                }
            }
            ReglaBrida()
            pie
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear {
            controlGeneracion.cancelarResolucion()
            ensamblador?.cancelar()
            ensamblador = nil
        }
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.001")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.002"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var vacio: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.003"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.004"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        }
        .padding(.vertical, Estilo.espacioGrupo)
        .accessibilityElement(children: .combine)
    }

    private var selector: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                MenuBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.005"),
                          opciones: FormatoEnsambladoVideo.allCases.map { ($0, $0.titulo) },
                          seleccion: $formato)
                Spacer(minLength: Estilo.espacioControl)
                Text(orden.isEmpty
                     ? TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.006")
                     : TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.007", [String(describing: (orden.count)), String(describing: (orden.count == 1 ? TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.042") : TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.043")))]))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }

            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.008"))
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(videos) { video in
                            filaDisponible(video)
                            ReglaBrida()
                        }
                    }
                }
                .frame(height: min(CGFloat(videos.count) * 44 + 4, 176))
                .barrasEnMargenBrida()
            }

            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.009"))
                if orden.isEmpty {
                    Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.010"))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                        .padding(.vertical, Estilo.espacioControl)
                } else {
                    ForEach(Array(orden.enumerated()), id: \.element.id) { indice, video in
                        filaOrden(video, indice: indice)
                        if indice < orden.count - 1 { ReglaBrida() }
                    }
                }
            }

            if orden.count == 1 {
                Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.011"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
            } else if orden.count >= 2 {
                Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.012"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private func filaDisponible(_ video: VideoGaleriaEditable) -> some View {
        let dentro = orden.contains { $0.id == video.id }
        return Button {
            alternar(video)
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(dentro ? .casillaMarcada : .casillaVacia)
                    .foregroundStyle(dentro ? Estilo.acento : Estilo.iconoTerciario)
                Text(video.titulo)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Estilo.espacioControl)
                Text(dentro ? TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.013") : TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.014"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(dentro ? Estilo.acento : Estilo.textoSecundario)
                Text(video.etiquetaLista)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityLabel(dentro ? TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.015", [String(describing: (video.titulo))])
                                  : TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.016", [String(describing: (video.titulo))]))
        .accessibilityAddTraits(dentro ? [.isSelected] : [])
        .focused($foco, equals: "disponible-\(video.id)")
    }

    private func filaOrden(_ video: VideoGaleriaEditable, indice: Int) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(String(format: "%02d", indice + 1))
                .font(Estilo.mono(11)).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                .frame(width: Estilo.escalado(24), alignment: .leading)
            Text(video.titulo)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.017")) { mover(indice, a: indice - 1) }
                .buttonStyle(.bridaSecundario)
                .font(Estilo.mono(12))
                .disabled(indice == 0)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.018", [String(describing: (video.titulo))]))
            Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.019")) { mover(indice, a: indice + 1) }
                .buttonStyle(.bridaSecundario)
                .font(Estilo.mono(12))
                .disabled(indice == orden.count - 1)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.020", [String(describing: (video.titulo))]))
            Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.021")) { quitar(video) }
                .buttonStyle(.bridaSecundario)
                .font(Estilo.mono(12))
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.022", [String(describing: (video.titulo))]))
        }
        .frame(minHeight: 28)
        .focused($foco, equals: "orden-\(video.id)")
    }

    private var enCurso: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                InsigniaBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.023"), tono: .trabajando)
                Spacer(minLength: Estilo.espacioControl)
                Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.024", [String(describing: (Int((progreso * 100).rounded())))]))
                    .font(Estilo.mono(11)).monospacedDigit()
                    .foregroundStyle(Estilo.textoSecundario)
            }
            BarraCapacidad(fraccion: progreso, tinte: Estilo.acento, altura: 6,
                           etiquetaAccesible: TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.025"))
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.026"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.027")) { cancelar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.028"))
                Spacer()
            }
        }
        .padding(.vertical, Estilo.espacioControl)
    }

    private func exito(_ resultado: ResultadoEnsamblado) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            InsigniaBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.029"), tono: .activo)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.030"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.031", [String(describing: (resultado.salida.lastPathComponent)), String(describing: (VideoEdicionNucleo.textoTiempo(resultado.duracion)))]))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.middle)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.032"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        .accessibilityElement(children: .combine)
    }

    private func fallo(_ mensaje: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            InsigniaBrida(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.033"), tono: .error)
            Text(mensaje)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.034"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.035")) { ensamblar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.036"))
        }
        .accessibilityElement(children: .contain)
    }

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.037"), action: cerrar)
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(ensamblando ? TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.038") : TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.039"))
            Spacer()
            if case .eligiendo = fase {
                Button(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.040")) { ensamblar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(orden.count < 2 || ensamblador != nil)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriaensambladovideogaleriaswi.041"))
            }
        }
    }

    private func alternar(_ video: VideoGaleriaEditable) {
        if let indice = orden.firstIndex(where: { $0.id == video.id }) {
            orden.remove(at: indice)
        } else {
            orden.append(video)
        }
    }

    private func quitar(_ video: VideoGaleriaEditable) {
        orden.removeAll { $0.id == video.id }
    }

    private func mover(_ indice: Int, a destino: Int) {
        guard orden.indices.contains(indice), orden.indices.contains(destino) else { return }
        orden.swapAt(indice, destino)
    }

    private func cerrar() {
        controlGeneracion.cancelarResolucion()
        ensamblador?.cancelar()
        ensamblador = nil
        alCerrar()
    }

    private func cancelar() {
        if let ensamblador {
            controlGeneracion.cancelarTareaVigente()
            ensamblador.cancelar()
        } else {
            controlGeneracion.cancelarResolucion()
            fase = .eligiendo
            progreso = 0
        }
    }

    private func ensamblar() {
        guard !ensamblando, ensamblador == nil else { return }
        guard orden.count >= 2, let primera = orden.first,
              let raiz = VideoEdicionNucleo.raizGeneraciones(desdeCarpeta: primera.carpeta) else {
            asignarMensajeErrorVideo(ErrorEnsambladoVideo.fueraDeGaleria, en: .ensamblado) {
                fase = .error($0)
            }
            return
        }
        let clips = orden.map { ClipEnsamblado(id: $0.id, ruta: $0.ruta, titulo: $0.titulo) }
        let formatoElegido = formato
        let control = controlGeneracion
        let salida = SalidaEnsambladoGaleria(
            alAsignarEnsamblador: { self.ensamblador = $0 },
            alCambiarFase: { fase = $0 },
            alCambiarProgreso: { progreso = $0 },
            alTerminar: alTerminar
        )
        control.iniciar(
            alIniciar: { _ in
                progreso = 0
                fase = .ensamblando
            },
            resolver: { await ResolutorHerramientasEnsamblado.resolver() },
            alResolver: { identificador, rutas in
                await control.resolverYEnsamblar(
                    identificador: identificador,
                    rutas: rutas,
                    clips: clips,
                    formato: formatoElegido,
                    raizGeneraciones: raiz,
                    tareaCancelada: { Task.isCancelled },
                    crearEnsamblador: { ffmpeg, ffprobe in
                        EjecutorVideoGaleriaFFmpeg(ejecutable: ffmpeg, ffprobe: ffprobe)
                    },
                    salida: salida
                )
            }
        )
    }
}
