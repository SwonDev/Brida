//
//  ShellView.swift
//  GestorModelos
//
//  Armazón propio (DESIGN.md): fondo animado como hoja aislada, barra
//  superior con el wordmark, navegación numerada «[01] Inicio» ligada a
//  ⌘1–⌘9 y cabecera de sección arriba a la izquierda. Sin
//  NavigationSplitView ni barra de herramientas del sistema. En los estilos
//  de cristal la barra lateral flota separada del borde de la ventana.
//

import GestorModelosCore
import AppKit
import SwiftUI

struct ShellView: View {
    let estado: EstadoSecciones
    @Environment(IdiomaApp.self) private var idioma
    @Environment(AlmacenApp.self) private var almacen
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(PanelGlobal.self) private var panel
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(AlmacenFavoritos.self) private var favoritos
    @Environment(SuperposicionesBrida.self) private var superposiciones
    @Environment(\.openWindow) private var abrirVentana
    @State private var actualizando = false
    @State private var contrasteElevado = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    /// Progreso visible del plegado (1 desplegada, 0 plegada). Lo mueve un
    /// único muelle tanto con clic como con ⌘0, y de él salen a la vez el ancho
    /// de la barra y el fotograma del icono.
    @State private var progresoBarra: CGFloat
    /// Si la sección ya tiene el sitio que deja la barra plegada. Mientras algo se mueve siempre tiene el estrecho: así nunca
    /// es más ancha que su hueco y no se corta por la derecha.
    @State private var sitioEntero: Bool
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    /// Ancho real de la ventana. Ninguna sección puede exigir más que él.
    @State private var anchoVentana: CGFloat = 1280
    /// Copia programada: una sola espera hasta la hora fijada.
    @State private var copia = ProgramadorCopiaBrida.compartido

    private var barraPlegada: Bool { estado.columnas == .detailOnly }
    /// Sección que había antes, para que la nueva entre desde el lado de su fila en la barra lateral.
    @State private var seccionPrevia: Seccion
    private var haciaAbajo: Bool { Seccion.estaDebajo(estado.seccion, de: seccionPrevia) }

    private var disposicion: DisposicionBrida { .para(anchoVentana: anchoVentana) }
    private var tituloSeccion: String {
        guard estado.seccion.id == "estudio" else { return estado.seccion.titulo }
        return CatalogoAplicacion.texto("estudio.titulo", locale: idioma.locale)
    }
    /// Ancho de la barra lateral desplegada, con su regla.
    private var anchoBarra: CGFloat { PlegadoNavegador.ancho(disposicion) }
    /// Lo que se pinta: su cambio no se anima.
    private var estiloPintado: AspectoBrida { TemaActivo.compartido.pintado }
    /// La barra lateral es una pieza suelta, con su esquina y su hueco alrededor.
    private var barraFlotante: Bool { Estilo.ficha.panel == .cristal }

    init(estado: EstadoSecciones) {
        self.estado = estado
        _seccionPrevia = State(initialValue: estado.seccion)
        // Arranque y `--barra=plegada` sin transición.
        _progresoBarra = State(initialValue: estado.columnas == .detailOnly ? 0 : 1)
        _sitioEntero = State(initialValue: estado.columnas == .detailOnly)
    }

