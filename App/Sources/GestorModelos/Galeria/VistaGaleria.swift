//
//  VistaGaleria.swift — pestaña «Galería»
//
//  Un tipo por generación (Imagen, Vídeo, Voz, Música, 3D) más la Papelera.
//  Rejilla perezosa con tarjeta por generación, filtros (modelo, LoRA, fecha,
//  orden, texto y duración), selección múltiple, favoritos, ficha completa,
//  «Usar en Estudio» y borrado/restauración con confirmación firmada. Sin red.
//

import UniformTypeIdentifiers
import AppKit
import Foundation
import GestorModelosCore
import SwiftUI

/// La galería tiene dos formas de buscar. El modo texto filtra la rejilla
/// existente; el modo significado consulta el índice local de artefactos.
enum ModoBusquedaGaleria: String, Sendable {
    case texto, semantico
}

/// Copia al estado de la cabecera la marca de lectura persistida por el almacén.
/// `initial: true` cubre el caso en que el resultado llegó antes de mostrar la vista.
struct SelloHoraLecturaGaleria: ViewModifier {
    let hora: Date?
    let publicar: (Date?) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: hora, initial: true) { _, nueva in publicar(nueva) }
    }
}

/// Pareja del comparador con la posición inicial de la cortinilla.
private struct ComparacionGaleria: Equatable {
    var a: ImagenComparador
    var b: ImagenComparador
    var fraccionInicial: CGFloat
    var volverAVersiones: ImagenEditableGaleria? = nil

    mutating func intercambiar() {
        let anteriorA = a
        a = b
        b = anteriorA
    }
}

struct VistaGaleria: View {
    let estado: EstadoSecciones

    @State var almacen = AlmacenGaleria()
    @State var almacenArtefactos = AlmacenArtefactosBusqueda()
    @State private var modoBusqueda: ModoBusquedaGaleria = .texto
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    @State private var exportando: DocumentoRecetaJSON? = nil
    /// La barra de filtros recuerda si está plegada entre sesiones.
    @AppStorage("galeria.filtros.plegados") private var filtrosPlegados = false
    /// Comparador A/B abierto sobre la rejilla de imágenes.
    @State private var comparacion: ComparacionGaleria?
    @State private var compararAlCargar = false
    @State private var cortinaCaptura = CortinaAB.fraccionInicial
    /// Generación abierta en la vista previa (Espacio).
    @State private var previa: ElementoGaleria?
    /// Editor de vídeo abierto sobre la sección, sin ventana aparte.
    @State private var editorVideo: VideoGaleriaEditable?
    /// Hoja para unir varios clips de la Galería.
    @State private var ensamblando = false
    /// Editor rápido de imagen abierto sobre la rejilla.
    @State private var editandoImagen: ImagenEditableGaleria?
    /// Original cuyas ediciones se listan en la hoja «Versiones».
    @State private var viendoVersiones: ImagenEditableGaleria?
    /// Continuación desde el último fotograma de un vídeo.
    @State private var continuandoVideo = false
    @State private var errorContinuacion: String?
    @State private var elementoPorContinuar: ElementoGaleria?
    @State private var importando = false
    @State private var errorImportacion: String?
    /// La hoja «Describir imagen» y su estado, compartida por toda la Galería.
    @State private var almacenDescribir = AlmacenDescribirImagen()
    @State private var describiendo: ElementoGaleria?
    /// Receta ya aplicada al abrir el editor en una captura.
    @State private var recetaCapturaR621 = RecetaEdicionImagen()
    /// Hojas para nombrar un tablero o una etiqueta de la selección.
    @State private var nombrandoTablero = false
    @State private var etiquetando = false
    /// Resultado del último lote exportado, en una frase.
    @State private var avisoLote: String?
    @State private var tareaExportacion: Task<Void, Never>?
    @State private var progresoLote: ExportacionLoteGaleria.Progreso?
    @State private var cancelandoLote = false
    /// Foco de teclado de la rejilla, con el mismo patrón que Descargas.
    @FocusState private var focoTarjeta: String?
    @State private var focoVisualTarjeta = FocoVisualFilas()
    @State private var tarjetaActiva: String?
    @State private var idsFocoGaleria: [String] = []
    @State private var indiceFocoPorID: [String: Int] = [:]
    @State private var enfocadoCaptura = false
    @State private var anchoRejilla = AnchoDeLista.alMontar("galeria")
    @State private var desplazadorFoco = DesplazadorFocoFilasBrida()
    /// Tarjeta con el aro de foco; no se lee `focoTarjeta` en las tarjetas (véase `NavegacionTecladoFilas.swift`).
    /// Ventana de trabajo: la sesión guarda y restaura su estado. La sección principal no.
    var sesionVentana = false
    /// Foco pedido al filtro de búsqueda al aparecer (ventana de Galería); la Galería principal no lo pide.
    var focoBusqueda: Binding<Bool>? = nil
    /// Desplazamiento de la rejilla por identidad del elemento de arriba: destino de restauración.
    @State private var desplazamiento: String?
    @State private var posicionRejilla = ScrollPosition()
    /// Primer elemento visible: lo que la sesión guarda mientras la persona recorre la rejilla.
    @State private var anclaVisible: String?
    /// Hasta aplicar la sesión no se guarda: evita escribir un estado a medias.
    @State private var sesionRestaurada = false
    /// Copia la hora que el almacén selló al completar la lectura viva.
    @State private var horaSellada: Date?

    /// Con filtros activos, la cabecera dice cuántos quedan de los del total («0 de 15»); sin filtros, el total.
    private var textoLecturaTotal: String {
        let total = PestanaGaleria.textoTotal(almacen.total, papelera: almacen.pestana.esPapelera)
        guard almacen.hayFiltrosActivos else { return total }
        return TextosZona02b.texto("zona02b.galeriavistagaleriaswift.114", [FormatoNumeros.entero(almacen.elementosVisibles.count), total])
    }

    /// La hora de la última lectura completada aparece una sola vez; el tiempo
    /// relativo vive solo en la ayuda emergente (`lecturaTooltip`).
    static func lecturaCabecera(total: String, desdeInstantanea: Bool, horaInstantanea: Date?,
                                horaLecturaViva: Date?) -> String {
        if desdeInstantanea {
            guard let horaInstantanea else { return TextosZona02b.texto("zona02b.galeriavistagaleriaswift.002") }
            let hora = FormatoNumeros.hora(horaInstantanea)
            return TextosZona02b.texto("zona02b.indicadoractualizandos24swift.003", [hora])
        }
        guard let horaLecturaViva else { return TextosZona02b.texto("zona02b.galeria.sinlectura") }
        let hora = FormatoNumeros.hora(horaLecturaViva)
        let actualizado = TextosZona02b.texto("zona02b.galeria.actualizado", [hora])
        return total.isEmpty ? actualizado : "\(actualizado) · \(total)"
    }

    static func indicadorActualizandoCabecera(refrescando: Bool) -> IndicadorCabecera? {
        guard refrescando else { return nil }
        return IndicadorCabecera(desdeInstantanea: true, refrescando: true, hora: nil)
    }

    /// Ayuda emergente de la cabecera: el tiempo relativo de la
    /// lectura viva, fuera de la pantalla. La cabecera cita la hora de reloj; el
    /// «hace N min» se queda aquí. Sin lectura viva no hay tooltip.
    static func lecturaTooltip(desdeInstantanea: Bool, horaLecturaViva: Date?, ahora: Date) -> String? {
        guard !desdeInstantanea, let horaLecturaViva else { return nil }
        let marca = MarcaFrescura(capturado: horaLecturaViva, fuente: "galeria", tipo: .lecturaViva)
        return marca.resumen(ahora: ahora)
    }

    private var lecturaCabecera: String {
        Self.lecturaCabecera(total: textoLecturaTotal,
                              desdeInstantanea: almacen.desdeInstantanea,
                              horaInstantanea: almacen.horaInstantanea,
                              horaLecturaViva: horaUltimaLectura)
    }

    private var lecturaTooltip: String? {
        Self.lecturaTooltip(desdeInstantanea: almacen.desdeInstantanea,
                            horaLecturaViva: horaUltimaLectura,
                            ahora: ArgumentosCaptura.ahora())
    }

    /// La instantánea tiene su propia marca; la lectura viva sale del almacén.
    private var horaUltimaLectura: Date? { horaSellada }

    /// Estado que la sesión guarda: pestaña, filtros y selección, más desplazamiento y pareja A/B.
    private var estadoSesion: EstadoGaleriaGuardado {
        var guardado = almacen.estadoGuardado
        guardado.desplazamiento = anclaVisible ?? desplazamiento
        guardado.comparacion = comparacion.map { [$0.a.id, $0.b.id] }
        return guardado
    }

    /// Tras la lectura de la sesión: la pareja A/B si sus dos elementos siguen, el desplazamiento si
    /// su elemento sigue visible y la selección sin ausentes. Lo que falta cae al inicio sin error.
    private func restaurarTrasLectura() {
        if let ids = RestauracionBrida.compartida.galeriaGuardada?.comparacion, ids.count == 2,
           let a = almacen.elementos.first(where: { $0.jobId == ids[0] }).flatMap(imagenComparador),
           let b = almacen.elementos.first(where: { $0.jobId == ids[1] }).flatMap(imagenComparador) {
            comparacion = ComparacionGaleria(a: a, b: b, fraccionInicial: cortinaCaptura)
        }
        if let guardado = RestauracionBrida.compartida.galeriaGuardada {
            almacen.restaurarSeleccion(guardado)
            // El desplazamiento se fija tras la carga: antes de que la rejilla tenga sus
            // elementos no hay ancla visible y el scroll no se aplica.
            if let id = guardado.desplazamiento,
               almacen.elementosVisibles.contains(where: { $0.jobId == id }) {
                desplazamiento = id
                anclaVisible = id
            } else {
                desplazamiento = nil
                anclaVisible = nil
            }
        }
        sesionRestaurada = true
    }

    /// Lleva la rejilla al ancla guardada, con un turno para que la rejilla ya tenga su ancho y otro por si cambió al ir.
    private func aplicarDesplazamiento(_ id: String?) {
        guard sesionVentana, let id else { return }
        Task { @MainActor in
            for _ in 0..<2 {
                await Task.yield()
                if let y = desplazadorFoco.destino(id, ancla: .top) { posicionRejilla.scrollTo(y: y) }
            }
        }
    }

