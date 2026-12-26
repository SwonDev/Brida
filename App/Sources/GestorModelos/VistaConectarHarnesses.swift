import AppKit
import GestorModelosCore
import SwiftUI

private enum ColumnaCatalogoHarness: String, Sendable {
    case harness
    case acciones
}

/// Un harness que Brida ya configura lo dice junto a su versión; los demás no necesitan insignia de conexión.
private func insigniaGestion(_ harness: HarnessDefinicion) -> String? {
    harness.conexion == .gestionadoPorBrida ? TextosZona02c.t("harness.insignia-gestionado") : nil
}

/// Texto de una respuesta del modelo: markdown en línea, de modo que `código` se muestra como código y sin backticks.
/// Si el markdown no se puede leer, se muestra tal cual, sin interpretar.
private func textoMarkdownLinea(_ texto: String) -> Text {
    let opciones = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard let atribuido = try? AttributedString(markdown: texto, options: opciones) else {
        return Text(verbatim: texto)
    }
    return Text(atribuido)
}

struct VistaConectarHarnesses: View {
    @Environment(AlmacenApp.self) private var almacen
    @State private var filtro = ""
    @State private var grupo: String = "Todos"
    @State private var modoVista: ModoVistaBrida
    @State private var densidadVista: DensidadVistaBrida
    private let defaults: UserDefaults
    private let alLeerConexiones: ([EstadoConexionPersona]) -> Void
    @AppStorage("harnesses.barraFiltrosPlegada") private var barraFiltrosPlegada = false
    @State private var modeloID = ""
    @State private var anchoVista: CGFloat = 1000
    /// Lo que mide el nombre con su frase en cada fila de «En este Mac».
    @State private var altosNombre: [String: CGFloat] = [:]
    /// El programa cuyo detalle está abierto o sobre el que se actuó el último.
    @State private var harnessID: String?
    /// Nil hasta la primera lectura: qué hay instalado y a qué modelo está conectado.
    @State private var conexiones: [EstadoConexionPersona]?
    @State private var estadoEndpoint = EstadoEndpointHarness()
    @State private var detecciones: [DeteccionHarness] = []
    @State private var detectando = true
    /// Nil si la orden de Brida que da la credencial no se puede ejecutar.
    @State private var api: ApiUnificadaHarness?
    @State private var probando = false
    @State private var piezas: AlmacenPiezasBase
    /// El programa que se está abriendo: preparar OMP tarda unos segundos la primera vez.
    @State private var abriendo: String?
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var instalando: Set<String> = []
    @State private var harnessPendienteInstalacion: HarnessDefinicion?
    @State private var mostrarConfirmacionInstalacion = false
    @State private var plan: PlanPerfilHarness?
    @State private var probandoConexion = false
    @State private var harnessPendienteDesconexion: HarnessDefinicion?
    @State private var carpetaPendienteDesconexion = ""
    @State private var mostrarConfirmacionDesconexion = false
    @State private var resultadoPrueba: ResultadoPruebaEndpointHarness?
    @State private var detalleAbierto: Bool
    @State private var mensaje: String?
    @State private var error: String?

    private let detectarAlAparecer: Bool
    private let detector: @Sendable () async -> [DeteccionHarness]

    init(
        modeloInicialID: String = "",
        endpointInicial: String = "",
        harnessInicialID: String? = nil,
        filtroInicial: String = "",
        grupoInicial: String? = nil,
        deteccionesIniciales: [DeteccionHarness] = [],
        conexionesIniciales: [EstadoConexionPersona]? = nil,
        alLeerConexiones: @escaping ([EstadoConexionPersona]) -> Void = { _ in },
        detectarAlAparecer: Bool = true,
        detector: @escaping @Sendable () async -> [DeteccionHarness] = { await DetectorHarnesses.detectar() },
        piezas: AlmacenPiezasBase? = nil,
        defaults: UserDefaults = .standard
    ) {
        _piezas = State(initialValue: piezas ?? .compartido)
        self.defaults = defaults
        self.alLeerConexiones = alLeerConexiones
        self.detectarAlAparecer = detectarAlAparecer
        self.detector = detector
        _modoVista = State(initialValue: PreferenciaVista.modo(de: "harnesses", defaults: defaults, porDefecto: .lista))
        _densidadVista = State(initialValue: PreferenciaVista.densidad(de: "harnesses", defaults: defaults))
        let harnessPedido = harnessInicialID ?? ArgumentosCaptura.valor("harness-inicial")
        let grupoInicialResuelto = grupoInicial
            ?? ArgumentosCaptura.valor("grupo-harnesses")
            ?? "Todos"
        _modeloID = State(initialValue: modeloInicialID)
        _estadoEndpoint = State(initialValue: EstadoEndpointHarness(endpoint: endpointInicial))
        _harnessID = State(initialValue: harnessPedido)
        _detalleAbierto = State(initialValue: harnessPedido != nil)
        _conexiones = State(initialValue: conexionesIniciales)
        _filtro = State(initialValue: filtroInicial)
        _grupo = State(initialValue: grupoInicialResuelto)
        _detecciones = State(initialValue: deteccionesIniciales)
        _detectando = State(initialValue: detectarAlAparecer)
    }

