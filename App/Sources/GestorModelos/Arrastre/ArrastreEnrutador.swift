//
//  ArrastreEnrutador.swift — aplicar el plan de un arrastre a la app real
//
//  El clasificador decide; este enrutador ejecuta con las rutas que ya
//  existían: el alta de modelos y el plan de `planificar` para enlaces de
//  Hugging Face y Civitai, la bandeja de Documentos y las entradas del Estudio.
//  Nada se copia aquí: las confirmaciones viven donde ya vivían.
//
//  Un rechazo nunca es silencioso: se explica en una banda con el destino
//  correcto y, cuando existe, la acción que sí sirve.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Estado visible del último rechazo

struct AvisoSoltarBrida: Identifiable, Equatable {
    enum Tono: Equatable {
        case rechazo
        case informacion
    }

    let id = UUID()
    var tono = Tono.rechazo
    /// Mensaje principal: nombra el archivo y el destino correcto.
    let mensaje: String
    /// Línea de apoyo: cuántos más y qué se ha hecho con lo aceptado.
    var detalle: String?
    /// Acción que sí sirve, si existe.
    var sugerencia: DestinoSugeridoBrida?
    /// Elemento sobre el que actúa la sugerencia.
    var elemento: ElementoSoltarBrida?
}

@Observable
@MainActor
final class EstadoSoltarBrida {
    static var compartido: EstadoSoltarBrida { EstadoPorTarea.dePrueba?.estadoSoltar ?? base }
    private static let base = EstadoSoltarBrida()

    private(set) var aviso: AvisoSoltarBrida?
    @ObservationIgnored private var cierre: Task<Void, Never>?

    func mostrar(_ aviso: AvisoSoltarBrida) {
        cierre?.cancel()
        self.aviso = aviso
        cierre = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.aviso = nil
        }
    }

    func cerrar() {
        cierre?.cancel()
        cierre = nil
        aviso = nil
    }
}

// MARK: - Bandeja de Documentos

/// Rutas que un arrastre o un Servicio dejan para que la vista de Documentos
/// cree su colección con el mismo flujo de siempre (progreso, errores y
/// avisos de EmbeddingGemma incluidos). La vista consume y vacía.
@Observable
@MainActor
final class PeticionDocumentosBrida {
    static var compartido: PeticionDocumentosBrida { EstadoPorTarea.dePrueba?.peticionDocumentos ?? base }
    private static let base = PeticionDocumentosBrida()

    private(set) var pendiente: [URL] = []

    func encolar(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendiente = urls
    }

    func vaciar() {
        pendiente = []
    }
}

// MARK: - Enrutador

@MainActor
final class EnrutadorSoltarBrida {
    static var compartido: EnrutadorSoltarBrida { EstadoPorTarea.dePrueba?.enrutador ?? base }
    private static let base = EnrutadorSoltarBrida()

    private weak var almacen: AlmacenApp?
    private weak var estado: EstadoSecciones?
    /// Lo que llegó antes de que la ventana existiera (Servicios al arrancar).
    private var pendientes: [([String], ZonaSoltarBrida)] = []

    func instalar(almacen: AlmacenApp, estado: EstadoSecciones) {
        self.almacen = almacen
        self.estado = estado
        let encolados = pendientes
        pendientes = []
        for (contenidos, zona) in encolados {
            if zona == .ventana, contenidos.count == 1,
               let url = URL(string: contenidos[0]), url.isFileURL {
                eventoExterno(url)
            } else {
                Task { await soltar(contenidos: contenidos, zona: zona) }
            }
        }
    }

    func quitar() {
        almacen = nil
        estado = nil
    }

    // MARK: Entradas

    func soltar(contenidos: [String], zona: ZonaSoltarBrida) async {
        let limpios = contenidos.compactMap { texto -> String? in
            let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
            return limpio.isEmpty ? nil : limpio
        }
        guard !limpios.isEmpty else { return }
        guard almacen != nil, estado != nil else {
            pendientes.append((limpios, zona))
            return
        }
        await aplicar(elementos: ClasificadorSoltarBrida.clasificar(limpios), zona: zona)
    }

    /// Evento externo síncrono (Dock y «Abrir con»): entrega el texto al
    /// asistente en el mismo giro y conserva el contrato, que espera la
    /// confirmación de la persona antes de actuar.
    func eventoExterno(_ url: URL) {
        guard url.isFileURL else { return }
        guard let almacen, let estado else {
            pendientes.append(([url.absoluteString], .ventana))
            return
        }
        EntradaModelosEnrutador.enrutar(url.absoluteString, almacen: almacen,
                                        estado: estado, activador: .eventoExterno)
    }

    func soltar(urls: [URL], zona: ZonaSoltarBrida) async {
        await soltar(contenidos: urls.map { url in
            url.isFileURL ? url.path : url.absoluteString
        }, zona: zona)
    }

    func soltar(providers: [NSItemProvider], zona: ZonaSoltarBrida) async {
        guard !providers.isEmpty else { return }
        let contenidos = await EntradaModelosEnrutador.contenidosDesdeProviders(providers)
        await soltar(contenidos: contenidos, zona: zona)
    }

