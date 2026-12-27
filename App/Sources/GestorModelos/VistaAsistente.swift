//
//  VistaAsistente.swift — enlace o nombre → propuesta → plan (sin ejecutar)
//
//  Chat de una sola vuelta: vistas del resultado y transcripción desplazable
//  arriba, compositor fijo abajo. La entrada se envía al asistente local acotado; su salida se muestra
//  como no confiable. El plan determinista y la guardia de memoria se preparan
//  con órdenes separadas y solo se registran en Descargas tras revisión
//  explícita.
//

import GestorModelosCore
import SwiftUI

struct VistaAsistente: View {
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var estado
    @State private var abrirOMP = false
    @State private var modoVista: ModoVistaAsistente
    @State private var chatVLM: AlmacenChatVLM
    @State private var documentos: AlmacenDocumentos
    @State private var comparacion = AlmacenComparacion()
#if BRIDA_SIN_CAPTURAS
    @State private var adjuntos = EstadoAdjuntosAsistente()
#else
    @State private var adjuntos = SemillaCapturaAdjuntos.estadoInicial()
#endif

    /// `almacenChat` es el almacén de una ventana de Chat; sin él, el de la ventana principal.
    /// `documentos` es el destino del chat de Documentos; por defecto uno nuevo, y
    /// las pruebas inyectan uno propio para observar la sincronización del inventario.
    init(almacenChat: AlmacenChatVLM? = nil, modoInicial: ModoVistaAsistente? = nil, documentos: AlmacenDocumentos? = nil) {
        _modoVista = State(initialValue: modoInicial ?? Self.modoPorOmision())
        _chatVLM = State(initialValue: almacenChat ?? AlmacenChatVLM.paraEsteMac())
        _documentos = State(initialValue: documentos ?? AlmacenDocumentos(espera: .compartida))
    }

    private static func modoPorOmision() -> ModoVistaAsistente {
        if let pedida = ArgumentosCaptura.valor("vista-asistente").flatMap({ ModoVistaAsistente(rawValue: $0.lowercased()) }) {
            return pedida
        }
        if ArgumentosCaptura.valor("vista")?.lowercased() == "comparar"
            || ArgumentosCaptura.capturaComparar() != nil {
            return .comparar
        }
        if ArgumentosCaptura.valor("vista")?.lowercased() == "documentos"
            || ArgumentosCaptura.documentos() != nil {
            return .documentos
        }
        return ArgumentosCaptura.autopiloto() == nil && ArgumentosCaptura.identificar() == nil ? .vision : .ficha
    }

    /// La cabecera está recogida: se conversa y no se ha subido al principio.
    @State private var recogida = false
    @State private var avisoExportacion: String?
    @State private var avisoExportacionEsError = false
    @Environment(\.reducirMovimientoBrida) private var reducir
    private var conversando: Bool { recogida && esVistaVision && !identificando && !chatVLM.sinMensajes }

    private var asistente: EstadoAsistente { almacen.asistente }
    private var identificando: Bool { almacen.identificar.fase != .inactivo }
    private var ocupado: Bool {
        asistente.fase == .consultando || asistente.fase == .proponiendo
            || [.diagnosticando, .preparando, .aplicando].contains(asistente.faseAutopiloto)
    }
    private var esVistaVision: Bool { modoVista == .vision }
    private var esVistaDocumentos: Bool { modoVista == .documentos }
    private var esVistaComparar: Bool { modoVista == .comparar }
    private var esVistaFicha: Bool { modoVista.pestana == .analisis }

    private var subtituloAsistente: String {
        if identificando {
            return TextosZona02c.t("vista-asistente.subtitulo-identificando")
        }
        switch modoVista {
        case .comparar:
            return TextosZona02c.t("vista-asistente.subtitulo-comparar")
        case .documentos:
            return TextosZona02c.t("vista-asistente.subtitulo-documentos")
        case .vision:
            if chatVLM.harness != nil {
                return TextosZona02c.t("vista-asistente.subtitulo-vision-omp")
            }
            return TextosZona02c.t("vista-asistente.subtitulo-vision")
        case .ficha, .razonamiento, .diagnostico:
            return TextosZona02c.t("vista-asistente.subtitulo-ficha")
        }
    }

