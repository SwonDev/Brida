import AppKit
import GestorModelosCore
import SwiftUI

private enum ModoProyectos: String, CaseIterable, Hashable {
    case activos
    case archivados
    case plantillas

    var titulo: String {
        switch self {
        case .activos: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.001")
        case .archivados: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.002")
        case .plantillas: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.003")
        }
    }
}

private struct PanelProyectoLocal<Contenido: View>: View {
    let titulo: String
    let detalle: String
    @ViewBuilder let contenido: Contenido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titulo)
                    .font(Estilo.tituloPanel)
                    .foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(detalle)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            contenido
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cajaBrida()
    }
}

private struct ColeccionDelProyecto: Identifiable { let id: String }

private struct CreacionDelProyecto: Identifiable {
    let referencia: String
    /// `nil` si ya no está en la Galería.
    let creacion: ResultadoGaleriaProyecto?
    var id: String { referencia }
}

private enum DialogoProyecto: Identifiable {
    case archivar(UUID, ImpactoProyecto)
    case borrar(UUID, ImpactoProyecto)
    case duplicar(UUID, ImpactoProyecto, chats: Int)
    case cambiarPreferencias(UUID, UUID, [String])
    case quitarReceta(proyectoID: UUID, recetaID: UUID, nombre: String)
    case borrarPlantilla(id: String, nombre: String)

    var id: String {
        switch self {
        case .archivar(let id, _): "archivar-\(id)"
        case .borrar(let id, _): "borrar-\(id)"
        case .duplicar(let id, _, _): "duplicar-\(id)"
        case .cambiarPreferencias(let proyecto, let chat, _): "preferencias-\(proyecto)-\(chat)"
        case .quitarReceta(let proyecto, let receta, _): "quitar-receta-\(proyecto)-\(receta)"
        case .borrarPlantilla(let id, _): "borrar-plantilla-\(id)"
        }
    }

    var titulo: String {
        switch self {
        case .archivar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.004")
        case .borrar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.005")
        case .duplicar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.006")
        case .cambiarPreferencias: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.007")
        case .quitarReceta: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.011")
        case .borrarPlantilla: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.012")
        }
    }

    var boton: String {
        switch self {
        case .archivar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.004")
        case .borrar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.005")
        case .duplicar: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.006")
        case .cambiarPreferencias: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.013")
        case .quitarReceta: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.017")
        case .borrarPlantilla: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.012")
        }
    }

    var destructivo: Bool {
        switch self {
        case .archivar, .borrar, .quitarReceta, .borrarPlantilla: true
        case .duplicar, .cambiarPreferencias: false
        }
    }

    var mensaje: String {
        switch self {
        case .archivar(_, let impacto):
            impacto.resumenLegible.map {
                TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.018", [String(describing: ($0))])
            } ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.019")
        case .borrar(_, let impacto):
            impacto.resumenLegible.map {
                TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.020", [String(describing: ($0))])
            } ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.021")
        case .duplicar(_, let impacto, let chats):
            mensajeDuplicado(impacto: impacto, chats: chats)
        case .cambiarPreferencias(_, _, let cambios):
            TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.022", [String(describing: (cambios.joined(separator: ", ")))])
        case .quitarReceta(_, _, let nombre):
            TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.026", [String(describing: (nombre))])
        case .borrarPlantilla(_, let nombre):
            TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.027", [String(describing: (nombre))])
        }
    }

    /// El recuento de chats aparece una sola vez: en los enlaces que se copian.
    private func mensajeDuplicado(impacto: ImpactoProyecto, chats: Int) -> String {
        let enlaces = fraseEnlaces(impacto)
        guard chats > 0 else {
            return TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.028", [String(describing: (enlaces))])
        }
        let copia = chats == 1
            ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.029")
            : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.030")
        return TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.031", [String(describing: (enlaces)), String(describing: (copia))])
    }

    private func fraseEnlaces(_ impacto: ImpactoProyecto) -> String {
        impacto.resumenLegible.map { TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.032", [String(describing: ($0))]) } ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.033")
    }
}

