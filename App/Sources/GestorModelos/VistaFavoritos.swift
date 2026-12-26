//
//  VistaFavoritos.swift — favoritos y colecciones
//
//  Lista filtrable por fuente, modalidad y colección. El botón «Buscar» de cada
//  fila abre el explorador de origen y lanza la consulta directa en HF o Civitai.
//  Incluye gestión completa: añadir, editar, ver detalle, abrir ficha en ventana
//  y quitar favoritos o colecciones con confirmación.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lógica pura y verificable de navegación y limpieza de filtros en Favoritos.
enum NavegacionFavoritos {
    /// Limpia todos los filtros de Favoritos, incluido `filtroModalidad`.
    static func limpiarFiltros(filtros: inout FiltrosFavoritos, modalidad: inout ModalidadBrida?) {
        filtros = FiltrosFavoritos()
        modalidad = nil
    }

    /// Consulta directa para el explorador del proveedor: repo exacto en HF y
    /// nombre legible en Civitai cuando el id es solo numérico.
    static func consultaDirecta(para favorito: FavoritoBrida) -> String {
        switch favorito.proveedor {
        case .hf:
            return favorito.modeloId
        case .civitai:
            let soloDigitos = !favorito.modeloId.isEmpty && favorito.modeloId.allSatisfy(\.isNumber)
            let titulo = favorito.tituloVisible.trimmingCharacters(in: .whitespacesAndNewlines)
            if soloDigitos, !titulo.isEmpty { return titulo }
            return favorito.modeloId
        }
    }

    /// Lanza la búsqueda directa en la sección HF o Civitai sin abrir ⌘K.
    @MainActor
    static func abrirBusqueda(_ favorito: FavoritoBrida, en estado: EstadoSecciones) {
        let id = favorito.proveedor == .hf ? "hf" : "civitai"
        guard let seccion = Seccion.todasPorId[id] else { return }
        estado.solicitarControl(seccion: id, consulta: consultaDirecta(para: favorito))
        estado.seleccionar(seccion)
    }

    /// Identificador para abrir la ficha completa en ventana independiente.
    static func idVentanaFicha(para favorito: FavoritoBrida) -> IdFichaModelo {
        IdFichaModelo(
            origen: favorito.proveedor == .hf ? .hf : .civitai,
            id: IdFichaModelo.clave(favorito.modeloId),
            referencia: favorito.modeloId,
            titulo: favorito.tituloVisible
        )
    }
}

private enum ConfirmacionFavoritos: Identifiable {
    case quitarFavorito(FavoritoBrida)
    case eliminarColeccion(ColeccionBrida, afectados: Int)

    var id: String {
        switch self {
        case .quitarFavorito(let fav): "fav-\(fav.id)"
        case .eliminarColeccion(let col, _): "col-\(col.id)"
        }
    }

    var titulo: String {
        switch self {
        case .quitarFavorito: TextosZona02d.t("favoritos.quitar-titulo")
        case .eliminarColeccion: TextosZona02d.t("favoritos.eliminar-coleccion")
        }
    }

    var boton: String {
        switch self {
        case .quitarFavorito: TextosZona02d.t("comun.quitar")
        case .eliminarColeccion: TextosZona02d.t("favoritos.eliminar-coleccion")
        }
    }

    var mensaje: String {
        switch self {
        case .quitarFavorito(let fav):
            return TextosZona02d.t("favoritos.quitar-mensaje", "\(fav.tituloVisible)")
        case .eliminarColeccion(let col, let afectados):
            if afectados == 0 {
                return TextosZona02d.t("favoritos.eliminar-mensaje-vacia", "\(col.nombre)")
            }
            if afectados == 1 {
                return TextosZona02d.t("favoritos.eliminar-mensaje-uno", col.nombre)
            }
            return TextosZona02d.t("favoritos.eliminar-mensaje-otros", col.nombre,
                                   FormatoNumeros.entero(afectados))
        }
    }
}