    /// Clasifica y ejecuta. Carga los recursos del Estudio solo cuando el
    /// arrastre trae audio o cae en el Estudio: sin motor cover, el audio se
    /// rechaza con su causa en vez de quedar en una entrada invisible.
    func aplicar(elementos: [ElementoSoltarBrida], zona: ZonaSoltarBrida) async {
        guard !elementos.isEmpty else { return }
        let estudio = AlmacenEstudio.compartido
        var contexto = ContextoSoltarBrida(zona: zona, modalidadEstudio: estudio.modalidad)
        // Los medios necesitan las plantillas del Estudio para elegir su modo;
        // sin ellas, «Imagen a imagen» no existiría al soltar una imagen.
        let necesitaRecursos = zona == .estudio || elementos.contains { elemento in
            switch elemento.tipo {
            case .imagen, .video, .audio: true
            default: false
            }
        }
        if necesitaRecursos {
            await estudio.cargar()
            contexto.modalidadEstudio = estudio.modalidad
            contexto.admiteAudioCover = estudio.modosMusicaDisponibles.contains(.cover)
                || (estudio.modalidad == .musica && estudio.modoMusica == .acompanamiento)
        }
        await ejecutar(ClasificadorSoltarBrida.plan(para: elementos, contexto: contexto))
    }

    // MARK: Plan

    private func ejecutar(_ plan: PlanSoltarBrida) async {
        guard let almacen, let estado else { return }
        var detalles: [String] = []

        if !plan.documentos.isEmpty {
            // La vista de Documentos crea la colección con su mismo flujo
            // (progreso, errores y avisos de EmbeddingGemma): aquí solo se
            // deja la petición y se abre la pestaña.
            PeticionDocumentosBrida.compartido.encolar(plan.documentos)
            estado.abrirAsistente(.documentos)
            if plan.documentos.count > 1 {
                detalles.append(TextosZona02a.t("arrastre.documentos.varios", String(plan.documentos.count)))
            }
        }

        if let primera = plan.estudio.first {
            aplicarEstudio(primera, estado: estado)
            if plan.estudio.count > 1 {
                detalles.append(TextosZona02a.t("arrastre.estudio.uno"))
            }
        }

        if let primerModelo = plan.altas.first {
            EntradaModelosEnrutador.enrutarContenidos([primerModelo.path], almacen: almacen,
                                                     estado: estado, activador: .gestoUsuario)
            if plan.altas.count > 1 {
                detalles.append(TextosZona02a.t("arrastre.alta.uno"))
            }
        }

        if let primerEnlace = plan.descargas.first {
            EntradaModelosEnrutador.enrutarContenidos([primerEnlace.absoluteString], almacen: almacen,
                                                     estado: estado, activador: .gestoUsuario)
            if plan.descargas.count > 1 {
                detalles.append(TextosZona02a.t("arrastre.descarga.una"))
            }
        }

        if plan.omitidos > 0 {
            detalles.append(MotivoRechazoBrida.exceso(plan.omitidos).mensaje(nombre: ""))
        }

        guard let primerRechazo = plan.rechazos.first else {
            if !detalles.isEmpty {
                EstadoSoltarBrida.compartido.mostrar(AvisoSoltarBrida(
                    tono: .informacion,
                    mensaje: detalles[0],
                    detalle: detalles.count > 1 ? detalles[1...].joined(separator: " ") : nil))
            }
            return
        }
        var detalle: String?
        let extras = plan.rechazos.count - 1
        if extras > 0 { detalle = extras == 1 ? TextosZona02a.t("arrastre.extra.uno") : TextosZona02a.t("arrastre.extra.otros", String(extras)) }
        let union = ([detalle].compactMap { $0 } + detalles).joined(separator: " ")
        EstadoSoltarBrida.compartido.mostrar(AvisoSoltarBrida(
            mensaje: primerRechazo.mensaje,
            detalle: union.isEmpty ? nil : union,
            sugerencia: primerRechazo.sugerencia,
            elemento: primerRechazo.elemento))
    }

    private func aplicarEstudio(_ entrada: EntradaEstudioSoltarBrida, estado: EstadoSecciones) {
        let estudio = AlmacenEstudio.compartido
        switch entrada.destino {
        case .imagen:
            // La entrada se confirma en el formulario de imagen a imagen. Si el
            // Estudio estaba en texto a imagen, se cambia; si no hay ese modo,
            // se explica en vez de dejar una entrada que no se puede ver.
            if estudio.modoImagen == .txt2img {
                guard estudio.modosDisponibles.contains(.img2img) else {
                    EstadoSoltarBrida.compartido.mostrar(AvisoSoltarBrida(
                        mensaje: TextosZona02a.t("arrastre.estudio.sin-img2img", entrada.url.lastPathComponent),
                        detalle: TextosZona02a.t("arrastre.estudio.instala-img2img")))
                    return
                }
                estudio.elegirModo(.img2img)
            }
            estudio.pedirArchivo(entrada.url)
        case .video:
            if estudio.modoVideo != .img2vid, estudio.modosVideoDisponibles.contains(.img2vid) {
                estudio.elegirModoVideo(.img2vid)
            }
            estudio.pedirArchivoVideo(entrada.url)
        case .musica:
            // Quien ya está acompañando una pista suelta la suya: no se le cambia de modo.
            if estudio.modoMusica != .acompanamiento, estudio.modosMusicaDisponibles.contains(.cover) {
                estudio.elegirModoMusica(.cover)
            }
            estudio.pedirArchivo(entrada.url)
        case .tresD:
            let tresD = AlmacenEstudio3D.compartido
            if tresD.modo == .piezas { tresD.anadirImagenPiezas(entrada.url) } else { tresD.usar(archivo: entrada.url) }
        }
        if let seccionEstudio = Seccion.todasPorId["estudio"] {
            estado.seleccionar(seccionEstudio)
        }
        estado.solicitarControl(seccion: "estudio", pestana: entrada.destino.pestana)
    }