    var body: some View {
        let _ = SondaFluidez.evaluaVentana()
        @Bindable var almacenEditable = almacen
        // Se lee aquí y no dentro del marco: el de la sección que sale también lo observaría y, antes de irse, montaría
        // la nueva en su sitio. Cada cambio construía dos veces la sección y repetía todas sus consultas.
        let seccion = estado.seccion
        ZStack {
            AbridorVentanasFicha()
            RespaldoVentana { FondoBrida(opacidad: $0) }
            VStack(spacing: 0) {
                BarraSuperiorBrida(
                    seccion: estado.seccion,
                    barraPlegada: barraPlegada,
                    progresoBarra: progresoBarra,
                    actualizando: actualizando,
                    alternarBarra: alternarBarra,
                    buscar: { panel.abrir() },
                    actualizar: actualizar,
                    atajoNavegacion: preferencias.atajos.texto(de: "ver.alternar-navegacion"),
                    atajoBuscar: preferencias.atajos.texto(de: "ver.buscar"),
                    solicitudesFocoBuscar: panel.solicitudesFocoDisparador
                )
                // Siempre ocupa su punto: si no, probar un estilo movería la ventana entera.
                ReglaBrida(color: barraFlotante ? .clear : Estilo.bordePanel)
                BandaCondiciones()
                BandaModoSeguro()
                BandaActualizacion()
                BandaVozEnMarcha()
                // La sección se desliza con la barra sin tocar nada de dentro y se recoloca una sola vez: recolocarla en
                // cada fotograma iba a tirones, y deslizarla ya ancha cortaba su columna derecha.
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        // Barra lateral sobre fondo liso o cristal: el dibujo animado no pasa por ella.
                        // Ancho fijo por dentro: al plegar se desliza entera, sin
                        // recolocar ni truncar ningún título.
                        NavegadorBrida(estado: estado, compacta: disposicion.navegadorCompacto)
                            .frame(width: (disposicion.navegadorCompacto
                                           ? Estilo.anchoNavegadorCompacto : Estilo.anchoNavegador)
                                   - (barraFlotante ? Estilo.huecoBarraFlotante : 0))
                            .modifier(BarraLateralBrida(flotante: barraFlotante))
                        if !barraFlotante { ReglaBrida(vertical: true, color: Estilo.bordePanel) }
                    }
                    .modifier(PlegadoNavegador(progreso: progresoBarra))
                    // Plegada no existe para el teclado, VoiceOver ni el puntero.
                    .accessibilityHidden(barraPlegada)
                    .allowsHitTesting(!barraPlegada)
                    .disabled(barraPlegada)
                    // Va delante en el dibujo y también en el orden de Tab y de VoiceOver.
                    .zIndex(1)
                    SitioDeSeccion(barra: sitioEntero ? 0 : anchoBarra) {
                        ZStack(alignment: .topLeading) {
                            MarcoSeccion(titulo: tituloSeccion) {
                                avisoRelacion(en: seccion)
                            } contenido: {
                                SeccionesVistas.vista(
                                    for: seccion,
                                    estado: estado,
                                    estadoSeccion: estado.estado(for: seccion),
                                    recomendados: almacen.recomendados
                                )
                            }
                            .environment(\.nivelMontaje, 0)
                            .id(seccion.id)
                            .transition(.cambioDeSeccion(haciaAbajo: haciaAbajo, reducir: reducirMovimiento))
                        }
                        .llenaElHueco()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { MedidaVariante.sitio = $0 }
                        // Banda del último rechazo de un arrastre: nombre, destino
                        // correcto y la acción que sí sirve.
                        .avisoSoltarBrida()
                        // El contenido entra desde el lado de su fila. ⌘1–⌘9 cambia en seco. Solo se mira el
                        // cambio de sección: las animaciones internas de cada vista conservan las suyas.
                        .animation(MovimientoBrida.desdeTeclado ? nil : MovimientoBrida.fundido(.estandar, reducir: reducirMovimiento),
                                   value: estado.seccion.id)
                        .clipped()
                        // Lo de dentro cuelga de su propio origen: al deslizarse, cambia un número y no el sitio de cada vista.
                        .geometryGroup()
                    }
                    .offset(x: anchoBarra * progresoBarra)
                }
            }
            .ignoresSafeArea(edges: .top)
            // Con una hoja o diálogo abierto, el resto queda inerte y oculto a VoiceOver.
            .allowsHitTesting(superposiciones.capas.isEmpty)
            .accessibilityHidden(!superposiciones.capas.isEmpty)
            // Sin atajos (⌘R, Retorno…) de la ventana de detrás mientras hay una capa.
            .disabled(!superposiciones.capas.isEmpty)
            CapaSuperposiciones()
            if ContadorMovimiento.visible {
                LecturaContadorMovimiento()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(8)
            }
        }
        .font(Estilo.cuerpo)
        .foregroundStyle(Estilo.texto, Estilo.textoSecundario, Estilo.iconoTerciario)
        .tint(Estilo.acento)
        // El estilo cambia en seco: cada uno tiene su letra y sus medidas, y un fundido enseñaría dos ventanas
        // superpuestas con los textos dobles. Lo que se funde es el fondo (`VistaFondoAnimado`).
        .transaction(value: estiloPintado) { $0.animation = nil }
        // Todo botón sin estilo propio es plano de Brida, nunca el bisel de macOS.
        .buttonStyle(.bridaSecundario)
        .scrollEdgeEffectHidden(true, for: .all)
        // Ninguna vista pone elementos en la barra de herramientas del sistema
        // (el «Actualizar» es de la barra superior propia); así la ventana
        // conserva sus semáforos sin material ni botones de cristal.
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .id(preferencias.tamanoTexto)
        .llenaElHueco()
        .frame(minWidth: 900, minHeight: 600)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchoVentana = $0 }
        .environment(\.disposicionBrida, disposicion)
        .onChange(of: estado.seccion) { _, nueva in seccionPrevia = nueva }
        .onChange(of: barraPlegada) { _, plegada in
            Task { await plegar(plegada) }
        }
        // Eventos externos — arrastre de archivos/enlaces — llegan a la ventana
        // ya abierta; sin este modificador SwiftUI crearía una segunda ventana.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        // Soltar sobre la ventana: el enrutador universal decide el destino
        // (alta de modelo, descarga, Estudio o Documentos) con las rutas de siempre.
        .onDrop(of: [.fileURL, .url, .text], isTargeted: nil) { providers, _ in
            Task {
                await EnrutadorSoltarBrida.compartido.soltar(providers: providers, zona: .ventana)
            }
            return true
        }
        // Pegar un modelo (atajo del registro, ⌘V por defecto): solo cuando ningún campo de texto tiene el foco.
        // Documentos abiertos por el Dock/«Abrir con»: enrutador del delegate.
        .onAppear {
            GestorPegarBrida.compartido.instalar(almacen: almacen, estado: estado, atajos: preferencias.atajos)
            GestorAbrirArchivos.compartido.instalar(almacen: almacen, estado: estado)
        }
        .task {
            // Lo que la persona aceptó antes de cerrar la app sigue y se vuelve a ver.
            if !ArgumentosCaptura.esCaptura {
                await almacen.puestaEnMarcha.reanudar()
                await AlmacenPiezasBase.compartido.reanudarPrincipal(preferencias.terminal)
            }
            else if let pedidas = ArgumentosCaptura.instalacionPedida() { almacen.pedirInstalacion(pedidas) }
        }
        .task {
            guard !ArgumentosCaptura.esCaptura else { return }
            await PrecargaSecciones.adelantar(almacen: almacen, memoria: estado.memoria, descargas: descargas,
                                              defaults: estado.defaults)
        }
        .manejadorEscapeBrida()
        .modifier(HojaPlanDescarga(almacen: almacen.recomendados, catalogo: almacen.motoresCatalogo.valor?.motores ?? []))
        .hojaBrida(item: $almacenEditable.instalacionPedida,
                   titulo: TextosZona02b.texto("zona02b.puestaenmarcha.instalar-lo-que-falta"), pieFijo: true) { peticion in
            InstalarLoQueFaltaVista(peticion: peticion, cliente: almacen.cliente)
        }
        // El bucle se reinicia al cambiar la programación y no sondea.
        .task(id: copia.ajustes) {
            await copia.bucle {
                try await ConstructorCopiaBrida.documento(
                    almacen: almacen,
                    favoritos: favoritos,
                    preferencias: preferencias
                )
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )) { _ in
            contrasteElevado = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            TemaActivo.compartido.resolver()
        }
        .onDisappear {
            GestorPegarBrida.compartido.quitar()
            GestorAbrirArchivos.compartido.quitar()
            EnrutadorSoltarBrida.compartido.quitar()
        }
    }

    /// De qué ficha viene el filtro con el que se abrió la sección, y cómo volver a ella.
    @ViewBuilder
    private func avisoRelacion(en seccion: Seccion) -> some View {
        if estado.seccionRelacionada == seccion.id {
            if let origen = estado.origenFichaRelacionada {
                BandaRelacion(texto: TextosZona02c.t("shell.relacionado-con", origen.titulo ?? origen.tipo.titulo), alQuitar: estado.limpiarRelacionFicha) {
                    Button(TextosZona02c.t("shell.volver-a-la-ficha")) {
                        abrirVentana(id: VentanaFichaUniversalScene.id, value: origen)
                    }
                    .tooltipBrida(TextosZona02c.t("shell.abrir-ficha-origen"))
                }
            } else if let guardado = estado.guardadoDeOrigen {
                BandaRelacion(texto: TextosZona02c.t("shell.relacionado-con", guardado.titulo), alQuitar: estado.limpiarRelacionFicha) {
                    Button(TextosZona02e.t("x.volver-al-guardado")) { estado.volverAlGuardado() }
                }
            }
        }
    }

    /// Al plegar, la sección se desliza con su ancho y se ensancha al final. Al desplegar se estrecha antes de moverse, en
    /// una vuelta aparte, para que ese trabajo no se coma el principio del movimiento.
    private func plegar(_ plegada: Bool) async {
        if !plegada, sitioEntero {
            MovimientoBrida.sinAnimar { sitioEntero = false }
            if !reducirMovimiento { await TurnosMontaje.compartido.esperar(nivel: .max) }
        }
        // Han vuelto a pulsar mientras tanto: manda lo último.
        guard barraPlegada == plegada else { return }
        MovimientoBrida.animar(MovimientoBrida.movimiento(plegada ? .salida : .entrada, reducir: reducirMovimiento)) {
            progresoBarra = plegada ? 0 : 1
        } alTerminar: {
            if barraPlegada, progresoBarra == 0 { MovimientoBrida.sinAnimar { sitioEntero = true } }
        }
    }

    private func alternarBarra() {
        estado.seleccionarColumnas(barraPlegada ? .all : .detailOnly)
    }

    private func actualizar() {
        guard !actualizando else { return }
        actualizando = true
        let seccion = estado.seccion
        Task {
            await SeccionesVistas.actualizar(seccion, almacen: almacen, descargas: descargas)
            actualizando = false
        }
    }
}