struct VistaFavoritos: View {
    @Environment(AlmacenFavoritos.self) private var favoritos
    @Environment(EstadoSecciones.self) private var estado
    @Environment(GestorVentanasFicha.self) private var gestorFichas
    @Environment(\.openWindow) private var openWindow
    @Environment(AlmacenExplorador.self) private var explorador
    @Environment(AlmacenApp.self) private var almacen
    @FocusState private var foco: String?
    @State private var ancho: CGFloat = 900
    @State private var filtros = FiltrosFavoritos()
    @State private var nombreColeccion = ""
    @State private var mensaje = ""
    /// La modalidad se presenta con la taxonomía única y su recuento.
    @State private var filtroModalidad: ModalidadBrida?
    @State private var mostrandoAnadir = false
    @State private var editandoFavorito: FavoritoBrida?
    /// Lo que había guardado al abrir el formulario.
    @State private var alAbrirFavorito: FavoritoBrida?
    @State private var viendoDetalle: FavoritoBrida?
    @State private var renombrandoColeccion: ColeccionBrida?
    @State private var confirmacion: ConfirmacionFavoritos?
    /// La barra de filtros se recuerda entre sesiones como en las demás secciones.
    @AppStorage("favoritos.filtros.plegada") private var barraPlegada = false

    /// Primero los filtros comunes (fuente, colección y texto) y después la
    /// modalidad de la taxonomía, que cuenta y filtra con la misma regla.
    private var visibles: [FavoritoBrida] {
        var comunes = filtros
        comunes.modalidad = nil
        let base = favoritos.estado.filtrados(comunes)
        return base.filter { ModalidadBrida.coincide(clave: $0.modalidad, con: filtroModalidad) }
    }

    private var recuentosModalidad: [ModalidadBrida: Int] {
        var comunes = filtros
        comunes.modalidad = nil
        return ModalidadBrida.recuentos(favoritos.estado.filtrados(comunes).map { [$0.modalidad] })
    }

    private var sinFiltroModalidad: [FavoritoBrida] {
        var comunes = filtros
        comunes.modalidad = nil
        return favoritos.estado.filtrados(comunes)
    }

