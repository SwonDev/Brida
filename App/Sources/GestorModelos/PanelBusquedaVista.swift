//
//  PanelBusquedaVista.swift — paleta de acciones ⌘K
//
//  Una sola superficie para buscar secciones, modelos, creaciones y acciones. Cada fila enseña lo que es (su logo, su
//  imagen, los colores de su estilo) y el pie dice lo que se puede hacer con la elegida y con qué teclas, sin abrir
//  otro menú. Lo que no se encuentra se puede buscar por significado o preguntar al Asistente con lo ya escrito.
//

import AppKit
import GestorModelosCore
import SwiftUI

@MainActor
func ejecutarAccionPaleta(_ accion: AccionPaleta, estado: EstadoSecciones,
                          preferencias: PreferenciasApp,
                          cliente: BackendCliente = BackendCliente(),
                          buscarSemantico: @MainActor (String) -> Void) {
    switch accion {
    case .alternarNavegacion:
        estado.seleccionarColumnas(estado.columnas == .detailOnly ? .all : .detailOnly)
    case let .vista(modo):
        estado.persistirModoVistaCivitai(modo)
    case let .tema(tema):
        preferencias.elegir(tema)
    case let .preguntar(texto):
        // Sin enviarlo y sin pisar lo que hubiera a medio escribir: la persona lo ve y decide.
        let chat = AlmacenChatVLM.paraEsteMac()
        chat.texto = chat.texto.isEmpty ? texto : "\(chat.texto)\n\(texto)"
        estado.abrirAsistente(.vision)
    case let .buscarSignificado(texto):
        if let semantica = Seccion.todasPorId["semantica"] { estado.seleccionar(semantica) }
        buscarSemantico(texto)
    case let .trabajarCon(modelo):
        TrabajarConModelo.abrir(modelo, terminal: preferencias.terminal, estado: estado, cliente: cliente)
    case let .sesionTrabajar(id):
        estado.abrirTrabajar(sesion: id)
    case let .conversacion(id):
        estado.abrirAsistente(.vision)
        AperturaChatBrida.abrir(id: id)
    case let .guardadoX(id):
        estado.abrirGuardadoDeX(id)
    case let .utilidad(id):
        ArranqueBarraBrida.mostrarUtilidad(id)
    }
}

struct PanelBusquedaVista: View {
    private enum AccionRapida {
        case liberarRAM
        case buscarActualizaciones
        case modelo(String, OperacionModelo)
    }

    @Environment(AlmacenApp.self) private var almacen
    @Environment(PanelGlobal.self) private var panel
    @Environment(EstadoSecciones.self) private var estado
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(AlmacenExplorador.self) private var explorador: AlmacenExplorador?
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?
    @Environment(\.openWindow) private var openWindow
    @State private var contexto = ContextoFichasUniversal.compartido
    @State private var foco = false
    @State private var hayBarra = ArranqueBarraBrida.hayBarra
    /// La fila elegida y lo que se buscaba entonces: con otra búsqueda vuelve a mandar la primera.
    @State private var elegida: (id: String, consulta: String)?
    /// Veces que se ha movido con las flechas.
    @State private var saltos = 0
    @State private var elegidaALaVista = ElegidaALaVista()
    @State private var puntero = SeguimientoPuntero()
    @State private var anunciador = AnunciadorLista()
    @State private var catalogo = CatalogoVivoPaleta<ClaveCatalogoPaleta>()
    /// Lo guardado de X, ya preparado para comparar. Va aparte: pueden ser miles.
    @State private var guardadosX: [EntradaBuscable] = []
    @State private var monitor: Any?
    @State private var actualizaciones = AlmacenActualizaciones()
    @State private var mostrarEstadoActualizaciones = false
    @State private var liberacionRAM = EstadoLiberacionRAM.compartido
    @State private var confirmarLiberacionRAM = false
    @State private var flujoAccionModelo: FlujoAccionesModelo?
    @State private var preparandoAccionModelo = false
    @State private var resultadoAccionModelo: ResultadoAccionModelo?
    @State private var mensajeAccionModelo: String?

    private var consulta: String { panel.consulta }

    private var hayConsulta: Bool { !IndiceAjustes.normalizar(consulta).isEmpty }

    /// Filtro local inmediato. Con la caja vacía se ofrece adónde ir (lo reciente, las secciones
    /// y los modelos); las acciones, los estilos y las creaciones aparecen al escribir.
    private func grupos() -> [GrupoPaleta] {
        let filtradas = hayConsulta
            // Las sesiones, aparte: cambian sin que cambie nada de lo que decide el catálogo.
            ? CatalogoPaleta.filtrar(consulta, en: catalogo.buscables(clave, construir: todo) + (deTrabajar + deConversaciones).map { EntradaBuscable($0) })
                + CatalogoPaleta.filtrar(consulta, en: guardadosX, limite: Self.maximoGuardadosX)
            : catalogo.destinos(clave) {
                CatalogoPaleta.destinos(modelos: almacen.inventario.valor ?? [], atajo: atajo, cargado: cargado)
            }
        let recientes = RecientesPaleta.leer(estado.defaults)
        var grupos = CatalogoPaleta.grupos(filtradas, recientes: recientes, hayConsulta: hayConsulta)
            .enumerated().map { indice, filas in
                let deReciente = !hayConsulta && indice == 0 && filas.first.map { recientes.contains($0.id) } == true
                return GrupoPaleta(titulo: deReciente ? TextosZona02b.texto("zona02b.paleta.reciente") : filas[0].familia.titulo,
                                   filas: filas)
            }
        if hayConsulta {
            grupos.append(GrupoPaleta(titulo: TextosZona02b.texto("zona02b.paleta.con-lo-escrito"),
                                      filas: CatalogoPaleta.conLoEscrito(consulta)))
        }
        return grupos
    }