/// Fondo de la barra lateral: pegada al borde, o suelta como una pieza de cristal.
private struct BarraLateralBrida: ViewModifier {
    let flotante: Bool

    func body(content: Content) -> some View {
        if flotante {
            content
                .clipShape(Estilo.forma(.panel))
                .cromoBrida(en: Estilo.forma(.panel))
                .padding(.leading, Estilo.huecoBarraFlotante)
                .padding(.bottom, Estilo.huecoBarraFlotante)
        } else {
            content.cromoBrida(en: Rectangle())
        }
    }
}

/// El sitio de la sección: el ancho de la ventana menos lo que ocupe la barra lateral. A propósito no es `Animatable`: pasa
/// de un ancho al otro de una vez, y de moverla se encarga el desplazamiento que la acompaña.
struct SitioDeSeccion: Layout {
    let barra: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: max(0, bounds.width - barra), height: bounds.height))
    }
}

/// La barra lateral conserva su ancho y se desliza entera bajo el borde de la ventana mientras se funde.
private struct PlegadoNavegador: ViewModifier {
    let progreso: CGFloat
    @Environment(\.disposicionBrida) private var disposicion

    static func ancho(_ disposicion: DisposicionBrida) -> CGFloat {
        (disposicion.navegadorCompacto ? Estilo.anchoNavegadorCompacto : Estilo.anchoNavegador) + Estilo.grosorLinea
    }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: Self.ancho(disposicion) * (progreso - 1))
            .opacity(Double(progreso))
    }
}