    var body: some View {
        contenidoAsistente
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cabeceraBrida(subtitulo: subtituloAsistente, lectura: nil, recogida: conversando)
        .task {
            let borradores = AlmacenBorradoresMensaje.compartido
            borradores.preparar()
            // Lo que quedó sin enviar vuelve solo a su cuadro. Nada se envía.
            chatVLM.retomarBorrador()
            // El borrador único de las versiones anteriores pasa a los de cada conversación.
            if let texto = borradores.reanudar(.chat) {
                chatVLM.adoptarBorrador(texto)
                borradores.enviado(.chat)
            }
            if let texto = borradores.reanudar(.asistente, conservando: almacen.asistente.entrada) { almacen.asistente.entrada = texto }
            chatVLM.vincularProyectos(AlmacenProyectos.compartido)
            if let pendiente = AlmacenChatVLM.modeloInicialPendiente {
                chatVLM.modelo = pendiente
                AlmacenChatVLM.modeloInicialPendiente = nil
            }
#if !BRIDA_SIN_CAPTURAS
            if ArgumentosCaptura.valor("captura-vlm") != nil {
                modoVista = .vision
                #if DEBUG
                if let escenario = ArgumentosCaptura.escenarioChatVLM() {
                    chatVLM.prepararCapturaT33(escenario)
                    return
                }
                #endif
                chatVLM.prepararCaptura(rutaImagen: ArgumentosCaptura.valor("vlmImagen"),
                                        modelo: ArgumentosCaptura.valor("vlmModelo"))
                await almacen.cargarPerfiles()
                chatVLM.perfilActivo = almacen.parametrosParaChat(modelo: chatVLM.modelo)
                return
            }
#endif
            await LecturaAlEntrar.perfiles(almacen)
            chatVLM.perfilActivo = almacen.parametrosParaChat(modelo: chatVLM.modelo)
            var capturaIdentificar = false
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.identificar() {
                await almacen.identificar.prepararCaptura(escenario)
                capturaIdentificar = true
            }
#endif
            if !capturaIdentificar {
                if let tarea = modoVista.tarea { almacen.asistente.tarea = tarea }
#if !BRIDA_SIN_CAPTURAS
                SemillaCapturaAutopiloto.aplicar(ArgumentosCaptura.autopiloto(), en: almacen)
#endif
                almacen.identificar.alAparecer()
                // El compositor decide con el inventario. Si esta sesión aún no lo
                // ha leído, se lee aquí: el Asistente no depende de que la persona
                // haya visitado Inventario antes de poder escribir.
                await almacen.asegurarDatoVivo("inventario")
                elegirModeloSiFalta()
                CableadoInventarioDocumentos.sincronizar(almacen: almacen, documentos: documentos)
            }
            MedicionArranque.registrar("datos-listos", seccion: "asistente", origen: "vivo")
        }
        .onChange(of: modoVista) { _, nuevo in
            if let tarea = nuevo.tarea { almacen.asistente.tarea = tarea }
        }
        .onChange(of: almacen.asistente.tarea) { _, tarea in
            if let modo = ModoVistaAsistente(tarea: tarea), esVistaFicha {
                modoVista = modo
            }
        }
        .anotaPestana(modoVista.rawValue, de: "asistente", en: estado)
        .onChange(of: estado.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "asistente" else { return }
            defer { estado.consumirControl(pedido.id) }
            guard let valor = pedido.pestana,
                  let modo = ModoVistaAsistente(rawValue: valor) else { return }
            modoVista = modo
        }
        .onChange(of: almacen.modelosConversacion) { _, _ in
            elegirModeloSiFalta()
            CableadoInventarioDocumentos.sincronizar(almacen: almacen, documentos: documentos)
        }
        .onChange(of: almacen.inventario.fase) { _, _ in elegirModeloSiFalta() }
        .onChange(of: chatVLM.herramientas.modelos) { _, _ in elegirModeloSiFalta() }
        .onChange(of: almacen.modelosCargados, initial: true) { _, cargados in chatVLM.modelosCargados = cargados }
        .onChange(of: chatVLM.servicio?.modelos.map(\.id)) { _, _ in elegirModeloSiFalta() }
        .onChange(of: almacen.asistente.entrada) { _, nuevo in
            AlmacenBorradoresMensaje.compartido.programar(.asistente, texto: nuevo)
        }
        .onChange(of: chatVLM.modelo) { _, modelo in
            chatVLM.perfilActivo = almacen.parametrosParaChat(modelo: modelo)
            // El perfil del modelo puede cambiar cómo se abre la sesión: que esté lista antes de escribir.
            Task { await chatVLM.prepararHerramientas() }
        }
        .onChange(of: chatVLM.conversacionActivaID, initial: true) { _, id in
            AlmacenProyectos.compartido.alCambiarConversacionActiva(id)
        }
        .onChange(of: documentos.modelo) { _, modelo in
            documentos.perfilActivo = almacen.parametrosParaChat(modelo: modelo)
        }
        .alActualizarBrida("asistente") {
            almacen.identificar.alAparecer()
        }
        .hojaBrida(isPresented: $abrirOMP) {
            ConfirmacionAperturaVista(
                destino: DestinoAperturaSeleccion(
                    id: "omp-\(asistente.modeloConversacion)",
                    destino: .omp,
                    modelo: asistente.modeloConversacion,
                    instancia: "omp"
                )
            )
        }
    }