    private var hayFiltrosActivos: Bool {
        filtros.fuente != nil || filtros.coleccionId != nil || filtroModalidad != nil
            || !filtros.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        // Sin favoritos no hay nada que filtrar: la primera pantalla es el
        // estado vacío con su acción, sin barra ni regla de filtros inertes.
        Group {
            if favoritos.estado.favoritos.isEmpty {
                ContenedorSeccion { contenidoFavoritos }
            } else {
                ContenedorSeccion {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        barraFiltros
                        colecciones
                    }
                } contenido: {
                    contenidoFavoritos
                }
            }
        }
        .cabeceraBrida(subtitulo: TextosZona02d.t("favoritos.subtitulo"))
        .task(id: favoritos.estado.favoritos.map(\.id)) {
            await explorador.completarFavoritos(favoritos.estado.favoritos)
        }
        .alActualizarBrida("favoritos") {
            favoritos.recargar()
            explorador.favoritos = [:]
            Task { await explorador.completarFavoritos(favoritos.estado.favoritos) }
        }
        .hojaBrida(isPresented: $mostrandoAnadir, titulo: TextosZona02d.t("favoritos.anadir")) {
            FormularioFavoritoVista(
                favoritoInicial: nil,
                colecciones: favoritos.estado.colecciones
            ) { proveedor, modeloId, titulo, modalidad, coleccionId in
                let nuevo = FavoritoBrida(
                    proveedor: proveedor,
                    modeloId: modeloId,
                    titulo: titulo,
                    modalidad: modalidad,
                    coleccionId: coleccionId
                )
                guard favoritos.agregar(nuevo) else {
                    return TextosZona02d.t("favoritos.error-duplicado")
                }
                mensaje = TextosZona02d.t("favoritos.anadido", "\(nuevo.tituloVisible)")
                return nil
            }
        }
        .hojaBrida(item: $editandoFavorito, titulo: TextosZona02d.t("favoritos.editar")) { favorito in
            FormularioFavoritoVista(
                favoritoInicial: favorito,
                colecciones: favoritos.estado.colecciones
            ) { _, _, titulo, modalidad, coleccionId in
                var formulario = favorito
                formulario.titulo = titulo
                formulario.modalidad = modalidad
                formulario.coleccionId = coleccionId
                let resultado = favoritos.guardarEdicion(formulario, alAbrir: alAbrirFavorito ?? favorito)
                guard resultado.guardado else {
                    if let ahora = favoritos.estado.favoritos.first(where: { $0.id == favorito.id }) {
                        alAbrirFavorito = EdicionCompartida.siguienteIntento(
                            alAbrir: alAbrirFavorito ?? favorito, formulario: formulario, ahora: ahora,
                            campos: FavoritoBrida.editables)
                    }
                    return resultado.chocan.isEmpty ? TextosZona02d.t("favoritos.error-actualizar")
                        : EdicionCompartida.aviso(resultado.chocan)
                }
                mensaje = TextosZona02d.t("favoritos.actualizado", "\(titulo.trimmingCharacters(in: .whitespacesAndNewlines))")
                return nil
            }
        }
        .onChange(of: editandoFavorito) { _, nuevo in alAbrirFavorito = nuevo }
        .hojaBrida(item: $viendoDetalle, titulo: TextosZona02d.t("favoritos.detalle-titulo")) { favorito in
            let actual = favoritos.estado.favoritos.first(where: { $0.id == favorito.id }) ?? favorito
            DetalleFavoritoVista(
                favorito: actual,
                nombreColeccion: favoritos.estado.nombreColeccion(actual.coleccionId),
                alBuscar: {
                    viendoDetalle = nil
                    NavegacionFavoritos.abrirBusqueda(actual, en: estado)
                },
                alAbrirFicha: {
                    viendoDetalle = nil
                    let idFicha = NavegacionFavoritos.idVentanaFicha(para: actual)
                    gestorFichas.abrir(idFicha)
                    openWindow(id: VentanaFichaScene.id, value: idFicha)
                },
                alEditar: {
                    viendoDetalle = nil
                    editandoFavorito = actual
                },
                alQuitar: {
                    viendoDetalle = nil
                    confirmacion = .quitarFavorito(actual)
                }
            )
        }
        .hojaBrida(item: $renombrandoColeccion, titulo: TextosZona02d.t("favoritos.renombrar-titulo")) { coleccion in
            RenombrarColeccionVista(coleccion: coleccion) { nuevoNombre in
                guard favoritos.renombrarColeccion(coleccion.id, nombre: nuevoNombre) else {
                    return TextosZona02d.t("favoritos.error-renombrar")
                }
                mensaje = TextosZona02d.t("favoritos.renombrada", "\(nuevoNombre.trimmingCharacters(in: .whitespacesAndNewlines))")
                return nil
            }
        }
        .dialogoBrida(
            confirmacion?.titulo ?? TextosZona02d.t("comun.confirmar"),
            isPresented: Binding(
                get: { confirmacion != nil },
                set: { if !$0 { confirmacion = nil } }
            ),
            mensaje: confirmacion?.mensaje ?? "",
            confirmar: AccionDialogoBrida(
                titulo: confirmacion?.boton ?? TextosZona02d.t("comun.confirmar"),
                destructiva: true,
                accion: ejecutarConfirmacion
            )
        )
    }

    private var contenidoFavoritos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            lista
            if !mensaje.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo).accessibilityHidden(true)
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Estilo.espacioMicro)
                    Button(TextosZona02d.t("comun.cerrar")) { mensaje = "" }
                        .buttonStyle(.bridaSecundario)
                }
                .padding(Estilo.espacioGrupo)
                .background(Estilo.relleno, in: Estilo.forma(.panel))
                .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            }
        }
    }

    private var barraFiltros: some View {
        BarraFiltrosBrida(
            consulta: $filtros.texto,
            indicacion: TextosZona02d.t("favoritos.indicacion-busqueda"),
            seccion: TextosZona02d.t("favoritos.seccion"),
            activos: activos,
            vista: .constant(.lista),
            plegada: $barraPlegada,
            mostrarVista: false,
            limpiar: accionLimpiar,
            orden: { ordenFavoritos },
            filtros: { filtrosFavoritos })
    }

    /// Controles de la derecha de la barra: recuento, modalidad y alta.
    @ViewBuilder
    private var ordenFavoritos: some View {
        RecuentoFilasBrida(filtradas: visibles.count, total: sinFiltroModalidad.count,
                           singular: TextosZona02d.t("favoritos.recuento-uno"), plural: TextosZona02d.t("favoritos.recuento-otros"))
        FiltroModalidadBrida(recuentos: recuentosModalidad,
                             total: sinFiltroModalidad.count,
                             seleccion: $filtroModalidad)
            .fixedSize()
        Button(TextosZona02d.t("favoritos.anadir")) { mostrandoAnadir = true }
            .buttonStyle(.bridaPrimario)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// El panel «Filtros»: fuente y colección, en columna.
    @ViewBuilder
    private var filtrosFavoritos: some View {
        MenuBrida<String>(
            TextosZona02d.t("x.ficha.fuente-boton"),
            opciones: [("todas", TextosZona02d.t("x.filtro.todas"))] + ProveedorFavorito.allCases.map { ($0.rawValue, $0.titulo) },
            seleccion: Binding(
                get: { filtros.fuente?.rawValue ?? "todas" },
                set: { filtros.fuente = $0 == "todas" ? nil : ProveedorFavorito(rawValue: $0) }
            )
        )
        MenuBrida<String>(
            TextosZona02d.t("comun.coleccion"),
            opciones: [("todas", TextosZona02d.t("x.filtro.todas"))]
                + favoritos.estado.colecciones.map { ($0.id, $0.nombre) },
            seleccion: Binding(
                get: { filtros.coleccionId ?? "todas" },
                set: { filtros.coleccionId = $0 == "todas" ? nil : $0 }
            )
        )
    }

    private var accionLimpiar: (() -> Void)? {
        hayFiltrosActivos ? { limpiarFiltrosLocales() } : nil
    }

    /// Filtros activos como chips quitables; el texto de la consulta va en el campo.
    private var activos: [FiltroActivoBrida] {
        var salida: [FiltroActivoBrida] = []
        if let fuente = filtros.fuente {
            salida.append(FiltroActivoBrida(id: "fuente", titulo: TextosZona02d.t("ficha-catalogo.fuente", "\(fuente.titulo)")) {
                filtros.fuente = nil
            })
        }
        if let id = filtros.coleccionId, let nombre = favoritos.estado.nombreColeccion(id) {
            salida.append(FiltroActivoBrida(id: "coleccion", titulo: TextosZona02d.t("favoritos.filtro-coleccion", "\(nombre)")) {
                filtros.coleccionId = nil
            })
        }
        if let modalidad = filtroModalidad {
            salida.append(FiltroActivoBrida(id: "modalidad", titulo: TextosZona02d.t("insignia-modalidad.modalidad-2", "\(modalidad.titulo)")) {
                filtroModalidad = nil
            })
        }
        return salida
    }

    private func limpiarFiltrosLocales() {
        filtros = FiltrosFavoritos()
        filtroModalidad = nil
    }

    /// Colecciones en una sola fila de chips; el alta vive al lado, sin panel propio.
    private var colecciones: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("favoritos.colecciones"))
            ForEach(favoritos.estado.colecciones) { coleccion in
                HStack(spacing: Estilo.espacioMicro) {
                    Button {
                        renombrandoColeccion = coleccion
                    } label: {
                        ConteoBrida(coleccion.nombre)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                    .tooltipBrida(TextosZona02d.t("favoritos.renombrar-tooltip", "\(coleccion.nombre)"))
                    .accessibilityLabel(TextosZona02d.t("favoritos.renombrar-accesible", "\(coleccion.nombre)"))
                    Button {
                        let afectados = favoritos.estado.favoritos.filter { $0.coleccionId == coleccion.id }.count
                        confirmacion = .eliminarColeccion(coleccion, afectados: afectados)
                    } label: {
                        IconoPixel(.cerrar).foregroundStyle(Estilo.textoSecundario)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                    .accessibilityLabel(TextosZona02d.t("favoritos.eliminar-accesible", "\(coleccion.nombre)"))
                }
            }
            HStack(spacing: Estilo.espacioMicro) {
                CampoTextoBrida(TextosZona02d.t("favoritos.nueva-coleccion"), texto: $nombreColeccion)
                    .frame(width: 180)
                Button(TextosZona02d.t("comun.crear")) { crearColeccion() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(nombreColeccion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var lista: some View {
        Group {
            if favoritos.estado.favoritos.isEmpty {
                // Sin enlace a otra sección: abrir modelos ya está en la barra lateral.
                // La acción local del vacío abre el alta manual.
                EstadoSinDatos(
                    titulo: TextosVacioSeccion.favoritos.titulo,
                    causa: TextosVacioSeccion.favoritos.causa,
                    esError: false,
                    accion: TextosZona02d.t("favoritos.anadir"),
                    refrescar: { mostrandoAnadir = true },
                    icono: .favorito)
                    .centrado()
            } else {
                if visibles.isEmpty {
                    EstadoSinDatos(
                        titulo: TextosZona02d.t("favoritos.sin-coincidencias"),
                        causa: TextosZona02d.t("favoritos.sin-coincidencias-causa"),
                        esError: false,
                        accion: TextosZona02d.t("explorador.quitar-filtros"),
                        refrescar: limpiarFiltrosLocales,
                        icono: .favorito)
                } else {
                    let instalados = almacen.inventario.valor.map { Set($0.compactMap(\.repo)) }
                    ListaBrida(visibles) { favorito in fila(favorito, instalados: instalados) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
                }
            }
        }
    }

    /// La fila de Hugging Face, con el nombre que le puso la persona y su menú.
    private func fila(_ favorito: FavoritoBrida, instalados: Set<String>?) -> some View {
        let visible = NombreModelo.visible(favorito.modeloId)
        // Lo que se guardó sin tocar es el nombre del repositorio, y ese se enseña limpio.
        let deFuera = [favorito.modeloId, favorito.modeloId.split(separator: "/").last.map(String.init) ?? "", visible.nombre,
                       NombreModelo.etiqueta(favorito.modeloId).titulo]
        let propio = favorito.proveedor == .hf && deFuera.contains(favorito.tituloVisible) ? nil : favorito.tituloVisible
        let coleccion = favoritos.estado.nombreColeccion(favorito.coleccionId)
        return FilaResultadoHF(
            item: explorador.item(de: favorito, instalados: instalados),
            propio: .init(proveedor: favorito.proveedor == .hf ? .hf : .civitai, nombre: propio,
                          nota: coleccion.map { TextosZona02d.t("favoritos.en-coleccion", $0) }),
            elegida: false, estrecha: ancho < 620, focoResultado: $foco, abrir: { abrirFicha(favorito) }) {
            MenuAccionesBrida(TextosZona02d.t("favoritos.mas-de", propio ?? visible.nombre), acciones: acciones(favorito),
                              estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true)
        }
    }

    private func abrirFicha(_ favorito: FavoritoBrida) {
        let idFicha = NavegacionFavoritos.idVentanaFicha(para: favorito)
        gestorFichas.abrir(idFicha)
        openWindow(id: VentanaFichaScene.id, value: idFicha)
    }

    private func acciones(_ favorito: FavoritoBrida) -> [AccionMenuBrida] {
        let colecciones: [AccionMenuBrida] = favoritos.estado.colecciones.isEmpty ? []
            : ([(nil, TextosZona02d.t("favoritos.sin-coleccion"))] + favoritos.estado.colecciones.map { ($0.id, $0.nombre) })
                .enumerated().map { indice, opcion in
                    AccionMenuBrida(titulo: opcion.1, marcada: favorito.coleccionId == opcion.0, abreGrupo: indice == 0) {
                        favoritos.asignar(coleccionId: opcion.0, proveedor: favorito.proveedor, modeloId: favorito.modeloId)
                    }
                }
        return [
            AccionMenuBrida(titulo: TextosZona02d.t("favoritos.abrir-ficha-ventana")) { abrirFicha(favorito) },
            AccionMenuBrida(titulo: TextosZona02d.t("favoritos.buscar-en", "\(favorito.proveedor.titulo)")) {
                NavegacionFavoritos.abrirBusqueda(favorito, en: estado)
            },
            AccionMenuBrida(titulo: TextosZona02d.t("favoritos.ver-detalle")) { viendoDetalle = favorito },
            AccionMenuBrida(titulo: TextosZona02d.t("comun.editar")) { editandoFavorito = favorito },
        ] + colecciones + [
            AccionMenuBrida(titulo: TextosZona02d.t("favoritos.quitar-de-favoritos"), destructiva: true, abreGrupo: true) {
                confirmacion = .quitarFavorito(favorito)
            },
        ]
    }

    private func ejecutarConfirmacion() {
        guard let actual = confirmacion else { return }
        confirmacion = nil
        switch actual {
        case .quitarFavorito(let favorito):
            guard favoritos.quitar(proveedor: favorito.proveedor, modeloId: favorito.modeloId) else { return }
            mensaje = TextosZona02d.t("favoritos.quitado", "\(favorito.tituloVisible)")
        case .eliminarColeccion(let coleccion, _):
            guard favoritos.eliminarColeccion(coleccion.id) else { return }
            if filtros.coleccionId == coleccion.id { filtros.coleccionId = nil }
            mensaje = TextosZona02d.t("favoritos.eliminada", "\(coleccion.nombre)")
        }
    }

    private func crearColeccion() {
        let limpio = nombreColeccion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }
        guard favoritos.crearColeccion(limpio) else { return }
        mensaje = TextosZona02d.t("favoritos.creada", "\(limpio)")
        nombreColeccion = ""
    }
}

private struct FormularioFavoritoVista: View {
    let favoritoInicial: FavoritoBrida?
    let colecciones: [ColeccionBrida]
    let alGuardar: (ProveedorFavorito, String, String, String?, String?) -> String?

    @Environment(\.cerrarBrida) private var dismiss
    @State private var proveedor: ProveedorFavorito
    @State private var modeloId: String
    @State private var titulo: String
    @State private var modalidad: String
    @State private var coleccionId: String
    @State private var avisoValidacion: String?

    private var esEdicion: Bool { favoritoInicial != nil }

    init(
        favoritoInicial: FavoritoBrida?,
        colecciones: [ColeccionBrida],
        alGuardar: @escaping (ProveedorFavorito, String, String, String?, String?) -> String?
    ) {
        self.favoritoInicial = favoritoInicial
        self.colecciones = colecciones
        self.alGuardar = alGuardar
        _proveedor = State(initialValue: favoritoInicial?.proveedor ?? .hf)
        _modeloId = State(initialValue: favoritoInicial?.modeloId ?? "")
        _titulo = State(initialValue: favoritoInicial?.titulo ?? "")
        _modalidad = State(initialValue: ModalidadBrida.desdeClave(favoritoInicial?.modalidad)?.rawValue ?? "")
        _coleccionId = State(initialValue: favoritoInicial?.coleccionId ?? "sin")
    }

    private var opcionesModalidad: [(String, String)] {
        [("", TextosZona02d.t("favoritos.sin-clasificar"))] + ModalidadBrida.allCases.map { ($0.rawValue, $0.titulo) }
    }

    private var opcionesColeccion: [(String, String)] {
        [("sin", TextosZona02d.t("favoritos.sin-coleccion"))] + colecciones.map { ($0.id, $0.nombre) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if esEdicion {
                FilaClaveValor(TextosZona02d.t("favoritos.proveedor"), proveedor.titulo, anchoClave: 124)
                FilaClaveValor(TextosZona02d.t("favoritos.identificador"), modeloId, anchoClave: 124)
                ReglaBrida()
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    EtiquetaBrida(TextosZona02d.t("favoritos.proveedor"))
                    SelectorBrida(
                        opciones: ProveedorFavorito.allCases.map { ($0, $0.titulo) },
                        seleccion: $proveedor,
                        etiquetaAccesible: TextosZona02d.t("favoritos.proveedor-accesible")
                    )
                }
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    EtiquetaBrida(TextosZona02d.t("favoritos.identificador-etiqueta"))
                    CampoTextoBrida(
                        proveedor == .hf ? TextosZona02d.t("favoritos.ejemplo-id-hf") : TextosZona02d.t("favoritos.ejemplo-id-civitai"),
                        texto: $modeloId
                    )
                }
            }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02d.t("favoritos.titulo-visible"))
                CampoTextoBrida(TextosZona02d.t("favoritos.nombre-legible"), texto: $titulo)
            }
            HStack(spacing: Estilo.espacioGrupo) {
                MenuBrida(TextosZona02d.t("modalidad.modalidad"), opciones: opcionesModalidad, seleccion: $modalidad)
                MenuBrida(TextosZona02d.t("comun.coleccion"), opciones: opcionesColeccion, seleccion: $coleccionId)
            }
            if let avisoValidacion {
                Text(avisoValidacion).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Estilo.espacioControl)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02d.t("comun.cancelar")) { dismiss() }.buttonStyle(.bridaSecundario)
                Button(esEdicion ? TextosZona02d.t("favoritos.guardar-cambios") : TextosZona02d.t("comun.anadir")) { guardar() }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 460, idealWidth: 520)
    }

    private func guardar() {
        let idLimpio = modeloId.trimmingCharacters(in: .whitespacesAndNewlines)
        let tituloLimpio = titulo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idLimpio.isEmpty else {
            avisoValidacion = TextosZona02d.t("favoritos.error-id-vacio")
            return
        }
        let tituloFinal = tituloLimpio.isEmpty ? idLimpio : tituloLimpio
        if let fallo = alGuardar(
            proveedor,
            idLimpio,
            tituloFinal,
            modalidad.isEmpty ? nil : modalidad,
            coleccionId == "sin" ? nil : coleccionId
        ) {
            avisoValidacion = fallo
            return
        }
        dismiss()
    }
}