struct VistaProyectos: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var estado
    @Environment(\.openWindow) private var abrirVentana

    @State private var proyectos: AlmacenProyectos
    @State private var chat = AlmacenChatVLM.paraEsteMac()
    @State private var instruccionesOfrecidas = RegistroInstruccionesProyecto()
    @State private var documentos: AlmacenDocumentos
    @State private var modo: ModoProyectos = .activos
    @State private var plantillaSeleccionadaID: String?
    @State private var creando = false
    /// «Más opciones» del proyecto nuevo. Al partir de una plantilla se abre: lo que trae se ve antes de crear.
    @State private var masOpciones = false
    @State private var dialogo: DialogoProyecto?
    @State private var nombre = ""
    @State private var descripcion = ""
    @State private var color: ColorProyecto = .grafito
    @State private var modeloPreferido = ""
    @State private var harnessPreferido = ""
    @State private var perfilPreferido = ""
    @State private var instrucciones = ""
    /// El proyecto tal como estaba al rellenar los campos o en la última puesta al día.
    @State private var alAbrir: ProyectoLocal?
    @State private var recetaAlAbrir: RecetaProyecto?
    @State private var recetasBorrador: [RecetaProyecto] = []
    @State private var plantillaElegidaID = ""
    @State private var nombrePlantillaEdicion = ""
    @State private var nombrePlantillaNueva = ""
    @State private var guardarPlantillaAbierto = false
    @State private var editorRecetaAbierto = false
    @State private var recetaEditandoID: UUID?
    @State private var recetaNombre = ""
    @State private var recetaModalidad: ModalidadRecetaProyecto = .imagen
    @State private var recetaIndicacion = ""
    @State private var mensaje: String?
    /// Lo que le pasa al nombre, dicho debajo de su campo.
    @State private var errorNombre: String?
    @State private var pedirNombre = false
    /// Los ajustes van plegados: lo primero es lo que hay dentro.
    @State private var ajustesAbiertos = false
    @State private var anadiendoCreaciones = false
    @State private var busqueda = ""
    @State private var ancho: CGFloat = 1000
    @State private var procesando = false
    @State private var resultados: AlmacenResultadosProyecto
    private let agentes: AgentesCliente
    /// Los cambios que se están revisando, y de qué proyecto: ocupan la sección entera mientras siga elegido.
    @State private var revision: (proyecto: UUID, almacen: AlmacenRevision)?

    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    init(proyectos: AlmacenProyectos = .compartido, documentos: AlmacenDocumentos = AlmacenDocumentos(espera: .compartida),
         resultados: AlmacenResultadosProyecto = AlmacenResultadosProyecto(), agentes: AgentesCliente = AgentesCliente()) {
        _proyectos = State(initialValue: proyectos)
        _documentos = State(initialValue: documentos)
        _resultados = State(initialValue: resultados)
        self.agentes = agentes
    }

    private var proyectoActual: ProyectoLocal? {
        guard !creando, modo != .plantillas, let id = proyectos.proyectoSeleccionadoID else { return nil }
        return proyectos.proyecto(id: id)
    }

    private var plantillaSeleccionada: PlantillaProyecto? {
        guard modo == .plantillas, let plantillaSeleccionadaID else { return nil }
        return proyectos.plantilla(id: plantillaSeleccionadaID)
    }

    private var proyectosVisibles: [ProyectoLocal] {
        switch modo {
        case .activos: proyectos.activos
        case .archivados: proyectos.archivados
        case .plantillas: []
        }
    }

    /// Con pocos, buscar estorba más que ayuda.
    private static let desdeCuantosSeBusca = 8

    private var proyectosEncontrados: [ProyectoLocal] {
        let pedido = ResultadosGaleriaProyectos.normalizar(busqueda)
        guard proyectosVisibles.count > Self.desdeCuantosSeBusca, !pedido.isEmpty else { return proyectosVisibles }
        return proyectosVisibles.filter {
            ResultadosGaleriaProyectos.normalizar("\($0.nombre) \($0.descripcion)").contains(pedido)
        }
    }

    private var conversacionesPorID: [UUID: ConversacionVLM] {
        Dictionary(uniqueKeysWithValues: chat.conversaciones.map { ($0.id, $0) })
    }

    private var coleccionesPorID: [String: ColeccionDocumentos] {
        Dictionary(uniqueKeysWithValues: documentos.colecciones.map { ($0.id, $0) })
    }

    private var opcionesModelo: [(valor: String, titulo: String)] {
        var ids = Set(almacen.modelosConversacion)
        ids.formUnion(chat.servicio?.modelos.map(\.id) ?? [])
        ids.formUnion(chat.herramientas.modelos)
        if !modeloPreferido.isEmpty { ids.insert(modeloPreferido) }
        if let actual = chat.modelo { ids.insert(actual) }
        let lista = ids.sorted().map { ($0, $0) }
        return [("", TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"))] + lista
    }

    private var opcionesHarness: [(valor: String, titulo: String)] {
        var opciones: [(valor: String, titulo: String)] = [("", TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"))]
        opciones.append(("directo", HarnessChat.titulo(nil)))
        for harness in HarnessChat.allCases {
            opciones.append((harness.rawValue, NombreMotorProyecto.titulo(harness.rawValue)))
        }
        if !harnessPreferido.isEmpty,
           !opciones.contains(where: { $0.valor == harnessPreferido }) {
            opciones.append((harnessPreferido, TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.036", [String(describing: (NombreMotorProyecto.titulo(harnessPreferido)))])))
        }
        return opciones
    }

    private var opcionesPerfil: [(valor: String, titulo: String)] {
        let modeloPerfil = modeloPreferido.isEmpty ? chat.modelo : modeloPreferido
        var filas = almacen.filasPerfiles.filter { $0.id == modeloPerfil }
        if !perfilPreferido.isEmpty, !filas.contains(where: { $0.id == perfilPreferido }) {
            return [("", TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034")), (perfilPreferido, TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.037", [String(describing: (perfilPreferido))]))]
        }
        filas.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return [("", TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"))] + filas.map { ($0.id, $0.id) }
    }

    private var conversacionesVinculables: [ConversacionVLM] {
        let yaVinculadas = Set(proyectos.proyectos.flatMap { $0.conversaciones.map(\.conversacionID) })
        return chat.conversaciones.filter { !yaVinculadas.contains($0.id) }
    }

    private var coleccionesVinculables: [ColeccionDocumentos] {
        guard let proyectoActual else { return [] }
        return documentos.colecciones.filter {
            $0.estado == "listo" && !proyectoActual.coleccionesDocumentos.contains($0.id)
        }
    }

    var body: some View {
        // Un contenedor de verdad: con `Group`, lo de abajo se aplicaría a cada parte, y al abrir y cerrar la revisión se
        // volverían a leer los proyectos encima de lo que se estuviera editando.
        ZStack(alignment: .topLeading) {
            if let revision, let proyecto = proyectoActual, revision.proyecto == proyecto.id {
                VistaRevision(almacen: revision.almacen, volverA: proyecto.nombre) { cerrarRevision() }
                    .cabeceraBrida(subtitulo: PanelCarpetaProyecto.rutaCorta(revision.almacen.origen))
                    .transition(.opacity)
            } else {
                ContenedorSeccion { barra } contenido: { contenido }
                    .cabeceraBrida(subtitulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.038"))
                    .transition(.opacity)
            }
        }
        .onAppear { prepararLocal() }
        .onDisappear { apartarBorrador() }
        .task { await cargarDatos() }
        .alActualizarBrida("proyectos") {
            Task { await recargarDesdeRefresco() }
        }
        .onChange(of: proyectos.proyectoSeleccionadoID) { _, _ in
            if let contexto = proyectos.contextoAbierto,
               contexto.proyectoID != proyectos.proyectoSeleccionadoID {
                proyectos.alCambiarConversacionActiva(nil)
            }
            guard !creando, modo != .plantillas else { return }
            cargarBorrador()
        }
        .onChange(of: proyectoActual) { _, ahora in ponerAlDia(ahora) }
        .onChange(of: modo) { _, nuevo in
            cambiarModo(nuevo)
        }
        .onChange(of: plantillaSeleccionadaID) { _, _ in
            cargarNombrePlantilla()
        }
        .onChange(of: plantillaElegidaID) { _, id in
            guard !id.isEmpty, let plantilla = proyectos.plantilla(id: id) else { return }
            aplicarPlantilla(plantilla)
        }
        .hojaBrida(isPresented: $guardarPlantillaAbierto, titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.039")) {
            HojaGuardarPlantillaBrida(nombre: $nombrePlantillaNueva,
                                      alGuardar: guardarPlantillaDelProyecto)
        }
        .hojaBrida(isPresented: $anadiendoCreaciones, titulo: TextosZona02b.texto("zona02b.proyectos.creaciones.anadir")) {
            if let proyectoActual {
                HojaAnadirCreaciones(resultados: resultados, nombresCatalogo: almacen.nombresModelos,
                                     enlazadas: Self.enlazadas(proyectoActual)) { enlazarResultado($0, proyecto: proyectoActual) }
            }
        }
        .onChange(of: nombre) { errorNombre = nil }
        .dialogoBrida(
            dialogo?.titulo ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.040"),
            isPresented: Binding(
                get: { dialogo != nil },
                set: { if !$0 { dialogo = nil } }
            ),
            mensaje: dialogo?.mensaje ?? "",
            confirmar: AccionDialogoBrida(
                titulo: dialogo?.boton ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.040"),
                destructiva: dialogo?.destructivo ?? false,
                accion: confirmarDialogo
            )
        )
    }

    private func abrirRevision(_ origen: OrigenRevision) {
        MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducirMovimiento)) {
            revision = proyectoActual.map { ($0.id, AlmacenRevision(origen: origen, cliente: agentes)) }
        }
    }

    private func cerrarRevision() {
        MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducirMovimiento)) { revision = nil }
    }

    /// Qué proyectos se miran y cómo se añade otro, siempre en el mismo sitio.
    private var barra: some View {
        HStack(spacing: Estilo.espacioControl) {
            SelectorBrida(opciones: opcionesModo, seleccion: $modo,
                          etiquetaAccesible: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.042"))
            Spacer(minLength: Estilo.espacioControl)
            if modo != .plantillas, !creando {
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.052")) { importarProyecto() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.097")) { empezarProyectoNuevo() }
                    .buttonStyle(.bridaPrimario)
            }
        }
    }

    /// La lista al lado mientras el proyecto tiene sitio para leerse; si no, encima.
    private var enDosColumnas: Bool { ancho >= 780 }

    @ViewBuilder
    private var contenido: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            if let descripcionModo {
                Text(descripcionModo)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let mensaje { aviso(mensaje) }
            if let error = proyectos.mensajeError { aviso(error, cerrar: proyectos.limpiarError) }

            if modo == .activos, proyectosVisibles.isEmpty {
                // Sin proyectos no hay lista que enseñar: ponerle nombre al primero es lo único que hay que hacer.
                formularioNuevo.frame(maxWidth: 720, alignment: .leading)
            } else {
                let disposicion = enDosColumnas ? AnyLayout(HStackLayout(alignment: .top, spacing: Estilo.espacioTarjeta))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: Estilo.espacioTarjeta))
                disposicion {
                    panelLista.frame(width: enDosColumnas ? 264 : nil)
                    detalle.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
    }

    private var descripcionModo: String? {
        switch modo {
        case .activos:
            nil
        case .archivados:
            TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.044")
        case .plantillas:
            TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.045")
        }
    }

    private var opcionesModo: [(valor: ModoProyectos, titulo: String)] {
        [
            (.activos, TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.046", [String(describing: (proyectos.activos.count))])),
            (.archivados, TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.047", [String(describing: (proyectos.archivados.count))])),
            (.plantillas, TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.048", [String(describing: (proyectos.plantillas.count))])),
        ]
    }

    private var panelLista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if modo != .plantillas, proyectosVisibles.count > Self.desdeCuantosSeBusca {
                CampoBusquedaBrida(texto: $busqueda, indicacion: TextosZona02b.texto("zona02b.proyectos.buscar"))
            }
            let muchas = (modo == .plantillas ? proyectos.plantillas.count : proyectosEncontrados.count) > 10
            if muchas {
                // Con muchos, la lista se desplaza por su cuenta: el proyecto elegido no se va de la vista.
                ScrollViewReader { lector in
                    ScrollView(.vertical) { filasLista }
                        .barrasBrida()
                        .frame(height: enDosColumnas ? 560 : 240)
                        .onAppear { ensenarElegido(en: lector) }
                        .onChange(of: proyectos.proyectoSeleccionadoID) { ensenarElegido(en: lector) }
                }
            } else {
                filasLista
            }
        }
        .padding(Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cajaBrida()
    }

    /// Al entrar o al crear uno, el elegido puede estar más abajo de lo que se ve.
    private func ensenarElegido(en lector: ScrollViewProxy) {
        guard modo != .plantillas, let id = proyectos.proyectoSeleccionadoID else { return }
        lector.scrollTo(id)
    }

    @ViewBuilder
    private var filasLista: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            if modo == .plantillas {
                ForEach(proyectos.plantillas) { plantilla in
                    FilaListaProyectos(
                        nombre: plantilla.nombre,
                        detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.058", [
                            plantilla.origen == .integrada ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.220") : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.221"),
                            String(plantilla.recetas.count)]),
                        color: colorVista(plantilla.color), elegida: plantilla.id == plantillaSeleccionadaID) {
                        creando = false
                        plantillaSeleccionadaID = plantilla.id
                        mensaje = nil
                    }
                }
                Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.053"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Estilo.espacioControl)
            } else if proyectosEncontrados.isEmpty {
                Text(proyectosVisibles.isEmpty ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.049") : TextosZona02b.texto("zona02b.proyectos.ninguno"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Estilo.espacioControl)
            } else {
                ForEach(proyectosEncontrados) { proyecto in
                    FilaListaProyectos(
                        nombre: proyecto.nombre, detalle: Self.resumen(proyecto), color: colorVista(proyecto.color),
                        elegida: proyecto.id == proyectos.proyectoSeleccionadoID && !creando,
                        sinGuardar: proyecto.id == alAbrir?.id ? hayCambios : proyectos.borradores[proyecto.id] != nil) {
                        creando = false
                        proyectos.seleccionarProyecto(proyecto.id)
                        mensaje = nil
                    }
                }
            }
        }
    }

    /// «3 chats · 12 creaciones»: solo lo que hay.
    static func resumen(_ proyecto: ProyectoLocal) -> String {
        let partes = [(proyecto.conversaciones.count, "chat"), (enlazadas(proyecto).count, "creacion"),
                      (proyecto.coleccionesDocumentos.count, "coleccion")]
            .filter { $0.0 > 0 }.map { RecuentoProyecto.cantidad($0.0, $0.1) }
        return partes.isEmpty ? TextosZona02b.texto("zona02b.proyectos.vacio") : partes.joined(separator: " · ")
    }

    static func enlazadas(_ proyecto: ProyectoLocal) -> Set<String> {
        Set(proyecto.recetas + proyecto.trabajos + proyecto.artefactos)
    }

    @ViewBuilder
    private var detalle: some View {
        if creando {
            formularioNuevo
        } else if modo == .plantillas {
            detallePlantilla
        } else if let proyectoActual {
            if proyectoActual.archivado {
                detalleArchivado(proyectoActual)
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    cabecera(proyectoActual)
                    panelChats(proyectoActual)
                    panelCreaciones(proyectoActual)
                        .destinoDesplazamiento("resultados")
                    panelDocumentos(proyectoActual)
                    PanelCarpetaProyecto(proyecto: proyectoActual, proyectos: proyectos, cliente: agentes, alRevisar: abrirRevision)
                        .id(proyectoActual.id)
                        .destinoDesplazamiento("carpeta")
                    panelRecetas(proyectoActual)
                    panelAjustes
                }
            }
        } else if modo == .archivados {
            PanelProyectoLocal(
                titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.062"),
                detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.063")
            ) {
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.064")) { cambiarModo(.activos) }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario))
            }
        } else {
            PanelProyectoLocal(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.065"), detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.055")) { EmptyView() }
        }
    }

    @ViewBuilder
    private var detallePlantilla: some View {
        if let plantilla = plantillaSeleccionada {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                PanelProyectoLocal(titulo: plantilla.nombre, detalle: plantilla.detalle) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioControl) {
                            InsigniaBrida(plantilla.origen == .integrada ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.067") : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.068"),
                                          tono: plantilla.origen == .integrada ? .desconocido : .activo)
                            Circle().fill(colorVista(plantilla.color)).frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            Text(plantilla.color.titulo)
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                            Spacer(minLength: 0)
                            Text(TextosZona02e.t(plantilla.recetas.count == 1 ? "app.vista-proyectos.receta-una"
                                                                                 : "app.vista-proyectos.recetas", plantilla.recetas.count))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                        ReglaBrida()
                        FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.070"), plantilla.usaModeloActivo ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.069") : plantilla.preferencias.modelo ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"), anchoClave: 120)
                        FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.071"), NombreMotorProyecto.titulo(plantilla.preferencias.harness), anchoClave: 120)
                        FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.072"), plantilla.preferencias.perfil ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"), anchoClave: 120)
                        ReglaBrida()
                        EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.073"))
                        Text(plantilla.instrucciones.isEmpty ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.074") : plantilla.instrucciones)
                            .font(Estilo.cuerpo)
                            .foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                        ReglaBrida()
                        EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.075"))
                        ForEach(plantilla.recetas) { receta in
                            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                                Text(receta.modalidad.titulo)
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                                    .padding(.horizontal, 6)
                                    .frame(minHeight: 20)
                                    .background { FondoInsignia(color: Estilo.bordeControl, neutra: true) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(receta.nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                                    Text(receta.indicacion)
                                        .font(Estilo.ayuda)
                                        .foregroundStyle(Estilo.textoSecundario)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, Estilo.espacioControl)
                            ReglaBrida()
                        }
                    }
                }
                if plantilla.origen == .propia {
                    PanelProyectoLocal(
                        titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.076"),
                        detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.077")
                    ) {
                        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                            campo(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.078"), indicacion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.079"), texto: $nombrePlantillaEdicion)
                            HStack(spacing: Estilo.espacioControl) {
                                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.080")) { renombrarPlantilla(plantilla) }
                                    .buttonStyle(EstiloBotonBrida(tipo: .secundario))
                                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.012")) {
                                    dialogo = .borrarPlantilla(id: plantilla.id, nombre: plantilla.nombre)
                                }
                                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.081")) { empezarDesdePlantilla(plantilla) }
                        .buttonStyle(EstiloBotonBrida(tipo: .primario))
                    if plantilla.origen == .integrada {
                        Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.082"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            PanelProyectoLocal(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.083"),
                               detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.084")) {
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.085")) { cambiarModo(.activos) }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario))
            }
        }
    }

    private func detalleArchivado(_ proyecto: ProyectoLocal) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            BotonFichaUniversal(
                entidad: IdFichaUniversal(tipo: .proyecto, referencia: proyecto.id.uuidString,
                                          titulo: proyecto.nombre))
            PanelProyectoLocal(
                titulo: proyecto.nombre,
                detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.086")
            ) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) {
                        InsigniaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.087"), tono: .neutro)
                        Circle().fill(colorVista(proyecto.color)).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(proyecto.color.titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    ReglaBrida()
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.088"), proyecto.descripcion.isEmpty ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.089") : proyecto.descripcion, anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.090"), proyecto.preferencias.modelo ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"), anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.091"), NombreMotorProyecto.titulo(proyecto.preferencias.harness), anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.092"), proyecto.preferencias.perfil ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.034"), anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.073"), proyecto.instrucciones.isEmpty ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.093") : proyecto.instrucciones, anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.094"), "\(proyecto.recetasProyecto.count)", anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.095"), FormatoNumeros.fecha(proyecto.creado), anchoClave: 140)
                    FilaClaveValor(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.096"), FormatoNumeros.fecha(proyecto.actualizado), anchoClave: 140)
                }
            }
            accionesProyecto(proyecto)
        }
    }

    /// Qué es el proyecto y qué se puede hacer con él.
    private func cabecera(_ proyecto: ProyectoLocal) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Circle().fill(colorVista(proyecto.color)).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(proyecto.nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if !proyecto.descripcion.isEmpty {
                Text(proyecto.descripcion).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlujoBrida(espacio: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.177")) { abrirEnAsistente(proyecto) }
                    .buttonStyle(.bridaPrimario)
                MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: masAcciones(proyecto))
            }
            .disabled(procesando)
            if hayCambios {
                // Los ajustes pueden estar plegados: que falta guardar se dice arriba.
                ReglaBrida()
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02b.texto("zona02b.proyectos.sin-guardar")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    Spacer(minLength: Estilo.espacioControl)
                    botonesGuardar
                }
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cajaBrida()
    }

    private func masAcciones(_ proyecto: ProyectoLocal) -> [AccionMenuBrida] {
        [
            AccionMenuBrida(titulo: TextosZona02a.t("zona02a.fichaentidaduniversalswift.019")) { abrirFicha(proyecto) },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.178")) { iniciarDuplicado(proyecto) },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.039")) { pedirGuardarPlantilla(proyecto) },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.180")) { exportarProyecto(proyecto) },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.181"), abreGrupo: true) {
                dialogo = .archivar(proyecto.id, proyectos.impacto(proyecto: proyecto.id))
            },
            AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.005"), destructiva: true) {
                dialogo = .borrar(proyecto.id, proyectos.impacto(proyecto: proyecto.id))
            },
        ]
    }

    private func abrirFicha(_ proyecto: ProyectoLocal) {
        let ficha = IdFichaUniversal(tipo: .proyecto, referencia: proyecto.id.uuidString, titulo: proyecto.nombre)
        estado.solicitarFicha(ficha)
        abrirVentana(id: VentanaFichaUniversalScene.id, value: ficha)
    }

    private var botonesGuardar: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02b.texto("zona02b.proyectos.descartar")) { descartarCambios() }
                .buttonStyle(.bridaSecundario)
            Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.110")) { guardarCambios() }
                .buttonStyle(.bridaPrimario)
        }
        .disabled(procesando || !hayCambios)
    }

    private var formularioNuevo: some View {
        PanelProyectoLocal(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.097"),
                           detalle: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.099")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                campoNombre
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.051")) { crearProyecto() }
                        .buttonStyle(.bridaPrimario)
                        .keyboardShortcut(.defaultAction)
                        .disabled(procesando)
                    if proyectos.activos.isEmpty {
                        Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.052")) { importarProyecto() }
                            .buttonStyle(.bridaSecundario)
                    } else {
                        Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.133")) { cancelarProyectoNuevo() }
                            .buttonStyle(.bridaSecundario)
                    }
                }
                DesplegableBrida(TextosZona02d.t("proyectos.mas-opciones"), recordado: $masOpciones) {
                    opcionesNuevoProyecto.padding(.top, Estilo.espacioGrupo)
                }
            }
        }
    }

    private var campoNombre: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            campo(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.078"), indicacion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.104"),
                  texto: $nombre, foco: $pedirNombre)
            if let errorNombre {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                    IconoPixel(.error).accessibilityHidden(true)
                    Text(errorNombre).font(Estilo.ayuda).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Estilo.estadoError)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Todo lo que se elige una vez, plegado y con un solo «Guardar».
    private var panelAjustes: some View {
        PanelDeProyecto(titulo: TextosZona02b.texto("zona02b.proyectos.ajustes"),
                        vacio: ajustesAbiertos ? nil : TextosZona02b.texto("zona02b.proyectos.ajustes.detalle")) {
            Button(ajustesAbiertos ? TextosZona02b.texto("zona02b.proyectos.ajustes.cerrar") : TextosZona02b.texto("zona02b.proyectos.ajustes.abrir")) { ajustesAbiertos.toggle() }
                .buttonStyle(.bridaSecundario)
                .accessibilityValue(ajustesAbiertos ? TextosZona02d.t("filtros.abierto") : TextosZona02d.t("filtros.cerrado"))
        } contenido: {
            if ajustesAbiertos {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    campoNombre
                    identidadSecundaria
                    ReglaBrida()
                    controlesPreferencias
                    ReglaBrida()
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.073"))
                        CampoTextoBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.107"), texto: $instrucciones, lineas: 3...8)
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.108"))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            // La cuenta solo importa cuando se acerca al límite.
                            if instrucciones.count > ProyectoLocal.limiteInstrucciones * 3 / 4 {
                                Text("\(instrucciones.count) / \(ProyectoLocal.limiteInstrucciones)").monospacedDigit()
                            }
                        }
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    HStack { Spacer(minLength: 0); botonesGuardar }
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
    }

    @ViewBuilder
    private var identidadSecundaria: some View {
        campo(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.088"), indicacion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.105"), texto: $descripcion)
        HStack(spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.106"))
            MenuBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.106"), opciones: ColorProyecto.allCases.map { ($0, $0.titulo) },
                      seleccion: $color, mostrarEtiqueta: false)
            Circle().fill(colorVista(color)).frame(width: 10, height: 10).accessibilityHidden(true)
        }
    }

    /// Lo que se puede dejar para después: todo esto se cambia también con el proyecto creado.
    private var opcionesNuevoProyecto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            filaPreferencia(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.101"), menu: MenuBrida(
                TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.102"),
                opciones: [("", TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.103"))] + proyectos.plantillas.map { ($0.id, $0.nombre) },
                seleccion: $plantillaElegidaID, mostrarEtiqueta: false, ajustaAlAncho: true))
            identidadSecundaria
            controlesPreferencias
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.073"))
                CampoTextoBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.107"), texto: $instrucciones,
                                lineas: 3...6)
                Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.108"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !recetasBorrador.isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.109", [String(describing: (recetasBorrador.count))]))
                    ForEach(recetasBorrador) { receta in
                        HStack(spacing: Estilo.espacioControl) {
                            Text(receta.modalidad.titulo)
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                            Text(receta.nombre)
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.texto)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    private var controlesPreferencias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            filaPreferencia(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.070"), menu: MenuBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.114"), opciones: opcionesModelo,
                                                        seleccion: $modeloPreferido, mostrarEtiqueta: false, ajustaAlAncho: true))
            filaPreferencia(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.071"), menu: MenuBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.115"), opciones: opcionesHarness,
                                                          seleccion: $harnessPreferido, mostrarEtiqueta: false, ajustaAlAncho: true))
            filaPreferencia(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.072"), menu: MenuBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.116"), opciones: opcionesPerfil,
                                                        seleccion: $perfilPreferido, mostrarEtiqueta: false, ajustaAlAncho: true))
            Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.117"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func filaPreferencia<Menu: View>(_ titulo: String, menu: Menu) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Text(titulo).font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .frame(width: 86, alignment: .leading)
            menu.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func campo(_ etiqueta: String, indicacion: String, texto: Binding<String>,
                       lineas: ClosedRange<Int>? = nil, foco: Binding<Bool>? = nil) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(etiqueta)
            CampoTextoBrida(indicacion, texto: texto, lineas: lineas, focoPedido: foco)
        }
    }

    private func panelRecetas(_ proyecto: ProyectoLocal) -> some View {
        PanelDeProyecto(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.094"), recuento: proyecto.recetasProyecto.count,
                        vacio: proyecto.recetasProyecto.isEmpty && !editorRecetaAbierto ? TextosZona02b.texto("zona02b.proyectos.recetas.vacio") : nil) {
            Button(editorRecetaAbierto ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.122") : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.123")) { alternarEditorReceta() }
                .buttonStyle(.bridaSecundario)
        } contenido: {
            if editorRecetaAbierto { editorReceta(proyecto) }
            if !proyecto.recetasProyecto.isEmpty {
                FilasDeProyecto(elementos: proyecto.recetasProyecto, nombre: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.094")) { filaReceta($0, proyecto: proyecto) }
            }
        }
    }

    private func filaReceta(_ receta: RecetaProyecto, proyecto: ProyectoLocal) -> some View {
        FilaDeProyecto(titulo: receta.nombre, detalle: "\(receta.modalidad.titulo) · \(receta.indicacion)") {
            EmptyView()
        } acciones: {
            Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.124")) { copiarReceta(receta) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel("\(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.124")): \(receta.nombre)")
            menuDeFila(receta.nombre, [
                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.125")) { editarReceta(receta) },
                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectos.quitar"), destructiva: true) {
                    dialogo = .quitarReceta(proyectoID: proyecto.id, recetaID: receta.id, nombre: receta.nombre)
                },
            ])
        }
    }

    private func menuDeFila(_ nombre: String, _ acciones: [AccionMenuBrida]) -> some View {
        MenuAccionesBrida(TextosZona02b.texto("zona02b.proyectos.mas-de", [nombre]), acciones: acciones,
                          estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true)
    }

    private func editorReceta(_ proyecto: ProyectoLocal) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            campo(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.078"), indicacion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.127"), texto: $recetaNombre)
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.128"))
                MenuBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.129"),
                          opciones: ModalidadRecetaProyecto.allCases.map { ($0, $0.titulo) },
                          seleccion: $recetaModalidad, mostrarEtiqueta: false)
                Spacer(minLength: 0)
            }
            campo(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.130"), indicacion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.131"), texto: $recetaIndicacion, lineas: 3...8)
            HStack(spacing: Estilo.espacioControl) {
                Text("\(recetaIndicacion.count) / \(RecetaProyecto.limiteIndicacion)")
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                Spacer(minLength: 0)
                Button(recetaEditandoID == nil ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.123") : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.132")) {
                    guardarReceta(proyecto)
                }
                .buttonStyle(EstiloBotonBrida(tipo: .primario))
                .disabled(procesando)
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.133")) { cerrarEditorReceta() }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario))
            }
        }
        .padding(Estilo.espacioTarjeta)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    // MARK: Chats

    private func panelChats(_ proyecto: ProyectoLocal) -> some View {
        let leido = chat.historialLeido
        let porID = conversacionesPorID
        // Lo último que se tocó, primero. Lo que ya no está en el historial, al final.
        let chats = proyecto.conversaciones.sorted {
            (porID[$0.conversacionID]?.actualizada ?? .distantPast) > (porID[$1.conversacionID]?.actualizada ?? .distantPast)
        }
        return PanelDeProyecto(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.134"), recuento: chats.count,
                               vacio: chats.isEmpty ? TextosZona02b.texto("zona02b.proyectos.chats.vacio") : nil) {
            if leido, !conversacionesVinculables.isEmpty {
                MenuAccionesBrida(TextosZona02b.texto("zona02b.proyectos.chats.anadir"), acciones: conversacionesVinculables.map { otra in
                    AccionMenuBrida(titulo: otra.titulo) { enlazarChat(otra.id, proyecto: proyecto) }
                }, alinearMenuDerecha: true)
            }
        } contenido: {
            if !leido, !chats.isEmpty {
                EstadoCargando(seccion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.136"), forma: .lineas)
            } else if !chats.isEmpty {
                FilasDeProyecto(elementos: chats, nombre: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.134")) {
                    filaChat($0, conversacion: porID[$0.conversacionID], proyecto: proyecto)
                }
            }
        }
    }

    private func filaChat(_ asociacion: AsociacionConversacionProyecto, conversacion: ConversacionVLM?,
                          proyecto: ProyectoLocal) -> some View {
        let titulo = conversacion?.titulo ?? TextosZona02b.texto("zona02b.proyectos.chats.falta")
        let consulta = proyectos.fuentesAdjuntas(proyecto: proyecto.id, conversacion: asociacion.conversacionID)
            .compactMap { coleccionesPorID[$0]?.nombre }
        let detalle = [conversacion.map { FormatoNumeros.fecha($0.actualizada) },
                       consulta.isEmpty ? nil : TextosZona02b.texto("zona02b.proyectos.chats.consulta", [consulta.formatted(.list(type: .and).locale(IdiomaApp.localeActiva))])]
            .compactMap(\.self).joined(separator: " · ")
        return FilaDeProyecto(titulo: titulo, detalle: detalle, ausente: conversacion == nil) {
            EmptyView()
        } acciones: {
            if conversacion != nil {
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.141")) { pedirApertura(proyecto, conversacion: asociacion.conversacionID) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel("\(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.141")): \(titulo)")
            }
            menuDeFila(titulo, accionesDeChat(asociacion, proyecto: proyecto, abierto: conversacion != nil))
        }
    }

    /// Qué documentos consulta ese chat, y quitarlo.
    private func accionesDeChat(_ asociacion: AsociacionConversacionProyecto, proyecto: ProyectoLocal, abierto: Bool) -> [AccionMenuBrida] {
        let consulta = proyectos.fuentesAdjuntas(proyecto: proyecto.id, conversacion: asociacion.conversacionID)
        let documentosDelChat = !abierto ? [] : proyecto.coleccionesDocumentos.compactMap { id -> AccionMenuBrida? in
            guard let nombre = coleccionesPorID[id]?.nombre else { return nil }
            let puesta = consulta.contains(id)
            return AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectos.chats.consultar", [nombre]), marcada: puesta) {
                actualizarFuente(id, adjuntar: !puesta, asociacion: asociacion, proyecto: proyecto)
            }
        }
        return documentosDelChat + [AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectos.quitar"), destructiva: true, abreGrupo: true) {
            quitarChat(asociacion.conversacionID, proyecto: proyecto)
        }]
    }

    private func enlazarChat(_ id: UUID, proyecto: ProyectoLocal) {
        do {
            try proyectos.asociarConversacion(id, a: proyecto.id)
            mensaje = nil
        } catch { mensaje = texto(error) }
    }

    // MARK: Documentos

    private func panelDocumentos(_ proyecto: ProyectoLocal) -> some View {
        let leidos = documentos.faseLista == .listo
        let colecciones = proyecto.coleccionesDocumentos.map(ColeccionDelProyecto.init)
        return PanelDeProyecto(titulo: TextosZona02b.texto("zona02b.proyectos.documentos"), recuento: colecciones.count,
                               vacio: !colecciones.isEmpty ? nil : leidos && documentos.colecciones.isEmpty
                                   ? TextosZona02b.texto("zona02b.proyectos.documentos.sin-colecciones") : TextosZona02b.texto("zona02b.proyectos.documentos.vacio")) {
            if !coleccionesVinculables.isEmpty {
                MenuAccionesBrida(TextosZona02b.texto("zona02b.proyectos.documentos.anadir"), acciones: coleccionesVinculables.map { coleccion in
                    AccionMenuBrida(titulo: coleccion.nombre) { enlazarColeccion(coleccion.id, proyecto: proyecto) }
                }, alinearMenuDerecha: true)
            }
        } contenido: {
            if !leidos, coleccionesPorID.isEmpty {
                if case let .error(causa) = documentos.faseLista {
                    Text(causa).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !colecciones.isEmpty {
                    EstadoCargando(seccion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.148"), forma: .lineas)
                }
            } else if !colecciones.isEmpty {
                FilasDeProyecto(elementos: colecciones, nombre: TextosZona02b.texto("zona02b.proyectos.documentos")) { filaColeccion($0.id, proyecto: proyecto) }
            }
        }
    }

    private func filaColeccion(_ id: String, proyecto: ProyectoLocal) -> some View {
        let coleccion = coleccionesPorID[id]
        let titulo = coleccion?.nombre ?? TextosZona02b.texto("zona02b.proyectos.documentos.falta")
        return FilaDeProyecto(titulo: titulo, detalle: coleccion.map { PalabrasServicio.texto($0.estado) } ?? "",
                              ausente: coleccion == nil) {
            EmptyView()
        } acciones: {
            Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.126")) { quitarColeccion(id, proyecto: proyecto) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel("\(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.126")): \(titulo)")
        }
    }

    private func enlazarColeccion(_ id: String, proyecto: ProyectoLocal) {
        do {
            try proyectos.asociarColeccion(id, a: proyecto.id)
            mensaje = nil
        } catch { mensaje = texto(error) }
    }

    // MARK: Creaciones

    private func panelCreaciones(_ proyecto: ProyectoLocal) -> some View {
        let enlazadas = Self.enlazadas(proyecto)
        let presentes = resultados.resultados.filter { enlazadas.contains($0.referencia) }
        // De más nueva a más antigua, como la Galería; las que ya no están en ella, al final.
        let faltan = enlazadas.subtracting(presentes.map(\.referencia)).sorted()
        let creaciones = presentes.map { CreacionDelProyecto(referencia: $0.referencia, creacion: $0) }
            + faltan.map { CreacionDelProyecto(referencia: $0, creacion: nil) }
        return PanelDeProyecto(titulo: TextosZona02b.texto("zona02b.proyectos.creaciones"), recuento: enlazadas.count,
                               vacio: enlazadas.isEmpty ? TextosZona02b.texto("zona02b.proyectos.creaciones.vacio") : nil) {
            Button(TextosZona02b.texto("zona02b.proyectos.creaciones.anadir")) { anadiendoCreaciones = true }
                .buttonStyle(.bridaSecundario)
        } contenido: {
            if resultados.cargando, !enlazadas.isEmpty {
                EstadoCargando(seccion: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.157"), forma: .lineas)
            } else if let error = resultados.errorTexto, presentes.isEmpty, !enlazadas.isEmpty {
                Text(error).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.159")) { Task { await resultados.cargar(nombresCatalogo: almacen.nombresModelos) } }
                    .buttonStyle(.bridaSecundario)
            } else if !creaciones.isEmpty {
                FilasDeProyecto(elementos: creaciones, nombre: TextosZona02b.texto("zona02b.proyectos.creaciones")) { filaCreacion($0, proyecto: proyecto) }
            }
        }
    }

    private func filaCreacion(_ una: CreacionDelProyecto, proyecto: ProyectoLocal) -> some View {
        let creacion = una.creacion
        let titulo = creacion.map { ResultadosGaleriaProyectos.titulo($0, nombresCatalogo: almacen.nombresModelos) }
            ?? TextosZona02b.texto("zona02b.proyectos.creaciones.falta")
        let detalle = creacion?.detalle ?? TextosGaleria.subtituloTipo(String(una.referencia.prefix { $0 != "/" }))
        return FilaDeProyecto(titulo: titulo, detalle: detalle, ausente: creacion == nil) {
            MiniaturaCreacion(creacion: creacion)
        } acciones: {
            Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.164")) { abrirEnGaleria(referencia: una.referencia) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel("\(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.164")): \(titulo), \(detalle)")
            menuDeFila("\(titulo), \(detalle)", [
                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.166"),
                                habilitada: creacion.map { estudioDisponiblePara($0.tipo) } ?? false) {
                    if let creacion { usarEnEstudio(creacion) }
                },
                AccionMenuBrida(titulo: TextosZona02b.texto("zona02b.proyectos.quitar"), destructiva: true, abreGrupo: true) {
                    quitarResultado(una.referencia, proyecto: proyecto)
                },
            ])
        }
    }

    /// La Galería general y el Estudio admiten las cinco modalidades.
    private func estudioDisponiblePara(_ tipo: String) -> Bool {
        ["imagen", "video", "musica", "voz", "audio_voz", "3d"].contains(tipo)
    }

    private func abrirEnGaleria(referencia: String) {
        let partes = referencia.split(separator: "/", maxSplits: 1).map(String.init)
        guard partes.count == 2 else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.170")
            return
        }
        abrirEnGaleria(tipo: partes[0], jobId: partes[1])
    }

    private func abrirEnGaleria(tipo: String, jobId: String) {
        guard let destino = PestanaGaleria.deTipoDeReferencia(tipo) else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.171")
            return
        }
        estado.solicitarControl(seccion: "galeria",
                                consulta: ReferenciaControlGaleria.consulta(jobId: jobId),
                                pestana: destino.rawValue)
        if let galeria = Seccion.todasPorId["galeria"] { estado.seleccionar(galeria) }
    }

    private func usarEnEstudio(_ resultado: ResultadoGaleriaProyecto) {
        guard estudioDisponiblePara(resultado.tipo) else { return }
        Task { await aplicarEnEstudio(resultado) }
    }

    private func aplicarEnEstudio(_ resultado: ResultadoGaleriaProyecto) async {
        guard let elemento = await resultados.elemento(jobId: resultado.jobId) else {
            mensaje = resultados.errorAccion ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.172")
            return
        }
        guard AlmacenEstudio.reutilizable(elemento) else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.173")
            return
        }
        if elemento.tipo == "audio_voz" {
            await AlmacenEstudioVoz.compartido.cargar()
        } else {
            await AlmacenEstudio.compartido.cargar()
        }
        AlmacenEstudio.compartido.aplicar(
            elemento: elemento,
            prompt: elemento.textos?.prompt,
            negativo: elemento.textos?.negativo,
            letra: elemento.textos?.letra)
        if let estudio = Seccion.todasPorId["estudio"] { estado.seleccionar(estudio) }
    }

    private func accionesProyecto(_ proyecto: ProyectoLocal) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if proyecto.archivado {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.176")) { reactivarProyecto(proyecto) }
                        .buttonStyle(EstiloBotonBrida(tipo: .primario))
                    Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.005")) {
                        dialogo = .borrar(proyecto.id, proyectos.impacto(proyecto: proyecto.id))
                    }
                    .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                    Spacer(minLength: 0)
                }
            }
        }
        .disabled(procesando)
    }

    private func reactivarProyecto(_ proyecto: ProyectoLocal) {
        do {
            try proyectos.reactivar(proyecto.id)
            modo = .activos
            creando = false
            proyectos.seleccionarProyecto(proyecto.id)
            cargarBorrador()
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.182", [String(describing: (proyecto.nombre))])
        } catch {
            mensaje = texto(error)
        }
    }

    private func cambiarModo(_ nuevo: ModoProyectos) {
        dialogo = nil
        cerrarEditorReceta()
        switch nuevo {
        case .activos:
            guard !creando else { return }
            if let actual = proyectos.proyectoSeleccionadoID,
               proyectos.proyecto(id: actual)?.archivado == false {
                cargarBorrador()
            } else {
                proyectos.seleccionarProyecto(proyectos.activos.first?.id)
                cargarBorrador()
            }
        case .archivados:
            creando = false
            proyectos.seleccionarProyecto(proyectos.archivados.first?.id)
        case .plantillas:
            creando = false
            if plantillaSeleccionadaID == nil {
                plantillaSeleccionadaID = proyectos.plantillas.first?.id
            }
            cargarNombrePlantilla()
        }
    }

    private func cargarNombrePlantilla() {
        nombrePlantillaEdicion = plantillaSeleccionada?.nombre ?? ""
    }

    private func empezarProyectoNuevo() {
        apartarBorrador()
        creando = true
        masOpciones = false
        modo = .activos
        limpiarBorrador()
        proyectos.seleccionarProyecto(nil)
        mensaje = nil
        pedirNombre = true
    }

    private func cancelarProyectoNuevo() {
        creando = false
        errorNombre = nil
        proyectos.seleccionarProyecto(proyectos.activos.first?.id)
        cargarBorrador()
    }

    private func empezarDesdePlantilla(_ plantilla: PlantillaProyecto) {
        apartarBorrador()
        creando = true
        masOpciones = true
        modo = .activos
        proyectos.seleccionarProyecto(nil)
        limpiarBorrador()
        aplicarPlantilla(plantilla)
    }

    private func aplicarPlantilla(_ plantilla: PlantillaProyecto) {
        plantillaElegidaID = plantilla.id
        nombre = plantilla.nombre
        descripcion = plantilla.detalle
        color = plantilla.color
        instrucciones = plantilla.instrucciones
        recetasBorrador = plantilla.recetas.map {
            RecetaProyecto(nombre: $0.nombre, modalidad: $0.modalidad, indicacion: $0.indicacion)
        }
        harnessPreferido = plantilla.preferencias.harness ?? ""
        let motorActual = chat.harness?.rawValue ?? "directo"
        var avisoModelo: String?
        if plantilla.usaModeloActivo {
            let motorPlantilla = plantilla.preferencias.harness ?? "directo"
            modeloPreferido = motorPlantilla == motorActual ? (chat.modelo ?? "") : ""
        } else if let modelo = plantilla.preferencias.modelo {
            let conocidos = Set(almacen.modelosConversacion)
                .union(chat.servicio?.modelos.map(\.id) ?? [])
                .union(chat.herramientas.modelos)
            if conocidos.contains(modelo) {
                modeloPreferido = modelo
            } else {
                modeloPreferido = ""
                avisoModelo = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.183", [String(describing: (modelo))])
            }
        } else {
            modeloPreferido = ""
        }
        let perfil = plantilla.preferencias.perfil ?? ""
        let perfilResuelto = PerfilPreferidoProyecto.resolver(
            perfil: perfil, modeloPreferido: modeloPreferido, modeloActivo: chat.modelo)
        perfilPreferido = perfilResuelto ?? ""
        if !perfil.isEmpty, perfilResuelto == nil {
            let avisoPerfil = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.184")
            avisoModelo = avisoModelo.map { "\($0) \(avisoPerfil)" } ?? avisoPerfil
        }
        mensaje = avisoModelo
    }

    private func pedirGuardarPlantilla(_ proyecto: ProyectoLocal) {
        nombrePlantillaNueva = String(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.185", [String(describing: (proyecto.nombre))]).prefix(PlantillaProyecto.limiteNombre))
        guardarPlantillaAbierto = true
    }

    private func guardarPlantillaDelProyecto() {
        guard let proyecto = proyectoActual else { return }
        do {
            let plantilla = try proyectos.guardarComoPlantilla(proyecto.id, nombre: nombrePlantillaNueva)
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.186", [String(describing: (plantilla.nombre))])
        } catch {
            mensaje = texto(error)
        }
    }

    private func renombrarPlantilla(_ plantilla: PlantillaProyecto) {
        do {
            try proyectos.renombrarPlantilla(plantilla.id, nombre: nombrePlantillaEdicion)
            cargarNombrePlantilla()
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.187")
        } catch {
            mensaje = texto(error)
        }
    }

    private func alternarEditorReceta() {
        if editorRecetaAbierto {
            cerrarEditorReceta()
        } else {
            recetaEditandoID = nil
            recetaNombre = ""
            recetaModalidad = .imagen
            recetaIndicacion = ""
            editorRecetaAbierto = true
        }
    }

    private func editarReceta(_ receta: RecetaProyecto) {
        recetaEditandoID = receta.id
        recetaAlAbrir = receta
        rellenarEditor(receta)
        editorRecetaAbierto = true
    }

    private func rellenarEditor(_ receta: RecetaProyecto) {
        recetaNombre = receta.nombre
        recetaModalidad = receta.modalidad
        recetaIndicacion = receta.indicacion
    }

    private var recetaDelEditor: RecetaProyecto {
        RecetaProyecto(id: recetaEditandoID ?? UUID(), nombre: recetaNombre, modalidad: recetaModalidad,
                       indicacion: recetaIndicacion)
    }

    private func cerrarEditorReceta() {
        editorRecetaAbierto = false
        recetaEditandoID = nil
        recetaAlAbrir = nil
        recetaNombre = ""
        recetaModalidad = .imagen
        recetaIndicacion = ""
    }

    private func guardarReceta(_ proyecto: ProyectoLocal) {
        do {
            if let recetaAlAbrir {
                try proyectos.actualizarReceta(recetaDelEditor, alAbrir: recetaAlAbrir, en: proyecto.id)
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.189")
            } else {
                try proyectos.agregarReceta(recetaDelEditor, a: proyecto.id)
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.188")
            }
            cerrarEditorReceta()
        } catch {
            ponerAlDia(proyectoActual)
            mensaje = texto(error)
        }
    }

    private func copiarReceta(_ receta: RecetaProyecto) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(receta.indicacion, forType: .string)
        mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.190", [String(describing: (receta.nombre))])
    }

    private func iniciarDuplicado(_ proyecto: ProyectoLocal) {
        Task {
            // Leer el historial antes de contar evita duplicar sin chats cuando
            // se entra directo a Proyectos y el chat aún no se había cargado.
            _ = await ChatsDuplicadoProyecto.cargarYFiltrar(proyecto, chat: chat)
            let chats = chatsDisponibles(proyecto).count
            if chats > 0 {
                dialogo = .duplicar(proyecto.id, proyectos.impacto(proyecto: proyecto.id), chats: chats)
            } else {
                duplicarProyecto(proyecto)
            }
        }
    }

    private func chatsDisponibles(_ proyecto: ProyectoLocal) -> [ConversacionVLM] {
        ChatsDuplicadoProyecto.disponibles(proyecto, en: chat)
    }

    private func duplicarProyecto(_ proyecto: ProyectoLocal) {
        let originales = chatsDisponibles(proyecto)
        var mapa: [UUID: UUID] = [:]
        do {
            if !originales.isEmpty { mapa = try copiarConversaciones(originales) }
            let copia = try proyectos.duplicar(proyecto.id, mapaConversaciones: mapa)
            if ArgumentosCaptura.proyectosCaptura() == nil {
                Task { await RefrescoHistoricoDuplicadoProyecto.recargar(chat, copias: mapa.count) }
            }
            creando = false
            proyectos.seleccionarProyecto(copia.id)
            cargarBorrador()
            mensaje = mapa.isEmpty
                ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.192", [String(describing: (copia.nombre))])
                : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.193", [String(describing: (copia.nombre)), String(describing: (mapa.count == 1 ? TextosZona02e.t("app.vista-proyectos.1-chat-copiado") : TextosZona02e.t("app.vista-proyectos.chats-copiados", mapa.count)))])
        } catch {
            for id in mapa.values { try? DirectorioConversacionesVLM().borrar(id: id) }
            mensaje = texto(error)
        }
    }

    /// Copia las conversaciones con identificadores nuevos y conserva sus mensajes.
    /// En capturas se queda en memoria para no escribir datos sembrados en disco.
    private func copiarConversaciones(_ originales: [ConversacionVLM]) throws -> [UUID: UUID] {
        if ArgumentosCaptura.proyectosCaptura() != nil {
            let (copias, mapa) = CopiadorConversacionesProyecto.copias(originales)
            chat.aplicarConversacionesCapturaProyectos(chat.conversaciones + copias,
                                                       modeloActivo: chat.modelo ?? "modelo-activo-captura")
            return mapa
        }
        let repositorio = DirectorioConversacionesVLM()
        return try CopiadorConversacionesProyecto.copiar(
            originales,
            guardar: { try repositorio.guardar($0) },
            borrar: { id in
                _ = try? repositorio.borrar(id: id)
            })
    }

    private func exportarProyecto(_ proyecto: ProyectoLocal) {
        do {
            let conversations = chatsDisponibles(proyecto)
            let historial: DocumentoExportacionHistorialVLM?
            if conversations.isEmpty {
                historial = nil
            } else {
                let datos = try ExportadorHistorialChatVLM.json(conversaciones: conversations, carpetaNombre: nil)
                historial = try ExportadorHistorialChatVLM.decodificar(datos)
            }
            let datosProyecto = try proyectos.exportar(proyecto.id, historial: historial)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(nombreArchivoProyecto(proyecto.nombre)).brida-proyecto.json"
            panel.allowedContentTypes = [.json]
            panel.message = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.194")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try datosProyecto.write(to: url, options: .atomic)
            mensaje = conversations.isEmpty
                ? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.195")
                : TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.196", [String(describing: (conversations.count))])
        } catch {
            mensaje = texto(error)
        }
    }

    private func nombreArchivoProyecto(_ nombre: String) -> String {
        let limpio = nombre
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
            .lowercased()
        return limpio.isEmpty ? "proyecto-brida" : limpio
    }

    private func importarProyecto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.197")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let tamano = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard tamano <= DocumentoProyectoPortable.limiteBytes else {
                throw ErrorProyectoLocal.archivoIncompatible
            }
            let datos = try Data(contentsOf: url, options: [.mappedIfSafe])
            let resultado = try proyectos.importar(datos)
            modo = .activos
            creando = false
            proyectos.seleccionarProyecto(resultado.proyecto.id)
            cargarBorrador()
            guard let historial = resultado.historial else {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.198", [String(describing: (resultado.proyecto.nombre))])
                Task { await crearPrimerChatDelProyecto(resultado.proyecto) }
                return
            }
            if ArgumentosCaptura.proyectosCaptura() != nil {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.199", [String(describing: (resultado.proyecto.nombre))])
                return
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let datosHistorial = try encoder.encode(historial)
            let previas = Set(chat.conversaciones.map(\.id))
            guard chat.importarJSON(datosHistorial) else {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.200", [String(describing: (chat.mensajeHistorial ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.230")))])
                Task { await crearPrimerChatDelProyecto(resultado.proyecto) }
                return
            }
            let nuevas = chat.conversaciones.filter { !previas.contains($0.id) }.map(\.id)
            for id in nuevas {
                try? proyectos.asociarConversacion(id, a: resultado.proyecto.id)
            }
            abrirPrimerChatSiHaceFalta(resultado.proyecto, nuevas: nuevas)
        } catch {
            mensaje = texto(error)
        }
    }

    private func abrirPrimerChatSiHaceFalta(_ proyecto: ProyectoLocal, nuevas: [UUID]) {
        switch PlanAperturaProyecto.elegir(conversaciones: nuevas,
                                           disponibles: Set(chat.conversaciones.map(\.id))) {
        case .abrirChat(let id):
            guard let actual = proyectos.proyecto(id: proyecto.id) else { return }
            abrirChat(actual, conversacion: id)
        case .crearChat:
            Task { await crearPrimerChatDelProyecto(proyecto) }
        }
    }

    private func abrirEnAsistente(_ proyecto: ProyectoLocal) {
        switch PlanAperturaProyecto.elegir(
            conversaciones: proyecto.conversaciones.map(\.conversacionID),
            disponibles: Set(chat.conversaciones.map(\.id))) {
        case .abrirChat(let id):
            pedirApertura(proyecto, conversacion: id)
        case .crearChat:
            Task { await crearPrimerChatDelProyecto(proyecto) }
        }
    }

    private func crearPrimerChatDelProyecto(_ proyecto: ProyectoLocal) async {
        let conversacion = ConversacionVLM(
            titulo: TituloPrimerChatProyecto.titulo(nombre: proyecto.nombre),
            modelo: chat.modelo ?? "",
            harness: chat.harness?.rawValue
        )
        do {
            if ArgumentosCaptura.proyectosCaptura() != nil {
                chat.aplicarConversacionesCapturaProyectos(chat.conversaciones + [conversacion],
                                                           modeloActivo: chat.modelo ?? "modelo-activo-captura")
            } else {
                try DirectorioConversacionesVLM().guardar(conversacion)
                await chat.cargar(forzar: true)
            }
            try proyectos.asociarConversacion(conversacion.id, a: proyecto.id)
            chat.abrir(conversacion.id, mantenerModeloActivo: true)
            try proyectos.abrirContexto(proyecto: proyecto.id, conversacion: conversacion.id)
            prepararMensajeConInstrucciones(proyecto)
            estado.abrirAsistente(.vision)
        } catch {
            mensaje = texto(error)
        }
    }

    /// Las instrucciones se ofrecen una vez por proyecto, al abrir su primer chat.
    /// Si la persona ya estaba escribiendo, se conserva su mensaje.
    private func prepararMensajeConInstrucciones(_ proyecto: ProyectoLocal) {
        guard instruccionesOfrecidas.reclamar(proyecto.id),
              let texto = MensajeConInstruccionesProyecto.preparar(
                instrucciones: proyecto.instrucciones, mensajeActual: chat.texto) else { return }
        chat.texto = texto
    }

    private func aviso(_ texto: String, cerrar: (() -> Void)? = nil) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioControl) {
            Text(texto).font(Estilo.descripcion).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.201")) {
                if let cerrar { cerrar() } else { mensaje = nil }
            }
            .buttonStyle(EstiloBotonBrida(tipo: .secundario))
        }
        .bandaBrida(margen: 0)
    }

