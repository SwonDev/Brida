//
//  VistaEstudio.swift — sección Estudio
//
//  Zona fija con las cinco modalidades; debajo, un único scroll. Solo Imagen
//  tiene motor instalado: las demás explican qué falta, sin controles que
//  no hagan nada. Abrir la sección lee el inventario una vez y la galería
//  local; no carga modelos ni arranca motores.
//

import GestorModelosCore
import SwiftUI

/// Los almacenes de las ocho modalidades. Una ventana montada aparte trae los suyos por el entorno; la app usa los
/// compartidos.
struct AlmacenesEstudio: Sendable {
    let estudio: AlmacenEstudio
    let texto: AlmacenTextoEstudio
    let voz: AlmacenEstudioVoz
    let tresD: AlmacenEstudio3D
}

extension EnvironmentValues {
    @Entry var almacenesEstudio: AlmacenesEstudio?
}

/// El Estudio como sección de la ventana.
struct SeccionEstudio: View {
    @Environment(\.almacenesEstudio) private var propios

    var body: some View {
        if let propios {
            VistaEstudio(almacen: propios.estudio, texto: propios.texto, voz: propios.voz, tresD: propios.tresD)
        } else {
            VistaEstudio()
        }
    }
}

struct VistaEstudio: View {
    @State private var almacen: AlmacenEstudio
    @State private var almacenVoz: AlmacenEstudioVoz
    @State private var almacen3D: AlmacenEstudio3D
    @State private var almacenTexto: AlmacenTextoEstudio
    @State private var autoaprovision = AlmacenAutoaprovision.compartido
    @State private var ventana = UUID().uuidString
    @State private var almacenComfy = AlmacenInspectorComfyUI()
    @State private var gestion: AlmacenGestion?
    @State private var mostrandoInspectorComfy = false
    @State private var mostrandoCola = false
    @FocusState private var focoCola: Bool
    @FocusState private var focoMas: Bool
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(\.reducirMovimientoBrida) private var reducir
    /// Sin resultado que enseñar, el cuadro está en el lienzo y no en la franja. Empieza donde estaba la última vez: hasta
    /// que el lienzo se monta no se sabe, y suponiendo la franja se construía abajo para tirarla y rehacerla en el centro.
    @State private var cuadroEnElCentro: Bool
    /// Lo último que ha dicho el lienzo, y si ya está puesto: antes de estarlo, su silencio no significa nada.
    @State private var lienzo = LoQueDiceElLienzo()
    private static var ultimoSitio: [ModalidadEstudio: Bool] = [:]

    /// No lo observa nadie.
    private final class LoQueDiceElLienzo {
        var enElCentro = false
        var puesto = false
    }
    @State private var mandosAbiertos = false
    /// La pestaña que alguien pidió al abrir la sección: manda sobre la de la última vez.
    @State private var pestanaPedida: ModalidadEstudio?
    /// El resumen queda bajo el pliegue: llega en el fotograma siguiente al primero.

    init(almacen: AlmacenEstudio = .compartido, texto: AlmacenTextoEstudio = .compartido,
         voz: AlmacenEstudioVoz = .compartido, tresD: AlmacenEstudio3D = .compartido) {
        _almacen = State(initialValue: almacen)
        _almacenTexto = State(initialValue: texto)
        _almacenVoz = State(initialValue: voz)
        _almacen3D = State(initialValue: tresD)
        _cuadroEnElCentro = State(initialValue: Self.ultimoSitio[almacen.modalidad] ?? (almacen.trabajo == nil))
    }

    private func colocarCuadro() {
        guard lienzo.puesto || lienzo.enElCentro else { return }
        if cuadroEnElCentro != lienzo.enElCentro { cuadroEnElCentro = lienzo.enElCentro }
        Self.ultimoSitio[almacen.modalidad] = lienzo.enElCentro
    }

    var body: some View {
        estudio
            // Lo que manda aquí es el resultado: los controles de alrededor pesan menos.
            .bordesSuaves()
            .escapeBrida { cancelarLoQueSeVe() }
    }

