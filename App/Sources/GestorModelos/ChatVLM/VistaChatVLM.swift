//
//  VistaChatVLM.swift — chat visual dentro del Asistente existente
//
//  Reutiliza el selector, los campos, superficies y estados de Brida. Las
//  referencias de imagen siguen apuntando al original y nunca se copian.
//

import AppKit
import Combine
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

/// Estado pasajero de la vista del chat: visor, sugerencias ocultas, índice elegido, error de adjuntos y lectura.
/// Vive aparte para poder probar sus reglas sin montar la vista entera.
@Observable
@MainActor
final class InterfazChatVLM {
    var visorImagenes: VisorImagenesChatVLM?
    /// Texto con el que se cerraron las sugerencias del compositor.
    private(set) var sugerenciasOcultasPara: String?
    var errorAdjunto: String?
    private(set) var sugerenciaElegida = 0
    /// Los archivos que se pueden nombrar con «@».
    private(set) var menciones: [MencionChatVLM] = []
    private(set) var buscandoEnHilo = false
    var consultaHilo = ""
    var halladoEnHilo: UUID?
    let lectura: ControlLecturaVozAltaChat
    @ObservationIgnored private var adjuntando = false
    @ObservationIgnored private let leerGaleria: @Sendable () -> [URL]

    init(lectura: ControlLecturaVozAltaChat = ControlLecturaVozAltaChat(),
         leerGaleria: @escaping @Sendable () -> [URL] = { GaleriaGeneraciones.leer().map(\.imagen) }) {
        self.lectura = lectura
        self.leerGaleria = leerGaleria
    }

    /// Al cambiar de conversación no queda nada de la anterior: ni visor, ni sugerencias, ni lectura. Las sugerencias vuelven en
    /// cuanto se escribe algo más.
    func alCambiarConversacion(texto: String) {
        visorImagenes = nil
        sugerenciasOcultasPara = texto
        sugerenciaElegida = 0
        lectura.detener()
        dejarDeBuscarEnHilo()
    }

    func buscarEnHilo() { buscandoEnHilo = true }

    func dejarDeBuscarEnHilo() {
        buscandoEnHilo = false
        consultaHilo = ""
        halladoEnHilo = nil
    }

    /// Vuelve a mirar qué archivos hay, fuera del hilo principal: la galería puede tener miles.
    func renovarMenciones(colecciones: [ColeccionDocumentos]) async {
        let leerGaleria = leerGaleria
        let halladas = await Task.detached(priority: .userInitiated) {
            MencionesChatVLM.candidatos(colecciones: colecciones, galeria: leerGaleria())
        }.value
        if !Task.isCancelled { menciones = halladas }
    }

    func ocultarSugerencias(para texto: String) {
        sugerenciasOcultasPara = texto
        sugerenciaElegida = 0
    }

    func alCambiarTexto() { sugerenciaElegida = 0 }

    /// Pasa a la sugerencia de al lado, en círculo, y devuelve cuál es; `nil` si no hay ninguna.
    func moverSugerencia(_ delta: Int, total: Int) -> Int? {
        guard let actual = indiceSugerenciaElegida(total: total) else { return nil }
        sugerenciaElegida = ((actual + delta) % total + total) % total
        return sugerenciaElegida
    }

    func indiceSugerenciaElegida(total: Int) -> Int? {
        total > 0 ? min(sugerenciaElegida, total - 1) : nil
    }

    /// Adjunta el archivo de la mención y la quita del cuadro solo si ha entrado; si no, deja el motivo a la vista. Leer un
    /// documento puede tardar: otra pulsación no lo adjunta dos veces, y lo que se escriba mientras tanto se queda.
    func adjuntarMencion(_ url: URL, a almacen: AlmacenChatVLM) async {
        guard !adjuntando else { return }
        adjuntando = true
        defer { adjuntando = false }
        let escrito = almacen.texto
        errorAdjunto = await almacen.admitirAdjuntos([url])
        guard errorAdjunto == nil, almacen.texto.hasPrefix(escrito) else { return }
        let despues = almacen.texto.dropFirst(escrito.count)
        let antes = MencionesChatVLM.quitarMencion(de: escrito)
        almacen.texto = despues.isEmpty || antes.isEmpty ? antes + despues : antes + " " + despues.drop(while: \.isWhitespace)
    }
}

/// Cuándo se vuelven a mirar los archivos de «@»: al cambiar las colecciones y cada vez que se empieza a escribir una mención,
/// que es cuando hace falta que estén las imágenes recién hechas.
private struct ClaveMencionesChatVLM: Equatable {
    let colecciones: [ColeccionDocumentos]
    let mencionando: Bool
}