    /// De qué depende el catálogo: con lo mismo, no se rehace.
    private var clave: ClaveCatalogoPaleta {
        let modelos = almacen.inventario.valor ?? []
        return ClaveCatalogoPaleta(
            modelos: modelos.map(\.id), cargados: Set(modelos.filter(cargado).map(\.id)),
            enCurso: Set(modelos.filter { almacen.estadoDeCarga($0.modelo).enCurso }.map(\.id)),
            generaciones: contexto.galeria.elementos.map(\.jobId), atajos: preferencias.atajos.asignaciones, hayBarra: hayBarra)
    }

    private func atajo(_ id: String) -> String? { preferencias.atajos.combinacion(de: id)?.visible }
    private func cargado(_ fila: FilaModelo) -> Bool { almacen.estadoDeCarga(fila.modelo).estaCargado }

    /// Lo que se encuentra al escribir.
    private func todo() -> [EntradaPaleta] {
        CatalogoPaleta.entradas(modelos: almacen.inventario.valor ?? [], generaciones: contexto.galeria.elementos,
                                atajo: atajo, cargado: cargado)
            + accionesGlobales + comandosModelo.map(\.entrada) + (hayBarra ? CatalogoPaleta.utilidades() : [])
    }

    private var deConversaciones: [EntradaPaleta] {
        CatalogoPaleta.conversaciones(AlmacenChatVLM.paraEsteMac().conversaciones)
    }

    private static let maximoGuardadosX = 8

    private func prepararGuardadosX() async {
        let entradas = CatalogoPaleta.guardadosX(await estado.todoLoGuardadoDeX())
        let textos = await TextoBuscable.aparte(entradas.map { ($0.titulo, $0.detalle ?? "", $0.terminos) })
        guard !Task.isCancelled else { return }
        guardadosX = zip(entradas, textos).map { EntradaBuscable($0, texto: $1) }
    }

    private var deTrabajar: [EntradaPaleta] {
        guard let trabajar = AlmacenTrabajar.compartido else { return [] }
        return CatalogoPaleta.trabajar(
            modelos: almacen.modelosConversacion.map { ($0, almacen.nombreVisibleModelo($0) ?? NombreModelo.presentable($0)) },
            sesiones: (trabajar.tareasQueSeBuscan + trabajar.sesiones.map(\.datos).filter { !$0.esDeTarea } + trabajar.paraSeguir).map {
                ($0.id, trabajar.titulo($0), trabajar.carpetas.visible($0.carpeta))
            })
    }

    private func seleccionada(en filas: [EntradaPaleta]) -> EntradaPaleta? {
        guard let elegida, elegida.consulta == consulta else { return filas.first }
        return filas.first { $0.id == elegida.id } ?? filas.first
    }

    /// Cuántos hay y cuál está elegido. Lo que siempre se ofrece hacer con lo escrito no cuenta como resultado.
    private func resumenHablado() -> String? {
        guard hayConsulta else { return nil }
        let grupos = grupos()
        return Self.resumenHablado(resultados: grupos.dropLast().map(\.filas.count).reduce(0, +),
                                   elegida: seleccionada(en: grupos.flatMap(\.filas)))
    }

    static func resumenHablado(resultados: Int, elegida: EntradaPaleta?) -> String {
        let cuantos = resultados == 0 ? TextosZona02b.texto("zona02b.paleta.sin-resultados")
            : TextosZona02b.texto("zona02b.paleta.resultados", [FormatoNumeros.entero(resultados)])
        return [cuantos, elegida?.hablada].compactMap(\.self).joined(separator: ". ")
    }

    private func elegir(_ id: String) {
        if elegida?.id != id || elegida?.consulta != consulta { elegida = (id, consulta) }
    }