    var body: some View {
        contenidoPrincipal
            .modifier(SelloHoraLecturaGaleria(hora: almacen.horaLecturaCompletada) { horaSellada = $0 })
            .cabeceraBrida(
                subtitulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.001"),
                lectura: lecturaCabecera,
                lecturaTooltip: lecturaTooltip,
                indicador: Self.indicadorActualizandoCabecera(refrescando: almacen.refrescando))
            .onAppear { sincronizarFocoGaleria() }
            .onChange(of: almacen.elementosVisibles.map(\.jobId)) { _, _ in sincronizarFocoGaleria() }
            .onChange(of: almacen.elegidoId) { anterior, nuevo in
                // Esc vuelve de la ficha: el foco regresa a la tarjeta que la abrió.
                guard anterior != nil, nuevo == nil, let anterior else { return }
                NavegacionFilasBrida.enfocar(anterior, foco: $focoTarjeta,
                                             activa: &tarjetaActiva, desplazador: desplazadorFoco,
                                             visual: focoVisualTarjeta)
            }
            .onChange(of: estadoSesion) { _, nuevo in
                guard sesionVentana, sesionRestaurada else { return }
                RestauracionBrida.compartida.guardarGaleria(nuevo)
            }
            .onChange(of: almacen.desdeInstantanea) { _, esInstantanea in
                if esInstantanea { horaSellada = nil }
            }
    }

    // MARK: Foco de teclado

    /// Ids en el orden visible de la rejilla; se refresca al cambiar los datos,
    /// no en cada pulsación de flecha.
    private func sincronizarFocoGaleria() {
        idsFocoGaleria = almacen.elementosVisibles.map(\.jobId)
        indiceFocoPorID = Dictionary(uniqueKeysWithValues: idsFocoGaleria.enumerated().map { ($0.element, $0.offset) })
        MedidorTecladoBrida.prepararSiProcede(seccion: "galeria", filas: { idsFocoGaleria.count })
        if let tarjetaActiva, idsFocoGaleria.contains(tarjetaActiva) {
            enfocarTarjetaDeCapturaSiProcede()
            return
        }
        tarjetaActiva = idsFocoGaleria.first
        if focoTarjeta != nil { focoTarjeta = tarjetaActiva }
        enfocarTarjetaDeCapturaSiProcede()
        MedidorTecladoBrida.prepararSiProcede(seccion: "galeria", filas: { idsFocoGaleria.count })
    }

    /// Solo capturas: deja el aro visible en la primera tarjeta.
    private func enfocarTarjetaDeCapturaSiProcede() {
        guard !enfocadoCaptura, let pedido = ArgumentosCaptura.filaEnfocada(), !idsFocoGaleria.isEmpty else { return }
        // La lista puede cambiar tras el primer foco: cada reaplicación vuelve a elegir
        // la tarjeta destino entre las que hay ahora.
        func destino() -> String? {
            pedido == "primera" ? idsFocoGaleria.first : (idsFocoGaleria.contains(pedido) ? pedido : idsFocoGaleria.first)
        }
        guard let id = destino() else { return }
        enfocadoCaptura = true
        tarjetaActiva = id
        FocoCapturaBrida.reaplicar {
            guard let id = destino() else { return }
            tarjetaActiva = id
            NavegacionFilasBrida.enfocar(id, foco: $focoTarjeta, activa: &tarjetaActiva,
                                         desplazador: desplazadorFoco, visual: focoVisualTarjeta)
        }
    }

    /// Columnas de la rejilla adaptable (mínimo 210 pt y espacio de tarjeta).
    private var columnasFocoGaleria: Int {
        NavegacionFilasBrida.columnas(ancho: anchoRejilla, minimo: 210, espacio: Estilo.espacioTarjeta)
    }

    /// Flechas: arriba y abajo por filas de la rejilla; izquierda y derecha por
    /// columnas. En el borde no cambia de tarjeta.
    private func moverFocoGaleria(_ direccion: DireccionNavegacionFilas) -> Bool {
        NavegacionFilasBrida.mover(direccion, desde: focoTarjeta ?? tarjetaActiva,
                                   ids: idsFocoGaleria, indicesPorID: indiceFocoPorID,
                                   columnas: columnasFocoGaleria,
                                   foco: $focoTarjeta, activa: &tarjetaActiva,
                                   desplazador: desplazadorFoco, visual: focoVisualTarjeta)
    }

    /// Escape en la rejilla vuelve de la ficha (si está abierta) sin cerrar la app.
    private func volverDeLaFicha() {
        if almacen.elementoElegido != nil { almacen.elegir(nil) }
    }