struct VistaChatVLM: View {
    @Bindable var almacen: AlmacenChatVLM
    /// Si la cabecera de la sección está recogida: lo decide el hilo, según por dónde se lee.
    @Binding var cabeceraRecogida: Bool
    /// Documentos del Asistente: sus archivos reales son los que se pueden adjuntar con «@».
    var documentos: AlmacenDocumentos?
    /// Las preguntas de muestra de la sección que lleva el chat al lado; sin ellas, las del Asistente.
    var ejemplosPropios: [String]?
    @State var moviendoAMano = false
    /// El hilo baja con la respuesta mientras se lea el final.
    @State var siguiendoHilo = true
    @State var puntero = PunteroHiloChatVLM()
    @Environment(AlmacenApp.self) var appAlmacen: AlmacenApp?
    @Environment(\.openWindow) var openWindow
    @Environment(\.reducirMovimientoBrida) var reducir

    init(almacen: AlmacenChatVLM, cabeceraRecogida: Binding<Bool> = .constant(false),
         documentos: AlmacenDocumentos? = nil, ejemplos: [String]? = nil, interfaz: InterfazChatVLM? = nil) {
        self.almacen = almacen
        _interfaz = State(initialValue: interfaz ?? InterfazChatVLM())
        _cabeceraRecogida = cabeceraRecogida
        self.documentos = documentos
        ejemplosPropios = ejemplos
    }

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }
    // Sin `private` los que comparte el cuadro para escribir (VistaChatVLM+Compositor).
    @State var importando = false
    @State var mostrandoGaleria = false
    @State private var mostrandoBiblioteca = false
    @State var panelMas: PanelMas?
    @State var mostrandoMemoria = false
    @State private var creandoCarpeta = false
    @State var imagenesGeneradas: [EntradaGaleria] = []
    @State var sobrevolando = false
    @State var campoEnfocado = false
    /// La flecha de versión con el teclado o VoiceOver: al cambiar de versión, el mensaje es otro y hay que volver a ella.
    @FocusState var versionEnfocada: PasoVersionChatVLM?
    @AccessibilityFocusState var versionLeida: PasoVersionChatVLM?
    @State var vueltaAVersion: VueltaAVersionChatVLM?
    @State var posicionHilo = ScrollPosition(edge: .bottom)
    @State var interfaz: InterfazChatVLM
    @State var copiado: String?

    /// Lo que el chat añade al menú del texto seleccionado en una respuesta.
    var accionesSeleccion: AccionesSeleccionBrida {
        AccionesSeleccionBrida(
            citar: { texto in citarEnElChat(texto) },
            leerEnVozAlta: { texto in interfaz.lectura.leer(texto) },
            detenerLectura: { interfaz.lectura.detener() },
            leyendo: interfaz.lectura.leyendo)
    }

    /// Cita lo seleccionado en el cuadro y deja el foco listo para escribir. Vacío no cambia nada.
    func citarEnElChat(_ seleccion: String) {
        let cita = CitaChatVLM.cita(seleccion)
        guard !cita.isEmpty else { return }
        almacen.texto = CitaChatVLM.insertar(cita, en: almacen.texto)
        campoEnfocado = true
        AccessibilityNotification.Announcement(TextosZona02a.t("chat.cita.anadida")).post()
    }

    /// Escucha o calla una respuesta: si ya era ese mensaje, lo calla; si era otro, pasa a leer el nuevo.
    func alternarLecturaEnVozAlta(_ mensaje: MensajeConversacionVLM) {
        interfaz.lectura.alternar(mensaje.texto, mensaje: mensaje.id)
    }

    private var conversacion: ConversacionVLM? { almacen.conversacionActiva }
    var sugerenciasPrompt: [PresetChatVLM] {
        guard interfaz.sugerenciasOcultasPara != almacen.texto else { return [] }
        return PresetChatVLM.sugerencias(para: almacen.texto, biblioteca: almacen.bibliotecaPrompts)
    }

    /// Menciones «@» que nombran un archivo real de Documentos o de las imágenes generadas.
    var sugerenciasMencion: [MencionChatVLM] {
        guard interfaz.sugerenciasOcultasPara != almacen.texto else { return [] }
        return MencionesChatVLM.sugerencias(en: almacen.texto, candidatos: interfaz.menciones)
    }

    private var claveMenciones: ClaveMencionesChatVLM {
        ClaveMencionesChatVLM(colecciones: documentos?.colecciones ?? [],
                              mencionando: MencionesChatVLM.consulta(en: almacen.texto) != nil)
    }

    /// Escape cancela lo que se ve en el chat: primero las sugerencias abiertas y, si no, la respuesta en curso.
    func cancelarLoQueSeVe() -> Bool {
        // Hablando, Escape es de «Terminar», que ocupa el sitio del cuadro.
        if almacen.mostrandoVoz { return false }
        if interfaz.buscandoEnHilo {
            interfaz.dejarDeBuscarEnHilo()
            return true
        }
        if !sugerenciasPrompt.isEmpty || !sugerenciasMencion.isEmpty {
            interfaz.ocultarSugerencias(para: almacen.texto)
            return true
        }
        if almacen.estado == .iniciando || almacen.estado == .enviando {
            Task { await almacen.detener() }
            return true
        }
        return false
    }

    /// Solo en DEBUG y solo en captura. `--captura-memoria=hoja` abre «Memoria y personas» al entrar;
    /// `--captura-memoria=panel` abre los ajustes de un chat de demostración con la memoria activa.
    /// No escribe en la memoria real: el chat de demostración vive solo en el almacén en RAM.
    private func prepararCapturaMemoria() {
        #if DEBUG && !BRIDA_SIN_CAPTURAS
        let escenario = ArgumentosCaptura.valor("captura-memoria")
        guard escenario == "hoja" || escenario == "panel" else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            if escenario == "panel" {
                almacen.prepararCapturaPanelMemoria()
                panelMas = .ajustes
            } else {
                mostrandoMemoria = true
            }
        }
        #endif
    }