#if !BRIDA_SIN_CAPTURAS
    private static var conversacionesCapturaProyectos: [ConversacionVLM] {
        let fecha = ArgumentosCaptura.fechaCongelada
        return [
            ConversacionVLM(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111101")!,
                titulo: "Curvas de disipación a 60 °C",
                creada: fecha, actualizada: fecha, modelo: "qwen3.5-9b-mlx",
                mensajes: [
                    MensajeConversacionVLM(rol: .usuario, texto: "Resume la curva de temperatura del ventilador de banco."),
                    MensajeConversacionVLM(rol: .modelo, texto: "La temperatura se estabiliza en 58 °C tras 12 minutos al 70 % de caudal."),
                ]
            ),
            ConversacionVLM(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111102")!,
                titulo: "Checklist de banco térmico",
                creada: fecha, actualizada: fecha, modelo: "qwen3.5-9b-mlx"
            ),
            ConversacionVLM(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111103")!,
                titulo: "Portadas y encuadres de otoño",
                creada: fecha, actualizada: fecha, modelo: "inkling-2-mini"
            ),
            ConversacionVLM(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111104")!,
                titulo: "Revisión del manual de instalación",
                creada: fecha, actualizada: fecha, modelo: "gemma-4-e4b-mlx"
            ),
        ]
    }