    /// Escape para lo que está en marcha en la modalidad visible: la generación actual.
    private func cancelarLoQueSeVe() -> Bool {
        switch almacen.modalidad {
        case .voz:
            guard almacenVoz.enviando || almacenVoz.trabajo.map({ !$0.terminado && $0.estado != "cancelando" }) == true else { return false }
            Task { await almacenVoz.cancelar() }
            return true
        case .tresD:
            guard almacen3D.enviando || almacen3D.trabajo.map({ !$0.terminado && $0.estado != "cancelando" }) == true else { return false }
            Task { await almacen3D.cancelar() }
            return true
        case .texto:
            guard almacenTexto.generando else { return false }
            if !almacenTexto.parando { almacenTexto.parar() }
            return true
        default:
            // Un trabajo de otra modalidad sigue en segundo plano: no se cancela desde esta pestaña.
            guard almacen.modalidadEnMarcha == almacen.modalidad else { return false }
            if almacen.trabajo?.estado == .cancelando { return true }
            Task { await almacen.cancelar() }
            return true
        }
    }

    private var estudio: some View {
        ContenedorSeccion {
            // Dos filas como mucho: lo que no es el resultado le quita sitio. Si todo cabe en una, van juntos.
            VariantesPorAncho("estudio.cabecera|\(claveCabecera)", total: 4, mismasPiezas: true) { variante in
                if variante < 3 {
                    let colocacion = variante == 0 ? AnyLayout(HStackLayout(spacing: Estilo.espacioGrupo))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: Estilo.espacioControl))
                    colocacion {
                        pestanas(conIconos: variante < 2)
                        segundaFila
                    }
                } else {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        ScrollView(.horizontal) { pestanas }.barrasBrida()
                        segundaFila
                    }
                }
            }
        } contenido: {
            PorPiezas(espacio: Estilo.espacioGrupo, alAcabar: {
                lienzo.puesto = true
                colocarCuadro()
            }) {
                if mostrandoInspectorComfy {
                    VistaInspectorComfyUI(
                        almacen: almacenComfy,
                        inventario: { AlmacenInspectorComfyUI.entradasInventario(app: app, estudio: almacen) }
                    )
                } else {
                    OfertaMotorEstudio(modalidad: almacen.modalidad, recursos: almacen.recursos) {
                        Task { await almacen.cargar(forzar: true) }
                    }
                    if let creacion = AvisoHacerSitio.Creacion(almacen.modalidad, estudio: almacen.trabajo,
                                                               voz: almacenVoz.trabajo, tresD: almacen3D.trabajo) {
                        AvisoHacerSitio(cliente: almacen.cliente, creacion: creacion).id(creacion.jobId)
                    }
                    Group {
                        if almacen.modalidad == .tresD {
                            Estudio3D(almacen: almacen3D, textos: almacenTexto)
                        } else if almacen.modalidad == .voz {
                            EstudioVoz(almacen: almacenVoz, estudio: almacen)
                        } else if almacen.modalidad == .musica {
                            EstudioMusica(almacen: almacen)
                        } else if almacen.modalidad == .audio {
                            EstudioAudio(almacen: almacen)
                        } else if almacen.modalidad == .texto {
                            EstudioTexto(almacen: almacenTexto)
                        } else if almacen.modalidad == .sfx {
                            EstudioSFX(almacen: almacen)
                        } else if almacen.modalidad == .video {
                            EstudioVideo(almacen: almacen)
                        } else {
                            EstudioImagen(almacen: almacen)
                        }
                    }
                    // Cada pestaña de modalidad tiene su propia fase al capturar.
                    .estadoS76(MatrizEstados.celda("estudio-\(almacen.modalidad.rawValue)")
                               ?? MatrizEstados.pestanasEstudio[0])
                    .environment(\.cuadroInicial, cuadroInicial)
                    .environment(\.mandosGuardados, cuadroEnElCentro && !mandosALaVista)
                    .environment(\.entradaEnElCentro, cuadroEnElCentro)
                    .id(almacen.modalidad)
                    .transition(.opacity)
                    ResumenMotoresEstudio(recursos: almacen.recursos)
                }
            }
        }
        // La pestaña «Texto» depende de los modelos de conversación, que los sabe el Inventario.
        .task { await app.cargarSiHaceFalta(.inventario) }
        .onPreferenceChange(ClaveCuadroInicial.self) {
            lienzo.enElCentro = $0
            colocarCuadro()
        }
        .anotaPestana(almacen.modalidad.rawValue, de: "estudio", en: secciones)
        .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "estudio" else { return }
            if let valor = pedido.pestana, let modalidad = ModalidadEstudio(rawValue: valor) {
                pestanaPedida = modalidad
                mostrandoInspectorComfy = false
                almacen.modalidad = modalidad
            }
            secciones.consumirControl(pedido.id)
        }
        .onChange(of: almacen.recetaDeFlujo, initial: true) { _, pedida in
            guard let pedida else { return }
            almacen.recetaDeFlujo = nil
            mostrandoInspectorComfy = true
            almacenComfy.zona = .oficiales
            Task { await AlmacenFlujosComfyUI.compartido.abrir(pedida) }
        }
        .environment(\.pieDesvanecido, true)
        // La acción principal sigue a la vista a 900 y a 1440 sin desplazar nada.
        .pieFijo {
            if !mostrandoInspectorComfy, !cuadroEnElCentro {
                VStack(spacing: 0) {
                    if let salida = SalidaPorGuardar(almacen.modalidad, estudio: almacen, voz: almacenVoz, tresD: almacen3D) {
                        pieGuardar(salida)
                    }
                    franja
                }
            }
        }
        .gestionModelos(gestion)
        .cabeceraBrida(subtitulo: TextosZona02c.t("estudio.subtitulo"),
                       lectura: autoaprovision.lectura, lecturaCompacta: autoaprovision.lecturaCompacta,
                       iconoLectura: autoaprovision.iconoLectura, enLinea: true)
        .onChange(of: almacen.modalidad) { _, _ in avisarRevision(.pestana) }
        // Qué motores quitó la persona lo dice el catálogo: sin él no se podría ofrecer volver a instalarlos.
        .task { if app.motoresCatalogo.valor == nil { await app.cargarCatalogoMotores() } }
        .task {
            avisarRevision(.abrirEstudio)
            // Leer y reconciliar la persistencia antes de mostrar acciones del Estudio.
            // Lo que quedó esperando no sale solo al abrir: la cola sigue en pausa hasta que la persona la reanude.
            almacen.cargarColaEstudio()
            // Lo que quedó a medias vuelve antes de que nadie escriba nada.
            almacen.prepararRecuperacion(pedida: pestanaPedida)
            recuperarTextosSueltos()
            Task { await almacen.retomarColaEstudio() }
            if gestion == nil {
                let almacenGestion = AlmacenGestion.para(app)
                gestion = almacenGestion
                Task { await LecturaAlEntrar.leer(almacenGestion) { await almacenGestion.cargarInventario() } }
            }
            sincronizarPreferenciaGeneracion()
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.valor("estudio") {
                if escenario.hasPrefix("comfyui-") {
                    mostrandoInspectorComfy = true
                    almacenComfy.prepararCaptura(escenario)
                } else {
                    #if DEBUG
                    if escenario.hasPrefix("texto") { almacenTexto.prepararCaptura(escenario) }
                    #endif
                    await almacen.prepararCaptura(escenario)
                }
            } else {
                #if DEBUG
                if !SemillaCapturaBorradores.aplicar(en: almacen) {
                    await almacen.cargar()
                }
                #else
                await almacen.cargar()
                #endif
            }
#else
            await almacen.cargar()
#endif
            // Se ha cerrado mientras cargaba: nadie pararía el seguimiento.
            guard !Task.isCancelled else { return }
            almacen.alAparecer()
MedicionArranque.registrar("datos-listos", seccion: "estudio", origen: "disco")
        }
        .alActualizarBrida("estudio") {
            #if DEBUG && !BRIDA_SIN_CAPTURAS
            guard !SemillaCapturaBorradores.habilitada else { return }
            #endif
            Task { await almacen.cargar(forzar: true) }
        }
        .onChange(of: almacenTexto.prompt) { _, texto in almacen.borradores.programar(.estudioTexto, texto: texto) }
        .onChange(of: almacenVoz.prompt) { _, texto in almacen.borradores.programar(.estudioVoz, texto: texto) }
        .onChange(of: almacen3D.piezas.texto) { _, texto in almacen.borradores.programar(.estudioPiezas, texto: texto) }
        .onChange(of: preferencias.guardarSiempreGeneraciones) { _, _ in
            sincronizarPreferenciaGeneracion()
        }
        .presencia(en: almacen.presencia, alIrse: { almacen.detenerObservador() })
        .hojaBrida(isPresented: $almacen.mostrandoGestionEstilos, titulo: TextosZona02d.t("estudio.estilos-del-estudio")) {
            HojaGestionEstilosEstudio(
                estilos: almacen.estilos,
                modalidadSeleccionada: almacen.modalidad
            ) { estilo in
                switch estilo.modalidad {
                case .imagen, .video, .musica, .sfx, .audio:
                    almacen.modalidad = estilo.modalidad
                    almacen.aplicarEstilo(estilo.id, para: estilo.modalidad)
                case .texto:
                    almacen.modalidad = .texto
                case .voz:
                    almacen.modalidad = .voz
                    almacenVoz.aplicarEstilo(estilo.id, estilos: almacen.estilos)
                case .tresD:
                    almacen.modalidad = .tresD
                    almacen3D.aplicarEstilo(estilo.id, estilos: almacen.estilos)
                }
            }
        }
        .hojaBrida(isPresented: $almacen.mostrandoHistorialEstudio, titulo: TextosZona02d.t("estudio.historial-del-estudio")) {
            HojaHistorialEstudio(estilos: almacen.estilos) { entrada in
                almacen.recuperarDelHistorial(entrada, voz: almacenVoz, tresD: almacen3D)
            }
        }
        .hojaBrida(isPresented: $almacen.mostrandoGlosarioPrompt, titulo: TextosZona02d.t("estudio.glosario-de-prompt"), anchoMaximo: 860) {
            HojaGlosarioPrompt(glosario: almacen.glosarioPrompt)
        }
        .hojaBrida(isPresented: $mostrandoCola, titulo: TextosZona02d.t("estudio.cola-del-estudio"), anchoMaximo: 640, pieFijo: true) {
            VistaColaEstudio(almacen: almacen) {
                mostrandoCola = false
            }
        }
        .onChange(of: mostrandoCola) { _, abierta in
            guard !abierta else { return }
            if hayCola { focoCola = true } else { focoMas = true }
        }
    }

    private var mandosHacenFalta: Bool { MandosEstudio.hacenFalta(almacen.modalidad, estudio: almacen, texto: almacenTexto) }
    private var mandosALaVista: Bool { mandosAbiertos || mandosHacenFalta }

    private var cuadroInicial: CuadroInicialEstudio {
        let escrito = switch almacen.modalidad {
        case .texto: almacenTexto.prompt
        case .voz: almacenVoz.prompt
        case .tresD: almacen3D.piezas.texto
        default: almacen.prompt
        }
        return CuadroInicialEstudio(franja: { AnyView(franja) }, texto: escrito, mandosALaVista: mandosALaVista,
                                    alternarMandos: mandosHacenFalta ? nil : { mandosAbiertos.toggle() })
    }

    private func pieGuardar(_ salida: SalidaPorGuardar) -> some View {
        let gestion = switch almacen.modalidad {
        case .voz: (id: almacenVoz.gestionEfimeraId, error: almacenVoz.errorGestionEfimera)
        case .tresD: (id: almacen3D.gestionEfimeraId, error: almacen3D.errorGestionEfimera)
        default: (id: almacen.gestionEfimeraId, error: almacen.errorGestionEfimera)
        }
        return PieGuardarEstudio(salida: salida, ocupado: gestion.id == salida.jobId, error: gestion.error) { accion, confirmacion in
            switch almacen.modalidad {
            case .voz: await almacenVoz.gestionarEfimera(accion, confirmacion: confirmacion)
            case .tresD: await almacen3D.gestionarEfimera(accion, confirmacion: confirmacion)
            default: await almacen.gestionarEfimera(accion, confirmacion: confirmacion)
            }
        }
        .id(salida.jobId)
    }

    /// Lo que se pide y el botón de crear, en la modalidad elegida.
    @ViewBuilder
    private var franja: some View {
        switch almacen.modalidad {
        case .imagen: BarraAccionEstudio(almacen: almacen)
        case .video: BarraAccionVideo(almacen: almacen)
        case .voz: BarraAccionVoz(almacen: almacenVoz)
        case .musica: BarraAccionMusica(almacen: almacen)
        case .sfx: BarraAccionSFX(almacen: almacen)
        case .audio: BarraAccionAudio(almacen: almacen)
        case .texto: BarraAccionTexto(almacen: almacenTexto)
        case .tresD where almacen3D.modo == .piezas: BarraAccionPiezas(almacen: almacen3D, textos: almacenTexto)
        case .tresD: BarraAccion3D(almacen: almacen3D)
        }
    }

    private var segundaFila: some View {
        VariantesPorAncho("estudio.segunda|\(claveCabecera)", total: 2) { variante in
            if variante == 0 {
                HStack(spacing: Estilo.espacioGrupo) {
                    selectorModo.fixedSize()
                    Spacer(minLength: Estilo.espacioControl)
                    acciones
                }
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ScrollView(.horizontal) { selectorModo }.barrasBrida()
                    acciones
                }
            }
        }
    }

    /// Lo que cambia lo que ocupan las dos filas de la cabecera.
    private var claveCabecera: String {
        "\(almacen.modalidad)|\(mostrandoInspectorComfy)|\(hayCola ? enCola : -1)|\(almacen.modosDisponibles.count)"
            + "|\(almacen.modosMusicaDisponibles.count)|\(almacen.modosVideoDisponibles.count)|\(almacen.modosAudioDisponibles.count)"
    }

    /// Lo que no tiene nada que enseñar no ocupa sitio: espera en «Más».
    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            if hayCola { botonCola }
            // Con los flujos abiertos, el mismo botón vuelve al formulario.
            if mostrandoInspectorComfy { botonInspectorComfy }
            MenuAccionesBrida(TextosZona02c.t("estudio.mas"), acciones: accionesGuardadas, alinearMenuDerecha: true)
                // Al cerrar la cola, el foco vuelve a donde se abrió.
                .focused($focoMas)
                .accessibilityIdentifier("estudio.mas")
        }
        .fixedSize()
    }

    private var accionesGuardadas: [AccionMenuBrida] {
        var acciones: [AccionMenuBrida] = []
        if !hayCola {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("comun.cola"), identificador: "b4.estudio.cola.abrir") { mostrandoCola = true })
        }
        if !mostrandoInspectorComfy {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("estudio.comfyui"), identificador: "estudio-inspector-comfyui-boton") {
                mostrandoInspectorComfy = true
            })
        }
        if !mostrandoInspectorComfy, almacen.modalidad.modalidadGlosarioPrompt != nil {
            acciones.append(AccionMenuBrida(titulo: TextosZona02a.t("glosario.menu"), identificador: "estudio.glosario.menu") {
                almacen.mostrandoGlosarioPrompt = true
            })
        }
        return acciones
    }

    /// Los que esperan, los que se están haciendo y los que piden revisar un archivo.
    private var porTerminar: Int { almacen.colaEstudio.elementos.count { !$0.estado.esTerminal } }
    /// Lo que falló o se aplazó sigue ahí hasta que se quita: también hay que verlo.
    private var sinHacer: Int { almacen.colaEstudio.elementos.count { [.fallido, .aplazado].contains($0.estado) } }
    /// Lo que se creó y dejó paso a otra creación sin guardarse. Lo que está en el lienzo ya lo ofrece el pie.
    private var sinGuardar: Int {
        almacen.colaEstudio.elementos.count {
            guard $0.estado == .completado, let t = almacen.resultadosColaEstudio[$0.id] else { return false }
            return t.efimero && !t.guardada && !t.descartada && !t.salidas.isEmpty && t.jobId != almacen.trabajo?.jobId
        }
    }
    private var enCola: Int { porTerminar + sinHacer + sinGuardar }
    private var cuentaCola: String {
        [sinHacer > 0 ? TextosZona02d.t("estudio.cola.sin-terminar", "\(porTerminar + sinHacer)")
            : porTerminar > 0 || sinGuardar == 0
            ? TextosZona02d.cantidad(porTerminar, uno: "estudio.cola.pendiente-uno", varios: "estudio.cola.pendiente-otros") : nil,
         sinGuardar > 0 ? TextosZona02d.t("estudio.cola.sin-guardar", "\(sinGuardar)") : nil]
            .compactMap(\.self).joined(separator: ", ")
    }
    private var hayCola: Bool {
        enCola > 0 || almacen.avisoCargaColaEstudio != nil || almacen.errorColaEstudio?.isEmpty == false
    }

    /// De qué se parte y qué se obtiene, en la modalidad elegida. Con un solo modo no hay nada que elegir.
    private var selectorModo: some View {
        modosDeLaModalidad.environment(\.selectorSecundario, true)
    }

    @ViewBuilder
    private var modosDeLaModalidad: some View {
        if !mostrandoInspectorComfy {
            switch almacen.modalidad {
            case .imagen where almacen.modosDisponibles.count > 1:
                modos(almacen.modosDisponibles, elegido: almacen.modoImagen,
                      etiqueta: TextosZona02d.t("estudio.modo-de-generacion-de-imagen"), ayuda: TextosZona02d.t("estudio.modos-que-declaran-las-plantillas-instaladas"),
                      elegir: almacen.elegirModo)
            case .musica where almacen.modosMusicaDisponibles.count > 1:
                modos(almacen.modosMusicaDisponibles, elegido: almacen.modoMusica,
                      etiqueta: TextosZona02d.t("estudio.modo-de-generacion-de-musica"), ayuda: TextosZona02d.t("estudio.modos-que-publican-las-plantillas-de"),
                      elegir: almacen.elegirModoMusica)
            case .video where almacen.modosVideoDisponibles.count > 1:
                modos(almacen.modosVideoDisponibles, elegido: almacen.modoVideo,
                      etiqueta: TextosZona02d.t("estudio.modo-de-generacion-de-video"), ayuda: TextosZona02d.t("estudio.modos-que-publican-las-plantillas-de-2"),
                      elegir: almacen.elegirModoVideo)
            case .audio where almacen.modosAudioDisponibles.count > 1:
                modos(almacen.modosAudioDisponibles, elegido: almacen.modoAudio,
                      etiqueta: TextosZona02d.t("estudio.modo-de-generacion-de-audio"), ayuda: TextosZona02d.t("estudio.modos-audio-ayuda"),
                      elegir: almacen.elegirModoAudio)
            case .voz: SelectorModosVoz(almacen: almacenVoz)
            case .tresD:
                SelectorBrida(opciones: Modo3D.allCases.map { ($0, TextosPiezas.modo($0)) }, seleccion: $almacen3D.modo,
                              etiquetaAccesible: TextosZona02c.t("piezas.modo"))
                    .disabled(almacen3D.trabajo?.terminado == false)
            default: EmptyView()
            }
        }
    }

    private func modos(_ disponibles: [ModoGeneracion], elegido: ModoGeneracion, etiqueta: String, ayuda: String,
                       elegir: @escaping (ModoGeneracion) -> Void) -> some View {
        SelectorBrida(opciones: disponibles.map { ($0, Self.tituloModo($0)) },
                      seleccion: Binding(get: { elegido }, set: elegir),
                      etiquetaAccesible: etiqueta)
            .tooltipBrida(ayuda)
    }

    private var pestanas: some View { pestanas(conIconos: true) }

    private func pestanas(conIconos: Bool) -> some View {
        PestanasModalidadEstudio(
            seleccion: Binding(
                get: { almacen.modalidad },
                set: { nueva in
                    mostrandoInspectorComfy = false
                    almacen.modalidad = nueva
                }
            ),
            recursos: almacen.recursos,
            desactivarSeleccionVisual: mostrandoInspectorComfy,
            conIconos: conIconos
        )
    }

    private var botonCola: some View {
        Button { mostrandoCola = true } label: {
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02d.t("comun.cola"))
                Text("\(enCola)")
                    .monospacedDigit()
                    .accessibilityLabel(cuentaCola)
            }
            .font(Estilo.fuente(.boton))
            .foregroundStyle(!almacen.colaEstudio.activos.isEmpty ? Estilo.estadoTrabajando : sinHacer > 0 ? Estilo.estadoError : Estilo.textoEnfasis)
            .padding(.horizontal, Estilo.espacioGrupo)
            .frame(minHeight: Estilo.altoControl)
            .background(Estilo.superficieSecundaria, in: Estilo.forma(.control))
            .modifier(BordeBotonEstudio())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .focused($focoCola)
        .accessibilityIdentifier("b4.estudio.cola.abrir")
        .accessibilityValue(almacen.colaEstudio.activos.isEmpty ? TextosZona02d.t("estudio.sin-trabajos-activos") : TextosZona02d.t("estudio.hay-trabajos-activos"))
        .accessibilityHint(TextosZona02d.t("estudio.abre-los-trabajos-de-imagen-video"))
    }

    private var botonInspectorComfy: some View {
        Button {
            MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducir)) {
                mostrandoInspectorComfy.toggle()
            }
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.usarReceta)
                Text(TextosZona02d.t("estudio.comfyui")).font(Estilo.fuente(.boton)).lineLimit(1)
            }
            .tooltipBrida(TextosZona02d.t("estudio.comfyui-ayuda"))
            .foregroundStyle(mostrandoInspectorComfy ? Estilo.textoElegido() : Estilo.textoEnfasis)
            .padding(.horizontal, Estilo.espacioGrupo)
            .frame(minHeight: Estilo.altoControl)
            .fondoElegido(mostrandoInspectorComfy)
            .modifier(BordeBotonEstudio())
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02d.t("estudio.comfyui-ayuda"))
        .accessibilityAddTraits(mostrandoInspectorComfy ? [.isSelected] : [])
        .accessibilityIdentifier("estudio-inspector-comfyui-boton")
    }

    private func avisarRevision(_ motivo: MotivoAutoaprovision) {
        autoaprovision.emitir(motivo, ventana: ventana, trabajoPropio: AlmacenAutoaprovision.estudioTrabajando)
    }

    /// Lo escrito en Texto, Voz y las piezas de 3D, que no pasan por la cola.
    private func recuperarTextosSueltos() {
        let borradores = almacen.borradores
        borradores.preparar()
        if let texto = borradores.reanudar(.estudioTexto, conservando: almacenTexto.prompt) { almacenTexto.prompt = texto }
        if let texto = borradores.reanudar(.estudioVoz, conservando: almacenVoz.prompt) { almacenVoz.prompt = texto }
        if let texto = borradores.reanudar(.estudioPiezas, conservando: almacen3D.piezas.texto) { almacen3D.piezas.texto = texto }
    }

    private func sincronizarPreferenciaGeneracion() {
        let guardar = preferencias.guardarSiempreGeneraciones
        almacen.guardarSiempreAutomaticamente = guardar
        almacenVoz.guardarSiempreAutomaticamente = guardar
        almacen3D.guardarSiempreAutomaticamente = guardar
    }

    /// Una fila por motor: instalado con su versión, o el motivo por el que
    /// falta. `detalle` conserva el texto completo (VoiceOver, copiar y
    /// pruebas); `compacto` es la etiqueta breve que se pinta en pantalla.
    struct FilaResumenMotor: Equatable, Sendable {
        let nombre: String
        let detalle: String
        let compacto: String
        let instalado: Bool
    }

    static func filasMotores(_ recursos: RespuestaRecursosGenerar?) -> [FilaResumenMotor] {
        guard let motores = recursos?.motores, !motores.isEmpty else { return [] }
        return motores.sorted { $0.key < $1.key }.map { id, motor in
            let nombre = NombreMotorEstudio.visible(id)
            if motor.instalado {
                return FilaResumenMotor(nombre: nombre,
                                        detalle: TextosZona02d.t("estudio.instalado"),
                                        compacto: TextosZona02d.t("estudio.instalado"),
                                        instalado: true)
            }
            let modalidades = Set((recursos?.plantillas ?? [])
                .filter { $0.motor == id }
                .map { NombreTipoEstudio.visible($0.tipo) })
                .sorted()
            if modalidades.isEmpty {
                return FilaResumenMotor(
                    nombre: nombre,
                    detalle: TextosZona02d.t("estudio.no-instalado-no-hay-una-plantilla"),
                    compacto: TextosZona02d.t("estudio.falta"),
                    instalado: false)
            }
            let uso = modalidades.joined(separator: ", ")
            return FilaResumenMotor(
                nombre: nombre,
                detalle: TextosZona02d.t("estudio.no-instalado-requerido-por-falta-el", "\(uso)"),
                compacto: TextosZona02d.t("estudio.falta-2", "\(uso)"),
                instalado: false)
        }
    }

    /// Texto de una línea: se conserva para VoiceOver, copiar y pruebas.
    static func resumenMotores(_ recursos: RespuestaRecursosGenerar?) -> String? {
        let lineas = filasMotores(recursos).map { TextosZona02d.t("comun.dos-partes", "\($0.nombre)", "\($0.detalle)") }
        return lineas.isEmpty ? nil : lineas.joined(separator: " · ")
    }

    /// Rótulos de producto para los modos de `generar`.
    static func tituloModo(_ modo: ModoGeneracion) -> String {
        switch modo {
        case .txt2img: TextosZona02d.t("estudio.texto-a-imagen")
        case .img2img: TextosZona02d.t("estudio.imagen-a-imagen")
        case .inpaint: TextosZona02d.t("estudio.relleno")
        case .upscale: TextosZona02d.t("estudio.ampliar")
        case .txt2vid: TextosZona02d.t("estudio.texto-a-video")
        case .img2vid: TextosZona02d.t("estudio.imagen-a-video")
        case .flf2vid: TextosZona02d.t("estudio.primer-y-ultimo-fotograma")
        case .txt2music: TextosZona02d.t("estudio.texto-a-musica")
        case .cover: TextosZona02d.t("estudio.version-cover")
        case .acompanamiento: TextosZona02d.t("estudio.acompanamiento.modo")
        case .txt2audio: TextosZona02d.t("estudio.texto-a-audio")
        case .audio2audio: TextosZona02d.t("estudio.transformar-audio")
        default: modo.rawValue
        }
    }
}