#if !BRIDA_SIN_CAPTURAS
    /// `--captura-voz=preparando|escuchando|pensando|hablando|error|descarga`: la banda de voz sin micrófono ni servicio.
    private func prepararCapturaVoz() {
        guard let escenario = ArgumentosCaptura.valor("captura-voz") else { return }
        almacen.mostrandoVoz = true
        VozEnMarcha.compartida.voz = almacen.voz
        AlmacenLoteDescarga.compartido(LoteBrida.vozAsistente)
            .sembrar(escenario == "descarga" ? SemillaCapturaVoz.loteVozAsistente() : SemillaCapturaVoz.loteCompleto())
        guard let fase = VozAsistente.Fase(rawValue: escenario) else { return }
        almacen.voz.prepararCaptura(fase, oido: [.pensando, .hablando].contains(fase) ? TextosZona02a.t("chat.ejemplo.espacio") : "",
                                    aviso: fase == .error ? TextosZona02d.t("voz.tiempo-real.microfono-denegado-activalo-en-ajustes-del") : nil)
    }

    private func prepararCapturaHistorial() {
        guard let escenario = ArgumentosCaptura.historialChat() else { return }
        almacen.mostrandoHistorial = true
        guard escenario == "nueva-carpeta" || escenario == "confirmacion-borrado"
                || escenario == "resultados-semanticos" else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            if escenario == "nueva-carpeta" {
                creandoCarpeta = true
            } else if escenario == "confirmacion-borrado" {
                almacen.conversacionParaBorrar = almacen.conversaciones.first?.id
            } else if escenario == "resultados-semanticos" {
                await almacen.buscarConversacionesPorSignificado()
            }
        }
    }
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if sinMensajes {
                presentacion
                errorSinMensajes
            } else {
                hilo
            }
            // Una sola posición en el árbol: al enviar el primer mensaje el campo se mueve, no se vuelve a crear.
            estadoOperacion
            otraVentana
            if !almacen.borradasHacePoco.isEmpty, !almacen.mostrandoHistorial { avisoBorradas }
            compositor
            if sinMensajes { ejemplos }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $sobrevolando) { soltar($0) }
        .background {
            BotonSoloAtajo(TextosZona02a.t("chat.hilo.buscar")) { almacen.vecesBuscarEnHilo += 1 }
                .keyboardShortcut("f", modifiers: .command).disabled(sinMensajes)
        }
        .onChange(of: almacen.vecesBuscarEnHilo) { if !sinMensajes { interfaz.buscarEnHilo() } }
        .task(id: claveMenciones) {
            await interfaz.renovarMenciones(colecciones: documentos?.colecciones ?? [])
        }
        .task {
            guard !almacen.capturaSimulada, ArgumentosCaptura.valor("captura-vlm") == nil else { return }
            await almacen.cargar()
            // Se ha cerrado mientras cargaba: abrirlas ahora las dejaría abiertas sin nadie delante.
            guard !Task.isCancelled else { return }
            await almacen.abrirHerramientas()
        }
        // Empezar a conversar, o abrir una conversación, la recoge; empezar otra la devuelve.
        .onChange(of: sinMensajes, initial: true) { _, vacia in cabeceraRecogida = !vacia }
        .onChange(of: almacen.conversacionActivaID) { _, _ in
            cabeceraRecogida = !sinMensajes
            interfaz.alCambiarConversacion(texto: almacen.texto)
        }
        .onChange(of: almacen.texto) { _, texto in
            interfaz.alCambiarTexto()
            if !texto.isEmpty { almacen.alEscribir() }
        }
        .onChange(of: almacen.modelo) { _, _ in
            almacen.limpiarAvisoAdjunto()
            interfaz.errorAdjunto = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !almacen.capturaSimulada,
                  ArgumentosCaptura.valor("captura-vlm") == nil,
                  ArgumentosCaptura.historialChat() == nil else { return }
            Task { await almacen.actualizarServicio() }
        }
        .onAppear {
#if !BRIDA_SIN_CAPTURAS
            prepararCapturaHistorial()
            prepararCapturaVoz()
#endif
            prepararCapturaMemoria()
        }
        // Cualquier archivo se puede elegir: los que no valen se explican con su nombre y qué hacer.
        .fileImporter(isPresented: $importando,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { resultado in
            switch resultado {
            case .success(let urls): Task { await admitir(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    interfaz.errorAdjunto = TextosZona02a.t("chat.error.abrir-archivo")
                }
            }
        }
        .hojaBrida(isPresented: $mostrandoGaleria, titulo: TextosZona02a.t("chat.hoja.galeria")) {
            galeria
        }
        .hojaBrida(item: $interfaz.visorImagenes, titulo: TextosZona02a.t("chat.imagen.visor"), anchoMaximo: 760) { visor in
            VisorImagenesChatVLMVista(visor: visor)
        }
        .hojaBrida(isPresented: $almacen.mostrandoHistorial, titulo: TextosZona02a.t("chat.hoja.historial"), anchoMaximo: 1400) {
            VistaHistorialChatVLM(almacen: almacen, nuevaCarpeta: { creandoCarpeta = true })
        }
        .hojaBrida(isPresented: $mostrandoBiblioteca, titulo: TextosZona02a.t("chat.hoja.biblioteca"), anchoMaximo: 900) {
            HojaBibliotecaPrompts(almacen: almacen)
        }
        .hojaBrida(isPresented: $mostrandoMemoria, titulo: TextosZona02a.t("chat.hoja.memoria"), anchoMaximo: 900) {
            VistaMemoriaPersonas(almacen: almacen)
        }
        .hojaBrida(isPresented: $creandoCarpeta, titulo: TextosZona02a.t("chat.hoja.nueva-carpeta")) {
            ContenidoVivoHoja {
                formularioCarpeta(titulo: TextosZona02a.t("chat.carpeta.crear-titulo"), guardar: {
                    guard almacen.crearCarpeta(almacen.nombreCarpetaEdicion) else { return }
                    almacen.nombreCarpetaEdicion = ""
                    creandoCarpeta = false
                }, cancelar: {
                    almacen.nombreCarpetaEdicion = ""
                    creandoCarpeta = false
                })
            }
        }
        .hojaBrida(isPresented: Binding(
            get: { almacen.carpetaParaRenombrar != nil },
            set: { if !$0 { almacen.carpetaParaRenombrar = nil } }
        ), titulo: TextosZona02a.t("chat.carpeta.renombrar")) {
            ContenidoVivoHoja {
                formularioCarpeta(titulo: TextosZona02a.t("chat.carpeta.renombrar"), guardar: {
                    _ = almacen.renombrarCarpetaConfirmado()
                }, cancelar: {
                    almacen.carpetaParaRenombrar = nil
                    almacen.nombreCarpetaEdicion = ""
                })
            }
        }
        .hojaBrida(isPresented: Binding(
            get: { almacen.conversacionParaRenombrar != nil },
            set: { if !$0 { almacen.conversacionParaRenombrar = nil } }
        ), titulo: TextosZona02a.t("chat.hoja.renombrar-conversacion")) {
            ContenidoVivoHoja { renombrar }
        }
        .dialogoBrida(
            TextosZona02a.t("chat.borrar.titulo"),
            isPresented: Binding(
                get: { almacen.conversacionParaBorrar != nil },
                set: { if !$0 { almacen.conversacionParaBorrar = nil } }
            ),
            mensaje: TextosZona02a.t(almacen.mostrandoHistorial ? "chat.borrar.mensaje" : "chat.borrar.mensaje.chat"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("chat.borrar.titulo"), destructiva: true) {
                almacen.borrarConfirmado()
            }
        )
        .dialogoBrida(
            TextosZona02a.t("chat.borrar-varias.titulo", String(almacen.conversacionesParaBorrar.count)),
            isPresented: Binding(
                get: { !almacen.conversacionesParaBorrar.isEmpty },
                set: { if !$0 { almacen.conversacionesParaBorrar = [] } }
            ),
            mensaje: TextosZona02a.t("chat.borrar-varias.mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("comun.borrar"), destructiva: true) {
                almacen.borrarVariasConfirmado()
            }
        )
        .dialogoBrida(
            TextosZona02a.t("chat.borrar-carpeta.titulo"),
            isPresented: Binding(
                get: { almacen.carpetaParaBorrar != nil },
                set: { if !$0 { almacen.carpetaParaBorrar = nil } }
            ),
            mensaje: TextosZona02a.t("chat.borrar-carpeta.mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("chat.borrar-carpeta.titulo"), destructiva: true) {
                almacen.borrarCarpetaConfirmado()
            }
        )
        .dialogoBrida(
            TextosZona02a.t("chat.cargar.titulo"),
            isPresented: Binding(
                get: { almacen.confirmacionServicioPendiente != nil },
                set: { if !$0 { almacen.cancelarConfirmacionServicio() } }
            ),
            mensaje: almacen.confirmacionServicioPendiente?.mensaje ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("chat.cargar.confirmar"), destructiva: false) {
                almacen.confirmarPreparacionServicio()
            }
        )
        .dialogoBrida(
            TextosZona02a.t("chat.internet.aviso.titulo"),
            isPresented: $almacen.mostrandoAvisoInternet,
            mensaje: TextosZona02a.t("chat.internet.aviso"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("chat.internet.aviso.activar"), destructiva: false) {
                almacen.aceptarAvisoInternet()
            }
        )
        .escapeBrida { cancelarLoQueSeVe() }
        .environment(\.accionesSeleccionBrida, accionesSeleccion)
        .menuSeleccionConTeclado(accionesSeleccion)
        .onDisappear { interfaz.lectura.detener() }
        .presencia(en: almacen.presencia, alIrse: { Task { await almacen.cerrarSesion() } })
        .onChange(of: almacen.mostrandoHistorial) { _, abierto in
            guard abierto else { return almacen.olvidarBorradas() }
            almacen.limpiarMensajeHistorial()
        }
        .onChange(of: almacen.estado) { anterior, actual in
            guard let texto = AnunciosChatVLM.texto(anterior: anterior, actual: actual) else { return }
            AccessibilityNotification.Announcement(texto).post()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.titulo.accesible"))
    }

    /// Un fallo antes del primer mensaje se dice junto al cuadro: no hay hilo donde ponerlo.
    @ViewBuilder
    private var errorSinMensajes: some View {
        if case let .error(mensaje) = almacen.estado {
            // La causa y el siguiente paso, en una línea: aquí manda la pregunta, no el fallo.
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(verbatim: mensaje.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02a.t("comun.reintentar")) { Task { await almacen.actualizarServicio() } }
                    .buttonStyle(.bridaSecundario)
            }
            .sinDibujoDetras()
            .frame(maxWidth: Self.anchoColumna)
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.top, Estilo.espacioTarjeta)
            .frame(maxWidth: .infinity)
        }
    }

    /// Los modelos con los que se puede conversar; con herramientas, primero los que las usan.
    /// Si la puesta en marcha eligió un modelo que el servicio aún no lista, se
    /// añade para que el selector no diga «Sin elegir» con un modelo elegido.
    var opcionesModelo: [(valor: String?, titulo: String)] {
        let deInventario = appAlmacen?.nombresModelos ?? [:]
        let deServicio = Dictionary((almacen.servicio?.modelos ?? []).map { ($0.id, $0.nombre) }, uniquingKeysWith: { uno, _ in uno })
        var opciones: [(valor: String?, titulo: String)] = almacen.modelosValidos().map {
            (valor: $0, titulo: deInventario[$0] ?? NombreModelo.presentable(deServicio[$0] ?? $0))
        }
        if let modelo = almacen.modelo, !modelo.isEmpty,
           !opciones.contains(where: { $0.valor == modelo }) {
            opciones.insert((valor: modelo, titulo: deInventario[modelo] ?? NombreModelo.presentable(modelo)), at: 0)
        }
        return opciones
    }

    func abrirBiblioteca() {
        almacen.limpiarErrorBibliotecaPrompts()
        mostrandoBiblioteca = true
    }

    @ViewBuilder
    private var estadoOperacion: some View {
        switch almacen.estado {
        case .cargando:
            if !sinMensajes { indicador(TextosZona02a.t("chat.leyendo-historial")) }
        case .listo:
            if let error = almacen.mensajeHistorial { errorVisible(error) }
        case .aplazado(let motivo):
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                Text(TextosZona02a.t("chat.servicio.aplazado", motivo.texto)).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(LineaDeColumnaChatVLM())
        case .ocupado:
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("chat.servicio.ocupado")).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.reintentar")) { Task { await almacen.reintentar() } }
                    .buttonStyle(.bridaSecundario)
            }
            .modifier(LineaDeColumnaChatVLM())
        case .inicial, .iniciando, .enviando, .detenido, .truncado, .denegado, .error:
            // Lo dice el propio hilo, junto a la respuesta: aquí no se repite.
            EmptyView()
        }
    }

    /// Lo pasajero que solo cuenta lo que hace otra ventana: no es un fallo.
    @ViewBuilder
    private var otraVentana: some View {
        if almacen.respondeOtraVentana {
            Text(TextosZona02a.t("chat.otra-ventana.respondiendo")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(LineaDeColumnaChatVLM())
                .onAppear { AccessibilityNotification.Announcement(TextosZona02a.t("chat.otra-ventana.respondiendo")).post() }
        }
    }

    /// Borrada desde el chat: se recupera aquí mismo.
    private var avisoBorradas: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.borradas", String(almacen.borradasHacePoco.count)))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            Button(TextosZona02a.t("chat.borradas.recuperar")) { almacen.recuperarBorradas() }
                .buttonStyle(.bridaSecundario)
            Button(TextosZona02a.t("comun.cerrar")) { almacen.olvidarBorradas() }
                .buttonStyle(EstiloBotonPlanoBrida()).foregroundStyle(Estilo.textoSecundario)
            Spacer(minLength: 0)
        }
        .modifier(LineaDeColumnaChatVLM())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.borradas")
    }

    private func indicador(_ texto: String) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            OrbesPensamiento(activo: true)
            Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        }
        .modifier(LineaDeColumnaChatVLM())
        .accessibilityElement(children: .combine)
    }

    private func errorVisible(_ texto: String, tono: InsigniaBrida.Tono = .error) -> some View {
        Text(verbatim: texto).font(Estilo.descripcion)
            .foregroundStyle(tono == .error ? Estilo.estadoError : Estilo.estadoTrabajando)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(LineaDeColumnaChatVLM())
    }

    private func formularioCarpeta(titulo: String, guardar: @escaping () -> Void, cancelar: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.mono(15)).foregroundStyle(Estilo.textoEnfasis)
            CampoTextoBrida(TextosZona02a.t("chat.carpeta.nombre"), texto: $almacen.nombreCarpetaEdicion)
                .accessibilityLabel(TextosZona02a.t("chat.carpeta.nombre"))
            if let mensaje = almacen.mensajeHistorial {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar"), action: cancelar).buttonStyle(.bridaSecundario)
                Button(TextosZona02a.t("comun.guardar"), action: guardar).buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 460, alignment: .topLeading)
    }

    private var renombrar: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            CampoMultilineaBrida(TextosZona02a.t("chat.renombrar.campo"), texto: $almacen.tituloEdicion, alEnviar: {
                almacen.renombrarConfirmado()
            })
            .accessibilityLabel(TextosZona02a.t("chat.renombrar.campo"))
            if let mensaje = almacen.mensajeHistorial {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) { almacen.conversacionParaRenombrar = nil }
                Button(TextosZona02a.t("chat.guardar-nombre")) { almacen.renombrarConfirmado() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.tituloEdicion.allSatisfy(\.isWhitespace))
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 520, alignment: .topLeading)
    }

    private var galeria: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.galeria.seleccion", almacenamiento.en))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if imagenesGeneradas.isEmpty {
                Text(TextosZona02a.t("chat.galeria.vacia"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoSecundario)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Estilo.espacioControl)],
                              spacing: Estilo.espacioControl) {
                        ForEach(imagenesGeneradas) { entrada in
                            Button {
                                Task {
                                    await admitir([entrada.imagen], soloGeneraciones: true)
                                    mostrandoGaleria = false
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let cg = GaleriaGeneraciones.miniatura(entrada.imagen, lado: 240) {
                                        Image(nsImage: NSImage(cgImage: cg, size: .zero))
                                            .resizable().aspectRatio(contentMode: .fit)
                                            .frame(height: 132)
                                    }
                                    Text(entrada.imagen.lastPathComponent).font(Estilo.procedencia)
                                        .foregroundStyle(Estilo.textoEnfasis).lineLimit(1)
                                    Text(entrada.fechaTexto).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                }
                                .margenCaja(Estilo.espacioControl)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .cajaBrida()
                            }
                            .buttonStyle(EstiloBotonPlanoBrida())
                        }
                    }
                }
                .barrasEnMargenBrida()
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { mostrandoGaleria = false }
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 760, height: 560, alignment: .topLeading)
    }

    func copiarBloque(_ clave: String, _ contenido: String) {
        guard !contenido.isEmpty else { return }
        almacen.anotarCopiado(contenido)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(contenido, forType: .string)
        copiado = clave
        AccessibilityNotification.Announcement(TextosZona02a.t("chat.copiado")).post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiado == clave { copiado = nil }
        }
    }

    /// Adjunta el archivo elegido en el menú «@». La mención se quita del borrador solo si entra.
    func adjuntarMencion(_ url: URL) async {
        campoEnfocado = true
        await interfaz.adjuntarMencion(url, a: almacen)
    }

    func admitir(_ urls: [URL], soloGeneraciones: Bool = false) async {
        interfaz.errorAdjunto = await almacen.admitirAdjuntos(urls, soloGeneraciones: soloGeneraciones)
    }
}