#endif

    private func recargarDesdeRefresco() async {
        if ArgumentosCaptura.proyectosCaptura() == nil {
            proyectos.cargar()
        }
        await cargarDatos(forzar: true)
    }

    private func cargarDatos(forzar: Bool = false) async {
        chat.vincularProyectos(proyectos)
#if !BRIDA_SIN_CAPTURAS
        if let escenario = ArgumentosCaptura.proyectosCaptura() {
            proyectos.aplicarSemillaCaptura(escenario)
            documentos.aplicarSemillaCaptura(escenario == "vacio" ? "vacio" : "conversacion")
            if escenario == "vacio" {
                chat.aplicarConversacionesCapturaProyectos([], modeloActivo: "modelo-activo-captura")
            } else {
                chat.aplicarConversacionesCapturaProyectos(
                    Self.conversacionesCapturaProyectos,
                    modeloActivo: "modelo-activo-captura"
                )
            }
            await resultados.cargar(nombresCatalogo: almacen.nombresModelos)
            creando = escenario == "vacio"
            if proyectoActual != nil { cargarBorrador() }
            if let actual = proyectoActual {
                switch escenario {
                case "borrado":
                    dialogo = .borrar(actual.id, proyectos.impacto(proyecto: actual.id))
                case "cambio-modelo":
                    if let primerChat = actual.conversaciones.first?.conversacionID {
                        var cambios: [String] = []
                        if let modelo = actual.preferencias.modelo {
                            cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.202", [String(describing: (modelo))]))
                        }
                        if let harness = actual.preferencias.harness {
                            cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.203", [String(describing: (NombreMotorProyecto.titulo(harness)))]))
                        }
                        if cambios.isEmpty { cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.231")) }
                        dialogo = .cambiarPreferencias(actual.id, primerChat, cambios)
                    }
                case "revision":
                    if let carpeta = actual.carpeta, revision == nil { revision = (actual.id, AlmacenRevision(origen: .carpeta(carpeta), cliente: agentes)) }
                default:
                    dialogo = nil
                }
            }
            return
        }
#endif
        // El contenido propio de la sección (proyectos, preferencias, instrucciones
        // y recetas) ya está en disco local. Se pinta primero y los datos
        // auxiliares (historial de chats, inventario, perfiles y colecciones) se
        // cargan en paralelo después. Antes, Proyectos esperaba a todos ellos y el
        // primer contenido útil superaba los 500 ms en frío.
        prepararLocal()
        // Punto propio: contenido local ya pintado. No sustituye al
        // `datos-listos` histórico, que sigue midiendo la sección completa.
        MedicionArranque.registrar("datos-locales-listos", seccion: "proyectos", origen: "disco")
        // Un turno de runloop deja pintar la sección antes de las lecturas
        // auxiliares, que pueden tardar y no bloquean el contenido principal.
        await Task.yield()
        async let historial: Void = chat.cargar()
        async let inventario: Void = almacen.asegurarDatoVivo("inventario")
        async let perfiles: Void = LecturaAlEntrar.perfiles(almacen, forzar: forzar)
        async let colecciones: Void = LecturaAlEntrar.leer(documentos, forzar: forzar) { await documentos.cargar(forzar: true) }
        _ = await (historial, inventario, perfiles, colecciones)
        // Las salidas se leen fuera del hilo principal y el panel pinta su
        // esqueleto mientras tanto; la sección no espera para mostrarse.
        await LecturaAlEntrar.leer(resultados, forzar: forzar) { await resultados.cargar(nombresCatalogo: almacen.nombresModelos) }
        // Mismo punto y misma definición que la base: toda la sección lista.
        MedicionArranque.registrar("datos-listos", seccion: "proyectos", origen: "disco")
    }

    /// Lo que ya está en memoria, antes del primer fotograma: la sección no parpadea entre dos contenidos.
    private func prepararLocal() {
        if ArgumentosCaptura.proyectosCaptura() != nil { return }
        if modo == .plantillas {
            if plantillaSeleccionada == nil { plantillaSeleccionadaID = proyectos.plantillas.first?.id }
            cargarNombrePlantilla()
        } else if proyectoActual != nil {
            if alAbrir == nil { cargarBorrador() }
        } else if proyectos.activos.isEmpty {
            creando = true
        }
    }

    private func cargarBorrador() {
        guard let proyectoActual else { limpiarBorrador(); return }
        apartarBorrador()
        errorNombre = nil
        if let apartado = proyectos.borradores.removeValue(forKey: proyectoActual.id) {
            rellenar(apartado.formulario)
            alAbrir = apartado.alAbrir
            ajustesAbiertos = true
            ponerAlDia(proyectoActual)
        } else {
            rellenar(proyectoActual)
            alAbrir = proyectoActual
        }
        cerrarEditorReceta()
    }

    /// La persona ha cambiado algo de los ajustes y aún no lo ha guardado.
    private var hayCambios: Bool {
        guard !creando, let alAbrir else { return false }
        return EdicionCompartida.hayCambios(alAbrir: alAbrir, formulario: conFormulario(alAbrir), campos: Self.editables)
    }

    private static let editables = ProyectoLocal.ficha + ProyectoLocal.guia

    /// Lo escrito sin guardar se queda esperando a que se vuelva a ese proyecto.
    private func apartarBorrador() {
        guard hayCambios, let alAbrir, proyectos.proyecto(id: alAbrir.id) != nil else { return }
        proyectos.borradores[alAbrir.id] = BorradorProyecto(alAbrir: alAbrir, formulario: conFormulario(alAbrir))
        self.alAbrir = nil
    }

    private func descartarCambios() {
        alAbrir = nil
        cargarBorrador()
    }

    private func rellenar(_ proyecto: ProyectoLocal) {
        nombre = proyecto.nombre
        descripcion = proyecto.descripcion
        color = proyecto.color
        modeloPreferido = proyecto.preferencias.modelo ?? ""
        harnessPreferido = proyecto.preferencias.harness ?? ""
        perfilPreferido = proyecto.preferencias.perfil ?? ""
        instrucciones = proyecto.instrucciones
    }

    /// El proyecto con lo que dicen ahora los campos.
    private func conFormulario(_ proyecto: ProyectoLocal) -> ProyectoLocal {
        var editado = proyecto
        editado.nombre = nombre
        editado.descripcion = descripcion
        editado.color = color
        editado.preferencias = preferenciasBorrador
        editado.instrucciones = instrucciones
        return editado
    }

    /// El Asistente puede cambiar el proyecto abierto: lo que la persona no ha tocado se pone al día y lo demás se queda.
    private func ponerAlDia(_ ahora: ProyectoLocal?) {
        guard !creando, let ahora, let alAbrir, ahora != alAbrir else { return }
        // Si el que se editaba ya no está, lo escrito no puede acabar en otro proyecto.
        guard ahora.id == alAbrir.id else { return cargarBorrador() }
        let (valor, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: conFormulario(alAbrir), ahora: ahora,
                                                       campos: Self.editables)
        rellenar(valor)
        self.alAbrir = ahora
        var avisos = chocan
        if let id = recetaEditandoID, let recetaAlAbrir, let receta = ahora.recetasProyecto.first(where: { $0.id == id }) {
            let (valor, chocan) = EdicionCompartida.reunir(alAbrir: recetaAlAbrir, formulario: recetaDelEditor, ahora: receta,
                                                           campos: RecetaProyecto.editables)
            rellenarEditor(valor)
            self.recetaAlAbrir = receta
            avisos += chocan
        }
        if !avisos.isEmpty { mensaje = EdicionCompartida.aviso(avisos) }
    }

    /// Guarda esos campos. Si el Asistente ha cambiado los mismos, no se guarda nada: se dice y se puede volver a guardar.
    private func guardar() {
        let campos = Self.editables
        guard let alAbrir, alAbrir.id == proyectoActual?.id else { return cargarBorrador() }
        do {
            let formulario = conFormulario(alAbrir)
            try proyectos.guardarEdicion(formulario, alAbrir: alAbrir, campos: campos)
            if let guardado = proyectoActual {
                let (campo, partida) = EdicionCompartida.trasGuardar(alAbrir: alAbrir, formulario: formulario, guardado: guardado,
                                                                     campos: campos)
                rellenar(campo)
                self.alAbrir = partida
                ponerAlDia(guardado)
            }
            mensaje = TextosZona02b.texto("zona02b.proyectos.guardado")
        } catch {
            ponerAlDia(proyectoActual)
            decir(error)
        }
    }

    /// Lo del nombre se dice bajo su campo, y el foco va a él; lo demás, arriba.
    private func decir(_ error: Error) {
        switch error as? ErrorProyectoLocal {
        case .nombreVacio, .nombreDemasiadoLargo:
            errorNombre = texto(error)
            mensaje = nil
            ajustesAbiertos = true
            pedirNombre = true
        default: mensaje = texto(error)
        }
    }

    private func limpiarBorrador() {
        apartarBorrador()
        errorNombre = nil
        nombre = ""
        descripcion = ""
        color = .grafito
        modeloPreferido = ""
        harnessPreferido = ""
        perfilPreferido = ""
        instrucciones = ""
        alAbrir = nil
        recetasBorrador = []
        plantillaElegidaID = ""
        cerrarEditorReceta()
    }

    private func crearProyecto() {
        let modeloPerfil = modeloPreferido.isEmpty ? chat.modelo : modeloPreferido
        guard perfilPreferido.isEmpty || perfilPreferido == modeloPerfil else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.205")
            return
        }
        do {
            let preferencias = preferenciasBorrador
            let proyecto = try proyectos.crear(
                nombre: nombre,
                descripcion: descripcion,
                color: color,
                preferencias: preferencias,
                instrucciones: instrucciones,
                recetasProyecto: recetasBorrador
            )
            creando = false
            proyectos.seleccionarProyecto(proyecto.id)
            mensaje = nil
        } catch { decir(error) }
    }

    private func guardarCambios() {
        let modeloPerfil = modeloPreferido.isEmpty ? chat.modelo : modeloPreferido
        guard perfilPreferido.isEmpty || perfilPreferido == modeloPerfil else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.205")
            return
        }
        guardar()
    }

    private var preferenciasBorrador: PreferenciasProyecto {
        PreferenciasProyecto(
            modelo: modeloPreferido.isEmpty ? nil : modeloPreferido,
            harness: harnessPreferido.isEmpty ? nil : harnessPreferido,
            perfil: perfilPreferido.isEmpty ? nil : perfilPreferido
        )
    }

    private func actualizarFuente(_ id: String, adjuntar: Bool,
                                  asociacion: AsociacionConversacionProyecto, proyecto: ProyectoLocal) {
        var seleccionadas = proyectos.fuentesAdjuntas(proyecto: proyecto.id, conversacion: asociacion.conversacionID)
        if adjuntar {
            if !seleccionadas.contains(id) { seleccionadas.append(id) }
        } else {
            seleccionadas.removeAll { $0 == id }
        }
        do {
            try proyectos.fijarFuentesAdjuntas(seleccionadas, conversacion: asociacion.conversacionID, en: proyecto.id)
            mensaje = nil
        } catch { mensaje = texto(error) }
    }

    private func quitarChat(_ id: UUID, proyecto: ProyectoLocal) {
        do {
            try proyectos.desasociarConversacion(id, de: proyecto.id)
            mensaje = TextosZona02b.texto("zona02b.proyectos.quitado")
        } catch { mensaje = texto(error) }
    }

    private func quitarColeccion(_ id: String, proyecto: ProyectoLocal) {
        do {
            try proyectos.desasociarColeccion(id, de: proyecto.id)
            mensaje = TextosZona02b.texto("zona02b.proyectos.quitado")
        } catch { mensaje = texto(error) }
    }

    private func enlazarResultado(_ resultado: ResultadoGaleriaProyecto, proyecto: ProyectoLocal) {
        do {
            try proyectos.asociarResultado(resultado.referencia, tipos: [.receta, .trabajo, .artefacto], a: proyecto.id)
            mensaje = nil
        } catch { mensaje = texto(error) }
    }

    private func quitarResultado(_ referencia: String, proyecto: ProyectoLocal) {
        do {
            try proyectos.desasociarResultado(referencia, de: proyecto.id)
            mensaje = TextosZona02b.texto("zona02b.proyectos.quitado")
        } catch { mensaje = texto(error) }
    }

    private func pedirApertura(_ proyecto: ProyectoLocal, conversacion id: UUID) {
        let preferencias = proyecto.preferencias
        let activas = PreferenciasChatActivasProyecto(
            modelo: chat.modelo,
            harness: chat.harness?.rawValue ?? "directo",
            perfil: almacen.filasPerfiles.first(where: \.activo)?.id
        )
        guard EvaluadorPreferenciasProyecto.evaluar(proyecto: preferencias, activas: activas) == .requiereConfirmacion else {
            abrirChat(proyecto, conversacion: id)
            return
        }
        var cambios: [String] = []
        if let modelo = preferencias.modelo, modelo != activas.modelo { cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.202", [String(describing: (modelo))])) }
        if let harness = preferencias.harness, harness != activas.harness {
            cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.203", [String(describing: (NombreMotorProyecto.titulo(harness)))]))
        }
        if let perfil = preferencias.perfil, perfil != activas.perfil { cambios.append(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.204", [String(describing: (perfil))])) }
        dialogo = .cambiarPreferencias(proyecto.id, id, cambios)
    }

    private func confirmarDialogo() {
        guard let actual = dialogo else { return }
        dialogo = nil
        switch actual {
        case .archivar(let id, _):
            do {
                try proyectos.archivarConfirmado(id)
                modo = .activos
                creando = false
                proyectos.seleccionarProyecto(proyectos.activos.first?.id)
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.207")
            } catch { mensaje = texto(error) }
        case .borrar(let id, _):
            do {
                try proyectos.borrarConfirmado(id)
                proyectos.seleccionarProyecto(modo == .archivados ? proyectos.archivados.first?.id : proyectos.activos.first?.id)
                cargarBorrador()
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.208")
            } catch { mensaje = texto(error) }
        case .duplicar(let id, _, _):
            if let proyecto = proyectos.proyecto(id: id) {
                duplicarProyecto(proyecto)
            }
        case .cambiarPreferencias(let proyectoID, let conversacionID, _):
            procesando = true
            Task { await aplicarPreferenciasYAbrir(proyectoID, conversacion: conversacionID) }
        case .quitarReceta(let proyectoID, let recetaID, _):
            do {
                try proyectos.quitarReceta(recetaID, de: proyectoID)
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.209")
            } catch { mensaje = texto(error) }
        case .borrarPlantilla(let id, _):
            do {
                try proyectos.borrarPlantilla(id)
                plantillaSeleccionadaID = proyectos.plantillas.first?.id
                cargarNombrePlantilla()
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.210")
            } catch { mensaje = texto(error) }
        }
    }

    private func aplicarPreferenciasYAbrir(_ proyectoID: UUID, conversacion id: UUID) async {
        defer { procesando = false }
        guard let proyecto = proyectos.proyecto(id: proyectoID), !proyecto.archivado else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.211")
            return
        }
        let anteriores = (modelo: chat.modelo, perfil: chat.perfilActivo)
        let preferencias = proyecto.preferencias
        let harnessDestino: HarnessChat?
        if let idHarness = preferencias.harness, idHarness != "directo" {
            guard let harness = HarnessChat(rawValue: idHarness) else {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.212")
                return
            }
            harnessDestino = harness
        } else if preferencias.harness == "directo" {
            harnessDestino = nil
        } else {
            harnessDestino = chat.harness
        }

        if let modelo = preferencias.modelo {
            guard chat.modelosValidos().contains(modelo) || almacen.modelosConversacion.contains(modelo) else {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.213", [String(describing: (modelo))])
                return
            }
        }
        if let perfil = preferencias.perfil {
            let modeloDestino = preferencias.modelo ?? chat.modelo
            guard perfil == modeloDestino,
                  almacen.filasPerfiles.contains(where: { $0.id == perfil }) else {
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.214")
                return
            }
        }

        if let modelo = preferencias.modelo { chat.modelo = modelo }
        if let perfil = preferencias.perfil {
            if let error = await almacen.activarPerfil(id: perfil) {
                chat.modelo = anteriores.modelo
                chat.perfilActivo = anteriores.perfil
                mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.215", [String(describing: (error))])
                return
            }
        }
        chat.perfilActivo = almacen.parametrosParaChat(modelo: chat.modelo)
        abrirChat(proyecto, conversacion: id, modo: preferencias.harness == nil ? .elSuyo : .este(harnessDestino))
    }

    private func abrirChat(_ proyecto: ProyectoLocal, conversacion id: UUID, modo: ModoAlAbrirChatVLM = .elSuyo) {
        guard chat.conversaciones.contains(where: { $0.id == id }) else {
            mensaje = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.216")
            return
        }
        chat.abrir(id, mantenerModeloActivo: true, modo: modo)
        do {
            try proyectos.abrirContexto(proyecto: proyecto.id, conversacion: id)
        } catch {
            proyectos.alCambiarConversacionActiva(nil)
            mensaje = texto(error)
            return
        }
        prepararMensajeConInstrucciones(proyecto)
        estado.abrirAsistente(.vision)
    }

    private func texto(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.217")
    }

    private func colorVista(_ color: ColorProyecto) -> Color {
        switch color {
        case .grafito: Estilo.textoSecundario
        case .musgo: Estilo.estadoActivo
        case .arcilla: Estilo.estadoTrabajando
        case .tinta: Estilo.acento
        }
    }
}

private struct HojaGuardarPlantillaBrida: View {
    @Binding var nombre: String
    let alGuardar: () -> Void
    @Environment(\.cerrarBrida) private var cerrar

    private var puedeGuardar: Bool {
        !nombre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.218"))
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.079"))
                CampoTextoBrida(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.079"), texto: $nombre)
            }
            HStack(spacing: Estilo.espacioControl) {
                Text("\(nombre.count) / \(PlantillaProyecto.limiteNombre)")
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                Spacer(minLength: 0)
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.133")) { cerrar() }
                    .buttonStyle(EstiloBotonBrida(tipo: .secundario))
                Button(TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.219")) {
                    alGuardar()
                    cerrar()
                }
                .buttonStyle(EstiloBotonBrida(tipo: .primario))
                .disabled(!puedeGuardar)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(minWidth: 420, alignment: .leading)
    }
}