    /// Ejecuta la acción que ofrece un rechazo (dar de alta, abrir en el
    /// Estudio o en Documentos) con el elemento que lo provocó.
    func realizar(sugerencia: DestinoSugeridoBrida, elemento: ElementoSoltarBrida?) async {
        guard let elemento, let url = elemento.url else { return }
        EstadoSoltarBrida.compartido.cerrar()
        switch sugerencia {
        case .alta:
            // La alta de modelos no depende de la zona: se abre su asistente.
            await soltar(contenidos: [url.path], zona: .ventana)
        case .estudio:
            await soltar(contenidos: [url.path], zona: .estudio)
        case .documentos:
            await soltar(contenidos: [url.path], zona: .documentos)
        }
    }
}

// MARK: - Modificadores

/// Zona que acepta un arrastre con su propia regla y un borde de acento
/// mientras el puntero está encima. El gesto se consume siempre: un tipo que
/// no vale se explica aquí, no cae en otro destino por detrás.
struct ModificadorRecibeSoltarBrida: ViewModifier {
    let zona: ZonaSoltarBrida
    @State private var sobrevolando = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if sobrevolando {
                    Estilo.forma(.control)
                        .strokeBorder(Estilo.acento, lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onDrop(of: [.fileURL, .url, .text], isTargeted: $sobrevolando) { providers in
                Task { await EnrutadorSoltarBrida.compartido.soltar(providers: providers, zona: zona) }
                return true
            }
    }
}

/// Banda del último rechazo. Superficie opaca, borde de 1 pt y una acción
/// real; se va sola a los 12 s o con «Cerrar».
struct VistaAvisoSoltarBrida: View {
    let aviso: AvisoSoltarBrida

    var body: some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(aviso.tono == .rechazo ? .aviso : .aplicado)
                .foregroundStyle(aviso.tono == .rechazo ? Estilo.estadoTrabajando : Estilo.estadoActivo)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(aviso.tono == .rechazo ? TextosZona02a.t("arrastre.aviso.rechazo") : TextosZona02a.t("arrastre.aviso.aceptado"))
                    .font(Estilo.fuente(.etiqueta))
                    .foregroundStyle(Estilo.textoEnfasis)
                Text(aviso.mensaje)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if let detalle = aviso.detalle, !detalle.isEmpty {
                    Text(detalle)
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            if let sugerencia = aviso.sugerencia {
                Button(sugerencia.titulo) {
                    Task {
                        await EnrutadorSoltarBrida.compartido.realizar(sugerencia: sugerencia,
                                                                       elemento: aviso.elemento)
                    }
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
            }
            Button {
                EstadoSoltarBrida.compartido.cerrar()
            } label: {
                IconoPixel(.cerrar)
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
            .tooltipBrida(TextosZona02a.t("arrastre.aviso.cerrar"))
            .accessibilityLabel(TextosZona02a.t("arrastre.aviso.cerrar"))
        }
        .padding(Estilo.espacioControl)
        .cajaBrida(borde: Estilo.lineaFuerte)
        .frame(maxWidth: 640)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("arrastre.aviso.accesible", aviso.mensaje))
    }
}

struct ModificadorAvisoSoltarBrida: ViewModifier {
    @State private var estado = EstadoSoltarBrida.compartido
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                ZStack {
                    if let aviso = estado.aviso {
                        VistaAvisoSoltarBrida(aviso: aviso)
                            .padding(Estilo.espacioMargen)
                            .transition(.aviso(reducir: reducir))
                    }
                }
                .animation(MovimientoBrida.fundido(estado.aviso == nil ? .salida : .estandar, reducir: reducir),
                           value: estado.aviso == nil)
            }
    }
}

extension View {
    /// Recibe arrastres con la regla de la zona. El borde de acento aparece
    /// solo mientras hay algo encima.
    func recibeSoltarBrida(_ zona: ZonaSoltarBrida) -> some View {
        modifier(ModificadorRecibeSoltarBrida(zona: zona))
    }

    /// Muestra el último rechazo de un arrastre sobre la sección.
    func avisoSoltarBrida() -> some View {
        modifier(ModificadorAvisoSoltarBrida())
    }
}