/// Una línea de estado, a plomo con el hilo y el cuadro.
private struct LineaDeColumnaChatVLM: ViewModifier {
    func body(content: Content) -> some View {
        content
            .sinDibujoDetras()
            .frame(maxWidth: VistaChatVLM.anchoColumna, alignment: .leading)
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.top, Estilo.espacioControl)
            .frame(maxWidth: .infinity)
    }
}

/// Biblioteca de prompts del chat. Lo que se escribe y el borrado por confirmar son estado
/// de la propia hoja: así «Guardar» se enciende y la fila cambia con la hoja abierta.
struct HojaBibliotecaPrompts: View {
    @Bindable var almacen: AlmacenChatVLM
    @Environment(\.cerrarBrida) private var cerrar
    @State private var nombrePreset = ""
    @State private var instruccionPreset = ""
    @State private var ajustesPreset = AjustesConversacionChatVLM.predeterminados
    /// La que se está cambiando; sin ella, los campos guardan una nueva.
    @State private var editando: PresetChatVLM?
    /// Prompt cuya eliminación espera confirmación en su fila.
    @State private var presetAEliminar: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            if almacen.bibliotecaPrompts.isEmpty {
                Text(TextosZona02a.t("chat.biblioteca.vacia"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                ScrollView {
                    LazyVStack(spacing: Estilo.espacioControl) {
                        ForEach(almacen.bibliotecaPrompts) { preset in
                            HStack(spacing: Estilo.espacioControl) {
                                Button("/\(preset.nombre)") {
                                    almacen.aplicarPresetChat(preset)
                                    cerrar()
                                }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(TextosZona02a.t("chat.prompt.usar.accesible", preset.nombre))
                                Text(preset.instruccion).font(Estilo.ayuda).lineLimit(2)
                                    .foregroundStyle(Estilo.textoSecundario)
                                Spacer(minLength: 0)
                                if presetAEliminar == preset.id {
                                    Text(TextosZona02a.t("chat.prompt.confirmar-borrar")).font(Estilo.ayuda)
                                        .foregroundStyle(Estilo.estadoError)
                                    Button(TextosZona02a.t("comun.confirmar")) {
                                        almacen.borrarPresetChat(preset.id)
                                        if editando?.id == preset.id { vaciar() }
                                        presetAEliminar = nil
                                    }
                                    .buttonStyle(.bridaSecundario)
                                    .accessibilityLabel(TextosZona02a.t("chat.prompt.confirmar-borrar.accesible", preset.nombre))
                                    Button(TextosZona02a.t("comun.cancelar")) { presetAEliminar = nil }
                                        .buttonStyle(.bridaSecundario)
                                } else {
                                    Button(TextosZona02a.t("chat.editar")) { editar(preset) }
                                        .buttonStyle(.bridaSecundario)
                                        .accessibilityLabel(TextosZona02a.t("chat.prompt.editar.accesible", preset.nombre))
                                    Button(TextosZona02a.t("comun.eliminar")) { presetAEliminar = preset.id }
                                        .buttonStyle(.bridaSecundario)
                                        .accessibilityLabel(TextosZona02a.t("chat.prompt.eliminar.accesible", preset.nombre))
                                }
                            }
                            .padding(.vertical, Estilo.espacioMicro)
                            ReglaBrida()
                        }
                    }
                }
                .barrasEnMargenBrida()
                .frame(maxHeight: 260)
            }
            ReglaBrida()
            Text(TextosZona02a.t(editando == nil ? "chat.biblioteca.guardar-titulo" : "chat.biblioteca.editar-titulo")).font(Estilo.encabezado)
            CampoTextoBrida(TextosZona02a.t("chat.biblioteca.campo.nombre"), texto: $nombrePreset)
                .accessibilityLabel(TextosZona02a.t("chat.biblioteca.campo.nombre.accesible"))
            CampoPromptBrida(indicacion: TextosZona02a.t("chat.biblioteca.campo.instruccion"),
                             texto: $instruccionPreset, lineas: 2...5)
                .accessibilityLabel(TextosZona02a.t("chat.biblioteca.campo.instruccion.accesible"))
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t(editando == nil ? "chat.biblioteca.guardar" : "chat.biblioteca.guardar-cambios"), action: guardar)
                    .buttonStyle(.bridaPrimario)
                    .disabled(nombrePreset.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || instruccionPreset.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if editando != nil {
                    Button(TextosZona02a.t("comun.cancelar"), action: vaciar).buttonStyle(.bridaSecundario)
                }
            }
            if let error = almacen.errorBibliotecaPrompts {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { ajustesPreset = almacen.ajustesChatActuales }
    }

    private func editar(_ preset: PresetChatVLM) {
        almacen.limpiarErrorBibliotecaPrompts()
        presetAEliminar = nil
        editando = preset
        nombrePreset = preset.nombre
        instruccionPreset = preset.instruccion
    }

    private func vaciar() {
        almacen.limpiarErrorBibliotecaPrompts()
        editando = nil
        nombrePreset = ""
        instruccionPreset = ""
    }

    /// Al editar se conservan su identidad y sus ajustes.
    private func guardar() {
        let hecho = if let editando {
            almacen.biblioteca.cambiar(PresetChatVLM(id: editando.id, nombre: nombrePreset, instruccion: instruccionPreset,
                                                     ajustes: editando.ajustes))
        } else {
            almacen.guardarPresetChat(nombre: nombrePreset, instruccion: instruccionPreset, ajustes: ajustesPreset)
        }
        if hecho { vaciar() }
    }
}

/// Ajustes de la conversación activa. El borrador se inicializa en `init` con el valor guardado,
/// así el primer render ya es el guardado (sin valores por defecto ni parpadeo). La vista padre lo
/// recrea con `.id` al cambiar de conversación.
struct PanelAjustesChatVLM: View {
    let almacen: AlmacenChatVLM
    let alCerrar: () -> Void
    let alAbrirMemoria: () -> Void
    @State private var borrador: AjustesConversacionChatVLM
    /// Persona y memoria del chat activo. Cambiarlas las guarda al instante.
    @State private var personaElegida: UUID?
    @State private var memoriaActiva: Bool