/// Nombres visibles de los motores (sin identificadores internos). Delega en la tabla única.
enum NombreMotorEstudio {
    static func visible(_ id: String) -> String {
        switch id.lowercased() {
        case "idol-sdk": TextosZona02d.t("estudio.motor-generacion-3d")
        case "seed-vc": TextosZona02d.t("estudio.motor-conversion-voz")
        case "mlx-audio": TextosZona02d.t("estudio.motor-generacion-audio")
        case "mflux": TextosZona02d.t("estudio.motor-imagen-acelerada")
        default: NombreModelo.motorPresentable(id) ?? TextosZona02d.t("estudio.motor-local")
        }
    }
}

enum NombreTipoEstudio {
    static func visible(_ tipo: TipoGeneracion) -> String {
        switch tipo {
        case .imagen: TextosZona02d.t("comun.imagen")
        case .video: TextosZona02d.t("comun.video")
        case .voz, .audioVoz: TextosZona02d.t("comun.voz")
        case .musica: TextosZona02d.t("comun.musica")
        case .audio: ModalidadEstudio.audio.titulo
        case .sfx: TextosZona02d.t("comun.sfx")
        case .tresD: TextosZona02d.t("comun.3d")
        case .desconocido: TextosZona02d.t("estudio.otra-modalidad")
        }
    }
}

/// Borde de los botones de cabecera que dibujan su propio fondo.
private struct BordeBotonEstudio: ViewModifier {
    @Environment(\.bordesSuaves) private var suaves
    @State private var encima = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if encima || !CaraControl.sinBorde(Estilo.ficha.panel) {
                    Estilo.forma(.control).strokeBorder(Estilo.bordeControl(suave: suaves, encima: encima), lineWidth: 1)
                }
            }
            .onHover { encima = $0 }
    }
}