    private var accionesGlobales: [EntradaPaleta] {
        [
            EntradaPaleta(
                id: "accion:liberar-ram", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.001"), detalle: TextosZona02b.texto("zona02b.panelbusquedavistaswift.002"),
                visual: .icono(.uso, .accion), destino: .accion(.alternarNavegacion),
                terminos: ["memoria", TextosZona02b.texto("zona02b.panelbusquedavistaswift.003"), TextosZona02b.texto("zona02b.panelbusquedavistaswift.004")]),
            EntradaPaleta(
                id: "accion:buscar-actualizaciones", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.005"), detalle: TextosZona02b.texto("zona02b.panelbusquedavistaswift.006"),
                visual: .icono(.desactualizado, .accion), destino: .accion(.alternarNavegacion),
                terminos: [TextosZona02b.texto("zona02b.panelbusquedavistaswift.007"), TextosZona02b.texto("zona02b.panelbusquedavistaswift.008"), TextosZona02b.texto("zona02b.panelbusquedavistaswift.009")])
        ]
    }

    private var comandosModelo: [(entrada: EntradaPaleta, accion: AccionRapida)] {
        (almacen.inventario.valor ?? []).compactMap { fila in
            let estado = almacen.estadoDeCarga(fila.modelo)
            guard !estado.enCurso else { return nil }
            let cargado = estado.estaCargado
            let operacion: OperacionModelo = cargado ? .liberar : .cargar
            let verbo = cargado ? "descargar" : "cargar"
            let titulo = cargado
                ? TextosZona02b.texto("zona02b.panelbusquedavistaswift.010", [fila.modelo.nombreVisible])
                : TextosZona02b.texto("zona02b.panelbusquedavistaswift.011", [fila.modelo.nombreVisible])
            let entrada = EntradaPaleta(
                id: "\(CatalogoPaleta.prefijoComandoModelo)\(fila.id):\(verbo)", familia: .accion,
                titulo: titulo,
                detalle: cargado ? TextosZona02b.texto("zona02b.panelbusquedavistaswift.012") : TextosZona02b.texto("zona02b.panelbusquedavistaswift.013"),
                visual: .modelo(id: fila.modelo.idBackend, nombre: fila.modelo.nombreVisible),
                destino: .accion(.alternarNavegacion),
                terminos: [fila.id, fila.modelo.idBackend, fila.modelo.nombre, verbo, "modelo",
                           cargado ? TextosZona02b.texto("zona02b.panelbusquedavistaswift.014") : TextosZona02b.texto("zona02b.panelbusquedavistaswift.015")])
            return (entrada, .modelo(fila.id, operacion))
        }
    }

    private var accionesRapidas: [String: AccionRapida] {
        var resultado: [String: AccionRapida] = [
            "accion:liberar-ram": .liberarRAM,
            "accion:buscar-actualizaciones": .buscarActualizaciones
        ]
        for comando in comandosModelo { resultado[comando.entrada.id] = comando.accion }
        return resultado
    }

    var body: some View {
        // Una vez por dibujo: la lista, la fila elegida y el pie salen de la misma cuenta.
        let grupos = self.grupos()
        let elegida = seleccionada(en: grupos.flatMap(\.filas))
        VStack(alignment: .leading, spacing: 0) {
            CampoBusquedaBrida(
                texto: Binding(get: { panel.consulta }, set: { panel.consulta = $0 }),
                indicacion: TextosZona02b.texto("zona02b.panelbusquedavistaswift.016"),
                etiquetaAccesibleCampo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.017"),
                alEnviar: { hacer(0) },
                anchoMaximo: .infinity,
                focoExterno: $foco,
                protagonista: true)
                .accessibilityHint(TextosZona02b.texto("zona02b.panelbusquedavistaswift.018"))
                .padding(.horizontal, Estilo.espacioTarjeta + Estilo.espacioMicro)
                .padding(.vertical, Estilo.espacioGrupo)
            ReglaBrida(color: Estilo.bordePanel)
            // El campo y el pie primero, para escribir ya; las filas llegan de tres en tres, una tanda por fotograma.
            // La cuenta de tandas va aparte: aquí, cada una volvería a calcular los grupos.
            PorTandas(total: Self.tandas) {
                // Ya se ve entera: queda listo lo que se busca al escribir.
                Task { await catalogo.preparar(clave, construir: todo) }
            } contenido: { tanda in
                lista(tanda >= Self.tandas ? grupos : Self.primeras((tanda - 1) * 3, de: grupos), elegida: elegida)
            }
            estadoAccionesRapidas
                .padding(.horizontal, Estilo.espacioTarjeta)
                .padding(.bottom, Estilo.espacioControl)
            ReglaBrida(color: Estilo.bordePanel)
            PiePaleta(entrada: elegida, acciones: elegida.map(acciones(de:)) ?? [])
        }
        // De borde a borde de su hoja: el aire lo pone cada parte.
        .padding(-Estilo.espacioSeccion)
        .frame(minWidth: 520, idealWidth: 712, maxWidth: .infinity, minHeight: 400, idealHeight: 560, maxHeight: 660)
        .onAppear {
            foco = true
            instalarMonitor()
            puntero.empezar(elegir)
        }
        .task { await prepararGuardadosX() }
        .onDisappear {
            quitarMonitor()
            puntero.parar()
            anunciador.callar()
            foco = false
        }
        .onChange(of: panel.consulta) { _, _ in anunciador.haEscrito(resumenHablado) }
        .hojaBrida(item: Binding(
            get: { flujoAccionModelo?.solicitud },
            set: { if $0 == nil { flujoAccionModelo?.solicitud = nil } }
        ), titulo: flujoAccionModelo?.solicitud.map { TextosZona02b.texto("zona02b.panelbusquedavistaswift.021", [String(describing: ($0.operacion.titulo))]) }
                    ?? TextosZona02b.texto("zona02b.panelbusquedavistaswift.022"), anchoMaximo: 560) { solicitud in
            if let flujo = flujoAccionModelo {
                ConfirmacionAccionVista(solicitud: solicitud) { confirmacion in
                    await flujo.confirmar(confirmacion)
                    guard flujoAccionModelo === flujo else { return }
                    resultadoAccionModelo = flujo.resultado
                    if flujo.resultado?.estado == .aplicado {
                        await actualizarDatosTrasAccionPaleta(almacen)
                    }
                }
            }
        }
        .dialogoBrida(
            TextosZona02b.texto("zona02b.panelbusquedavistaswift.001"),
            isPresented: $confirmarLiberacionRAM,
            mensaje: TextosZona02b.texto("zona02b.panelbusquedavistaswift.023"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.001"), destructiva: true) {
                Task {
                    await liberacionRAM.ejecutar()
                    if let resultado = liberacionRAM.resultado, case .correcto = resultado {
                        await actualizarDatosTrasAccionPaleta(almacen)
                    }
                }
            }
        )
        .task {
            await almacen.cargarSiHaceFalta(.inventario)
            await AlmacenChatVLM.paraEsteMac().cargar()
            if contexto.galeria.elementos.isEmpty {
                await contexto.galeria.preparar()
                await contexto.galeria.recargar()
            }
        }
    }