/// Barra lateral propia: grupos con etiqueta atenuada y filas «[01] Inicio».
struct NavegadorBrida: View {
    @Bindable var estado: EstadoSecciones
    /// Raíl de 64 pt por debajo de 1100: icono y número, sin título.
    var compacta = false
    private var margenFilas: CGFloat { compacta ? 4 : 8 }
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    /// Indicador deslizante de la sección seleccionada.
    @Namespace private var indicador
    @State private var elegida = ElegidaALaVista()
    /// El foco es de la barra entera, no de sus filas: para Tab es una sola parada, y dentro se va con las flechas.
    @FocusState private var enfocada: Bool
    /// La fila a la que han llevado las flechas. Sin ella, la de la sección abierta.
    @State private var parada: ParadaNavegador?
    @State private var alto: CGFloat = 0

    /// Lo que se ve, en orden: títulos de grupo y filas.
    private var paradas: [ParadaNavegador] { ParadaNavegador.enOrden(plegados: estado.gruposPlegados, compacta: compacta) }

    private var paradaVigente: ParadaNavegador? {
        ParadaNavegador.vigente(parada, seccion: estado.seccion, en: paradas)
    }

    /// El aire que el estilo da a cada fila, o el que quepa: con una letra amplia, las 21 secciones siguen entrando enteras
    /// en la ventana de fábrica en vez de fundirse al pie.
    private var aireFila: CGFloat {
        let filas = paradas.count { if case .seccion = $0 { true } else { false } }
        return Self.aireFila(pedido: Estilo.aireFila, alto: alto, filas: filas, titulos: paradas.count - filas)
    }