    var body: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            if modelos.isEmpty {
                sinModelos
                // Sin modelo no hay con qué conectar, pero lo conectado se puede desconectar.
                if !instalados.isEmpty { PanelBrida(titulo: TextosZona02c.t("harness.en-este-mac")) { listaInstalados } }
                resultadoSinFila
            } else {
                programasInstalados
            }
            if conexiones != nil {
                DesplegableBrida(TextosZona02c.t("harness.mas-programas", String(reparto.otros.count)),
                                 abierto: instalados.allSatisfy { $0.harness == AperturaPrograma.principal } || !filtro.isEmpty || grupo != "Todos",
                                 sangria: 0) {
                    masProgramas.padding(.top, Estilo.espacioControl)
                }
            }
            if !modelos.isEmpty {
                DesplegableBrida(TextosZona02c.t("harness.avanzado-servidor"),
                                 abierto: ArgumentosCaptura.valor("harness-avanzado") != nil, sangria: 0) {
                    servidorManual.padding(.top, Estilo.espacioControl)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchoVista = $0 }
        .onChange(of: modoVista) { _, _ in
            PreferenciaVista.guardar(modo: modoVista, densidad: densidadVista, en: "harnesses", defaults: defaults)
        }
        .onChange(of: densidadVista) { _, _ in
            PreferenciaVista.guardar(modo: modoVista, densidad: densidadVista, en: "harnesses", defaults: defaults)
        }
        .task {
            await almacen.asegurarDatoVivo("inventario")
            await almacen.asegurarDatoVivo("harnesses")
            seleccionarModeloInicial()
            sincronizarEndpoint()
            guard detectarAlAparecer else { return }
            leerConexiones()
            await piezas.comprobar()
#if !BRIDA_SIN_CAPTURAS
            if let modo = ArgumentosCaptura.valor("piezas"), ["instalando", "error"].contains(modo) { instalarPrincipal() }
#endif
            await actualizarDetecciones()
        }
        .onChange(of: clavesInventario) { _, _ in
            guard modeloID.isEmpty else { return }
            seleccionarModeloInicial()
            sincronizarEndpoint()
        }
        .onChange(of: modeloID) { _, _ in
            estadoEndpoint.cambiarModelo(endpointNuevo: endpointDelModelo)
            resultadoPrueba = nil
            plan = nil
            mensaje = nil
            error = nil
        }
        .onChange(of: estadoEndpoint.endpoint) { _, _ in
            resultadoPrueba = nil
            plan = nil
            mensaje = nil
            error = nil
        }
        .dialogoBrida(
            TextosZona02c.t("harness.instalar-pregunta", harnessPendienteInstalacion?.nombre ?? TextosZona02c.t("harness.este-harness")),
            isPresented: $mostrarConfirmacionInstalacion,
            mensaje: harnessPendienteInstalacion.map {
                TextosZona02c.t("harness.instalacion-aviso", $0.instalacion.resumen, comandoInstalacion($0))
            } ?? TextosZona02c.t("harness.perfil-separado"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("harness.instalar"), destructiva: false) {
                guard let harness = harnessPendienteInstalacion else { return }
                harnessPendienteInstalacion = nil
                Task { await instalar(harness) }
            }
        )
        .dialogoBrida(
            TextosZona02c.t("harness.deshacer-pregunta", harnessPendienteDesconexion?.nombre ?? ""),
            isPresented: $mostrarConfirmacionDesconexion,
            mensaje: TextosZona02c.t("harness.deshacer-carpeta", carpetaPendienteDesconexion,
                                     harnessPendienteDesconexion?.nombre ?? ""),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("harness.desconectar"), destructiva: true) {
                guard let harness = harnessPendienteDesconexion else { return }
                harnessPendienteDesconexion = nil
                deshacer(harness)
            }
        )
    }

    /// Modelos de chat que se pueden conectar, primero los que ya están cargados.
    private var modelos: [ModeloSnapshot] {
        let inventario = almacen.inventario.valor ?? []
        if let hechos = modelosOrdenados.ultimos, hechos.inventario == inventario { return hechos.modelos }
        let modelos = SeleccionModeloHarness.chats(entre: filasModelos).sorted {
            if $0.activo != $1.activo { return $0.activo }
            if $0.trabajando != $1.trabajando { return $0.trabajando }
            return $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending
        }
        modelosOrdenados.ultimos = (inventario, modelos)
        return modelos
    }

    /// Cada fila pregunta varias veces por el modelo elegido: la lista se ordena solo cuando cambia el inventario.
    private final class ModelosOrdenados {
        var ultimos: (inventario: [FilaModelo], modelos: [ModeloSnapshot])?
    }
    @State private var modelosOrdenados = ModelosOrdenados()

    private var modeloSeleccionado: ModeloSnapshot? { modelos.first { $0.idBackend == modeloID } }
    private var instanciaModeloSeleccionada: InstanciaHarness? {
        let instancias = almacen.harnesses.valor ?? []
        guard let endpoint = ResolverEndpointHarness.endpoint(modelo: modeloSeleccionado,
                                                               instancias: instancias),
              let puerto = endpoint.port else { return nil }
        return instancias.first { $0.puerto == puerto && $0.estado == .activo }
    }
    private var harnessSeleccionado: HarnessDefinicion? { harnessID.flatMap(CatalogoHarnesses.buscar(id:)) }
    private var reparto: RepartoProgramas { RepartoProgramas(conexiones ?? []) }
    private var instalados: [EstadoConexionPersona] { reparto.arriba }

    private func estaConectado(_ id: String) -> Bool { conexiones?.contains { $0.harness == id && $0.conectado } == true }
    private var esHerramientaVerificada: Bool { resultadoPrueba?.modelo == modeloSeleccionado?.nombre }

    /// Lo que ya tienes, primero: cada programa con su estado y su botón, y el modelo con el que se conectan.
    private var programasInstalados: some View {
        PanelBrida(titulo: TextosZona02c.t("harness.en-este-mac"), detalle: TextosZona02c.t("harness.modelo-local-detalle")) {
            PorPiezas(espacio: Estilo.espacioControl) {
                if almacen.inventario.fase == .obsoleto, let marca = almacen.inventario.marca {
                    AvisoObsoleto(marca: marca) { Task { await almacen.cargarInventario() } }
                }
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02c.t("harness.conectar-con"))
                    MenuBrida(TextosZona02c.t("harness.modelo"), opciones: SeleccionModeloHarness.opciones(modelos).map { ($0.id, $0.etiqueta) },
                              seleccion: $modeloID, mostrarEtiqueta: false, ajustaAlAncho: true)
                    if let modeloSeleccionado { estadoModeloVista(modeloSeleccionado) }
                    Spacer(minLength: 0)
                }
                if conexiones == nil {
                    EstadoCargando(seccion: TextosZona02c.t("harness.buscando-herramientas"), forma: .lineas)
                } else if instalados.isEmpty {
                    Text(TextosZona02c.t("harness.ninguno-instalado"))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    listaInstalados
                }
                resultadoSinFila
            }
        }
    }

    private var listaInstalados: some View {
        PorPiezas(espacio: 0) {
            ForEach(instalados, id: \.harness) { estado in
                VStack(alignment: .leading, spacing: 0) {
                    ReglaBrida()
                    filaInstalado(estado).padding(.vertical, Estilo.espacioControl)
                }
            }
        }
    }

    private func filaInstalado(_ estado: EstadoConexionPersona) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            FilaProgramaInstalado(
                estado: estado, situacion: situacion(estado),
                abierta: detalleAbierto && harnessID == estado.harness,
                apilada: FilasPrograma.apiladas(ancho: anchoVista / Estilo.escalaLetra),
                altoNombre: altosNombre.filter { id, _ in instalados.contains { $0.harness == id } }.values.max() ?? 0,
                alMedirNombre: { altosNombre[estado.harness] = $0 },
                puedeConectar: modeloSeleccionado != nil,
                conectar: { elegir(estado.harness); conectar() },
                abrir: { elegir(estado.harness); abrir(estado) },
                desconectar: { elegir(estado.harness); harnessSeleccionado.map(pedirDeshacer) },
                instalar: { elegir(estado.harness); instalarPrincipal() },
                alternarDetalle: {
                    let cerrar = detalleAbierto && harnessID == estado.harness
                    elegir(estado.harness)
                    detalleAbierto = !cerrar
                }
            ) {
                if let detalle = situacion(estado).detalle(estado) {
                    Text(detalle)
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let harness = CatalogoHarnesses.buscar(id: estado.harness) {
                    detalleConexion(harness, version: detecciones.first { $0.id == harness.id }?.estado)
                }
            }
            if harnessID == estado.harness { resultado }
        }
    }

    private var terminal: TerminalElegido { preferencias?.terminal ?? .tern }

    private func situacion(_ estado: EstadoConexionPersona) -> SituacionPrograma {
        guard estado.harness == AperturaPrograma.principal else {
            return SituacionPrograma(estado, modeloElegido: modeloSeleccionado?.idBackend)
        }
        return .principal(PasoPrincipal(piezas, terminal: terminal, instalado: estado.instalado),
                          modelo: modeloSeleccionado.map {
                              AlmacenAliasModelos.compartido.nombre(
                                  de: $0.idBackend, porDefecto: PresentacionEvento.nombreDeModelo(nombre: $0.nombre, id: $0.idBackend))
                          }, abriendo: abriendo == estado.harness)
    }

    private func instalarPrincipal() {
        mensaje = nil
        error = nil
        Task {
            await piezas.instalarPrincipal(terminal)
            leerConexiones()
        }
    }

    @ViewBuilder
    private var resultado: some View {
        if let mensaje { textoEstado(mensaje, esError: false) }
        if let error { textoEstado(error, esError: true) }
    }

    /// Un fallo sin programa delante (leer lo guardado, instalar) no tiene fila donde salir.
    @ViewBuilder
    private var resultadoSinFila: some View {
        if !instalados.contains(where: { $0.harness == harnessID }) { resultado }
    }

    /// Lo que se ve sin ningún modelo de chat: un solo estado, con un solo botón.
    @ViewBuilder
    private var sinModelos: some View {
        if case let .error(causa) = almacen.inventario.fase, almacen.inventario.valor == nil {
            EstadoSinDatos(
                titulo: TextosZona02c.t("harness.error-inventario"),
                causa: causa, esError: true, accion: TextosZona02c.t("harness.actualizar-inventario"),
                detalle: almacen.inventario.detalle
            ) { Task { await almacen.cargarInventario() } }
        } else if almacen.inventario.valor == nil, almacen.inventario.fase != .vacio {
            EstadoCargando(seccion: TextosZona02c.t("harness.cargando-inventario"), forma: .lineas)
        } else {
            PanelBrida(titulo: TextosZona02c.t("harness.sin-chat.ninguno"), detalle: TextosZona02c.t("harness.sin-chat.ayuda")) {
                BotonInstalarLoQueFalta(capacidades: [.chat])
            }
        }
    }

    /// Con qué servidor se habla y cómo probarlo: Brida lo elige sola, así que solo hace falta para usar otro.
    private var servidorManual: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if anchoVista / Estilo.escalaLetra < 760 {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) {
                        EtiquetaBrida(TextosZona02c.t("harness.endpoint"))
                        CampoTextoBrida(TextosZona02c.t("harness.endpoint-placeholder"), texto: endpointEditable)
                            .frame(maxWidth: .infinity)
                    }
                    botonPrueba
                }
            } else {
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02c.t("harness.endpoint"))
                    CampoTextoBrida(TextosZona02c.t("harness.endpoint-placeholder"), texto: endpointEditable)
                        .frame(maxWidth: 460)
                    botonPrueba
                }
            }

            if instanciaModeloSeleccionada?.puerto == nil, let modeloSeleccionado {
                Text(TextosZona02c.t(modeloSeleccionado.activo ? "harness.sin-instancia" : "harness.se-enciende-solo"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02c.t("harness.instancia-detectada"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            estadoInstancias

            if estadoEndpoint.debeAvisar(endpointValido: urlEndpointValida != nil) {
                Text(TextosZona02c.t("harness.endpoint-invalido"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if probando {
                Text(TextosZona02c.t("harness.esperando-prueba"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let resultadoPrueba {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) {
                        InsigniaBrida(TextosZona02c.t("harness.tool-call-ejecutada"), tono: .activo)
                        let linea = TextoResultadoPruebaHarness.linea(herramienta: resultadoPrueba.herramienta,
                                                                      modelo: resultadoPrueba.modelo)
                        Text(linea.texto)
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1)
                            .tooltipBrida(linea.ayuda)
                    }
                    Text(TextosZona02c.t("harness.prueba-efimera"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    if !resultadoPrueba.respuestaFinal.isEmpty {
                        textoMarkdownLinea(resultadoPrueba.respuestaFinal)
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                            .lineLimit(2).seleccionBrida()
                    }
                }
                .padding(.top, Estilo.espacioControl)
                .overlay(alignment: .top) { ReglaBrida() }
            }
        }
    }

    @ViewBuilder
    private var estadoInstancias: some View {
        switch almacen.harnesses.fase {
        case .cargando:
            if almacen.harnesses.valor == nil {
                EstadoCargando(seccion: TextosZona02c.t("harness.cargando-instancias"), forma: .lineas)
            }
        case let .error(causa):
            EstadoSinDatos(
                titulo: TextosZona02c.t("harness.error-instancias"),
                causa: causa, esError: true, accion: TextosZona02c.t("harness.actualizar-instancias"),
                detalle: almacen.harnesses.detalle
            ) { Task { await almacen.cargarHarnesses() } }
        case .obsoleto:
            if let marca = almacen.harnesses.marca {
                AvisoObsoleto(marca: marca) { Task { await almacen.cargarHarnesses() } }
            }
        case .listo, .vacio:
            EmptyView()
        }
    }

    private var botonPrueba: some View {
        Button(probando ? TextosZona02c.t("harness.esperando-o-probando") : TextosZona02c.t("harness.probar-sin-escribir"), action: probar)
            .buttonStyle(.bridaSecundario)
            .disabled(probando || modeloSeleccionado == nil)
            .accessibilityHint(TextosZona02c.t("harness.probar-ayuda"))
    }

    private var filtros: some View {
        BarraFiltrosBrida(
            consulta: $filtro,
            indicacion: TextosZona02c.t("harness.filtrar"),
            seccion: TextosZona02c.t("harness.seccion"),
            activos: filtrosActivos,
            vista: $modoVista,
            densidad: $densidadVista,
            recuento: textoRecuento,
            plegada: $barraFiltrosPlegada
        ) {
            Button(detectando ? TextosZona02c.t("harness.detectando")
                              : TextosZona02c.t("harness.actualizar-deteccion"),
                   action: { Task { await actualizarDetecciones() } })
                .buttonStyle(.bridaSecundario)
                .disabled(detectando)
                .accessibilityHint(TextosZona02c.t("harness.actualizar-deteccion-ayuda"))
        } filtros: {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02c.t("harness.grupo"))
                    .padding(.bottom, Estilo.espacioMicro)
                FiltroOpcionBrida(titulo: TextosZona02c.t("harness.todos"), recuento: totalCoincidentes,
                                  elegida: grupo == "Todos") { grupo = "Todos" }
                ForEach(GrupoHarness.allCases) { seccion in
                    FiltroOpcionBrida(titulo: tituloGrupo(seccion),
                                      recuento: coincidencias(en: seccion).count,
                                      elegida: grupo == seccion.rawValue) { grupo = seccion.rawValue }
                }
            }
        }
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        guard grupo != "Todos" else { return [] }
        let titulo = GrupoHarness(rawValue: grupo).map(tituloGrupo) ?? grupo
        return [FiltroActivoBrida(id: "grupo", titulo: titulo) { grupo = "Todos" }]
    }

    /// Los que no están en este Mac: buscarlos, instalarlos o dejar su conexión preparada.
    private var masProgramas: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            filtros
            if modoVista == .rejilla, detalleAbierto, let harness = harnessSeleccionado,
               !instalados.contains(where: { $0.harness == harness.id }) {
                PanelBrida(titulo: harness.nombre, detalle: harness.protocolo.etiqueta) {
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        detalleConexion(harness, version: nil)
                        resultado
                    }
                }
            }
            listaHarnesses
        }
    }

    private var listaHarnesses: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            ForEach(GrupoHarness.allCases) { seccion in
                let filas = harnesses(en: seccion)
                if !filas.isEmpty {
                    if modoVista == .lista {
                        PanelBrida(titulo: tituloGrupo(seccion)) {
                            PorPiezas(espacio: 0) {
                                ForEach(Array(filas.enumerated()), id: \.element.id) { indice, harness in
                                    VStack(alignment: .leading, spacing: 0) {
                                        if indice > 0 { ReglaBrida() }
                                        filaHarness(harness, enRejilla: false)
                                        if abierto(harness) {
                                            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                                                detalleConexion(harness, version: nil)
                                                resultado
                                            }
                                            .padding(.leading, FilaProgramaCatalogo.sangria)
                                            .padding(.bottom, Estilo.espacioTarjeta)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                            Text(tituloGrupo(seccion)).font(Estilo.tituloPanel).foregroundStyle(Estilo.texto)
                                .accessibilityAddTraits(.isHeader)
                            PorPiezas(en: RejillaFilasIguales(
                                minimo: DisposicionCatalogoHarnesses.minimoTarjeta,
                                espacio: densidadVista.aire,
                                maximoColumnas: DisposicionCatalogoHarnesses.maximoColumnas
                            )) {
                                ForEach(filas) { harness in filaHarness(harness, enRejilla: true) }
                            }
                        }
                    }
                }
            }
            if GrupoHarness.allCases.allSatisfy({ harnesses(en: $0).isEmpty }) {
                EstadoSinDatos(titulo: TextosZona02c.t("harness.sin-coincidencias"), causa: TextosZona02c.t("harness.sin-coincidencias-ayuda"), esError: false) {
                    filtro = ""
                    grupo = "Todos"
                }
            }
        }
    }

    private func abierto(_ harness: HarnessDefinicion) -> Bool { detalleAbierto && harness.id == harnessID }

    private func permiteInstalar(_ harness: HarnessDefinicion) -> Bool {
        if case .guiaOficial = harness.instalacion { return false }
        return !harness.instalacion.orden.ejecutable.isEmpty
    }

    @ViewBuilder
    private func filaHarness(_ harness: HarnessDefinicion, enRejilla: Bool) -> some View {
        let deteccion = detecciones.first { $0.id == harness.id }?.estado
        let instalado = deteccion?.estaInstalado == true
        let fila = FilaProgramaCatalogo(
            harness: harness, version: instalado ? deteccion?.versionVisible : nil, abierta: abierto(harness),
            instalar: permiteInstalar(harness) && !instalado
                ? { confirmarInstalacion(harness) } : nil,
            ocupada: detectando || instalando.contains(harness.id), instalando: instalando.contains(harness.id),
            alternarDetalle: { alternarDetalle(harness) })
        if enRejilla {
            // Contrato de RejillaFilasIguales (DESIGN.md §rejilla): la tarjeta llena la altura de su fila.
            fila.padding(.horizontal, Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .cajaBrida()
        } else {
            fila
        }
    }

    private func alternarDetalle(_ harness: HarnessDefinicion) {
        let cerrar = detalleAbierto && harnessID == harness.id
        elegir(harness.id)
        detalleAbierto = !cerrar
    }

    private func perfil(de harness: HarnessDefinicion) -> PerfilConfiguracionHarness? {
        guard let modelo = modeloSeleccionado, let endpointURL = endpointPerfil(harness) else { return nil }
        return ConstructorPerfilHarness.construir(harness: harness, modelo: modelo, endpoint: endpointURL, api: api,
                                                  admiteHerramientas: esHerramientaVerificada)
    }

    /// Qué cambia al conectar un programa, cómo se abre después y, si no se puede, por qué.
    @ViewBuilder
    private func detalleConexion(_ harness: HarnessDefinicion, version: EstadoDeteccionHarness?) -> some View {
        let perfil = perfil(de: harness)
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text("\(harness.protocolo.etiqueta) · \(harness.instalacion.resumen)")
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            if case let .instalado(version, ruta)? = version {
                Text([version, ruta].compactMap(\.self).joined(separator: " · "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.middle)
            }
            if !harness.conexion.esConectable {
                sinConexion(harness)
            } else if modeloSeleccionado == nil {
                Text(TextosZona02c.t("harness.sin-modelo-chat"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else if endpointPerfil(harness) == nil {
                Text(ApiUnificadaHarness.atiende(harness.protocolo) ? ErrorApiUnificadaHarness.faltaOrden.localizedDescription
                    : TextosZona02c.t("harness.introduce-endpoint"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let perfil {
                if modeloSeleccionado?.trabajando == true {
                    Text(TextosZona02c.t("harness.otra-sesion"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(TextosZona02c.t("harness.conectar-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if let detalle = perfil.detalle {
                    Text(detalle)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !instalados.contains(where: { $0.harness == harness.id }) {
                    Button(TextosZona02c.t("harness.conectar"), action: conectar).buttonStyle(.bridaSecundario)
                }
            } else {
                sinConexion(harness)
            }
            avanzado(harness, perfil: perfil)
        }
    }

    /// Lo que solo hace falta para revisar o depurar la conexión.
    @ViewBuilder
    private func avanzado(_ harness: HarnessDefinicion, perfil: PerfilConfiguracionHarness?) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if harness.conexion.esConectable, let perfil {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    Button(TextosZona02c.t("harness.preparar-diff"), action: preparar)
                        .buttonStyle(.bridaSecundario)
                    if ApiUnificadaHarness.atiende(harness.protocolo) {
                        Button(probandoConexion ? TextosZona02c.t("harness.probando-conexion")
                                                : TextosZona02c.t("harness.probar-conexion")) { probarConexion(harness) }
                            .buttonStyle(.bridaSecundario)
                            .disabled(probandoConexion || modeloSeleccionado == nil)
                            .accessibilityHint(TextosZona02c.t("harness.probar-ayuda"))
                    }
                }
                if let plan, plan.harnessID == harness.id {
                    diffPanel(plan.lineasDiff)
                    Button(TextosZona02c.t("harness.aplicar-cambios"), action: aplicarPlan)
                        .buttonStyle(.bridaSecundario)
                }
                Text(TextosZona02c.t("harness.archivo", perfil.archivoRelativo))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                if let comando = perfil.comandoInicio {
                    Text(TextosZona02c.t("harness.inicia-con", comando))
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        .seleccionBrida()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            estadoInvocacion(harness.invocacionMaquina)
            if let ficha = harness.fichaCompatibilidad {
                fichaCompatibilidadVista(ficha)
            }
        }
    }

    private func sinConexion(_ harness: HarnessDefinicion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(motivoNoConfigurable(harness))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02c.t("harness.guia-oficial", harness.documentacion.absoluteString))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .seleccionBrida()
        }
    }

    private func estadoInvocacion(_ perfil: InvocacionMaquinaHarness) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                InsigniaBrida(perfil.estado.etiqueta, tono: tonoInvocacion(perfil.estado))
                Text(perfil.modoHeadless)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Text(TextosZona02c.t("harness.modelo-local-conexion", perfil.conexionLocal))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            DesplegableBrida(TextosZona02c.t("harness.mcp-eventos-titulo")) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02c.t("harness.eventos", perfil.salidaEventos))
                    Text(TextosZona02c.t("harness.mcp-externo", perfil.mcpExterno))
                    Text(TextosZona02c.t("harness.cancelacion", perfil.cancelacion))
                    Text(perfil.evidenciaCLI)
                    Text(perfil.pruebaToolCall)
                }
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Estilo.espacioMicro)
            }
            .accessibilityHint(TextosZona02c.t("harness.mcp-eventos-ayuda"))
        }
        .padding(.vertical, Estilo.espacioControl)
        .padding(.horizontal, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    private func fichaCompatibilidadVista(_ ficha: FichaCompatibilidadHarness) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InsigniaBrida(TextosZona02c.t("harness.ficha-compatibilidad"), tono: .neutro)
            Text(TextosZona02c.t("harness.protocolo", ficha.protocolo))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Text(ficha.estadoEvidencia)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            DesplegableBrida(TextosZona02c.t("harness.capacidades-titulo")) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02c.t("harness.capacidades", ficha.capacidades))
                    Text(TextosZona02c.t("harness.permisos", ficha.modeloPermisos))
                    Text(TextosZona02c.t("harness.conexion-local", ficha.metodoConexionLocal))
                    ForEach(ficha.fuentesOficiales, id: \.self) { fuente in
                        Text(TextosZona02c.t("harness.fuente", fuente))
                            .font(Estilo.procedencia)
                            .seleccionBrida()
                    }
                }
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Estilo.espacioMicro)
            }
            .accessibilityHint(TextosZona02c.t("harness.capacidades-ayuda"))
        }
        .padding(.vertical, Estilo.espacioControl)
        .padding(.horizontal, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    private func tonoInvocacion(_ estado: EstadoInvocacionMaquinaHarness) -> InsigniaBrida.Tono {
        switch estado {
        case .documentada, .noApta, .pendiente: .desconocido
        }
    }

    private func diffPanel(_ lineas: [String]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ForEach(Array(lineas.enumerated()), id: \.offset) { elemento in
                Text(elemento.element).font(Estilo.mono(12)).foregroundStyle(Estilo.estadoActivo)
            }
        }
        .padding(Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.relleno, in: Estilo.forma(.control))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02c.t("harness.diff-accesible", lineas.joined(separator: ", ")))
    }

    /// Solo los que no están ya arriba.
    private func coincidencias(en grupo: GrupoHarness) -> [HarnessDefinicion] {
        let otros = Set(reparto.otros)
        return CatalogoHarnesses.en(grupo: grupo).filter { otros.contains($0.id) }.filter { harness in
            let consulta = filtro.trimmingCharacters(in: .whitespacesAndNewlines)
            let coincideFiltro = consulta.isEmpty ||
                harness.nombre.localizedCaseInsensitiveContains(consulta) ||
                harness.id.localizedCaseInsensitiveContains(consulta) ||
                harness.protocolo.etiqueta.localizedCaseInsensitiveContains(consulta)
            return coincideFiltro
        }
    }

    private func harnesses(en seccion: GrupoHarness) -> [HarnessDefinicion] {
        guard grupo == "Todos" || grupo == seccion.rawValue else { return [] }
        return coincidencias(en: seccion)
    }

    private var totalCoincidentes: Int {
        GrupoHarness.allCases.reduce(0) { $0 + coincidencias(en: $1).count }
    }

    private var harnessesVisibles: Int {
        guard let grupoElegido = GrupoHarness(rawValue: grupo) else { return totalCoincidentes }
        return coincidencias(en: grupoElegido).count
    }

    private func tituloGrupo(_ seccion: GrupoHarness) -> String {
        switch seccion {
        case .terminal: return TextosZona02c.t("harness.grupo.terminal")
        case .editor: return TextosZona02c.t("harness.grupo.editor")
        case .agentes: return TextosZona02c.t("harness.grupo.agentes")
        }
    }

    private var textoRecuento: String {
        FormatoNumeros.plural(harnessesVisibles, TextosZona02c.t("harness.recuento-uno"), TextosZona02c.t("harness.recuento-varios"))
    }

    /// Modelos del inventario con sus modalidades declaradas; alimenta la preselección de chat.
    private var filasModelos: [(modelo: ModeloSnapshot, modalidades: [String])] {
        (almacen.inventario.valor ?? []).map { (modelo: $0.modelo, modalidades: $0.modalidades) }
    }

    /// Cambia cuando el inventario cambia de forma que afecta a la preselección (llegada, carga, parada).
    private var clavesInventario: [String] {
        (almacen.inventario.valor ?? []).map { "\($0.id)|\($0.modelo.activo)|\($0.modelo.trabajando)" }
    }

    /// Escribir en el campo marca la interacción del usuario; el rellenado por programa no.
    private var endpointEditable: Binding<String> {
        Binding(get: { estadoEndpoint.endpoint }, set: { estadoEndpoint.escribir($0) })
    }

    private var endpointNormalizado: String {
        var valor = estadoEndpoint.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while valor.hasSuffix("/") { valor.removeLast() }
        return valor
    }

    private var urlEndpointValida: URL? {
        guard let url = URL(string: endpointNormalizado),
              let componentes = URLComponents(url: url, resolvingAgainstBaseURL: false),
              componentes.scheme == "http",
              let host = componentes.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
              componentes.user == nil, componentes.password == nil,
              componentes.query == nil, componentes.fragment == nil,
              componentes.path.hasSuffix("/v1") else { return nil }
        return url
    }

    private func seleccionarModeloInicial() {
        guard modeloID.isEmpty else { return }
        modeloID = SeleccionModeloHarness.inicial(entre: filasModelos) ?? ""
    }

    private var endpointDelModelo: String {
        SeleccionModeloHarness.endpoint(de: modeloSeleccionado, instancias: almacen.harnesses.valor ?? [])
    }

    /// Lo que se dijo de otro programa no vale para este.
    private func elegir(_ id: String) {
        guard harnessID != id else { return }
        harnessID = id
        detalleAbierto = false
        plan = nil
        mensaje = nil
        error = nil
    }

    /// Rellenado por programa: no marca la interacción del usuario.
    private func sincronizarEndpoint() {
        estadoEndpoint.rellenar(endpointDelModelo)
    }

    @ViewBuilder
    private func estadoModeloVista(_ modelo: ModeloSnapshot) -> some View {
        if modelo.trabajando {
            InsigniaBrida(TextosZona02c.t("harness.trabajando"), tono: .trabajando)
        } else if modelo.activo {
            InsigniaBrida(TextosZona02c.t("harness.cargado"), tono: .activo)
        } else {
            Text(TextosZona02c.t("harness.parado")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private func actualizarDetecciones() async {
        detectando = true
        defer { detectando = false }
        actualizarApi()
        detecciones = await detector()
        leerConexiones()
    }

    private func leerConexiones() {
        do {
            conexiones = try ContextoOrdenApp.conector(hogar: hogarConfiguracionHarness, entorno: ProcessInfo.processInfo.environment,
                                                 almacen: perfiles).conexiones()
            if let conexiones { alLeerConexiones(conexiones) }
        } catch {
            conexiones = conexiones ?? []
            self.error = error.localizedDescription
        }
    }

    private func actualizarApi() {
        let control = ResolvedorEjecutables.rutaModelosControl().map { URL(filePath: $0) }
            ?? ResolvedorEjecutables.ordenPropia("modelos-control")
        api = try? ApiUnificadaHarness.vigente(control: control, carpetaEstado: RaizEstadoBrida.delProceso)
    }

    /// Claude Code y Codex hablan con la API unificada; los demás, con el servidor elegido arriba.
    private func endpointPerfil(_ harness: HarnessDefinicion) -> URL? {
        ApiUnificadaHarness.atiende(harness.protocolo) ? api?.base : urlEndpointValida
    }

    private func probarConexion(_ harness: HarnessDefinicion) {
        actualizarApi()
        guard let modeloSeleccionado, let api else { return }
        probandoConexion = true
        mensaje = nil
        error = nil
        Task {
            defer { probandoConexion = false }
            do {
                _ = try await ServicioPruebaUnificadaHarness.probar(protocolo: harness.protocolo, modelo: modeloSeleccionado, api: api)
                mensaje = TextosZona02c.t("harness.conexion-probada", harness.nombre)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func probar() {
        // «Probar» siempre cuenta como interacción; con el endpoint inválido no se envía nada.
        guard let modeloSeleccionado,
              estadoEndpoint.pulsarProbar(endpointValido: urlEndpointValida != nil) else { return }
        probando = true
        resultadoPrueba = nil
        mensaje = nil
        error = nil
        Task {
            defer { probando = false }
            do {
                resultadoPrueba = try await ServicioPruebaEndpointHarness.probar(endpoint: endpointNormalizado,
                                                                                   modelo: modeloSeleccionado)
                mensaje = TextosZona02c.t("harness.endpoint-verificado")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func preparar() {
        actualizarApi()
        guard let harnessSeleccionado, let modeloSeleccionado,
              let endpointURL = endpointPerfil(harnessSeleccionado),
              let perfil = ConstructorPerfilHarness.construir(harness: harnessSeleccionado,
                                                              modelo: modeloSeleccionado,
                                                              endpoint: endpointURL, api: api,
                                                              admiteHerramientas: esHerramientaVerificada) else {
            error = TextosZona02c.t("harness.error-sin-perfil")
            return
        }
        do {
            plan = try perfiles.preparar(harnessID: harnessSeleccionado.id, perfil: perfil)
            mensaje = TextosZona02c.t("harness.diff-preparado")
            error = nil
        } catch {
            self.error = error.localizedDescription
            plan = nil
        }
    }

    private func abrir(_ estado: EstadoConexionPersona) {
        mensaje = nil
        error = nil
        guard abriendo == nil else { return }
        if terminal == .brida, estado.harness == AperturaPrograma.principal,
           secciones?.abrirTrabajar(PeticionTrabajar(modelo: modeloID), origen: .brida) == true { return }
        abriendo = estado.harness
        Task {
            defer { abriendo = nil }
            do {
                let apertura = AperturaPrograma(terminal: terminal)
                let sitio = if estado.harness == AperturaPrograma.principal {
                    try await apertura.abrirPrincipal(modelo: modeloID, cliente: almacen.cliente)
                } else {
                    try await apertura.abrir(estado)
                }
                mensaje = sitio.texto(estado.nombre)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Un clic: prepara los cambios y los aplica. Se puede deshacer con el botón que aparece al lado.
    private func conectar() {
        preparar()
        if plan != nil { aplicarPlan() }
    }

    private func aplicarPlan() {
        guard let plan, plan.harnessID == harnessID else { return }
        do {
            switch try perfiles.aplicar(plan, automatica: false) {
            case let .archivo(ruta):
                mensaje = TextosZona02c.t("harness.perfil-independiente-escrito", ruta)
            case let .claves(_, respaldo?, _):
                mensaje = TextosZona02c.t("harness.perfil-anadido-copia", respaldo)
            case .claves:
                mensaje = TextosZona02c.t("harness.perfil-anadido")
            case nil:
                mensaje = TextosZona02c.t("harness.eleccion-guardada")
            }
            leerConexiones()
            self.plan = nil
            error = nil
        } catch {
            self.error = error.localizedDescription
            leerConexiones()
        }
    }

    /// Un perfil con carpeta propia guarda también conversaciones: se pregunta antes de borrarlas.
    private func pedirDeshacer(_ harness: HarnessDefinicion) {
        do {
            guard let carpeta = try perfiles.carpetaPropia(de: harness.id) else { return deshacer(harness) }
            harnessPendienteDesconexion = harness
            carpetaPendienteDesconexion = carpeta
            mostrarConfirmacionDesconexion = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deshacer(_ harness: HarnessDefinicion) {
        do {
            switch try perfiles.deshacer(harnessID: harness.id) {
            case let .archivo(ruta):
                mensaje = TextosZona02c.t("harness.perfil-retirado", ruta)
            case let .claves(_, _, rutas):
                mensaje = TextosZona02c.t("harness.claves-retiradas", String(rutas))
            }
            leerConexiones()
            plan = nil
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func instalar(_ harness: HarnessDefinicion) async {
        guard !instalando.contains(harness.id) else { return }
        instalando.insert(harness.id)
        mensaje = TextosZona02c.t("harness.instalacion-iniciada", harness.instalacion.resumen)
        error = nil
        defer { instalando.remove(harness.id) }
        do {
            let resultado = try await InstaladorHarness.instalar(harness)
            if resultado.correcto {
                mensaje = TextosZona02c.t("harness.instalacion-correcta", resultado.resumenVisible)
                await actualizarDetecciones()
            } else {
                error = TextosZona02c.t("harness.instalacion-error", resultado.resumenVisible, String(resultado.codigoSalida))
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func confirmarInstalacion(_ harness: HarnessDefinicion) {
        harnessPendienteInstalacion = harness
        mostrarConfirmacionInstalacion = true
    }

    private func comandoInstalacion(_ harness: HarnessDefinicion) -> String {
        let orden = harness.instalacion.orden
        return ([orden.ejecutable] + orden.argumentos).joined(separator: " ")
    }

    private func motivoNoConfigurable(_ harness: HarnessDefinicion) -> String {
        switch harness.conexion {
        case let .noDocumentado(motivo): return motivo
        case let .necesitaSandbox(motivo): return motivo
        case .gestionadoPorBrida: return TextosZona02c.t("harness.detalle.gestionado")
        case .perfilLocal:
            if ["crush", "kilo", "zed"].contains(harness.id), modeloSeleccionado?.contexto == nil {
                return TextosZona02c.t("harness.motivo-sin-contexto")
            }
            return TextosZona02c.t("harness.motivo-datos-insuficientes")
        }
    }

    private var perfiles: AlmacenPerfilesHarness {
        AlmacenPerfilesHarness(hogar: hogarConfiguracionHarness, soporte: soporteConfiguracionHarness)
    }

    private var hogarConfiguracionHarness: URL {
        AlmacenBrida.hogarConfiguracionHarness()
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    private var soporteConfiguracionHarness: URL {
        // Si hay hogar de pruebas (bundle de pruebas o proceso XCTest/swift-testing), nunca el real.
        if AlmacenBrida.hogarConfiguracionHarness() != nil {
            return hogarConfiguracionHarness.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? hogarConfiguracionHarness.appending(path: "Library/Application Support", directoryHint: .isDirectory)
    }

    @ViewBuilder
    private func textoEstado(_ texto: String, esError: Bool) -> some View {
        Text(texto)
            .font(Estilo.ayuda)
            .foregroundStyle(esError ? Estilo.estadoError : Estilo.estadoActivo)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(texto)
    }
}

/// Un programa que aún no está en este Mac: quién es y un botón. La fila entera abre sus detalles.
struct FilaProgramaCatalogo: View {
    /// Donde empieza el nombre: los detalles se alinean con él.
    static let sangria: CGFloat = 36 + 12

    let harness: HarnessDefinicion
    let version: String?
    let abierta: Bool
    /// `nil`: ya está, o solo se instala siguiendo su guía.
    let instalar: (() -> Void)?
    let ocupada: Bool
    let instalando: Bool
    let alternarDetalle: () -> Void

    private var nota: String? {
        if harness.conexion.causaIncompatibilidadLocal != nil { return TextosZona02c.t("harness.no-compatible") }
        return insigniaGestion(harness) ?? version
    }

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Button(action: alternarDetalle) {
                HStack(alignment: .center, spacing: 12) {
                    LogoHarness(id: harness.id, nombre: harness.nombre)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(harness.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1)
                        if let nota {
                            Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    IconoPixel(abierta ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                }
                .padding(.vertical, Estilo.espacioControl)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityElement(children: .combine)
            .accessibilityHint(TextosZona02c.t(abierta ? "harness.ocultar-detalles" : "harness.detalles"))
            if let instalar {
                Button(TextosZona02c.t(instalando ? "harness.instalando" : "harness.instalar"), action: instalar)
                    .buttonStyle(.bridaSecundario)
                    .disabled(ocupada)
                    .accessibilityLabel(TextosZona02c.t("harness.instalar-cual", harness.nombre))
            }
        }
    }
}

struct LogoHarness: View {
    let id: String
    let nombre: String

    private var marca: String {
        switch id {
        case "pi-puro": "π"
        case "omp": "OMP"
        case "opencode": "OC"
        case "aider": "A"
        case "goose": "G"
        case "crush": "C"
        case "openhands": "OH"
        case "hermes": "H"
        case "openclaw": "OCW"
        case "gentle-shell": "GS"
        case "gentle-ai": "GA"
        case "continue": "CN"
        case "cline": "CL"
        case "roo-code": "R"
        case "kilo": "K"
        case "zed": "Z"
        default: String(nombre.prefix(2)).uppercased()
        }
    }

    private var logoEmpaquetado: NSImage? {
        ResolverLogoHarness.imagen(id: id)
    }

    var body: some View {
        Group {
            if let logoEmpaquetado {
                let llevaPlaca = ResolverLogoHarness.conPlaca.contains(id)
                Image(nsImage: logoEmpaquetado)
                    .renderingMode(logoEmpaquetado.isTemplate ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(Estilo.texto)
                    .frame(width: 38, height: 38)
                    // Un logo opaco es su propia placa: toma la esquina del estilo.
                    .clipShape(llevaPlaca ? AnyShape(Estilo.forma(.panel)) : AnyShape(Rectangle()))
                    .overlay {
                        if llevaPlaca { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
                    }
                    .accessibilityHidden(true)
            } else {
                Text(marca)
                    .font(Estilo.mono(14))
                    .foregroundStyle(Estilo.textoEnfasis)
                    .frame(width: 38, height: 38)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
                    .accessibilityHidden(true)
            }
        }
    }
}

/// SwiftPM procesa la carpeta de recursos y aplana los PNG en el bundle. El
/// lector acepta también la carpeta original y el bundle anidado de la app,
/// sin depender de Bundle.module en el ejecutable ni fallar si falta.
enum ResolverLogoHarness {
    /// Logos monocromos sobre fondo transparente: se renderizan como plantilla
    /// para conservar el contraste en modo claro y oscuro.
    static let monocromos: Set<String> = [
        "cline", "codex", "goose", "hermes", "kilo", "opencode", "roo-code",
    ]

    /// Harnesses cuyos PNG oficiales son opacos: toman la esquina y el borde de una caja del estilo.
    static let conPlaca: Set<String> = [
        "aider", "continue", "crush", "omp", "openclaw", "zed",
    ]

    /// Las ya leídas: cada fila pide la suya cada vez que se dibuja.
    private static var leidas: [String: NSImage] = [:]

    static func imagen(id: String, bundle: Bundle = .main) -> NSImage? {
        let clave = "\(bundle.bundlePath)|\(id)"
        if let leida = leidas[clave] { return leida }
        guard let url = url(id: id, bundle: bundle),
              let imagen = NSImage(contentsOf: url) else { return nil }
        imagen.isTemplate = monocromos.contains(id)
        leidas[clave] = imagen
        return imagen
    }

    static func url(id: String, bundle: Bundle = .main) -> URL? {
        guard !id.isEmpty, id.utf8.allSatisfy({
            ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
        }) else { return nil }
        let nombre = "harness-\(id)"
        if let url = bundle.url(forResource: nombre, withExtension: "png", subdirectory: "HarnessLogos")
            ?? bundle.url(forResource: nombre, withExtension: "png") {
            return url
        }
        if let url = Bundle.module.url(forResource: nombre, withExtension: "png") {
            return url
        }
        guard let recursos = bundle.resourceURL else { return nil }
        let rutas = [
            recursos.appending(path: "GestorModelos_GestorModelos.bundle/Contents/Resources/\(nombre).png"),
            recursos.appending(path: "GestorModelos_GestorModelos.bundle/\(nombre).png"),
        ]
        return rutas.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