    /// Las que se ven sin desplazar, y con la última tanda todas.
    private static let tandas = 6

    private static func primeras(_ cuantas: Int, de grupos: [GrupoPaleta]) -> [GrupoPaleta] {
        var quedan = cuantas
        return grupos.compactMap { grupo in
            guard quedan > 0 else { return nil }
            defer { quedan -= grupo.filas.count }
            return GrupoPaleta(titulo: grupo.titulo, filas: Array(grupo.filas.prefix(quedan)))
        }
    }

    private func lista(_ grupos: [GrupoPaleta], elegida: EntradaPaleta?) -> some View {
        ScrollViewReader { lector in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(grupos) { grupo in
                        EtiquetaBrida(grupo.titulo)
                            .padding(.horizontal, Estilo.espacioGrupo)
                            .padding(.top, Estilo.espacioGrupo)
                            .padding(.bottom, Estilo.espacioMicro)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(grupo.filas) { entrada in
                            FilaPaleta(entrada: entrada, seleccionada: entrada.id == elegida?.id) { ejecutar(entrada) }
                                .onHover { puntero.atender($0, entrada.id) }
                                .fila(entrada.id, elegida: entrada.id == elegida?.id, en: elegidaALaVista)
                        }
                    }
                }
                .padding(.horizontal, Estilo.espacioControl)
                .padding(.bottom, Estilo.espacioGrupo)
            }
            .barrasBrida()
            .frame(maxHeight: .infinity)
            // Solo las flechas desplazan la lista: con el puntero, la fila ya se está viendo.
            .onChange(of: saltos) { _, _ in
                guard let id = self.elegida?.id else { return }
                // La primera, con el rótulo de su grupo.
                if id == grupos.first?.filas.first?.id { return lector.scrollTo(id, anchor: .bottom) }
                elegidaALaVista.ensenar(id, siFalta: { lector.scrollTo(id) })
            }
            .onChange(of: panel.consulta) { _, _ in
                if let primera = grupos.first?.filas.first { lector.scrollTo(primera.id, anchor: .bottom) }
            }
        }
    }

    // MARK: - Lo que se puede hacer con una fila

    /// Hasta tres: Retorno, ⌘↩ y ⌥↩. La primera es la de pulsar la fila.
    private func acciones(de entrada: EntradaPaleta) -> [AccionPaletaPie] {
        func texto(_ clave: String) -> String { TextosZona02b.texto("zona02b.paleta.\(clave)") }
        switch entrada.destino {
        case let .seccion(id):
            var acciones = [AccionPaletaPie(titulo: texto("ir")) { ejecutar(entrada) }]
            if let superficie = Self.ventanas[id], RestauracionBrida.compartida.hayHuecoTrabajo {
                acciones.append(AccionPaletaPie(titulo: texto("en-otra-ventana")) {
                    AperturaVentanaTrabajo.abrir(IdVentanaTrabajo.nueva(superficie), con: openWindow)
                    panel.abierto = false
                })
            }
            return acciones
        case let .ficha(ficha) where ficha.tipo == .modelo:
            var acciones = [AccionPaletaPie(titulo: texto("ver-ficha")) { ejecutar(entrada) }]
            guard let fila = almacen.inventario.valor?.first(where: { $0.id == ficha.referencia }) else { return acciones }
            let carga = almacen.estadoDeCarga(fila.modelo)
            if !carga.enCurso {
                acciones.append(AccionPaletaPie(titulo: texto(carga.estaCargado ? "quitar-de-memoria" : "cargar")) {
                    prepararAccionModelo(id: fila.id, operacion: carga.estaCargado ? .liberar : .cargar)
                })
            }
            if let explorador, let descargas, fila.ejecucion?.ejecutable ?? true,
               let objetivo = ReglasObjetivoModelo.objetivos(modalidad: fila.modalidades.first ?? "texto").first {
                acciones.append(AccionPaletaPie(titulo: objetivo.titulo) {
                    FlujoChatearModelo.compartido.usar(fila, objetivo: objetivo, entorno: EntornoFlujoModelo(
                        explorador: explorador, descargas: descargas, chat: .paraEsteMac(), estudio: .compartido,
                        estudioVoz: .compartido, estado: estado, motores: .compartido, benchmarks: .compartido, app: almacen))
                    panel.abierto = false
                })
            }
            return acciones
        case let .ficha(ficha):
            var acciones = [AccionPaletaPie(titulo: texto("ver-ficha")) { ejecutar(entrada) }]
            guard let generacion = contexto.galeria.elementos.first(where: { $0.jobId == ficha.referencia }) else { return acciones }
            if let carpeta = generacion.carpeta {
                acciones.append(AccionPaletaPie(titulo: texto("en-finder")) {
                    NSWorkspace.shared.selectFile(generacion.salidas.first?.ruta, inFileViewerRootedAtPath: carpeta)
                    panel.abierto = false
                })
            }
            if let prompt = generacion.textos?.prompt, !prompt.isEmpty {
                acciones.append(AccionPaletaPie(titulo: texto("copiar-prompt")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    panel.abierto = false
                })
            }
            return acciones
        case .accion(.tema):
            return [AccionPaletaPie(titulo: texto("usar-estilo")) { ejecutar(entrada) }]
        case .accion(.trabajarCon), .accion(.sesionTrabajar), .accion(.conversacion):
            return [AccionPaletaPie(titulo: texto("abrir")) { ejecutar(entrada) }]
        case .accion(.buscarSignificado):
            return [AccionPaletaPie(titulo: texto("buscar")) { ejecutar(entrada) }]
        case .accion(.preguntar):
            return [AccionPaletaPie(titulo: texto("preguntar")) { ejecutar(entrada) }]
        case .accion(.utilidad):
            return [AccionPaletaPie(titulo: TextosZona02c.t("utilidades-barra.abrir")) { ejecutar(entrada) }]
        case .accion:
            return [AccionPaletaPie(titulo: texto("ejecutar")) { ejecutar(entrada) }]
        }
    }

    /// Las secciones que también viven en su propia ventana.
    private static let ventanas: [String: IdVentanaTrabajo.Superficie] = ["asistente": .chat, "galeria": .galeria, "estudio": .estudio]

    /// Hace la acción `posicion` del pie con la fila elegida.
    private func hacer(_ posicion: Int) {
        guard let entrada = seleccionada(en: grupos().flatMap(\.filas)) else { return }
        let acciones = acciones(de: entrada)
        if acciones.indices.contains(posicion) { acciones[posicion].ejecutar() }
    }

    private func ejecutar(_ entrada: EntradaPaleta) {
        RecientesPaleta.anotar(entrada, en: estado.defaults)
        if let accion = accionesRapidas[entrada.id] {
            // Estas acciones muestran confirmación, progreso o resultado dentro
            // de la paleta. Mantener la hoja viva conserva ese feedback y su estado.
            ejecutar(accion)
            return
        }
        if entrada.id.hasPrefix(CatalogoPaleta.prefijoComandoModelo) {
            mensajeAccionModelo = TextosZona02b.texto("zona02b.panelbusquedavistaswift.024")
            resultadoAccionModelo = nil
            return
        }
        switch entrada.destino {
        case let .seccion(id):
            if let seccion = Seccion.todasPorId[id] { estado.seleccionar(seccion) }
        case let .ficha(ficha):
            // Abre la ficha 360 sin mover la sección de detrás: buscar no es
            // navegar. La ventana conserva la identidad exacta del resultado.
            openWindow(id: VentanaFichaUniversalScene.id, value: ficha)
        case let .accion(accion):
            ejecutar(accion)
        }
        // Cerrar al final: cerrar antes cancelaba la apertura de la ventana.
        panel.abierto = false
    }

    @ViewBuilder
    private var estadoAccionesRapidas: some View {
        if mostrarEstadoActualizaciones || preparandoAccionModelo || flujoAccionModelo?.fase == .siguiendo
            || resultadoAccionModelo != nil
            || mensajeAccionModelo != nil || liberacionRAM.enCurso || liberacionRAM.resultado != nil {
            PanelBrida(titulo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.025")) {
                if mostrarEstadoActualizaciones {
                    estadoDeActualizaciones
                }
                if preparandoAccionModelo || flujoAccionModelo?.fase == .siguiendo {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                        Text(preparandoAccionModelo ? TextosZona02b.texto("zona02b.panelbusquedavistaswift.026")
                                                    : flujoAccionModelo?.textoFase ?? "")
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                if let mensajeAccionModelo {
                    Text(mensajeAccionModelo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    botonAbrirInventario
                }
                if let resultadoAccionModelo {
                    ResultadoAccionModeloVista(
                        resultado: resultadoAccionModelo,
                        consultaJob: flujoAccionModelo?.consultaJob,
                        compacto: true,
                        consultar: { job in
                            guard let flujoAccionModelo else { return }
                            await flujoAccionModelo.consultar(job)
                        })
                    if resultadoAccionModelo.estado == .fallo
                        || resultadoAccionModelo.estado == .sinEfecto {
                        botonAbrirInventario
                    }
                }
                if liberacionRAM.enCurso {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                        Text(TextosZona02b.texto("zona02b.panelbusquedavistaswift.027"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                if case let .correcto(mensaje)? = liberacionRAM.resultado {
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case let .fallo(mensaje)? = liberacionRAM.resultado {
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextosZona02b.texto("zona02b.panelbusquedavistaswift.028")) { abrirSeccion("actividad") }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    @ViewBuilder
    private var estadoDeActualizaciones: some View {
        switch actualizaciones.fase {
        case .inicial:
            Text(TextosZona02b.texto("zona02b.panelbusquedavistaswift.029"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        case .cargando:
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
                Text(TextosZona02b.texto("zona02b.panelbusquedavistaswift.030"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        case .listo, .vacio:
            let cantidad = actualizaciones.respuesta?.modelos.filter { $0.estado == "actualizacion" }.count ?? 0
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(cantidad == 0
                     ? TextosZona02b.texto("zona02b.panelbusquedavistaswift.031")
                     : TextosZona02b.texto("zona02b.panelbusquedavistaswift.032", [String(describing: (cantidad))]))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                if cantidad > 0 {
                    Button(TextosZona02b.texto("zona02b.panelbusquedavistaswift.033")) { abrirSeccion("inventario") }
                        .buttonStyle(.bridaSecundario)
                }
            }
        case let .fallo(motivo):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02b.texto("zona02b.panelbusquedavistaswift.034", [String(describing: (motivo))]))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.panelbusquedavistaswift.035")) { buscarActualizaciones() }
                        .buttonStyle(.bridaSecundario)
                    Button(TextosZona02b.texto("zona02b.panelbusquedavistaswift.028")) { abrirSeccion("actividad") }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    private var botonAbrirInventario: some View {
        Button(TextosZona02b.texto("zona02b.panelbusquedavistaswift.033")) { abrirSeccion("inventario") }
            .buttonStyle(.bridaSecundario)
    }

    private func ejecutar(_ accion: AccionRapida) {
        switch accion {
        case .liberarRAM:
            confirmarLiberacionRAM = true
        case .buscarActualizaciones:
            buscarActualizaciones()
        case let .modelo(id, operacion):
            prepararAccionModelo(id: id, operacion: operacion)
        }
    }

    private func buscarActualizaciones() {
        guard actualizaciones.fase != .cargando else { return }
        mostrarEstadoActualizaciones = true
        Task { await actualizaciones.cargar() }
    }

    private func prepararAccionModelo(id: String, operacion: OperacionModelo) {
        guard !preparandoAccionModelo else { return }
        guard let fila = almacen.inventario.valor?.first(where: { $0.id == id }) else {
            mensajeAccionModelo = TextosZona02b.texto("zona02b.panelbusquedavistaswift.036")
            resultadoAccionModelo = nil
            return
        }
        if almacen.estadoDeCarga(fila.modelo).enCurso {
            mensajeAccionModelo = TextosZona02b.texto("zona02b.panelbusquedavistaswift.037")
            resultadoAccionModelo = nil
            return
        }
        flujoAccionModelo = FlujoAccionesModelo(almacen: almacen, modelo: fila.modelo)
        resultadoAccionModelo = nil
        mensajeAccionModelo = nil
        preparandoAccionModelo = true
        Task {
            guard let flujo = flujoAccionModelo else {
                preparandoAccionModelo = false
                mensajeAccionModelo = TextosZona02b.texto("zona02b.panelbusquedavistaswift.038")
                return
            }
            await flujo.preparar(operacion)
            preparandoAccionModelo = false
            if let resultado = flujo.resultado {
                resultadoAccionModelo = resultado
            } else if flujo.solicitud == nil {
                mensajeAccionModelo = TextosZona02b.texto("zona02b.panelbusquedavistaswift.039")
            }
        }
    }

    private func abrirSeccion(_ id: String) {
        if let seccion = Seccion.todasPorId[id] { estado.seleccionar(seccion) }
        panel.abierto = false
    }

    private func ejecutar(_ accion: AccionPaleta) {
        ejecutarAccionPaleta(accion, estado: estado, preferencias: preferencias, cliente: almacen.cliente) { texto in
            Task { await almacen.buscarSemantico(consulta: texto) }
        }
    }

    // MARK: - Teclado

    /// Las teclas de la lista funcionan con el cursor en el campo, que es donde está siempre. Las de editar el texto
    /// siguen siendo del campo.
    private func instalarMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { evento in
            let (codigo, modificadores) = (evento.keyCode, evento.modifierFlags)
            let consumido = MainActor.assumeIsolated { () -> Bool in
                // Con una confirmación encima, el teclado es suyo.
                guard panel.abierto, flujoAccionModelo?.solicitud == nil, !confirmarLiberacionRAM,
                      let accion = AccionTeclaPaleta.de(codigo: codigo, modificadores: modificadores) else { return false }
                switch accion {
                case let .mover(delta): mover(delta)
                case let .accion(posicion): hacer(posicion)
                case .cerrar: panel.abierto = false
                }
                return true
            }
            return consumido ? nil : evento
        }
    }

    private func quitarMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func mover(_ delta: Int) {
        let filas = grupos().flatMap(\.filas)
        guard let actual = seleccionada(en: filas), let indice = filas.firstIndex(where: { $0.id == actual.id }) else { return }
        let nueva = filas[min(max(0, indice + delta), filas.count - 1)]
        elegir(nueva.id)
        saltos += 1
        anunciador.haMovido { nueva.hablada }
    }
}

@MainActor
func actualizarDatosTrasAccionPaleta(_ almacen: AlmacenApp) async {
    await almacen.cargarInventario()
    await almacen.cargarCapacidad()
}

/// Lo que ofrece el pie para la fila elegida.
struct AccionPaletaPie {
    let titulo: String
    let ejecutar: () -> Void

    /// Las teclas de cada posición.
    static let teclas = ["↩", "⌘↩", "⌥↩"]
}

private struct GrupoPaleta: Identifiable {
    let titulo: String
    let filas: [EntradaPaleta]
    var id: String { titulo }
}

/// De qué depende el catálogo de la paleta. Mientras no cambie, escribir no lo rehace.
private struct ClaveCatalogoPaleta: Equatable {
    let modelos: [String]
    let cargados: Set<String>
    let enCurso: Set<String>
    let generaciones: [String]
    let atajos: [String: AsignacionAtajo]
    let hayBarra: Bool
}

/// Elige la fila que señala el ratón, solo si se mueve: al abrirse la paleta debajo de él, o al desplazarse la lista con
/// las flechas, la fila que le toca debajo no es la que la persona ha elegido. Va fuera del estado de la vista: cada paso
/// del ratón la volvería a dibujar.
@MainActor
private final class SeguimientoPuntero {
    private var puntero = PunteroQueMira<String>()
    private let vigia = VigiaPuntero()
    private var alElegir: (String) -> Void = { _ in }

    func empezar(_ alElegir: @escaping (String) -> Void) {
        self.alElegir = alElegir
        vigia.empezar { [weak self] tiempo in
            guard let self, let id = puntero.seMueve(a: tiempo) else { return }
            self.alElegir(id)
        }
    }

    func atender(_ dentro: Bool, _ id: String) {
        if !dentro { _ = puntero.sale(de: id) } else if puntero.entra(en: id, a: VigiaPuntero.ahora) != nil { alElegir(id) }
    }

    func parar() { vigia.parar() }
}

extension EntradaPaleta {
    /// Cómo se dice la fila, al llegar a ella con el cursor de VoiceOver o con las flechas.
    var hablada: String {
        "\(familia.titulo): " + [titulo, detalle, estado, atajo].compactMap(\.self).joined(separator: ", ")
    }
}

private struct FilaPaleta: View {
    let entrada: EntradaPaleta
    let seleccionada: Bool
    let ejecutar: () -> Void

    var body: some View {
        Button(action: ejecutar) {
            HStack(spacing: Estilo.espacioGrupo) {
                VisualFilaPaleta(visual: entrada.visual, sobreMarca: seleccionada)
                // El nombre no cede sitio al detalle, y el alto de la fila no cambia al elegirla.
                Text(entrada.titulo)
                    .font(MedidasPaleta.nombre)
                    .foregroundStyle(seleccionada ? Estilo.textoElegido() : Estilo.texto)
                    .lineLimit(1).truncationMode(.middle)
                    .layoutPriority(1)
                if let detalle = entrada.detalle {
                    Text(detalle)
                        .font(Estilo.cuerpo.fuente)
                        .foregroundStyle(seleccionada ? Estilo.textoElegido() : Estilo.textoSecundario)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if let estado = entrada.estado {
                    HStack(spacing: 5) {
                        Circle().fill(seleccionada ? Estilo.textoElegido() : Estilo.estadoActivo).frame(width: 6, height: 6)
                        Text(estado).font(Estilo.ayuda.fuente)
                            .foregroundStyle(seleccionada ? Estilo.textoElegido() : Estilo.textoSecundario)
                    }
                    .fixedSize()
                }
                if let atajo = entrada.atajo {
                    TeclasBrida(atajo).fixedSize()
                } else if entrada.estado == nil {
                    // Qué es, a la derecha: entre secciones, modelos y creaciones se distingue sin leer el nombre.
                    Text(entrada.familia.singular).font(Estilo.descripcion.fuente)
                        .foregroundStyle(seleccionada ? Estilo.textoElegido() : Estilo.textoSecundario)
                        .fixedSize()
                }
            }
            .padding(.horizontal, Estilo.espacioGrupo)
            .frame(minHeight: Estilo.escalado(MedidasPaleta.fila) + Estilo.aireFila)
            .background { if seleccionada { MarcaElegida() } }
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloPulsacionBrida(rellenoHover: false, mostrarFoco: false))
        .accessibilityLabel(entrada.hablada)
        .accessibilityHint(pista)
        .accessibilityAddTraits(seleccionada ? [.isSelected] : [])
    }

    private var pista: String {
        switch entrada.destino {
        case .seccion: TextosZona02b.texto("zona02b.panelbusquedavistaswift.040")
        case .ficha: TextosZona02b.texto("zona02b.panelbusquedavistaswift.041")
        case .accion: TextosZona02b.texto("zona02b.panelbusquedavistaswift.042")
        }
    }
}

private struct VisualFilaPaleta: View {
    let visual: VisualPaleta
    let sobreMarca: Bool
    private var lado: CGFloat { MedidasPaleta.icono }

    var body: some View {
        Group {
            switch visual {
            case let .icono(icono, familia): PlacaIconoBrida(icono: icono, familia: familia, sobreMarca: sobreMarca, ladoPropio: lado)
            case let .modelo(id, nombre):
                IconoModelo(id: id, tamano: lado, nombre: nombre)
                    // Un logo de color sobre una marca maciza se perdería.
                    .background { if sobreMarca { Estilo.formaMenuda.fill(Estilo.superficieOpaca) } }
            case let .miniatura(ruta):
                Color.clear
                    .overlay { MiniaturaGaleria(ruta: ruta, lado: 96).scaledToFill() }
                    .frame(width: lado, height: lado)
                    .marcoMenudo()
            case let .utilidad(id): PlacaUtilidadBrida(id: id, sobreMarca: sobreMarca)
            case let .estilo(base): MuestraColorEstilo(base: base).frame(width: lado, height: lado).marcoMenudo()
            }
        }
        .frame(width: lado, height: lado)
        .accessibilityHidden(true)
    }
}

/// Las medidas de la paleta: se lee de un vistazo y desde más lejos que el resto de la ventana.
@MainActor
private enum MedidasPaleta {
    static let fila: CGFloat = 46
    static let icono: CGFloat = 30
    static var nombre: Font { Font(Estilo.letras.fuente(Estilo.ficha.letra.rotulo(.media), puntos: Estilo.tamanoActual.puntos(base: 15))) }
}

/// Un estilo en 30 puntos: su fondo, su superficie y su acento.
private struct MuestraColorEstilo: View {
    let base: BaseEstilo
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let paleta = base.ficha.paletas[oscuro: esquema == .dark]
        func color(_ c: ColorTema) -> Color { Color(nsColor: Paleta.nsColor(c.hex)) }
        return ZStack(alignment: .bottomTrailing) {
            color(paleta.barra?.fondo ?? paleta.tono)
            color(paleta.superficie).frame(width: 21, height: 21)
            color(paleta.acento).frame(width: 12, height: 12)
        }
    }
}

private extension View {
    func marcoMenudo() -> some View {
        clipShape(Estilo.formaMenuda).overlay { Estilo.formaMenuda.strokeBorder(Estilo.lineaFuerte, lineWidth: 1) }
    }
}

/// Lo que se puede hacer con la fila elegida, siempre a la vista y con sus teclas.
private struct PiePaleta: View {
    let entrada: EntradaPaleta?
    let acciones: [AccionPaletaPie]

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            if let entrada {
                Text(entrada.titulo).font(Estilo.descripcion.fuente).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: Estilo.espacioGrupo)
            // La principal, en la esquina: es la que se busca con la vista.
            ForEach(Array(acciones.enumerated().reversed()), id: \.offset) { posicion, accion in
                if posicion < acciones.count - 1 {
                    ReglaBrida(vertical: true).frame(height: 14).accessibilityHidden(true)
                }
                Button(action: accion.ejecutar) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(accion.titulo).font(Estilo.mono(13))
                            .foregroundStyle(posicion == 0 ? Estilo.texto : Estilo.textoCuerpo)
                        TeclasBrida(AccionPaletaPie.teclas[posicion])
                    }
                    .fixedSize()
                    .padding(.horizontal, Estilo.espacioControl)
                    .frame(minHeight: Estilo.altoControl)
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloPulsacionBrida())
                .accessibilityLabel(accion.titulo)
            }
        }
        .padding(.leading, Estilo.espacioTarjeta + Estilo.espacioControl)
        .padding(.trailing, Estilo.espacioControl)
        .frame(minHeight: 48)
        .accessibilityElement(children: .contain)
    }
}