    static func aireFila(pedido: CGFloat, alto: CGFloat, filas: Int, titulos: Int) -> CGFloat {
        guard pedido > 0, alto > 0, filas > 0 else { return pedido }
        // Una fila mide 28 pt; un título, 28 con su aire; y el margen de la lista, otros 28.
        let sobra = alto - CGFloat((filas + titulos + 1) * 28)
        return min(pedido, max(0, (sobra / CGFloat(filas)).rounded(.down)))
    }

    private func tituloDeGrupo(_ grupo: GrupoSeccion) -> some View {
        let parada = ParadaNavegador.grupo(grupo), plegado = estado.gruposPlegados.contains(grupo)
        return Button { alternar(grupo) } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(plegado ? .desplegableCerrado : .desplegableAbierto)
                    .foregroundStyle(Estilo.barraSecundario)
                    .accessibilityHidden(true)
                EtiquetaBrida(TextosZona02c.etiquetaGrupo(grupo), color: Estilo.barraSecundario)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloFilaDeBarra())
        .anilloFocoBrida(enfocada && paradaVigente == parada, margen: -4, enBarra: true)
        .fila(parada, elegida: paradaVigente == parada, en: elegida)
        // El mismo margen que las filas: el rótulo y sus elementos comparten el borde.
        .padding(.horizontal, 8)
        // Con todo abierto, las 21 secciones caben enteras en la ventana de fábrica (1280 × 800).
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityLabel(etiquetaGrupoAccesible(grupo))
        .accessibilityAddTraits(.isHeader)
    }

    private func fila(_ seccion: Seccion) -> some View {
        let suya = ParadaNavegador.seccion(seccion.id)
        return FilaNavegacion(seccion: seccion, seleccionActual: estado.seccion, indicador: indicador, compacta: compacta,
                              aire: aireFila, enfocada: enfocada && paradaVigente == suya,
                              sinMovimiento: reducirMovimiento) { seleccionar(seccion) }
            .equatable()
            .fila(suya, elegida: seccion == estado.seccion || paradaVigente == suya, en: elegida)
    }

    private func alternar(_ grupo: GrupoSeccion) {
        MovimientoBrida.animar(MovimientoBrida.movimiento(
            estado.gruposPlegados.contains(grupo) ? .estandar : .salida,
            reducir: reducirMovimiento || MovimientoBrida.desdeTeclado
        )) { estado.alternarGrupo(grupo) }
    }

    private func seleccionar(_ seccion: Seccion) {
        // El bloque se desliza a la fila de al lado; más lejos taparía lo que cruza.
        if Seccion.sonContiguas(estado.seccion, seccion), !reducirMovimiento, !MovimientoBrida.desdeTeclado {
            MovimientoBrida.animar(MovimientoBrida.muelle(.estandar)) { estado.seleccionar(seccion) }
        } else {
            MovimientoBrida.sinAnimar { estado.seleccionar(seccion) }
        }
    }

    private func tecla(_ pulsada: KeyPress) -> KeyPress.Result {
        guard pulsada.modifiers.isDisjoint(with: [.command, .option, .control]), let actual = paradaVigente,
              let efecto = actual.tras(pulsada.key, en: paradas, plegados: estado.gruposPlegados) else { return .ignored }
        switch efecto {
        case .nada: break
        case let .ir(destino):
            parada = destino
            elegida.ensenar(destino)
        case let .alternar(grupo):
            parada = .grupo(grupo)
            alternar(grupo)
        case let .abrir(id): if let seccion = Seccion.todasPorId[id] { seleccionar(seccion) }
        }
        return .handled
    }

    /// Estado del grupo en el raíl para su etiqueta accesible: plegado o desplegado.
    private func estadoGrupo(_ grupo: GrupoSeccion) -> String {
        estado.gruposPlegados.contains(grupo)
            ? TextosZona02c.t("shell.grupo-plegado")
            : TextosZona02c.t("shell.grupo-desplegado")
    }

    /// Etiqueta accesible del botón de grupo: nombre visible y estado del plegado.
    private func etiquetaGrupoAccesible(_ grupo: GrupoSeccion) -> String {
        TextosZona02c.t("shell.grupo-estado-accesible",
                        TextosZona02c.etiquetaGrupo(grupo), estadoGrupo(grupo))
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(Seccion.gruposEnOrden.enumerated()), id: \.element.grupo) { indice, bloque in
                    if !compacta, bloque.grupo == .inicio {
                        // Inicio queda fijado arriba sin rótulo: la fila ya se llama Inicio.
                        Spacer().frame(height: 4)
                    } else if !compacta {
                        tituloDeGrupo(bloque.grupo)
                    } else if indice > 0 {
                        // Sin etiquetas de grupo, una regla fina conserva la
                        // agrupación del raíl sin gastar ancho.
                        ReglaBrida()
                            .padding(.vertical, Estilo.espacioMicro)
                            .accessibilityHidden(true)
                    }
                    if compacta || bloque.grupo == .inicio || !estado.gruposPlegados.contains(bloque.grupo) {
                        ForEach(bloque.secciones, id: \.id) { fila($0) }
                    }
                }
            }
            .padding(.horizontal, margenFilas)
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { alto = $0 }
        .barrasBrida()
        .modifier(MiraNavegador(margen: margenFilas))
        .onAppear { elegida.ensenar(ParadaNavegador.seccion(estado.seccion.id)) }
        .onChange(of: estado.seccion) { _, nueva in
            elegida.ensenar(ParadaNavegador.seccion(nueva.id))
            parada = nil
        }
        // Al salir de la barra, la próxima vez se vuelve a entrar por la sección abierta.
        .onChange(of: enfocada) { _, dentro in if !dentro { parada = nil } }
        .receptorFocoBrida($enfocada)
        .onKeyPress(phases: [.down, .repeat], action: tecla)
        .focusSection()
        .accessibilityLabel(TextosZona02c.t("shell.secciones"))
    }
}