private struct DetalleFavoritoVista: View {
    let favorito: FavoritoBrida
    let nombreColeccion: String?
    let alBuscar: () -> Void
    let alAbrirFicha: () -> Void
    let alEditar: () -> Void
    let alQuitar: () -> Void
    @Environment(\.cerrarBrida) private var dismiss
    @State private var copiado = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(favorito.tituloVisible).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            ReglaBrida()
            FilaClaveValor(TextosZona02d.t("favoritos.proveedor"), favorito.proveedor.titulo, anchoClave: 124)
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02d.t("favoritos.identificador"), favorito.modeloId, anchoClave: 124)
                Button(copiado ? TextosZona02d.t("favoritos.copiado") : TextosZona02d.t("comun.copiar")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(favorito.modeloId, forType: .string)
                    copiado = true
                }
                .buttonStyle(.bridaSecundario)
            }
            FilaClaveValor(TextosZona02d.t("modalidad.modalidad"), ModalidadBrida.desdeClave(favorito.modalidad)?.titulo ?? TextosZona02d.t("favoritos.sin-clasificar"), anchoClave: 124)
            FilaClaveValor(TextosZona02d.t("comun.coleccion"), nombreColeccion ?? TextosZona02d.t("favoritos.sin-coleccion"), anchoClave: 124)
            FilaClaveValor(TextosZona02d.t("favoritos.anadido-campo"), FormatoNumeros.fecha(texto: favorito.anadido), anchoClave: 124)
            Spacer(minLength: Estilo.espacioControl)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comun.quitar")) { alQuitar() }
                    .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                Button(TextosZona02d.t("comun.editar")) { alEditar() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("inicio.abrir-ficha")) { alAbrirFicha() }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("comun.buscar")) { alBuscar() }
                    .buttonStyle(.bridaPrimario)
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02d.t("comun.cerrar")) { dismiss() }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 500, idealWidth: 560)
    }
}

private struct RenombrarColeccionVista: View {
    let coleccion: ColeccionBrida
    let alGuardar: (String) -> String?
    @Environment(\.cerrarBrida) private var dismiss
    @State private var nombre: String
    @State private var avisoValidacion: String?

    init(coleccion: ColeccionBrida, alGuardar: @escaping (String) -> String?) {
        self.coleccion = coleccion
        self.alGuardar = alGuardar
        _nombre = State(initialValue: coleccion.nombre)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(TextosZona02d.t("favoritos.nombre-coleccion"))
            CampoTextoBrida(TextosZona02d.t("favoritos.nombre-coleccion"), texto: $nombre)
            if let avisoValidacion {
                Text(avisoValidacion).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02d.t("comun.cancelar")) { dismiss() }.buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("comun.guardar")) {
                    if let fallo = alGuardar(nombre) {
                        avisoValidacion = fallo
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(.bridaPrimario)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 380, idealWidth: 440)
    }
}