    init(almacen: AlmacenChatVLM, alCerrar: @escaping () -> Void, alAbrirMemoria: @escaping () -> Void) {
        self.almacen = almacen
        self.alCerrar = alCerrar
        self.alAbrirMemoria = alAbrirMemoria
        _borrador = State(initialValue: almacen.ajustesChatActuales)
        _personaElegida = State(initialValue: almacen.personaActual)
        _memoriaActiva = State(initialValue: almacen.memoriaActual)
    }

    private var opcionesPersona: [(valor: UUID?, titulo: String)] {
        [(valor: nil, titulo: TextosZona02a.t("chat.ajustes.sin-persona"))]
            + almacen.memoriaPersonas.personas.map { (valor: Optional($0.id), titulo: $0.nombre) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.ajustes.persona-memoria")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
            MenuBrida(TextosZona02a.t("chat.ajustes.persona"), opciones: opcionesPersona, seleccion: $personaElegida)
                .onChange(of: personaElegida) { _, nuevo in
                    if !almacen.aplicarPersona(nuevo, modelosDisponibles: almacen.modelosValidos()) {
                        personaElegida = almacen.personaActual
                    }
                }
            InterruptorBrida(TextosZona02a.t("chat.ajustes.usar-memoria"), activo: $memoriaActiva)
                .onChange(of: memoriaActiva) { _, nuevo in almacen.actualizarMemoriaActiva(nuevo) }
            Button(TextosZona02a.t("chat.ajustes.memoria-personas")) { alAbrirMemoria() }
                .buttonStyle(.bridaSecundario)
            ReglaBrida()
            Text(TextosZona02a.t("chat.ajustes.instrucciones-sistema")).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
            CampoPromptBrida(indicacion: TextosZona02a.t("chat.ajustes.instrucciones-chat"),
                             texto: $borrador.systemPrompt, lineas: 2...5)

            FilaAjusteBrida(TextosZona02a.t("chat.ajustes.temperatura")) {
                CampoNumeroBrida(titulo: TextosZona02a.t("chat.ajustes.temperatura"), valor: borrador.temperature,
                                 paso: 0.1, rango: 0...2, decimales: 1) {
                    borrador.temperature = $0
                }
                .frame(width: 150)
            }
            FilaAjusteBrida("Top P") {
                CampoNumeroBrida(titulo: "Top P", valor: borrador.topP,
                                 paso: 0.01, rango: 0.01...1, decimales: 2) {
                    borrador.topP = $0
                }
                .frame(width: 150)
            }
            FilaAjusteBrida(TextosZona02a.t("chat.ajustes.limite-tokens")) {
                CampoNumeroBrida(titulo: TextosZona02a.t("chat.ajustes.limite-tokens"), valor: Double(borrador.maxTokens),
                                 paso: 256, rango: 64...65_536, decimales: 0) {
                    borrador.maxTokens = Int($0.rounded())
                }
                .frame(width: 170)
            }
            if let tope = almacen.servicio?.maxTokens {
                Text(TextosZona02a.t("chat.ajustes.maximo-modelo", FormatoNumeros.entero(tope)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(TextosZona02a.t("chat.guardar")) {
                almacen.actualizarAjustesChat(borrador)
                alCerrar()
            }
            .buttonStyle(.bridaPrimario)
        }
        .onSubmit {
            almacen.actualizarAjustesChat(borrador)
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 390)
        .background(Estilo.superficie)
    }
}