/// Una fila de la barra lateral: se pulsa y VoiceOver la anuncia como un botón, pero no es una parada de Tab. Con un botón
/// normal lo sería cada una, y se tardaban veinte pulsaciones en llegar a la sección.
private struct EstiloFilaDeBarra: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Cuerpo(configuration: configuration) }

    private struct Cuerpo: View {
        let configuration: Configuration
        @GestureState private var pulsada = false

        var body: some View {
            configuration.label
                .pulsacionBrida(pulsada)
                .contentShape(Rectangle())
                .onTapGesture { configuration.trigger() }
                .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pulsada) { _, estado, _ in estado = true })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { configuration.trigger() }
        }
    }
}

/// Dónde se para el teclado dentro de la barra lateral. Para Tab, la barra entera es una sola parada.
enum ParadaNavegador: Hashable {
    case grupo(GrupoSeccion), seccion(String)

    /// Lo que se ve, de arriba abajo. El raíl no lleva títulos de grupo, y «Inicio» tampoco.
    static func enOrden(plegados: Set<GrupoSeccion>, compacta: Bool) -> [Self] {
        Seccion.gruposEnOrden.flatMap { grupo, secciones -> [Self] in
            let conTitulo = !compacta && grupo != .inicio
            let filas = conTitulo && plegados.contains(grupo) ? [] : secciones.map { Self.seccion($0.id) }
            return (conTitulo ? [.grupo(grupo)] : []) + filas
        }
    }

    enum Efecto: Equatable { case nada, ir(ParadaNavegador), alternar(GrupoSeccion), abrir(String) }