    /// Contenido de la sección; «Actualizando…» se muestra en la cabecera durante el refresco.
    private var contenidoPrincipal: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let motivo = almacen.errorInstantanea {
                // La cabecera ya cita la hora de la instantánea; el
                // aviso no la repite (el resto de secciones la conserva).
                AvisoInstantanea(motivo: motivo, hora: almacen.horaInstantanea,
                                    mostrarHoraEnAviso: false) {
                    Task { await almacen.recargar() }
                }
            }
            if let errorBorrado = almacen.ejecucionErrorTexto {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError)
                    Text(errorBorrado).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(TextosZona02d.t("comun.cerrar")) { almacen.limpiarAvisoBorrado() }
                        .buttonStyle(.bridaSecundario)
                }
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                .accessibilityIdentifier("galeria-borrado-error")
            } else if let resultadoBorrado = almacen.resultado {
                HStack(spacing: Estilo.espacioControl) {
                    Text(resultadoBorrado).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                    Spacer(minLength: 0)
                    Button(TextosZona02d.t("comun.cerrar")) { almacen.limpiarAvisoBorrado() }
                        .buttonStyle(.bridaSecundario)
                }
                .padding(Estilo.espacioControl)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                .accessibilityIdentifier("galeria-borrado-resultado")
            }
            if let editorVideo {
                GeometryReader { geo in
                    EditorVideoGaleria(
                        video: editorVideo,
                        otros: videosGaleria,
                        altoDisponible: geo.size.height,
                        modoCaptura: ArgumentosCaptura.valor("galeria-editor-modo"),
                        alCerrar: { self.editorVideo = nil },
                        alRefrescarGaleria: { Task { await almacen.recargar() } })
                }
            } else if let comparacion {
                GeometryReader { geo in
                    ScrollView(.vertical, showsIndicators: true) {
                        ComparadorABGaleria(
                            a: comparacion.a,
                            b: comparacion.b,
                            fraccionInicial: comparacion.fraccionInicial,
                            altoDisponible: geo.size.height,
                            alIntercambiar: { self.comparacion?.intercambiar() },
                            alVolver: volverDeComparacion)
                        .padding(.bottom, Estilo.espacioSeccion)
                    }
                    .barrasBrida()
                }
            } else {
                pestañas
                if modoBusqueda == .texto {
                    filtros
                    barraOrganizacion
                    seleccion
                    progresoExportacion
                }
                // De la rejilla a la ficha y de vuelta: la que sale no se queda debajo de la que entra.
                // Al entrar en la sección, las tarjetas empiezan en el fotograma siguiente al de las pestañas y los filtros.
                EnSuTurno {
                    contenido
                        .id(almacen.elementoElegido == nil)
                        .transition(.asymmetric(insertion: .entraDesde(almacen.elementoElegido == nil ? .top : .bottom, reducir: reducirMovimiento),
                                                removal: AnyTransition(SaleEnSeco())))
                }
                .animation(MovimientoBrida.desdeTeclado ? nil : MovimientoBrida.fundido(.estandar, reducir: reducirMovimiento),
                           value: almacen.elementoElegido == nil)
            }
        }
        .padding([.horizontal, .bottom], Estilo.espacioMargen)
        // En la sección, la cabecera ya deja su aire; en una ventana propia no hay cabecera.
        .padding(.top, sesionVentana ? Estilo.espacioMargen : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Vista previa tipo Quick Look sobre la sección, sin ventana aparte.
        .overlay {
            ZStack {
                if let previa {
                    VistaPreviaGaleria(elemento: previa) { self.previa = nil }
                }
            }
            // Con Espacio, como en el Finder, se abre y se cierra en seco.
            .animation(MovimientoBrida.desdeTeclado ? nil
                : MovimientoBrida.fundido(previa == nil ? .salida : .estandar, reducir: reducirMovimiento), value: previa == nil)
        }
        .hojaBrida(isPresented: Binding(get: { almacen.solicitudBorrado != nil },
                                       set: { if !$0 { almacen.cancelarPreparacion() } }),
                   titulo: tituloConfirmacion,
                   alEsc: { almacen.faseBorrado == .ejecutando }) {
            if let solicitud = almacen.solicitudBorrado {
                ConfirmacionGaleriaHoja(solicitud: solicitud,
                                        ejecutando: almacen.faseBorrado == .ejecutando) { humana in
                    await almacen.ejecutar(humana)
                }
            }
        }
        .fileExporter(isPresented: .init(get: { exportando != nil },
                                         set: { if !$0 { exportando = nil } }),
                      document: exportando, contentType: .json,
                      defaultFilename: exportando?.nombreArchivo ?? "receta.json") { _ in }
        .hojaBrida(isPresented: $nombrandoTablero, titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.005")) {
            HojaTextoGaleria(marcador: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.006"), accion: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.007"),
                             errorAlFallar: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.008"),
                             textoInicial: ArgumentosCaptura.valor("galeria-nombre") ?? "") { nombre in
                let ids = idsSeleccionados
                guard let id = almacen.organizacion.crearTablero(nombre: nombre) else { return false }
                almacen.organizacion.añadir(ids, alTablero: id)
                almacen.limpiarSeleccion()
                return true
            }
        }
        .hojaBrida(isPresented: $etiquetando, titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.009")) {
            HojaTextoGaleria(marcador: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.010"), accion: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.011"),
                             errorAlFallar: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.012"),
                             textoInicial: ArgumentosCaptura.valor("galeria-nombre") ?? "") { etiqueta in
                guard almacen.organizacion.etiquetar(idsSeleccionados, con: etiqueta) else { return false }
                almacen.limpiarSeleccion()
                return true
            }
        }
        .hojaBrida(item: $editandoImagen, titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.013"), anchoMaximo: 920) { imagen in
            EditorRapidoImagenVista(imagen: imagen, alGuardar: { version in
                almacen.organizacion.registrarVersion(version)
                editandoImagen = nil
            }, alAmpliar: {
                enviarAAmpliar(imagen)
            }, recetaInicial: recetaCapturaR621)
        }
        .dialogoBrida(
            TextosZona02b.texto(elementoPorContinuar?.esImagen == true
                                ? "zona02b.galeriafotograma.errortitulo" : "zona02b.galeriacontinuar.errorTitulo"),
            isPresented: Binding(get: { errorContinuacion != nil },
                                 set: { if !$0 { errorContinuacion = nil } }),
            mensaje: errorContinuacion ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.galeriacontinuar.reintentar"), destructiva: false) {
                errorContinuacion = nil
                guard let elementoPorContinuar else { return }
                if elementoPorContinuar.esImagen {
                    usarComoFotograma(elementoPorContinuar)
                } else {
                    continuarDesdeVideo(elementoPorContinuar)
                }
            }
        )
        .dialogoBrida(
            TextosZona02b.texto("zona02b.galeriavistagaleriaswift.067"),
            isPresented: Binding(get: { almacen.tableroPendienteBorrar != nil },
                                 set: { if !$0 { almacen.cancelarBorradoTablero() } }),
            mensaje: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.tablero-borrar-mensaje",
                                         [almacen.tableroPendienteBorrar.flatMap { id in
                                             almacen.organizacion.estado.tableros.first { $0.id == id }?.nombre
                                         } ?? ""]),
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.067"),
                                          destructiva: true) {
                almacen.confirmarBorradoTablero()
            }
        )
        .dialogoBrida(
            TextosZona02b.texto("zona02b.galeriaimportar.errortitulo"),
            isPresented: Binding(get: { errorImportacion != nil }, set: { if !$0 { errorImportacion = nil } }),
            mensaje: errorImportacion ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.galeriaimportar.otro"), destructiva: false) {
                errorImportacion = nil
                importar()
            }
        )
        .hojaBrida(item: $viendoVersiones, titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.014"), anchoMaximo: 600) { imagen in
            VersionesImagenVista(
                original: imagen,
                almacen: almacen.organizacion,
                alComparar: { version in compararVersion(version, original: imagen) },
                alEliminar: { version in
                    try EditorRapidoImagen.eliminarVersion(version)
                    almacen.organizacion.eliminarVersion(version.id, de: version.jobIdOriginal)
                })
        }
        .hojaBrida(isPresented: $ensamblando, titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.015"), anchoMaximo: 720) {
            EnsambladoVideoGaleria(videos: videosGaleria, seleccionInicial: almacen.seleccion,
                                   alCerrar: { ensamblando = false },
                                   alTerminar: { _ in Task { await almacen.recargar() } })
        }
        .hojaBrida(isPresented: Binding(get: { describiendo != nil },
                                        set: { if !$0 { describiendo = nil } }),
                   titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.016")) {
            if let elemento = describiendo {
                HojaDescribirImagen(almacen: almacenDescribir, alUsar: { texto in
                    reutilizar(ele: elemento, promptSustituido: texto)
                })
            }
        }
        .onAppear(perform: aplicarArgumentosCaptura)
        .anotaPestana(almacen.pestana.rawValue, de: "galeria", en: estado)
        .onChange(of: estado.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "galeria" else { return }
            if let jobId = ReferenciaControlGaleria.jobId(pedido.consulta) {
                // Sin tipo (enlace manual) se busca en Imágenes; Spotlight
                // siempre manda el tipo real de la generación.
                let destino = pedido.pestana.flatMap(PestanaGaleria.init(rawValue:)) ?? .imagen
                comparacion = nil
                modoBusqueda = .texto
                estado.consumirControl(pedido.id)
                Task { await almacen.abrirDesdeFuera(jobId: jobId, en: destino) }
                return
            }
            if let valor = pedido.pestana, let pestana = PestanaGaleria(rawValue: valor) {
                almacen.pestana = pestana
            }
            estado.consumirControl(pedido.id)
        }
        .task {
            almacen.organizacion.cargar()
            if sesionVentana {
                await almacen.preparar()
                if let guardado = RestauracionBrida.compartida.galeriaGuardada { almacen.aplicarFiltrosGuardados(guardado) }
                await almacen.recargar()
                restaurarTrasLectura()
            } else {
                await LecturaAlEntrar.galeria(almacen)
            }
            abrirEditorCapturaSiHaceFalta()
            abrirHojasCapturaR621()
            if let pedido = ArgumentosCaptura.valor("galeria-previa"), ArgumentosCaptura.esCaptura {
                abrirPreviaCaptura(pedido)
            }
            // La captura puede pedir el comparador sin depender del orden de
            // `onAppear` y `task`: el argumento es la fuente de verdad.
            if compararAlCargar || ArgumentosCaptura.valor("galeria-comparar") != nil {
                compararAlCargar = false
                if let valor = ArgumentosCaptura.valor("galeria-cortina"),
                   let fraccion = Double(valor) {
                    cortinaCaptura = CortinaAB.limitar(CGFloat(fraccion))
                }
                abrirComparacionCaptura()
            }
        }
        .task {
            guard !ArgumentosCaptura.esCaptura else { return }
            let avisos = await VigilanteGeneraciones.cambios(en: GaleriaGeneraciones.raiz)
            for await _ in avisos {
                await almacen.refrescar()
            }
        }
        .alActualizarBrida("galeria") { Task { await almacen.recargar() } }
        // La puerta visual fuerza el estado de la pestaña abierta.
        .estadoS76(MatrizEstados.celda("galeria-\(almacen.pestana.rawValue)")
            ?? MatrizEstados.pestanasGaleria[0])
    }

    // MARK: - Pestañas

    /// Pestañas y acciones en una fila; si no caben, las acciones pasan debajo sin recortarse.
    private var pestañas: some View {
        VariantesPorAncho("galeria.pestanas|\(almacen.pestana.admiteImportar)|\(modoBusqueda == .texto)", total: 4, mismasPiezas: true) { variante in
            // Con la letra grande y en español las ocho pestañas no caben: primero se
            // aprieta su relleno y, si aun así no caben, se desplazan en horizontal en
            // vez de empujar la ventana fuera de su marco.
            if variante < 3 {
                let colocacion = variante == 0 ? AnyLayout(HStackLayout(alignment: .center, spacing: Estilo.espacioGrupo))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: Estilo.espacioGrupo))
                colocacion {
                    grupoPestañas(compactas: variante == 2)
                    if variante == 0 { Spacer(minLength: Estilo.espacioGrupo) }
                    accionesGaleria
                }
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    ScrollView(.horizontal) { grupoPestañas(compactas: true) }.barrasBrida()
                    accionesGaleria
                }
            }
        }
    }

    // Sin etiqueta en el contenedor: si se la pone, SwiftUI la usa para
    // todas las pestañas y VoiceOver oye seis veces el mismo nombre.
    private func grupoPestañas(compactas: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(PestanaGaleria.allCases.enumerated()), id: \.element) { indice, pestana in
                pestanaBoton(indice: indice, pestana: pestana, compacta: compactas)
                if indice < PestanaGaleria.allCases.count - 1, !CaraControl.sinBorde(Estilo.ficha.panel) {
                    ReglaBrida(vertical: true, color: Estilo.lineaFuerte).frame(height: Estilo.altoControl)
                }
            }
        }
        .background { CaraControl() }
        .fixedSize()
    }

    private var accionesGaleria: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            if almacen.pestana.admiteImportar, modoBusqueda == .texto { botonImportar }
            selectorModoBusqueda
        }
        .fixedSize()
        .sinDibujoDetras()
    }

    private func pestanaBoton(indice: Int, pestana: PestanaGaleria, compacta: Bool = false) -> some View {
        let elegida = pestana == almacen.pestana
        let atajo = "⌘⌥\(indice + 1)"
        return Button {
            almacen.pestana = pestana
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(pestana.icono, tamano: .normal)
                Text(pestana.titulo).font(Estilo.fuente(.boton)).lineLimit(1)
            }
            .foregroundStyle(elegida ? Estilo.textoElegido() : (pestana.esPapelera ? Estilo.textoSecundario : Estilo.textoEnfasis))
            .padding(.horizontal, compacta ? 8 : 12)
            .frame(minHeight: Estilo.altoControl)
            .accessibilityIdentifier("galeria-pestana-\(pestana.rawValue)")
            .fondoElegido(elegida)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .keyboardShortcut(KeyEquivalent(Character(String(indice + 1))), modifiers: [.command, .option])
        .accessibilityLabel(pestana.titulo)
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
        .tooltipBrida("\(pestana.titulo) (\(atajo))")
    }

    // MARK: - Filtros

    /// Sin elementos ni filtros activos no hay nada que filtrar: presentar la barra
    /// sugeriría una lista oculta. Con un filtro activo que deja cero resultados la
    /// barra sigue visible para poder cambiarlo o quitarlo.
    /// Con algo que filtrar. También mientras se lee: así las tarjetas no bajan al llegar.
    private var barraVisible: Bool {
        !almacen.elementos.isEmpty || almacen.hayFiltrosActivos || [.inicial, .cargando].contains(almacen.fase)
    }

    // MARK: - Editor de vídeo

    private var videosGaleria: [VideoGaleriaEditable] {
        almacen.elementos.compactMap { VideoGaleriaEditable(elemento: $0) }
    }

    private func abrirEditorVideo(_ elemento: ElementoGaleria) {
        guard let video = VideoGaleriaEditable(elemento: elemento) else { return }
        comparacion = nil
        previa = nil
        editorVideo = video
    }

    /// Captura: `--galeria-editor=primera` abre el editor en cuanto la galería
    /// tiene su primer vídeo. `--galeria-editor-modo=recorte|exportacion|comparar`
    /// elige el panel para las fotos.
    private func abrirEditorCapturaSiHaceFalta() {
        guard editorVideo == nil,
              ArgumentosCaptura.valor("galeria-editor") != nil,
              let elemento = almacen.elementos.first(where: {
                  $0.tipo == "video" && $0.salidas.first?.ruta != nil
              }),
              let video = VideoGaleriaEditable(elemento: elemento) else { return }
        editorVideo = video
    }

    /// Captura: `--galeria-editar=<ruta>` o `--galeria-versiones=<ruta>` abren las
    /// hojas de edición y versiones sobre una imagen real; `--galeria-receta`
    /// aplica la receta (`16:9,giro,…`) y `--galeria-version-sembrada=1` escribe
    /// una edición real antes de abrir la lista. Solo dentro del modo captura.
    private func abrirHojasCapturaR621() {
        guard ArgumentosCaptura.esCaptura else { return }
        // Solo capturas y pruebas: abre la hoja de tablero o etiqueta sin pasar por el menú.
        switch ArgumentosCaptura.valor("galeria-hoja") {
        case "tablero": nombrandoTablero = true
        case "etiqueta": etiquetando = true
        case "ensamblado": ensamblando = true
        default: break
        }
        let receta = RecetaEdicionImagen.desdeClaves(ArgumentosCaptura.valor("galeria-receta") ?? "")
        if let ruta = ArgumentosCaptura.valor("galeria-editar"),
           let imagen = imagenCapturaR621(ruta) {
            recetaCapturaR621 = receta
            editandoImagen = imagen
        } else if let ruta = ArgumentosCaptura.valor("galeria-versiones"),
                  let imagen = imagenCapturaR621(ruta) {
            if ArgumentosCaptura.valor("galeria-version-sembrada") != nil {
                sembrarVersionCapturaR621(imagen, receta: receta)
            }
            viendoVersiones = imagen
        }
    }

    private func imagenCapturaR621(_ ruta: String) -> ImagenEditableGaleria? {
        guard let url = GaleriaGeneraciones.dentro(ruta),
              FileManager.default.fileExists(atPath: url.path),
              EditorRapidoImagen.extensionesSoportadas.contains(url.pathExtension.lowercased()) else { return nil }
        return ImagenEditableGaleria(jobId: "captura-\(url.deletingPathExtension().lastPathComponent)", ruta: url.path)
    }

    private func sembrarVersionCapturaR621(_ imagen: ImagenEditableGaleria, receta: RecetaEdicionImagen) {
        guard almacen.organizacion.estado.versionesDe(imagen.jobId).isEmpty,
              let version = try? EditorRapidoImagen.guardarVersion(
                origen: URL(fileURLWithPath: imagen.ruta),
                receta: receta.esNeutra ? RecetaEdicionImagen.desdeClaves("giro") : receta,
                jobIdOriginal: imagen.jobId) else { return }
        almacen.organizacion.registrarVersion(version)
    }

    /// Captura: `--galeria-filtros=contraida|desplegada` fija la barra sin tocar la preferencia guardada, y
    /// `--galeria-modelo=<id>` aplica un filtro de modelo sin clic (chips y «Limpiar filtros» visibles).
    private func aplicarArgumentosCaptura() {
        if let modo = ArgumentosCaptura.valor("galeria-filtros") { filtrosPlegados = modo == "contraida" }
        if let modelo = ArgumentosCaptura.valor("galeria-modelo") { almacen.filtroModelo = modelo }
        if let semilla = ArgumentosCaptura.artefactos() {
            modoBusqueda = .semantico
            almacenArtefactos.consulta = semilla == "resultados"
                ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.017") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.018")
        }
        if let consultaSem = ArgumentosCaptura.valor("galeria-consulta-semantica"), !consultaSem.isEmpty {
            modoBusqueda = .semantico
            almacenArtefactos.consulta = consultaSem
        }
        if let comparar = ArgumentosCaptura.valor("galeria-comparar"),
           comparar == "1" || comparar == "primera" {
            compararAlCargar = true
        }
        if let valor = ArgumentosCaptura.valor("galeria-cortina"), let fraccion = Double(valor) {
            cortinaCaptura = CortinaAB.limitar(CGFloat(fraccion))
        }
    }

    private var botonImportar: some View {
        Button { importar() } label: {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(.importarDatos)
                Text(TextosZona02b.texto(importando ? "zona02b.galeriaimportar.encurso" : "zona02b.galeriaimportar.accion"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(importando)
        .tooltipBrida(TextosZona02b.texto("zona02b.galeriaimportar.ayuda"))
        .accessibilityIdentifier("galeria-importar")
    }

    /// Copia archivos de la persona a la Galería. Uno solo se abre al terminar, para suavizarlo o
    /// llevarlo al Estudio sin buscarlo.
    private func importar() {
        guard !importando else { return }
        let urls = ImportacionGaleria.elegir(ayuda: TextosZona02b.texto("zona02b.galeriaimportar.ayuda"))
        guard !urls.isEmpty else { return }
        importando = true
        Task { @MainActor in
            defer { importando = false }
            let (importados, fallo) = await ImportacionGaleria.importar(urls, raiz: GaleriaGeneraciones.raiz)
            if let unico = importados.first, urls.count == 1, let destino = PestanaGaleria(rawValue: unico.tipo) {
                await almacen.abrirDesdeFuera(jobId: unico.jobId, en: destino)
            } else if !importados.isEmpty {
                await almacen.recargar()
            }
            errorImportacion = fallo
        }
    }

    /// Los dos modos conviven en la misma pestaña. El interruptor lleva la
    /// consulta escrita al cambiar de modo, sin duplicar archivos ni estados.
    /// Comparte fila con las pestañas para no restar una línea a la galería.
    private var selectorModoBusqueda: some View {
        InterruptorBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.019"), activo: Binding(
                get: { modoBusqueda == .semantico },
                set: { activo in
                    if activo {
                        almacenArtefactos.consulta = almacen.filtroTexto
                        modoBusqueda = .semantico
                    } else {
                        almacen.filtroTexto = almacenArtefactos.consulta
                        modoBusqueda = .texto
                    }
                }))
        .accessibilityIdentifier("galeria-modo-busqueda")
        .tooltipBrida(modoBusqueda == .semantico
                      ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.020")
                      : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.021"))
    }

    /// Opciones de «Desde» y «Hasta»: la misma lista sirve al menú y al texto del chip.
    private static var opcionesDesde: [(valor: String, titulo: String)] {
        [
            ("", TextosGaleria.desdeSinLimite),
            ("7", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.022")),
            ("30", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.023")),
            ("90", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.024")),
            ("365", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.025")),
        ]
    }
    private static var opcionesHasta: [(valor: String, titulo: String)] {
        [
            ("", TextosGaleria.hastaSinLimite),
            ("0", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.026")),
            ("1", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.027")),
            ("7", TextosZona02b.texto("zona02b.galeriavistagaleriaswift.028")),
        ]
    }

    /// Barra de filtros compacta: búsqueda, menú «Filtros» (modelo, LoRA, duración, desde y
    /// hasta), chips activos, orden y «Limpiar filtros»/«Ocultar barra» en «Más» cuando el ancho
    /// es estrecho. Sin huecos fijos ni tercera fila.
    @ViewBuilder
    private var filtros: some View {
        if barraVisible {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                BarraFiltrosBrida(
                    consulta: textoBusquedaBinding, indicacion: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.029"), seccion: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.030"),
                    activos: chipsFiltros,
                    vista: .constant(.rejilla),
                    focoBusqueda: focoBusqueda,
                    plegada: $filtrosPlegados,
                    mostrarBusqueda: true,
                    mostrarVista: false,
                    identificadorAccesibleCampo: "galeria-busqueda",
                    mostrarMenuFiltros: true,
                    limpiar: { almacen.limpiarFiltros() },
                    orden: { menuOrden },
                    filtros: { filtrosGaleria })
                if !filtrosPlegados, case .fallo = almacen.fase {
                    Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.031")) { Task { await almacen.recargar() } }
                        .buttonStyle(.bridaSecundario)
                }
            }
            // «Filtros» y «Orden» no siempre van rellenos.
            .sinDibujoDetras()
        }
    }

    /// Opciones dentro del popover «Filtros» de Galería: solo las facetas aplicables a la pestaña.
    private var filtrosGaleria: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: 0) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.032"))
                        .padding(.bottom, Estilo.espacioMicro)
                    FiltroOpcionBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.033"), recuento: nil, elegida: almacen.filtroModelo == nil) {
                        almacen.filtroModelo = nil
                    }
                    ForEach(opcionesModeloFiltro, id: \.id) { opcion in
                        FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.recuento,
                                          elegida: almacen.filtroModelo == opcion.id) {
                            almacen.filtroModelo = opcion.id
                        }
                        .tooltipBrida(opcion.completo)
                    }
                }
                if almacen.pestana.admiteLoRA {
                    VStack(alignment: .leading, spacing: 0) {
                        EtiquetaBrida("LoRA")
                            .padding(.bottom, Estilo.espacioMicro)
                        FiltroOpcionBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.034"), recuento: nil, elegida: almacen.filtroLoRa == nil) {
                            almacen.filtroLoRa = nil
                        }
                        ForEach(almacen.facetasLoras, id: \.id) { faceta in
                            FiltroOpcionBrida(titulo: faceta.nombre ?? faceta.id, recuento: faceta.n,
                                              elegida: almacen.filtroLoRa == faceta.id) {
                                almacen.filtroLoRa = faceta.id
                            }
                        }
                    }
                }
                if almacen.pestana.admiteDuracion {
                    VStack(alignment: .leading, spacing: 0) {
                        EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.035"))
                            .padding(.bottom, Estilo.espacioMicro)
                        ForEach(Self.opcionesDuracion, id: \.valor) { opcion in
                            let elegida = (almacen.filtroDuracionMinima ?? 0) == opcion.valor
                            FiltroOpcionBrida(titulo: opcion.titulo, recuento: nil, elegida: elegida) {
                                almacen.filtroDuracionMinima = opcion.valor > 0 ? opcion.valor : nil
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.036"))
                        .padding(.bottom, Estilo.espacioMicro)
                    ForEach(Self.opcionesDesde, id: \.valor) { opcion in
                        FiltroOpcionBrida(titulo: opcion.titulo, recuento: nil, elegida: presetDesde == opcion.valor) {
                            almacen.filtroFechaDesde = fechaDesdeDe(preset: opcion.valor)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.037"))
                        .padding(.bottom, Estilo.espacioMicro)
                    ForEach(Self.opcionesHasta, id: \.valor) { opcion in
                        FiltroOpcionBrida(titulo: opcion.titulo, recuento: nil, elegida: presetHasta == opcion.valor) {
                            almacen.filtroFechaHasta = fechaHastaDe(preset: opcion.valor)
                        }
                    }
                }
            }
        }
        .barrasEnMargenBrida()
        .frame(maxHeight: 380)
    }

    private var opcionesModeloFiltro: [(id: String, titulo: String, completo: String, recuento: Int?)] {
        var lista = almacen.facetasModelos.map { faceta -> (id: String, titulo: String, completo: String, recuento: Int?) in
            let completo = nombreModelo(faceta.id)
            return (faceta.id, TextosGaleria.truncadoCentral(completo, maximo: 22), completo, faceta.n)
        }
        if let elegido = almacen.filtroModelo, !lista.contains(where: { $0.id == elegido }) {
            let completo = nombreModelo(elegido)
            lista.append((elegido, TextosGaleria.truncadoCentral(completo, maximo: 22), completo, nil))
        }
        return lista
    }

    private static var opcionesDuracion: [(valor: Double, titulo: String)] {
        [
            (0.0, TextosZona02b.texto("zona02b.galeriavistagaleriaswift.038")),
            (5.0, TextosZona02b.texto("zona02b.galeriavistagaleriaswift.039")),
            (10.0, TextosZona02b.texto("zona02b.galeriavistagaleriaswift.040")),
            (30.0, TextosZona02b.texto("zona02b.galeriavistagaleriaswift.041")),
            (60.0, TextosZona02b.texto("zona02b.galeriavistagaleriaswift.042")),
        ]
    }

    /// Un chip por criterio activo; quitarlo devuelve ese criterio a su valor inicial.
    private var chipsFiltros: [FiltroActivoBrida] {
        var chips: [FiltroActivoBrida] = []
        if let modelo = almacen.filtroModelo {
            let nombre = TextosGaleria.truncadoCentral(nombreModelo(modelo), maximo: 28)
            chips.append(FiltroActivoBrida(id: "modelo", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.043", [String(describing: (nombre))])) { almacen.filtroModelo = nil })
        }
        if let lora = almacen.filtroLoRa {
            chips.append(FiltroActivoBrida(id: "lora", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.113", [String(describing: (lora))])) { almacen.filtroLoRa = nil })
        }
        if almacen.orden != "reciente" {
            chips.append(FiltroActivoBrida(id: "orden", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.044")) { almacen.orden = "reciente" })
        }
        if let minimo = almacen.filtroDuracionMinima {
            chips.append(FiltroActivoBrida(id: "duracion", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.045", [String(describing: (Int(minimo)))])) {
                almacen.filtroDuracionMinima = nil
            })
        }
        if almacen.filtroFechaDesde != nil {
            let titulo = Self.opcionesDesde.first { $0.valor == presetDesde }?.titulo ?? TextosZona02b.texto("zona02b.vistagaleria.fechaFallback")
            chips.append(FiltroActivoBrida(id: "desde", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.046", [String(describing: (titulo))])) { almacen.filtroFechaDesde = nil })
        }
        if almacen.filtroFechaHasta != nil {
            let titulo = Self.opcionesHasta.first { $0.valor == presetHasta }?.titulo ?? TextosZona02b.texto("zona02b.vistagaleria.fechaFallback")
            chips.append(FiltroActivoBrida(id: "hasta", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.047", [String(describing: (titulo))])) { almacen.filtroFechaHasta = nil })
        }
        let texto = almacen.filtroTexto.trimmingCharacters(in: .whitespacesAndNewlines)
        if !texto.isEmpty {
            chips.append(FiltroActivoBrida(id: "texto", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.048", [String(describing: (texto))])) { almacen.filtroTexto = "" })
        }
        return chips
    }

    private var textoBusquedaBinding: Binding<String> {
        Binding(get: { almacen.filtroTexto }, set: { almacen.filtroTexto = $0 })
    }

    /// Nombre del modelo sin extensión ni hash, para el menú y el chip. El id completo queda en el tooltip.
    private func nombreModelo(_ id: String) -> String {
        TextosGaleria.nombreLegible(modeloId: id, nombreCatalogo: app.nombresModelos[id]) ?? id
    }

    private var menuOrden: some View {
        MenuBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.051"), opciones: [(valor: "reciente", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.052")),
                                       (valor: "antigua", titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.053"))],
                  seleccion: Binding(
            get: { almacen.orden },
            set: { almacen.orden = $0 }))
    }

    // MARK: - Selección

    @ViewBuilder
    private var seleccion: some View {
        if !almacen.seleccion.isEmpty {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02e.t(almacen.seleccion.count == 1 ? "app.vista-galeria.seleccionada-una"
                                                                             : "app.vista-galeria.seleccionadas", almacen.seleccion.count))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                if almacen.pestana == .imagen, !almacen.esPapelera, almacen.seleccion.count <= 2 {
                    controlComparacion
                }
                Spacer()
                if almacen.esPapelera == false {
                    if almacen.pestana == .video, almacen.seleccion.count >= 2 {
                        Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.015")) { ensamblando = true }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.054"))
                    }
                    Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.055")) {
                        Task { await almacen.prepararBorrado() }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.faseBorrado == .preparando)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.055"))
                } else if let operacionId = mismoOperacionId {
                    Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.056")) {
                        Task { await almacen.prepararRestauracion(operacionId: operacionId) }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.faseBorrado == .preparando)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.056"))
                }
                if !almacen.esPapelera {
                    MenuAccionesBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.057"), acciones: accionesOrganizar)
                        .accessibilityIdentifier(IdentificadoresGaleria.organizar)
                    if let editable = imagenEditable {
                        Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.058")) { editandoImagen = editable }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.058"))
                            .accessibilityIdentifier(IdentificadoresGaleria.editarImagen)
                    }
                    if let editable = imagenEditable {
                        Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.014")) { viendoVersiones = editable }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityIdentifier(IdentificadoresGaleria.versiones)
                    }
                }
                Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.059")) { almacen.limpiarSeleccion() }
                    .buttonStyle(.bridaSecundario)
            }
            .padding(.horizontal, Estilo.espacioControl)
            .padding(.vertical, 6)
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        }
    }

    // MARK: - Organización y editor rápido

    private var idsSeleccionados: [String] { Array(almacen.seleccion) }

    /// Reutiliza el modo de ampliación existente del Estudio con la imagen elegida.
    private func enviarAAmpliar(_ imagen: ImagenEditableGaleria) -> Bool {
        guard PreparacionUpscaleGaleria.preparar(imagen) else { return false }
        if let estudio = Seccion.todasPorId["estudio"] { estado.seleccionar(estudio) }
        editandoImagen = nil
        return true
    }

    /// Abre el comparador A/B entre el original y una de sus ediciones.
    private func compararVersion(_ version: VersionEditadaGaleria, original: ImagenEditableGaleria) {
        guard let a = comparadorArchivo(id: original.jobId, ruta: original.ruta,
                                        titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.060"), detalle: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.061")),
              let b = comparadorArchivo(id: version.id, ruta: version.ruta,
                                        titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.062"), detalle: EditorRapidoImagen.resumen(version.receta))
        else { return }
        viendoVersiones = nil
        comparacion = ComparacionGaleria(a: a, b: b, fraccionInicial: cortinaCaptura,
                                         volverAVersiones: original)
    }

    private func volverDeComparacion() {
        let volverAVersiones = comparacion?.volverAVersiones
        comparacion = nil
        if let volverAVersiones { viendoVersiones = volverAVersiones }
    }

    private func comparadorArchivo(id: String, ruta: String, titulo: String, detalle: String) -> ImagenComparador? {
        guard let tamano = EditorRapidoImagen.tamanoArchivo(ruta), tamano.height > 0 else { return nil }
        return ImagenComparador(id: id, ruta: ruta, titulo: titulo, detalle: detalle,
                                proporcion: tamano.width / tamano.height)
    }

    /// Acciones del menú «Organizar» sobre la selección: tableros, etiquetas y exportación.
    private var accionesOrganizar: [AccionMenuBrida] {
        var acciones = almacen.organizacion.estado.tableros.map { tablero in
            AccionMenuBrida(titulo: tablero.nombre,
                            identificador: IdentificadoresGaleria.organizarTablero(tablero.id)) {
                almacen.organizacion.añadir(idsSeleccionados, alTablero: tablero.id)
                almacen.limpiarSeleccion()
            }
        }
        acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.063"),
                                        identificador: IdentificadoresGaleria.organizarNuevoTablero) { nombrandoTablero = true })
        acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.064"),
                                        identificador: IdentificadoresGaleria.organizarEtiquetar) { etiquetando = true })
        acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.065"),
                                        identificador: IdentificadoresGaleria.organizarExportar) { exportarLote() })
        if case .tablero(let id) = almacen.filtroOrganizacion {
            acciones.append(AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.066"),
                                            identificador: IdentificadoresGaleria.organizarQuitarDeTablero) {
                almacen.organizacion.quitar(idsSeleccionados, delTablero: id)
                almacen.limpiarSeleccion()
            })
        }
        return acciones
    }

    /// Tableros y etiquetas como filtros de la rejilla.
    @ViewBuilder
    private var barraOrganizacion: some View {
        let organizacion = almacen.organizacion.estado
        if !organizacion.tableros.isEmpty || !organizacion.todasLasEtiquetas.isEmpty || almacen.filtroOrganizacion != .todas {
            ScrollView(.horizontal) {
                HStack(spacing: Estilo.espacioControl) {
                    ForEach(organizacion.tableros) { tablero in
                        chipOrganizacion(tablero.nombre, activo: almacen.filtroOrganizacion == .tablero(tablero.id)) {
                            almacen.filtroOrganizacion = .tablero(tablero.id)
                        }
                    }
                    ForEach(organizacion.todasLasEtiquetas, id: \.self) { etiqueta in
                        chipOrganizacion("#" + etiqueta, activo: almacen.filtroOrganizacion == .etiqueta(etiqueta)) {
                            almacen.filtroOrganizacion = .etiqueta(etiqueta)
                        }
                    }
                    if case .tablero(let id) = almacen.filtroOrganizacion {
                        Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.067")) {
                            almacen.pedirBorrarTablero(id)
                        }
                        .buttonStyle(.bridaSecundario)
                    }
                    if almacen.filtroOrganizacion != .todas {
                        Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.068")) { almacen.filtroOrganizacion = .todas }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            }
            .barrasBrida()
        }
    }

    @ViewBuilder
    private func chipOrganizacion(_ titulo: String, activo: Bool, accion: @escaping () -> Void) -> some View {
        if activo {
            Button(titulo, action: accion).buttonStyle(.bridaPrimario)
        } else {
            Button(titulo, action: accion).buttonStyle(.bridaSecundario)
        }
    }

    /// El editor rápido solo se ofrece con una imagen PNG o JPEG seleccionada.
    private var imagenEditable: ImagenEditableGaleria? {
        guard almacen.seleccion.count == 1, let elemento = elementosSeleccionados.first,
              let url = archivoExportable(elemento),
              EditorRapidoImagen.extensionesSoportadas.contains(url.pathExtension.lowercased()) else { return nil }
        return ImagenEditableGaleria(jobId: elemento.jobId, ruta: url.path)
    }

    /// Primer archivo de la generación que está dentro de la Galería y existe en disco.
    private func archivoExportable(_ elemento: ElementoGaleria) -> URL? {
        for ruta in elemento.salidas.compactMap(\.ruta) {
            guard let url = GaleriaGeneraciones.dentro(ruta),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            return url
        }
        return nil
    }

    /// Copia los archivos de la selección en una carpeta elegida. Nunca sobrescribe.
    private func exportarLote() {
        var fuentes: [ExportacionLoteGaleria.Fuente] = []
        var sinArchivo = 0
        for elemento in elementosSeleccionados {
            let rutas = elemento.salidas.compactMap(\.ruta).filter { ruta in
                GaleriaGeneraciones.dentro(ruta) != nil && FileManager.default.fileExists(atPath: ruta)
            }
            guard !rutas.isEmpty else {
                sinArchivo += 1
                continue
            }
            fuentes += ExportacionLoteGaleria.fuentes(jobId: elemento.jobId, rutas: rutas)
        }
        guard !fuentes.isEmpty else {
            avisoLote = TextosZona02b.texto("zona02b.galeriavistagaleriaswift.069")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = TextosZona02b.texto("zona02b.galeriavistagaleriaswift.070")
        guard panel.runModal() == .OK, let carpeta = panel.url else { return }
        guard tareaExportacion == nil else { return }
        avisoLote = nil
        cancelandoLote = false
        progresoLote = ExportacionLoteGaleria.Progreso(
            archivosCompletados: 0, archivosTotales: fuentes.count,
            bytesCopiados: 0, bytesTotales: 0, nombreActual: nil)
        tareaExportacion = Task { @MainActor in
            do {
                let resultado = try await ExportacionLoteGaleria.exportar(fuentes, a: carpeta) { progreso in
                    Task { @MainActor in progresoLote = progreso }
                }
                if resultado.cancelada {
                    avisoLote = resultado.copiados.isEmpty
                        ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.071")
                        : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.072", [String(describing: (resultado.copiados.count))])
                } else {
                    let fallidos = resultado.fallidos.count + sinArchivo
                    avisoLote = fallidos == 0
                        ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.073", [String(describing: (resultado.copiados.count))])
                        : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.074", [String(describing: (resultado.copiados.count)), String(describing: (fallidos))])
                }
            } catch is CancellationError {
                let completos = progresoLote?.archivosCompletados ?? 0
                avisoLote = completos > 0
                    ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.075", [String(describing: (completos))])
                    : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.071")
            } catch {
                avisoLote = TextosZona02b.texto("zona02b.galeriavistagaleriaswift.076")
            }
            tareaExportacion = nil
            progresoLote = nil
            cancelandoLote = false
        }
    }

    @ViewBuilder
    private var progresoExportacion: some View {
        if let progresoLote, tareaExportacion != nil {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.077", [String(describing: (min(progresoLote.archivosCompletados + 1, progresoLote.archivosTotales))), String(describing: (progresoLote.archivosTotales))]))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                    BarraProgreso(fraccion: progresoLote.fraccion, tinte: Estilo.acento)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.078"))
                    if let avisoLote {
                        Text(avisoLote).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                Button(cancelandoLote ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.079") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.080")) {
                    cancelandoLote = true
                    tareaExportacion?.cancel()
                }
                .buttonStyle(.bridaSecundario)
                .disabled(cancelandoLote)
                .accessibilityLabel(cancelandoLote ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.081") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.082"))
                .accessibilityIdentifier(IdentificadoresGaleria.cancelarExportacion)
            }
            .padding(Estilo.espacioControl)
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        } else if let avisoLote {
            Text(avisoLote).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    /// Entrada al comparador desde la propia selección. Con una sola imagen se
    /// explica qué falta; con dos que no son imágenes, el motivo.
    @ViewBuilder
    private var controlComparacion: some View {
        if puedeComparar {
            Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.083")) { abrirComparacion() }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.084"))
                .accessibilityIdentifier(IdentificadoresGaleria.compararAB)
        } else if almacen.seleccion.count == 1 {
            Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.085"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        } else if !elementosSeleccionados.allSatisfy(\.esImagen) {
            Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.086"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        } else {
            Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.087"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        }
    }

    /// Dos imágenes distintas y visibles; cualquier otro caso queda fuera.
    private var puedeComparar: Bool {
        guard almacen.pestana == .imagen, !almacen.esPapelera, almacen.seleccion.count == 2 else { return false }
        let elegidos = elementosSeleccionados
        guard elegidos.count == 2, elegidos[0].jobId != elegidos[1].jobId else { return false }
        return elegidos.allSatisfy { $0.esImagen && rutaImagen($0) != nil }
    }

    private var elementosSeleccionados: [ElementoGaleria] {
        almacen.elementos.filter { almacen.seleccion.contains($0.jobId) }
    }

    private func rutaImagen(_ elemento: ElementoGaleria) -> String? {
        let extensiones: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tif", "tiff", "bmp"]
        let candidatas = elemento.salidas.compactMap(\.ruta) + [elemento.miniatura?.ruta].compactMap { $0 }
        for ruta in candidatas {
            guard extensiones.contains(URL(fileURLWithPath: ruta).pathExtension.lowercased()),
                  let url = GaleriaGeneraciones.dentro(ruta),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            return url.path
        }
        return nil
    }

    private func imagenComparador(_ elemento: ElementoGaleria) -> ImagenComparador? {
        guard let ruta = rutaImagen(elemento) else { return nil }
        let nombre = TextosGaleria.titulo(
            modeloId: elemento.modelo?.id,
            tipo: elemento.tipo,
            nombreCatalogo: elemento.modelo?.id.flatMap { app.nombresModelos[$0] })
        return ImagenComparador(
            id: elemento.jobId,
            ruta: ruta,
            titulo: nombre,
            detalle: elemento.fechaTexto,
            proporcion: elemento.proporcion)
    }

    private func abrirComparacion() {
        guard puedeComparar else { return }
        let elegidos = elementosSeleccionados
        guard elegidos.count == 2,
              let a = imagenComparador(elegidos[0]),
              let b = imagenComparador(elegidos[1]) else { return }
        let pareja = ComparacionGaleria(a: a, b: b, fraccionInicial: cortinaCaptura)
        // En la ventana de trabajo la selección se conserva para restaurarla con la pareja A/B
        // por identidad. La sección principal mantiene su comportamiento de siempre.
        if !sesionVentana { almacen.limpiarSeleccion() }
        comparacion = pareja
    }

    /// Captura: `--galeria-previa=primera|<job>` abre la vista previa por la
    /// misma vía que la barra espaciadora. `--galeria-previa-tipo` acota el tipo.
    private func abrirPreviaCaptura(_ pedido: String) {
        let tipo = ArgumentosCaptura.valor("galeria-previa-tipo")
        let candidatos = almacen.elementosVisibles
        if pedido == "primera" {
            previa = candidatos.first { tipo == nil || $0.tipo == tipo } ?? candidatos.first
        } else {
            previa = candidatos.first { $0.jobId == pedido }
        }
    }

    /// Captura: abre las dos primeras imágenes por la misma vía que el clic.
    private func abrirComparacionCaptura() {
        let elegibles = almacen.elementos.filter { $0.esImagen && rutaImagen($0) != nil }
        guard elegibles.count >= 2,
              let a = imagenComparador(elegibles[0]),
              let b = imagenComparador(elegibles[1]) else { return }
        comparacion = ComparacionGaleria(a: a, b: b, fraccionInicial: cortinaCaptura)
    }

    /// Si todo lo seleccionado en Papelera pertenece al mismo lote, restaurarlo.
    private var mismoOperacionId: String? {
        let ids = almacen.seleccion.filter { elegidoRestaurar($0) }
        guard !ids.isEmpty else { return nil }
        let operacionIds = ids.compactMap { jobId in almacen.elementos.first(where: { $0.jobId == jobId })?.papelera?.operacionId }
        guard let primera = operacionIds.first, operacionIds.allSatisfy({ $0 == primera }) else { return nil }
        return primera
    }

    private func elegidoRestaurar(_ jobId: String) -> Bool {
        almacen.elementos.first(where: { $0.jobId == jobId })?.papelera?.restaurable == true
    }

    // MARK: - Contenido

    @ViewBuilder
    private var contenido: some View {
        if modoBusqueda == .semantico {
            VistaBusquedaArtefactos(
                almacen: almacenArtefactos,
                alBuscarPorTexto: {
                    almacen.filtroTexto = almacenArtefactos.consulta
                    modoBusqueda = .texto
                })
        } else if let elemento = almacen.elementoElegido {
            ScrollView(.vertical, showsIndicators: true) {
                GaleriaDetalle(
                    elemento: elemento,
                    textos: almacen.textosDetalle,
                    cargandoTextos: almacen.detalleCargando,
                    errorTextos: almacen.detalleErrorTexto,
                    botonReutilizar: !almacen.esPapelera && AlmacenEstudio.reutilizable(elemento),
                    botonRestaurar: almacen.esPapelera,
                    onEditarVideo: { abrirEditorVideo(elemento) },
                    onContinuarVideo: elemento.esVideo && !almacen.esPapelera ? { continuarDesdeVideo(elemento) } : nil,
                    onUsarComoFotograma: elemento.esImagen && !almacen.esPapelera ? { usarComoFotograma(elemento) } : nil,
                    continuandoVideo: continuandoVideo,
                    parecidos: almacenArtefactos.parecidosFichaRuta
                        == ValidadorRutasArtefactos.resolver(elemento.salidas.first?.ruta ?? "")
                        ? almacenArtefactos.parecidosFicha : [],
                    cargandoParecidos: almacenArtefactos.cargandoParecidos,
                    errorParecidos: almacenArtefactos.parecidosFichaRuta
                        == ValidadorRutasArtefactos.resolver(elemento.salidas.first?.ruta ?? "")
                        ? almacenArtefactos.errorParecidos : nil,
                    onBuscarParecidos: {
                        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else { return }
                        Task { await almacenArtefactos.cargarParecidosParaFicha(ruta: ruta) }
                    },
                    onBuscarPorFotograma: { segundo in
                        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else { return }
                        almacen.elegir(nil)
                        modoBusqueda = .semantico
                        Task {
                            await almacenArtefactos.buscarPorFotograma(
                                ruta: ruta, segundo: segundo, etiqueta: elemento.nombreModelo)
                        }
                    },
                    onVerTodosParecidos: {
                        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else { return }
                        almacen.elegir(nil)
                        modoBusqueda = .semantico
                        Task {
                            await almacenArtefactos.buscarPorImagen(
                                ruta: ruta, etiqueta: elemento.nombreModelo)
                        }
                    },
                    onAbrirParecido: { resultado in
                        if let jobId = resultado.jobId,
                           almacen.elementos.contains(where: { $0.jobId == jobId }) {
                            almacen.elegir(jobId)
                        } else {
                            _ = almacenArtefactos.abrir(resultado)
                        }
                    },
                    urlMiniaturaParecido: { item in
                        almacenArtefactos.urlAutorizadaParaMiniatura(item)
                    },
                    onAbrirOrigen: { await almacen.abrirFicha($0) },
                    onReutilizar: { reutilizar(ele: elemento) },
                    onDescribir: { abrirDescripcion(elemento) },
                    onPrevisualizar: { previa = elemento },
                    onCopiarReceta: { copiarReceta(elemento) },
                    onFinder: { abrirEnFinder(elemento) },
                    onExportar: { exportar(elemento) },
                    onFavorito: { almacen.alternarFavorito(elemento.jobId) },
                    favorito: almacen.favorito(elemento.jobId),
                    onBorrar: { borrarElemento(elemento) },
                    onRestaurar: { restaurarElemento(elemento) },
                    onVolver: { almacen.elegir(nil) }
                )
                .task(id: elemento.jobId) {
                    if ArgumentosCaptura.valor("galeria-parecidos") == "1",
                       let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty {
                        await almacenArtefactos.cargar()
                        await almacenArtefactos.cargarParecidosParaFicha(ruta: ruta)
                    }
                }
            }
            // La ficha y la rejilla llegan al borde de la ventana, como las demás secciones: el margen de abajo va
            // dentro de lo que se desplaza.
            .contentMargins(.bottom, Estilo.espacioMargen, for: .scrollContent)
            .barrasEnMargenBrida()
            .padding(.bottom, -Estilo.espacioMargen)
            .defaultScrollAnchor(ArgumentosCaptura.fichaPorElFinal ? .bottom : nil)
            // Escape vuelve de la ficha a la rejilla sin cerrar la app.
            .onExitCommand { volverDeLaFicha() }
        } else {
            switch almacen.fase {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02d.t("esqueleto.la-galeria"), forma: .galeriaRejilla)
            case .listo, .vacio:
                if almacen.elementosVisibles.isEmpty {
                    vacio
                } else {
                    rejilla
                }
            case .fallo(let mensaje):
                EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.galeriavistagaleriaswift.095"), causa: mensaje, esError: true) {
                    Task { await almacen.recargar() }
                }
                .centrado()
            }
        }
    }

    /// Pestaña de la Galería → modalidad del Estudio. Las claves no coinciden
    /// (`audio_voz`/`3d` frente a `voz`/`tresD`); la Papelera no tiene
    /// modalidad y abre el Estudio en su pestaña por defecto.
    static func modalidadEstudio(de pestana: PestanaGaleria) -> ModalidadEstudio? {
        switch pestana {
        case .imagen: return .imagen
        case .video: return .video
        case .voz: return .voz
        case .musica: return .musica
        case .audio: return .audio
        case .sfx: return .sfx
        case .tresD: return .tresD
        case .papelera: return nil
        }
    }

    // MARK: - Rejilla

    private func clave(_ elemento: ElementoGaleria, nombreCatalogo: String?) -> AnyHashable {
        // Incluye origen, modelo y miniatura para que al llegar la lectura viva sobre
        // la instantánea la tarjeta se repinte con su título y miniatura reales.
        AnyHashable([elemento.jobId,
                     almacen.seleccion.contains(elemento.jobId) ? "sel" : "",
                     almacen.favorito(elemento.jobId) ? "fav" : "",
                     almacen.elegidoId == elemento.jobId ? "elegido" : "",
                     focoVisible(elemento.jobId) ? "foco" : "",
                     almacen.desdeInstantanea ? "snap" : "vivo",
                     elemento.modelo?.id ?? "",
                     nombreCatalogo ?? "",
                     elemento.miniatura?.ruta ?? "",
                     elemento.salidas.first?.ruta ?? ""])
    }

    /// La fila activa solo dibuja el aro cuando tiene foco real o cuando el
    /// lanzador de capturas pidió fijarlo; así no se muestra antes del primer Tab.
    private func focoVisible(_ id: String) -> Bool {
        guard tarjetaActiva == id else { return false }
        return focoTarjeta == id || ArgumentosCaptura.filaEnfocada() != nil
    }

    private var vacio: some View {
        let accion = accionVacio
        return EstadoSinDatos(
            titulo: almacen.esPapelera
                ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.089")
                : almacen.hayFiltrosActivos
                    ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.090")
                    : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.091", [almacen.pestana.titulo.lowercased()]),
            causa: almacen.esPapelera
                ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.092")
                : almacen.hayFiltrosActivos
                    ? TextosZona02b.texto("zona02b.galeria.vacio-filtros")
                    : TextosZona02b.texto(almacen.pestana.admiteImportar ? "zona02b.galeria.vacio-importar" : "zona02b.galeria.vacio-estudio"),
            esError: false, accion: accion.titulo, refrescar: accion.ejecutar)
            .centrado()
    }

    /// La salida de cada vacío: volver a lo generado, quitar los filtros o ir a crear algo.
    private var accionVacio: AccionEstadoBrida {
        if almacen.esPapelera {
            return AccionEstadoBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.093")) { almacen.pestana = .imagen }
        }
        if almacen.hayFiltrosActivos {
            return AccionEstadoBrida(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.094")) { almacen.limpiarFiltros() }
        }
        return AccionEstadoBrida(TextosZona02b.texto("zona02b.galeriageneracionesvistaswift.042")) {
            if let estudio = Seccion.todasPorId["estudio"] { secciones?.seleccionar(estudio) }
        }
    }

    private var rejilla: some View {
        // Un diccionario por pintado, no una búsqueda en el inventario por cada tarjeta.
        let nombres = app.nombresModelos
        return Group {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    FilasRecicladas(almacen.elementosVisibles, id: \.jobId, columnas: columnasFocoGaleria, espacio: Estilo.espacioTarjeta,
                                    espacioColumnas: Estilo.espacioTarjeta, anchoMaximo: 300, altoEstimado: 240, alVer: { id in
                                        // El primero que la persona deja a la vista, con al menos media tarjeta: con una fila asomando por
                                        // arriba, al restaurar volvería al principio. Va aparte del destino para que guardar no mueva nada.
                                        if sesionVentana, sesionRestaurada { anclaVisible = id }
                                    }) { elemento, _ in
                        let nombreCat = elemento.modelo?.id.flatMap { nombres[$0] }
                        FilaIgualable(clave: clave(elemento, nombreCatalogo: nombreCat)) {
                            if almacen.esPapelera {
                                GaleriaTarjetaPapelera(
                                    elemento: elemento,
                                    elegida: almacen.elegidoId == elemento.jobId,
                                    onElegir: { almacen.elegir(elemento.jobId) },
                                    nombreCatalogo: nombreCat,
                                    foco: $focoTarjeta,
                                    volver: volverDeLaFicha,
                                    moverFoco: moverFocoGaleria)
                            } else {
                                GaleriaTarjeta(
                                    elemento: elemento,
                                    provisional: almacen.desdeInstantanea,
                                    seleccionada: almacen.seleccion.contains(elemento.jobId),
                                    elegida: almacen.elegidoId == elemento.jobId,
                                    favorita: almacen.favorito(elemento.jobId),
                                    onElegir: { almacen.elegir(elemento.jobId) },
                                    onVerPrevia: { previa = elemento },
                                    onAlternarSeleccion: { almacen.alternarSeleccion(elemento.jobId) },
                                    onAlternarFavorito: { almacen.alternarFavorito(elemento.jobId) },
                                    nombreCatalogo: nombreCat,
                                    foco: $focoTarjeta,
                                    visualFoco: focoVisualTarjeta,
                                    activa: focoVisible(elemento.jobId),
                                    volver: volverDeLaFicha,
                                    moverFoco: moverFocoGaleria)
                            }
                        }
                        .equatable()
                    }
                }
                .contenidoDesplazable(desplazadorFoco)
                .padding(.bottom, Estilo.espacioTarjeta)
                if let cursor = almacen.siguienteCursor, !cursor.isEmpty {
                    VStack {
                        if almacen.cargandoMas {
                            Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.096")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        } else {
                            Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.097")) { Task { await almacen.cargarMas() } }
                                .buttonStyle(.bridaSecundario)
                        }
                    }
                    .padding(.vertical, Estilo.espacioGrupo)
                }
            }
            .contentMargins(.bottom, Estilo.espacioMargen, for: .scrollContent)
            .barrasEnMargenBrida()
            .padding(.bottom, -Estilo.espacioMargen)
            .scrollPosition($posicionRejilla)
            .environment(\.desplazadorFocoFilas, desplazadorFoco)
            .puenteFocoFilasBrida(foco: $focoTarjeta, visual: focoVisualTarjeta)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                anchoRejilla = $0
                AnchoDeLista.anotar($0, de: "galeria")
            }
            .onAppear {
                aplicarDesplazamiento(desplazamiento)
            }
            .onChange(of: desplazamiento) { _, nuevo in
                aplicarDesplazamiento(nuevo)
            }
        }
    }

    // MARK: - Acciones

    private func reutilizar(ele elemento: ElementoGaleria, promptSustituido: String? = nil) {
        // Lee antes los textos protegidos y el inventario; aplicar una receta
        // antes de terminar la carga restablecería los valores del formulario.
        Task { @MainActor in
            if elemento.tipo == "audio_voz" {
                await AlmacenEstudioVoz.compartido.cargar()
            } else if elemento.tipo != "3d" {
                await AlmacenEstudio.compartido.cargar()
            }
            if elemento.tipo != "3d" {
                await almacen.detalle(elemento.jobId)
                guard almacen.jobIdDetalle == elemento.jobId else { return }
            }
            if elemento.tipo != "3d", let error = almacen.detalleErrorTexto {
                AlmacenEstudio.compartido.avisoReceta =
                    TextosZona02b.texto("zona02b.galeriavistagaleriaswift.098", [String(describing: (error))])
                if let estudio = Seccion.todasPorId["estudio"] { estado.seleccionar(estudio) }
                return
            }
            let textos = almacen.textosDetalle ?? elemento.textos
            AlmacenEstudio.compartido.aplicar(
                elemento: elemento,
                prompt: promptSustituido ?? textos?.prompt,
                negativo: textos?.negativo,
                letra: textos?.letra,
                textos: textos)
            if let estudio = Seccion.todasPorId["estudio"] { estado.seleccionar(estudio) }
        }
    }

    /// Pasa el último fotograma y la receta del vídeo al Estudio, sin tocar el vídeo.
    private func continuarDesdeVideo(_ elemento: ElementoGaleria) {
        elementoPorContinuar = elemento
        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else {
            errorContinuacion = ErrorContinuacionVideo.sinRuta.localizedDescription
            return
        }
        continuandoVideo = true
        Task { @MainActor in
            defer { continuandoVideo = false }
            // Sin inventario no se puede elegir modelo: se lee aunque haya otra lectura en vuelo.
            await AlmacenEstudio.compartido.cargar(forzar: AlmacenEstudio.compartido.recursos == nil)
            await almacen.detalle(elemento.jobId)
            guard almacen.jobIdDetalle == elemento.jobId else { return }
            if let error = almacen.detalleErrorTexto {
                errorContinuacion = TextosZona02b.texto("zona02b.galeriacontinuar.errorDetalle", [error])
                return
            }
            do {
                let (imagen, instante) = try await ContinuacionVideoGaleria.ultimoFotograma(
                    de: URL(fileURLWithPath: ruta))
                let raiz = AlmacenEstudio.compartido.raizGaleria
                let entrada = try await Task.detached(priority: .userInitiated) {
                    try ContinuacionVideoGaleria.guardarEntrada(imagen, en: raiz)
                }.value
                let textos = almacen.textosDetalle ?? elemento.textos
                ContinuacionVideoGaleria.preparar(estudio: AlmacenEstudio.compartido, elemento: elemento,
                                                  prompt: textos?.prompt, negativo: textos?.negativo,
                                                  entrada: entrada, instante: instante)
                if let estudio = Seccion.todasPorId["estudio"] { estado.seleccionar(estudio) }
            } catch {
                errorContinuacion = ErrorLegible.causa(error)
            }
        }
    }

    private func usarComoFotograma(_ elemento: ElementoGaleria) {
        elementoPorContinuar = elemento
        guard let ruta = elemento.salidas.first?.ruta, let url = GaleriaGeneraciones.dentro(ruta) else {
            errorContinuacion = TextosZona02b.texto("zona02b.galeriafotograma.sinarchivo")
            return
        }
        Task { @MainActor in
            let estudio = AlmacenEstudio.compartido
            await estudio.cargar(forzar: estudio.recursos == nil)
            do {
                try ContinuacionVideoGaleria.preparar(estudio: estudio, imagen: elemento, ruta: url)
                if let seccion = Seccion.todasPorId["estudio"] { estado.seleccionar(seccion) }
            } catch {
                errorContinuacion = ErrorLegible.causa(error)
            }
        }
    }

    /// Abre la hoja «Describir imagen» sobre la salida de la generación.
    private func abrirDescripcion(_ elemento: ElementoGaleria) {
        guard let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty else { return }
        almacenDescribir.describir(ruta)
        describiendo = elemento
    }

    private func copiarReceta(_ elemento: ElementoGaleria) {
        let datos = recetaJSON(elemento)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: datos, as: UTF8.self), forType: .string)
    }

    private func abrirEnFinder(_ elemento: ElementoGaleria) {
        let carpeta = elemento.carpeta.flatMap { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? elemento.salidas.first?.ruta.flatMap { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        guard let carpeta else { return }
        NSWorkspace.shared.activateFileViewerSelecting([carpeta])
    }

    private func exportar(_ elemento: ElementoGaleria) {
        exportando = DocumentoRecetaJSON(nombre: "receta-\(elemento.jobId).json", texto: String(decoding: recetaJSON(elemento), as: UTF8.self))
    }

    private func recetaJSON(_ elemento: ElementoGaleria) -> Data {
        var objeto: [String: Any] = ["version_contrato": 1]
        objeto["job_id"] = elemento.jobId
        objeto["tipo"] = elemento.tipo
        if let modo = elemento.modo { objeto["modo"] = modo }
        if let motor = elemento.motorId { objeto["motor_id"] = motor }
        if let version = elemento.motorVersion { objeto["motor_version"] = version }
        if let estado = elemento.estado { objeto["estado"] = estado }
        if let fecha = elemento.terminada ?? elemento.fecha { objeto["fecha"] = fecha }
        if let bytes = elemento.bytes { objeto["bytes"] = bytes }
        if let prompt = almacen.textosDetalle?.prompt { objeto["prompt"] = prompt }
        if let negativo = almacen.textosDetalle?.negativo { objeto["negativo"] = negativo }
        if let receta = elemento.receta {
            if let datos = try? JSONEncoder().encode(receta),
               var original = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] {
                if let prompt = almacen.textosDetalle?.prompt { original["prompt"] = prompt }
                if let negativo = almacen.textosDetalle?.negativo { original["negativo"] = negativo }
                objeto["receta"] = original
            }
        }
        if let metricas = elemento.metricas,
           let datos = try? JSONEncoder().encode(metricas),
           let metricas = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] {
            objeto["metricas"] = metricas
        }
        return (try? JSONSerialization.data(withJSONObject: objeto, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    private func borrarElemento(_ elemento: ElementoGaleria) {
        Task { await almacen.prepararBorrado(ids: [elemento.jobId]) }
    }

    private func restaurarElemento(_ elemento: ElementoGaleria) {
        guard let operacion = elemento.papelera?.operacionId else { return }
        Task { await almacen.prepararRestauracion(operacionId: operacion) }
    }

    // MARK: - Confirmación

    private var tituloConfirmacion: String {
        almacen.solicitudBorrado?.modo == .restaurar ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.099") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.100")
    }

    // MARK: - Fechas

    private var presetDesde: String {
        guard let valor = almacen.filtroFechaDesde else { return "" }
        for (dias, preset) in [(7, "7"), (30, "30"), (90, "90"), (365, "365")] {
            if valor == isoFecha(diasAtras: dias) { return preset }
        }
        return ""
    }

    private var presetHasta: String {
        guard let valor = almacen.filtroFechaHasta else { return "" }
        for (dias, preset) in [(0, "0"), (1, "1"), (7, "7")] {
            if valor == isoFecha(diasAtras: dias) { return preset }
        }
        return ""
    }

    private func fechaDesdeDe(preset: String) -> String? {
        guard let dias = Int(preset) else { return nil }
        return isoFecha(diasAtras: dias)
    }

    private func fechaHastaDe(preset: String) -> String? {
        guard preset != "", let dias = Int(preset) else { return nil }
        return isoFecha(diasAtras: dias)
    }

    private func isoFecha(diasAtras: Int) -> String {
        let fecha = Calendar.current.date(byAdding: .day, value: -diasAtras, to: Date()) ?? Date()
        let formato = DateFormatter()
        formato.dateFormat = "yyyy-MM-dd"
        formato.timeZone = TimeZone.current
        return formato.string(from: fecha)
    }
}

// MARK: - Confirmar

private struct ConfirmacionGaleriaHoja: View {
    let solicitud: SolicitudBorradoGaleria
    let ejecutando: Bool
    let confirmar: (ConfirmacionHumana) async -> Void
    @Environment(\.cerrarBrida) private var cerrarCapa
    @State private var enCurso = false

    private var ocupado: Bool { enCurso || ejecutando }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(titulo)
                .font(Estilo.encabezado)
            Text(resumen)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
            Text(firmaTexto)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if !solicitud.efectos.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.101")).font(Estilo.mono(13))
                    ForEach(solicitud.efectos, id: \.self) { efecto in
                        Text(efecto).font(Estilo.ayuda)
                    }
                }
            }
            if !solicitud.bloqueados.isEmpty {
                Text(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.102", [String(describing: (solicitud.bloqueados.count))]))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
            HStack {
                Button(TextosZona02b.texto("zona02b.galeriavistagaleriaswift.080")) { cerrarCapa() }
                    .disabled(ocupado)
                if ocupado {
                    Text(TextosZona02b.texto(solicitud.modo == .restaurar
                        ? "zona02b.galeriavistagaleriaswift.116"
                        : "zona02b.galeriavistagaleriaswift.115"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .accessibilityIdentifier("galeria-borrado-en-curso")
                }
                Spacer()
                Button(botón) {
                    guard !ocupado else { return }
                    enCurso = true
                    Task {
                        let humana = ConfirmacionHumana.trasClicExplicito(
                            accion: solicitud.modo == .restaurar
                                ? AccionFirmableBrida.generacionesRestaurar.rawValue
                                : AccionFirmableBrida.generacionesBorrar.rawValue,
                            huella: solicitud.huella)
                        await confirmar(humana)
                        enCurso = false
                    }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(solicitud.huella.isEmpty || ocupado)
                .accessibilityLabel(TextosZona02b.texto(solicitud.modo == .restaurar ? "zona02b.galeriavistagaleriaswift.107" : "zona02b.galeriavistagaleriaswift.106"))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 440)
    }

    private var titulo: String {
        solicitud.modo == .restaurar ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.099") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.100")
    }

    private var resumen: String {
        let n = String(describing: solicitud.jobIds.count)
        if let bytes = solicitud.bytes {
            let tamano = AlmacenGaleria.textoBytes(bytes) ?? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.112")
            let clave = solicitud.modo == .restaurar ? "zona02b.galeriavistagaleriaswift.108" : "zona02b.galeriavistagaleriaswift.110"
            return TextosZona02b.texto(clave, [n, tamano])
        }
        let clave = solicitud.modo == .restaurar ? "zona02b.galeriavistagaleriaswift.109" : "zona02b.galeriavistagaleriaswift.111"
        return TextosZona02b.texto(clave, [n])
    }

    private var firmaTexto: String {
        TextosZona02b.texto("zona02b.galeriavistagaleriaswift.103", [String(describing: (solicitud.huella.prefix(20)))])
    }

    private var botón: String {
        solicitud.modo == .restaurar ? TextosZona02b.texto("zona02b.galeriavistagaleriaswift.104") : TextosZona02b.texto("zona02b.galeriavistagaleriaswift.105")
    }
}

// MARK: - Exportar (receta JSON)

struct DocumentoRecetaJSON: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var nombreArchivo: String
    var texto: String

    init(nombre: String, texto: String) {
        self.nombreArchivo = nombre
        self.texto = texto
    }

    init(configuration: FileDocument.ReadConfiguration) throws {
        let file = configuration.file
        guard let contenido = file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.nombreArchivo = file.preferredFilename ?? "receta.json"
        self.texto = String(decoding: contenido, as: UTF8.self)
    }

    func fileWrapper(configuration: FileDocument.WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(texto.utf8))
    }
}