    @ViewBuilder
    private var contenidoAsistente: some View {
        PorPiezas(espacio: 0) {
            if !identificando {
                Group {
                    if conversando {
                        CabeceraConversacion(almacen: chatVLM, pestana: pestana)
                    } else {
                        selectorVistas
                    }
                }
                .transition(.opacity)
                .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: conversando)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sinDibujoDetras(hastaElBorde: true)
                if esVistaFicha { tareas.frame(maxWidth: .infinity, alignment: .leading).sinDibujoDetras(hastaElBorde: true) }
                ReglaBrida()
            }
            vistaCentral
                .background { if esVistaVision && !identificando { AtajosConversacionVLM(almacen: chatVLM) } }
            if !identificando && esVistaFicha {
                ReglaBrida()
                compositor
            }
        }
    }

    @ViewBuilder
    private var vistaCentral: some View {
        if esVistaVision && !identificando {
            VStack(alignment: .leading, spacing: 0) {
                if let id = chatVLM.conversacionActivaID,
                   let contexto = AlmacenProyectos.compartido.contextoAdjuntoParaChat(id) {
                    bannerContextoProyecto(contexto)
                }
                VistaChatVLM(almacen: chatVLM, cabeceraRecogida: $recogida, documentos: documentos)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else if esVistaDocumentos && !identificando {
            VistaDocumentos(almacen: documentos)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if esVistaComparar && !identificando {
            VistaComparar(almacen: comparacion)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .onDisappear { comparacion.detenerTodas() }
        } else {
            DesplazableBrida {
                if identificando {
                    IdentificarModelo()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if modoVista == .diagnostico {
                            VistaDiagnosticoSistema(reparacion: almacen.reparacion)
                                .padding(.horizontal, Estilo.espacioMargen)
                                .padding(.vertical, Estilo.espacioTarjeta)
                            ReglaBrida()
                        }
                        AsistenteResultado(muestraVacio: modoVista != .diagnostico)
                            .padding(.horizontal, Estilo.espacioMargen)
                            .padding(.vertical, Estilo.espacioTarjeta)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func bannerContextoProyecto(_ contexto: ContextoChatProyecto) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosZona02c.t("vista-asistente.proyecto", contexto.proyecto))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                Text(contexto.coleccionesID.isEmpty
                     ? TextosZona02c.t("vista-asistente.sin-fuentes")
                     : TextosZona02c.t("vista-asistente.fuentes-adjuntas", "\(contexto.coleccionesID.count)"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                switch chatVLM.estadoFuentesProyecto {
                case .sinFuentes(let aviso):
                    Text(aviso)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(TextosZona02c.t("vista-asistente.aviso-fuentes-accesible", aviso))
                case .error(let aviso):
                    Text(aviso)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(TextosZona02c.t("vista-asistente.error-fuentes-accesible", aviso))
                case .inactivo, .recuperadas:
                    EmptyView()
                }
            }
            Spacer(minLength: Estilo.espacioGrupo)
            Button(TextosZona02c.t("vista-asistente.quitar-contexto")) {
                chatVLM.limpiarAvisoFuentesProyecto()
                AlmacenProyectos.compartido.alCambiarConversacionActiva(nil)
            }
            .buttonStyle(EstiloBotonBrida(tipo: .secundario))
            .accessibilityLabel(TextosZona02c.t("vista-asistente.quitar-contexto-accesible"))
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    /// Las pestañas y, conversando, lo que cambia de conversación: la única fila de mandos sobre el cuadro.
    private var selectorVistas: some View {
        VStack(alignment: .leading, spacing: 0) {
            filaVistas
            if esVistaVision { AvisoExportacionHistorial(texto: $avisoExportacion, esError: $avisoExportacionEsError) }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }

    private var filaVistas: some View {
        HStack(spacing: Estilo.espacioControl) {
            pestanas
            if esVistaVision {
                if chatVLM.conversacionActiva != nil {
                    Button(TextosZona02a.t("chat.nueva-conversacion")) { chatVLM.nuevaConversacion() }
                        .buttonStyle(.bridaSecundario)
                        .disabled(chatVLM.ocupado)
                        .tooltipBrida(preferencias?.atajos.combinacion(de: "asistente.nueva")?.visible)
                        .accessibilityLabel(TextosZona02a.t("chat.nueva-conversacion.accesible"))
                }
                MenuRecientesVLM(almacen: chatVLM)
                Button(TextosZona02a.t("chat.historial.titulo")) { chatVLM.mostrandoHistorial = true }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(preferencias?.atajos.combinacion(de: "asistente.historial")?.visible)
                    .accessibilityLabel(TextosZona02a.t("chat.historial.accesible"))
                MenuConversacionVLM(almacen: chatVLM, aviso: $avisoExportacion, avisoEsError: $avisoExportacionEsError)
            }
        }
    }

    private var pestana: Binding<PestanaAsistente> {
        Binding(get: { modoVista.pestana }, set: { pestana in
            if pestana != modoVista.pestana { modoVista = pestana.modoInicial(tarea: almacen.asistente.tarea) }
        })
    }

    private var pestanas: some View {
        SelectorSegmentadoBrida(
            opciones: PestanaAsistente.allCases.map { ($0, $0.titulo) },
            seleccion: pestana,
            etiquetaAccesible: TextosZona02c.t("vista-asistente.vista-accesible"))
    }

    /// Qué se analiza de un modelo: van arriba, con el resultado, y lejos del campo de escritura. El
    /// modelo que responde y su herramienta solo hacen falta en el diagnóstico.
    private var tareas: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            SelectorSegmentadoBrida(
                opciones: ModoVistaAsistente.allCases.filter { $0.pestana == .analisis }.map { ($0, $0.titulo) },
                seleccion: $modoVista,
                etiquetaAccesible: TextosZona02c.t("vista-asistente.analisis-accesible"))
            if modoVista == .diagnostico {
                MenuBrida(TextosZona02c.t("vista-asistente.modelo-local"),
                          opciones: almacen.modelosConversacion.map { ($0, almacen.nombreVisibleModelo($0) ?? $0) },
                          seleccion: Binding(get: { almacen.asistente.modeloConversacion },
                                             set: { almacen.asistente.modeloConversacion = $0 }),
                          mostrarEtiqueta: false)
                    .tooltipBrida(TextosZona02c.t("vista-asistente.modelo-local-tooltip"))
                MenuBrida(TextosZona02c.t("vista-asistente.herramienta"),
                          opciones: HerramientaAutopiloto.allCases.map { ($0.rawValue, $0.titulo) },
                          seleccion: Binding(get: { almacen.asistente.herramienta.rawValue },
                                             set: { valor in
                                                 if let herramienta = HerramientaAutopiloto(rawValue: valor) {
                                                     almacen.asistente.herramienta = herramienta
                                                 }
                                             }),
                          mostrarEtiqueta: false)
                    .tooltipBrida(TextosZona02c.t("vista-asistente.herramienta-tooltip"))
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.bottom, Estilo.espacioGrupo)
    }

    /// Solo la tarea Diagnóstico usa el ciclo de herramientas `autopiloto`.
    /// Ficha y Razonamiento conservan el flujo de `asistir` anterior; el
    /// selector vuelve a mandar.
    static func usaAutopiloto(_ tarea: TareaAsistencia) -> Bool { tarea == .diagnosticar }

    private func analizar() {
        guard bloqueo == nil else { return }
        if EntradaModelosEnrutador.consumirEntradaPendiente(almacen: almacen, estado: estado) { return }
        AlmacenBorradoresMensaje.compartido.enviado(.asistente)
        let tarea = almacen.asistente.tarea
        Task {
            if Self.usaAutopiloto(tarea) {
                await almacen.consultarAsistenteAutopiloto()
            } else {
                await almacen.consultarAsistente()
            }
        }
    }

    /// Deja un modelo útil elegido solo cuando no hay ninguno; no pisa una elección previa de la
    /// persona. Con un harness no se elige: su lista es otra y la decide quien lo usa. Mientras se
    /// lee el inventario tampoco: aún no se sabe cuál está cargado y se quedaría otro.
    private func elegirModeloSiFalta() {
        guard almacen.inventario.valor != nil || almacen.inventario.fase != .cargando else { return }
        if almacen.asistente.modeloConversacion.isEmpty, let preferido = almacen.modeloConversacionPreferido {
            almacen.asistente.modeloConversacion = preferido
        }
        chatVLM.elegirModeloSiFalta(cargados: almacen.modelosCargados)
    }

    /// Zona fija de abajo: enlace o nombre (hasta 4 líneas) y acciones. Cuando
    /// el envío no puede ocurrir, el motivo se dice al lado del botón con la
    /// acción que lo desbloquea: nunca un botón muerto sin explicación.
    private var compositor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let aviso = AlmacenBorradoresMensaje.compartido.aviso {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityHidden(true)
                    Text(aviso).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("avisoLimiteBorrador")
            }
            if let bloqueo, let explicacion = bloqueo.explicacion {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityHidden(true)
                    Text(explicacion).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Estilo.espacioControl)
                    if let accion = bloqueo.accion {
                        Button(accion.titulo) { ejecutar(accion) }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            }
            SelectorAdjuntosAsistente(estado: $adjuntos)
            ReglaBrida()
            HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
                CampoMultilineaBrida(TextosZona02c.t("vista-asistente.campo-enlace"), texto: Binding(
                    get: { almacen.asistente.entrada },
                    set: {
                        almacen.asistente.entrada = $0
                        almacen.asistente.entradaExternaPendiente = false
                    }
                ), alEnviar: analizar)
                .hazBordeTramado(actividad: ocupado)
                .accessibilityLabel(TextosZona02c.t("vista-asistente.campo-enlace"))
                Button(TextosZona02c.t("vista-asistente.abrir-en-omp")) { abrirOMP = true }
                    .disabled(asistente.modeloConversacion.isEmpty)
                    .accessibilityLabel(TextosZona02c.t("vista-asistente.abrir-en-omp-accesible"))
                Button(TextosZona02c.t("vista-asistente.pedir"), action: analizar)
                    .buttonStyle(.bridaPrimario)
                    .disabled(bloqueo != nil)
                    .accessibilityLabel(TextosZona02c.t("vista-asistente.pedir-accesible"))
            }
        }
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: adjuntos.adjuntos) { _, nuevos in
            almacen.asistente.adjuntos = nuevos
        }
    }

    /// Motivo por el que «Pedir a Brida» no puede enviar; `nil` si puede.
    private var bloqueo: BloqueoEnvioAsistente? {
        bloqueoEnvioAsistente(
            modoSeguro: ModoSeguro.activoGlobal,
            texto: asistente.entrada, tarea: asistente.tarea, ocupado: ocupado,
            inventarioLeido: almacen.inventario.valor != nil, modelosConversacion: almacen.modelosConversacion,
            modelo: asistente.modeloConversacion,
            herramientasUsadas: asistente.herramientasUsadas)
    }

    private func ejecutar(_ accion: AccionBloqueoAsistente) {
        switch accion {
        case .cargarInventario:
            Task { await almacen.cargarInventario() }
        case .instalarModelo:
            almacen.pedirInstalacion([.chat])
        case .elegirModelo:
            almacen.asistente.modeloConversacion = almacen.modeloConversacionPreferido ?? ""
        case .nuevaConsulta:
            almacen.limpiarEstadoAutopiloto()
        }
    }
}

// MARK: - Comprobaciones puras del compositor

/// Por qué el compositor del Asistente no puede enviar. El botón y su
/// explicación leen este mismo valor: no hay dos reglas que se contradigan.
enum BloqueoEnvioAsistente: Equatable {
    case sinTexto
    case consultando
    case modoSeguro
    case inventarioSinLeer
    case sinModeloConversacion
    case modeloFueraDelInventario
    case limiteHerramientas

    /// Solo se explica lo que deja el botón muerto sin otra señal en pantalla:
    /// el texto vacío lo dice el marcador y «consultando» lo dice el resultado.
    var explicacion: String? {
        switch self {
        case .sinTexto, .consultando:
            return nil
        case .modoSeguro:
            return TextosZona02c.t("vista-asistente.bloqueo-modo-seguro")
        case .inventarioSinLeer:
            return TextosZona02c.t("vista-asistente.bloqueo-inventario-sin-leer")
        case .sinModeloConversacion:
            return TextosZona02c.t("vista-asistente.bloqueo-sin-modelo")
        case .modeloFueraDelInventario:
            return TextosZona02c.t("vista-asistente.bloqueo-modelo-fuera")
        case .limiteHerramientas:
            return TextosZona02c.t("vista-asistente.bloqueo-limite-herramientas")
        }
    }

    var accion: AccionBloqueoAsistente? {
        switch self {
        case .inventarioSinLeer: return .cargarInventario
        case .sinModeloConversacion: return .instalarModelo
        case .modeloFueraDelInventario: return .elegirModelo
        case .limiteHerramientas: return .nuevaConsulta
        case .sinTexto, .consultando, .modoSeguro: return nil
        }
    }
}

/// Acción que desbloquea el compositor; su rótulo es el de la interfaz.
enum AccionBloqueoAsistente: Equatable {
    case cargarInventario, instalarModelo, elegirModelo, nuevaConsulta

    var titulo: String {
        switch self {
        case .cargarInventario: return TextosZona02c.t("vista-asistente.accion-cargar-inventario")
        case .instalarModelo: return BotonInstalarLoQueFalta.titulo(instalando: false)
        case .elegirModelo: return TextosZona02c.t("vista-asistente.accion-elegir-modelo")
        case .nuevaConsulta: return TextosZona02c.t("vista-asistente.accion-nueva-consulta")
        }
    }
}

/// Regla única del envío. Ficha y Razonamiento funcionan sin modelo de
/// conversación (el backend no lo usa); Diagnóstico sí lo exige y su lista se
/// limita al inventario. Pura: se prueba sin abrir ventanas.
func bloqueoEnvioAsistente(
    modoSeguro: Bool = false, texto: String, tarea: TareaAsistencia, ocupado: Bool,
    inventarioLeido: Bool = true, modelosConversacion: [String], modelo: String, herramientasUsadas: Int
) -> BloqueoEnvioAsistente? {
    if modoSeguro { return .modoSeguro }
    if texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .sinTexto }
    if ocupado { return .consultando }
    guard tarea == .diagnosticar else { return nil }
    if modelosConversacion.isEmpty { return inventarioLeido ? .sinModeloConversacion : .inventarioSinLeer }
    if !modelosConversacion.contains(modelo) { return .modeloFueraDelInventario }
    if herramientasUsadas >= 4 { return .limiteHerramientas }
    return nil
}

/// Campo de texto de Brida que crece hasta 4 líneas. Retorno envía;
/// ⇧Retorno o ⌥Retorno añaden una línea. Es un campo de AppKit: publica cada cambio,
/// incluido el que llega por accesibilidad, antes de que el compositor decida
/// si puede enviar.
struct CampoMultilineaBrida: View {
    let indicacion: String
    @Binding var texto: String
    /// Con un cuadro alrededor que ya dibuja borde y foco, el campo no pinta los suyos y dice aquí si tiene el foco.
    var focoDelCuadro: Binding<Bool>?
    var maximoLineas: Int
    /// Al aparecer toma el foco, salvo que otro control ya lo tenga.
    var tomaElFoco: Bool
    /// Flechas arriba y abajo en un menú de sugerencias abierto (las usa el chat).
    var alMoverSugerencia: ((Int) -> Bool)?
    /// Retorno con sugerencias abiertas: elige la resaltada en vez de enviar.
    var alConfirmarSugerencia: (() -> Bool)?
    /// ⌘V con algo que no es un texto que quepa: devuelve true si se ha hecho cargo.
    var alPegar: (() -> Bool)?
    var alEnviar: () -> Void
    @State private var puente = PuenteCampoNativoBrida()
    @State private var enfocado = false
    @State private var focoSolicitado = false

    init(_ indicacion: String, texto: Binding<String>, focoDelCuadro: Binding<Bool>? = nil,
         maximoLineas: Int = 4, tomaElFoco: Bool = false,
         alMoverSugerencia: ((Int) -> Bool)? = nil, alConfirmarSugerencia: (() -> Bool)? = nil,
         alPegar: (() -> Bool)? = nil,
         alEnviar: @escaping () -> Void) {
        self.indicacion = indicacion
        _texto = texto
        self.focoDelCuadro = focoDelCuadro
        self.maximoLineas = maximoLineas
        self.tomaElFoco = tomaElFoco
        self.alMoverSugerencia = alMoverSugerencia
        self.alConfirmarSugerencia = alConfirmarSugerencia
        self.alPegar = alPegar
        self.alEnviar = alEnviar
    }

    var body: some View {
        CampoTextoMultilineaNativoBrida(
            texto: $texto,
            indicacion: indicacion,
            puente: puente,
            maximoLineas: maximoLineas,
            focoPedido: focoSolicitado,
            alCambiarFoco: { activo in
                enfocado = activo
                focoDelCuadro?.wrappedValue = activo
                if !activo { focoSolicitado = false }
            },
            alEnviar: {
                // La consulta es la que el campo muestra, no una copia atrasada.
                if let actual = puente.valorActual(), actual != texto { texto = actual }
                alEnviar()
            },
            alMoverSugerencia: alMoverSugerencia,
            alConfirmarSugerencia: alConfirmarSugerencia,
            alPegar: alPegar
        )
        // Mide siempre lo que su texto: si no, con la letra grande y poco sitio se cortaba la línea que se escribe.
        .fixedSize(horizontal: false, vertical: true)
        .menuEdicionBrida { focoSolicitado = true }
        // Quien lleva el cuadro también puede pedirle el foco, como al citar o al cerrar la búsqueda.
        .onChange(of: focoDelCuadro?.wrappedValue) { _, pedido in
            if pedido == true, !enfocado { focoSolicitado = true }
        }
        .onAppear {
            guard tomaElFoco else { return }
            // Un instante después: lo que había en su sitio, como un terminal, aún tiene el teclado.
            Task {
                guard let ventana = puente.campo?.window, ventana.isKeyWindow, ventana.firstResponder === ventana else { return }
                focoSolicitado = true
            }
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .padding(.vertical, Estilo.espacioControl)
        .frame(minHeight: Estilo.altoCompositorMinimo, alignment: .topLeading)
        .background(focoDelCuadro == nil ? Estilo.relleno : Color.clear, in: Estilo.forma(.control))
        .overlay {
            if focoDelCuadro == nil {
                Estilo.forma(.control).strokeBorder(enfocado ? Estilo.acento : Estilo.linea,
                                         lineWidth: enfocado ? Estilo.grosorFoco : Estilo.grosorLinea)
            }
        }
    }
}

/// Las pestañas del Asistente: primero se conversa. Lo que se analiza de un modelo comparte una.
enum PestanaAsistente: Hashable, CaseIterable {
    case chat, documentos, comparar, analisis

    var titulo: String {
        switch self {
        case .chat: ModoVistaAsistente.vision.titulo
        case .documentos: ModoVistaAsistente.documentos.titulo
        case .comparar: ModoVistaAsistente.comparar.titulo
        case .analisis: TextosZona02c.t("vista-asistente.titulo-analisis")
        }
    }

    func modoInicial(tarea: TareaAsistencia) -> ModoVistaAsistente {
        switch self {
        case .chat: .vision
        case .documentos: .documentos
        case .comparar: .comparar
        case .analisis: ModoVistaAsistente(tarea: tarea) ?? .ficha
        }
    }
}

/// Cada vista del Asistente. Los valores son los de los enlaces, el menú y las herramientas; el chat
/// conserva el suyo, `vision`.
enum ModoVistaAsistente: String, Hashable, CaseIterable {
    case ficha, razonamiento, diagnostico, vision, documentos, comparar

    var pestana: PestanaAsistente {
        switch self {
        case .vision: .chat
        case .documentos: .documentos
        case .comparar: .comparar
        case .ficha, .razonamiento, .diagnostico: .analisis
        }
    }

    nonisolated var titulo: String {
        switch self {
        case .ficha: TextosZona02c.t("vista-asistente.titulo-ficha")
        case .razonamiento: TextosZona02c.t("vista-asistente.titulo-razonamiento")
        case .diagnostico: TextosZona02c.t("vista-asistente.titulo-diagnostico")
        case .vision: TextosZona02c.t("vista-asistente.titulo-vision")
        case .documentos: TextosZona02c.t("vista-asistente.titulo-documentos")
        case .comparar: TextosZona02c.t("vista-asistente.titulo-comparar")
        }
    }

    var tarea: TareaAsistencia? {
        switch self {
        case .ficha: .muestreoFicha
        case .razonamiento: .mapaRazonamiento
        case .diagnostico: .diagnosticar
        case .vision, .documentos, .comparar: nil
        }
    }

    init?(tarea: TareaAsistencia) {
        switch tarea {
        case .muestreoFicha: self = .ficha
        case .mapaRazonamiento: self = .razonamiento
        case .diagnosticar: self = .diagnostico
        }
    }
}