    /// Arriba y abajo recorren la barra; a los lados se pliega y se despliega; Espacio y Retorno abren. `nil`: la tecla no
    /// es de la barra.
    func tras(_ tecla: KeyEquivalent, en paradas: [Self], plegados: Set<GrupoSeccion>) -> Efecto? {
        let sitio = paradas.firstIndex(of: self) ?? 0
        func ir(_ destino: Self?) -> Efecto { destino.map(Efecto.ir) ?? .nada }
        switch (tecla, self) {
        case (.upArrow, _): return ir(paradas[..<sitio].last)
        case (.downArrow, _): return ir(paradas.dropFirst(sitio + 1).first)
        case (.home, _): return ir(paradas.first)
        case (.end, _): return ir(paradas.last)
        case let (.leftArrow, .grupo(grupo)): return plegados.contains(grupo) ? .nada : .alternar(grupo)
        case let (.rightArrow, .grupo(grupo)): return plegados.contains(grupo) ? .alternar(grupo) : ir(paradas.dropFirst(sitio + 1).first)
        case let (.leftArrow, .seccion(id)):
            // Al título de su grupo, si tiene.
            return ir(Seccion.todasPorId[id].map { Self.grupo($0.grupo) }.flatMap { paradas.contains($0) ? $0 : nil })
        case (.rightArrow, .seccion): return .nada
        case let (.return, .grupo(grupo)), let (.space, .grupo(grupo)): return .alternar(grupo)
        case let (.return, .seccion(id)), let (.space, .seccion(id)): return .abrir(id)
        default: return nil
        }
    }

    /// La pedida si sigue a la vista; si no, la sección abierta o, con su grupo plegado, el título del grupo.
    static func vigente(_ pedida: Self?, seccion: Seccion, en paradas: [Self]) -> Self? {
        [pedida, .seccion(seccion.id), .grupo(seccion.grupo)].compactMap(\.self).first(where: paradas.contains) ?? paradas.first
    }
}

/// Geometría del raíl compacto (ventanas estrechas): icono y número apilados.
/// Con la fila de 28 pt el icono se recortaba, pisaba la fila anterior y el
/// número llegaba a partirse en dos líneas.
enum RaílNavegacion {
    static let alto: CGFloat = 40
    static let altoIcono: CGFloat = IconoPixel.Tamano.normal.rawValue
    static let separacion: CGFloat = 2
    static let altoNumero: CGFloat = 13

    /// Alto que necesita el contenido apilado, sin recortes.
    static var altoMinimo: CGFloat { altoIcono + separacion + altoNumero }

    /// «[04]» → «04»: el raíl no tiene sitio para los corchetes.
    static func numero(_ texto: String) -> String {
        texto.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
    }
}

/// Se compara por lo que enseña: al cambiar de sección solo se rehacen la fila que se deja y la que se elige.
private struct FilaNavegacion: View, Equatable {
    let seccion: Seccion
    let seleccionActual: Seccion
    let indicador: Namespace.ID
    var compacta = false
    var aire: CGFloat = 0
    /// El foco es de la barra entera: aquí solo se dibuja.
    var enfocada = false
    /// La acción de pulsar depende de él, así que también cuenta al comparar.
    var sinMovimiento = false
    let seleccionar: () -> Void
    @State private var encima = false
    @State private var revisionConfigAlmacenamiento = 0
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @Environment(IdiomaApp.self) private var idioma
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    /// El número visible sale de la misma posición que el atajo ⌘1…⌘9.
    private var indice: String { seccion.etiquetaNumero }
    private var tituloVisible: String {
        _ = revisionConfigAlmacenamiento
        if seccion.id == "estudio" {
            return CatalogoAplicacion.texto("estudio.titulo", locale: idioma.locale)
        }
        return seccion.tituloSidebar
    }

    /// Alguna sesión de Trabajar pide algo o ha acabado sin que nadie la mirara.
    private var reclama: Bool {
        guard seccion.id == "trabajar", let almacen, let trabajar = AlmacenTrabajar.compartido, !trabajar.sinNada else { return false }
        return !trabajar.esperan(VistaTrabajar.modelos(almacen)).isEmpty
    }

    nonisolated static func == (una: Self, otra: Self) -> Bool {
        una.seccion == otra.seccion && una.compacta == otra.compacta && una.sinMovimiento == otra.sinMovimiento
            && una.aire == otra.aire && una.enfocada == otra.enfocada && una.indicador == otra.indicador
            && (una.seccion == una.seleccionActual) == (otra.seccion == otra.seleccionActual)
    }

    private var seleccionada: Bool { seccion == seleccionActual }

    var body: some View {
        let tinta = Estilo.tinta(elegida: seleccionada, enBarra: true)
        Button(action: seleccionar) {
            Group {
                if compacta {
                    VStack(spacing: RaílNavegacion.separacion) {
                        IconoPixel(IconoBrida.seccion(seccion.id))
                            .foregroundStyle(tinta.icono)
                        // El número es el atajo: se muestra en la fila activa y
                        // su espacio queda reservado para que nada salte.
                        if Estilo.numeraSecciones {
                            Text(RaílNavegacion.numero(indice))
                                .font(Estilo.mono(11)).monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                                .opacity(seleccionada ? 1 : 0)
                                .foregroundStyle(tinta.secundario)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(IconoBrida.seccion(seccion.id))
                            .foregroundStyle(tinta.icono)
                        Text(tituloVisible)
                            .underline(seleccionada && Estilo.ficha.seleccion == .subrayado)
                            .foregroundStyle(tinta.texto)
                            // Con texto «Grande» el nombre más largo cabe en una
                            // línea solo recortado: se permite una segunda y la
                            // fila crece, en vez de esconder el final.
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if reclama {
                            IconoPixel(.aviso).foregroundStyle(seleccionada ? Estilo.iconoElegido(enBarra: true) : Estilo.estadoTrabajando).accessibilityHidden(true)
                        }
                        // Índice como pista de atajo, solo en la fila activa.
                        // La navegación conserva todos los números (paleta, tooltip
                        // y VoiceOver); a la vista basta el de la sección abierta,
                        // y solo en los estilos técnicos.
                        if seleccionada, Estilo.numeraSecciones {
                            Text(indice)
                                .font(Estilo.indice)
                                .fixedSize()
                                .foregroundStyle(tinta.secundario)
                                // El piloto de la marca ocupa ese borde.
                                .padding(.trailing, Estilo.ficha.seleccion == .piloto ? 10 : 0)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .font(Estilo.navegacion(elegida: seleccionada))
            .lineSpacing(0)
            .monospacedDigit()
            .padding(.horizontal, compacta ? 2 : 8)
            .frame(minHeight: compacta ? RaílNavegacion.alto : 28 + aire)
            .background {
                if seleccionada {
                    MarcaElegida(enBarra: true)
                        .matchedGeometryEffect(id: "seleccionNavegacion", in: indicador)
                } else if encima {
                    Estilo.forma(.control).fill(Estilo.barraHover)
                }
            }
            .anilloFocoBrida(enfocada, enBarra: true)
            .contentShape(Rectangle())
        }
        // Pulsación a 0,98; el relleno de hover lo pinta la propia fila.
        .buttonStyle(EstiloFilaDeBarra())
        .onHover { dentro in
            MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducirMovimiento)) {
                encima = dentro
            }
        }
        .senaladaPorMira(encima)
        .tooltipBrida(seccion.numeroAtajo == nil
                          ? tituloVisible
                          : "\(tituloVisible) (\(preferencias.atajos.texto(de: "ver.seccion.\(seccion.id)")))",
                      inmediato: compacta)
        .accessibilityLabel(TextosZona02c.t("shell.seccion-accesible", tituloVisible))
        .accessibilityValue(reclama ? TextosZona02c.t("trabajar.te-esperan") : "")
        .accessibilityAddTraits(seccion.traitsFila(seleccionada: seleccionActual))
        .onReceive(NotificationCenter.default.publisher(for: .almacenamientoConfigActualizada)) { _ in
            revisionConfigAlmacenamiento &+= 1
        }
    }
}

extension Seccion {
    /// Rasgo de estado de la fila de navegación; el rol lo da el botón.
    func traitsFila(seleccionada: Seccion) -> AccessibilityTraits {
        self == seleccionada ? [.isSelected] : []
    }
}

/// De dónde viene el filtro con el que se abrió una sección, con el botón para volver y el de quitarlo.
struct BandaRelacion<Volver: View>: View {
    let texto: String
    let alQuitar: () -> Void
    @ViewBuilder let volver: Volver

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(texto)
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            volver
            Button(TextosZona02c.t("shell.quitar-filtro"), action: alQuitar)
                .tooltipBrida(TextosZona02c.t("shell.quitar-filtro-relacion"))
        }
        .buttonStyle(.bridaSecundario)
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(texto)
    }
}
