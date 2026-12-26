//
//  VistaDocumentos.swift — chat con documentos, carpetas y páginas web
//
//  El chat es la pieza principal: la transcripción ocupa el área de trabajo y el
//  compositor queda fijo abajo. Las colecciones y el estado real de cada fuente
//  viven en una columna secundaria que se pliega (o en una hoja en ventanas
//  estrechas), de modo que la tabla nunca desplaza la conversación fuera de vista.
//
//  Reutiliza los componentes comunes de Brida (`EstadoSinDatos`, `InsigniaBrida`,
//  `DesplegableBrida`, `Estilo`). Todo se procesa en local; las citas abren el
//  archivo, lo revelan en Finder o, si la fuente es una URL, abren la página.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que se edita en el panel de fuentes. Es observable porque el panel también se abre como
/// hoja, que solo se repinta con lo que lee en su propio `body`.
@Observable
@MainActor
final class EdicionFuentesDocumentos {
    /// Colección con sus errores desplegados.
    var erroresAbiertosID: String?
    /// Dirección que se pega para indexar una página web.
    var urlNueva = ""
}

struct VistaDocumentos: View {
    @Bindable var almacen: AlmacenDocumentos
    @Environment(\.disposicionBrida) private var disposicion
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @State private var edicion = EdicionFuentesDocumentos()
    @State private var copiadoID: String?
    @State private var nombreNuevaColeccion = ""
    @State private var mostrandoCrear = false
    @State private var mostrandoFuentes = false
    @State private var panelFuentesVisible = true
    @State private var rutasPendientes: [String] = []
    /// Rutas que dejan un arrastre o un Servicio de macOS para indexar aquí.
    @State private var peticion = PeticionDocumentosBrida.compartido

    private var esEstrecha: Bool { disposicion == .estrecha }
    private var anchoPanel: CGFloat { disposicion == .amplia ? 340 : 300 }

    private var opcionesModelo: [(valor: String?, titulo: String)] {
        almacen.modelosDisponibles.map { (valor: $0.id, titulo: $0.nombre) }
    }

    private var opcionesColeccion: [(valor: String?, titulo: String)] {
        [(valor: nil, titulo: almacen.colecciones.isEmpty ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.001") : TextosZona02a.t("zona02a.documentosvistadocumentosswift.002"))]
            + almacen.colecciones.map { (valor: Optional($0.id), titulo: $0.nombre) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            barraControles
            ReglaBrida()
            if esEstrecha {
                areaChat
            } else if panelFuentesVisible {
                HStack(alignment: .top, spacing: 0) {
                    areaChat
                    ReglaBrida(vertical: true)
                    panelFuentes(ancho: anchoPanel)
                }
            } else {
                areaChat
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .recibeSoltarBrida(.documentos)
        .task {
#if !BRIDA_SIN_CAPTURAS
            if let escenario = ArgumentosCaptura.documentos() {
                almacen.aplicarSemillaCaptura(escenario, rutaArchivoPrueba: ArgumentosCaptura.documentosRuta())
            } else {
                await consumirPeticion()
                await almacen.cargar()
            }
#else
            await consumirPeticion()
            await almacen.cargar()
#endif
            // Solo en la captura de una ranura: el mismo alta que el botón «Añadir página».
            if let url = ArgumentosCaptura.urlDocumentos() {
                edicion.urlNueva = url
                anadirURL()
            }
            switch ArgumentosCaptura.documentosFuentes() {
            case "hoja": mostrandoFuentes = true
            case "plegadas": panelFuentesVisible = false
            default: break
            }
        }
        .onChange(of: modeloDeBusquedaListo, initial: true) { _, listo in
            if listo { Task { await almacen.retomarCreacion() } }
        }
        .onChange(of: almacen.anadidasTrasEsperar) { _, _ in
            if !almacen.creandoColeccion { Task { await almacen.refrescarLista() } }
        }
        .onChange(of: peticion.pendiente) { _, urls in
            guard !urls.isEmpty else { return }
            Task { await consumirPeticion() }
        }
        .dialogoBrida(
            TextosZona02a.t("zona02a.documentosvistadocumentosswift.003"),
            isPresented: Binding(
                get: { !almacen.coleccionesParaBorrar.isEmpty },
                set: { if !$0 { almacen.coleccionesParaBorrar = [] } }
            ),
            mensaje: mensajeBorrado,
            confirmar: AccionDialogoBrida(titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.003"), destructiva: true) {
                Task { await almacen.borrarConfirmado() }
            }
        )
        .hojaBrida(isPresented: $mostrandoCrear, titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.004")) {
            hojaCrearColeccion
        }
        .hojaBrida(isPresented: $mostrandoFuentes, titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.005")) {
            ContenidoVivoHoja { panelFuentes(enHoja: true) }
                .frame(minWidth: 420)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("documentos.titulo.accesible"))
    }

    /// Crea la colección con las rutas que dejó el arrastre o el Servicio,
    /// reutilizando el flujo de siempre (progreso, errores y modelo que falte).
    private func consumirPeticion() async {
        let urls = peticion.pendiente
        guard !urls.isEmpty else { return }
        peticion.vaciar()
        let nombre: String
        if urls.count == 1 {
            nombre = urls[0].lastPathComponent
        } else {
            nombre = TextosZona02a.t("zona02a.documentosvistadocumentosswift.006", String(describing: (urls[0].lastPathComponent)), String(describing: (urls.count - 1)))
        }
        await almacen.crearColeccion(rutas: urls.map(\.path), nombre: nombre)
    }

    private var mensajeBorrado: String {
        let nombres = almacen.coleccionesParaBorrar.map(\.nombre)
        if nombres.count > 1 {
            return TextosZona02a.t("documentos.quitar-ausentes.mensaje", FormatoNumeros.entero(nombres.count))
        }
        let nombre = nombres.first ?? TextosZona02a.t("zona02a.documentosvistadocumentosswift.007")
        return TextosZona02a.t("zona02a.documentosvistadocumentosswift.008", String(describing: (nombre)))
    }

    // MARK: - Fases de la lista

    private var faseCarga: Bool {
        switch almacen.faseLista {
        case .inicial, .cargando: return true
        default: return false
        }
    }

    private var faseListo: Bool {
        switch almacen.faseLista {
        case .listo: return true
        default: return false
        }
    }

    // MARK: - Controles superiores

    private var barraControles: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioControl) {
                selectoresBarra
                Spacer(minLength: Estilo.espacioControl)
                accionesBarra
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    selectoresBarra
                    Spacer(minLength: 0)
                }
                HStack(spacing: Estilo.espacioControl) {
                    accionesBarra
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
    }

    @ViewBuilder
    private var selectoresBarra: some View {
        if !faseCarga {
            // El modelo solo se nombra si el inventario vivo tiene algún nombre:
            // un modelo que el servicio inventa pero el inventario no nombra no aparece.
            if !almacen.modelosInventario.isEmpty {
                MenuBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.009"), opciones: opcionesModelo, seleccion: $almacen.modelo)
                    .fixedSize()
                    .tooltipBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.010"))
            }
            MenuBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.011"), opciones: opcionesColeccion, seleccion: $almacen.coleccionSeleccionadaID)
                .fixedSize()
                .tooltipBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.012"))
        }
    }

    @ViewBuilder
    private var accionesBarra: some View {
        // «Nueva colección…» se oculta en la barra cuando el panel ya ofrece la
        // acción de vacío (ventanilla no estrecha, panel visible, sin colecciones).
        if !panelOfreceVacio {
            Button(TextosZona02a.t("documentos.nueva-coleccion")) { abrirPanelRutas() }
                .buttonStyle(.bridaPrimario)
                .fixedSize()
                .disabled(almacen.creandoColeccion)
                .accessibilityLabel(TextosZona02a.t("documentos.nueva-coleccion.etiqueta"))
        }
        Button(TextosZona02a.t("comun.actualizar")) { Task { await almacen.refrescarLista() } }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(almacen.creandoColeccion || almacen.borrandoColeccion)
            .accessibilityLabel(TextosZona02a.t("documentos.actualizar.etiqueta"))
        Button(TextosZona02a.t("documentos.nueva-conversacion")) { almacen.nuevaConversacion() }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(almacen.enviando || almacen.mensajes.isEmpty)
            .accessibilityLabel(TextosZona02a.t("documentos.nueva-conversacion.etiqueta"))
        Button(esEstrecha ? TextosZona02a.t("documentos.fuentes") : (panelFuentesVisible ? TextosZona02a.t("documentos.ocultar-fuentes") : TextosZona02a.t("documentos.fuentes"))) {
            if esEstrecha {
                mostrandoFuentes = true
            } else {
                panelFuentesVisible.toggle()
            }
        }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .accessibilityLabel(esEstrecha
                                ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.013")
                                : (panelFuentesVisible
                                    ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.014")
                                    : TextosZona02a.t("zona02a.documentosvistadocumentosswift.015")))
    }

    private var panelOfreceVacio: Bool {
        !esEstrecha && panelFuentesVisible && almacen.colecciones.isEmpty && faseListo
    }

    // MARK: - Área de chat (transcripción, barra de estado y compositor)

    private var areaChat: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { lector in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                        franjaPrivacidad
                        if almacen.esperaModelo != nil, almacen.vacioChatModelos() != .sinModeloInstalado {
                            avisoFaltaModelo
                        } else if let avisoEmbedding = almacen.avisoEmbedding {
                            avisoEmbeddingVista(avisoEmbedding)
                        }
                        contenidoChat
                        Color.clear.frame(height: 1).id("doc-chat-final")
                    }
                    .padding(.horizontal, Estilo.espacioMargen)
                    .padding(.vertical, Estilo.espacioTarjeta)
                }
                .barrasBrida()
                .onChange(of: almacen.mensajes.count) { _, _ in
                    lector.scrollTo("doc-chat-final", anchor: .bottom)
                }
                .onChange(of: almacen.respuestaEnCurso.count) { _, _ in
                    lector.scrollTo("doc-chat-final", anchor: .bottom)
                }
            }
            barraEstadoEnvio
            ReglaBrida()
            compositor
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var contenidoChat: some View {
        if faseCarga {
            EstadoCargando(seccion: TextosZona02a.t("zona02a.documentosvistadocumentosswift.016"), forma: .lineas)
        } else {
            switch almacen.vacioChatModelos() {
            case .conversacion:
                bloqueConversacion
            case .sinModeloInstalado:
                chatSinModelo
            case .inventarioNoConsultable:
                chatSinInventario
            }
        }
    }

    private var chatSinModelo: some View {
        FaltaParaUsarVista(titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.017"), .chat, .embeddings)
    }

    /// El inventario de la app no se pudo consultar: no es que no haya modelos,
    /// es que no se sabe. Se ofrece reintentar la lectura viva del inventario.
    private var chatSinInventario: some View {
        EstadoSinDatos(
            titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.020"),
            causa: TextosZona02a.t("zona02a.documentosvistadocumentosswift.021"),
            esError: true,
            accion: TextosZona02a.t("zona02a.documentosvistadocumentosswift.022")
        ) {
            Task {
                if let reintento = almacen.reintentoInventario {
                    await reintento()
                }
            }
        }
    }

    // MARK: - Privacidad y avisos del modelo de búsqueda

    private var franjaPrivacidad: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.escaneoLimpio)
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            Text(TextosZona02a.t("documentos.privacidad"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .padding(.vertical, Estilo.espacioControl)
        .cajaBrida()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documentos-privacidad")
    }

    private var modeloDeBusquedaListo: Bool {
        app?.puestaEnMarcha.estado?.capacidades.contains { $0.id == .embeddings && $0.fase == .lista } ?? false
    }

    /// Lo elegido no se pierde: al terminar la instalación se crea la colección.
    private var avisoFaltaModelo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("documentos.falta-modelo"))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(Estilo.texto)
            Text(TextosZona02a.t("documentos.falta-modelo-causa"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            BotonInstalarLoQueFalta(capacidades: [.embeddings])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .margenCaja(Estilo.espacioGrupo)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentos-falta-modelo")
    }

    private func avisoEmbeddingVista(_ texto: String) -> some View {
        let prefijo = TextosZona02a.t("zona02a.documentosvistadocumentosswift.051")
        let cuerpo = texto.hasPrefix(prefijo) ? String(texto.dropFirst(prefijo.count)) : texto
        return HStack(alignment: .top, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02a.t("documentos.embedding-no-disponible"))
                    .font(Estilo.fuente(.etiqueta))
                    .foregroundStyle(Estilo.estadoTrabajando)
                Text(verbatim: cuerpo)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: Estilo.estadoTrabajando, grosor: Estilo.grosorLinea)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documentos-aviso-embedding")
    }

    // MARK: - Panel de fuentes (colecciones y estado real de cada fuente)

    private func panelFuentes(ancho: CGFloat = 300, enHoja: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            encabezadoPanel
            ReglaBrida()
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    panelContenido
                }
                .padding(.horizontal, Estilo.espacioGrupo)
                .padding(.top, Estilo.espacioGrupo)
            }
            .barrasBrida()
            ReglaBrida()
            filaAnadirURL
                .padding(.horizontal, Estilo.espacioGrupo)
                .padding(.vertical, Estilo.espacioGrupo)
        }
        .frame(minWidth: enHoja ? 0 : ancho, idealWidth: enHoja ? nil : ancho,
               maxWidth: enHoja ? .infinity : ancho, maxHeight: .infinity, alignment: .topLeading)
        .background(enHoja ? Estilo.superficie : Estilo.relleno)
    }

    private var encabezadoPanel: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("zona02a.documentosvistadocumentosswift.005"))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(Estilo.textoEnfasis)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Estilo.espacioGrupo)
        .padding(.top, Estilo.espacioGrupo)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documentos-panel-fuentes")
    }

    @ViewBuilder
    private var panelContenido: some View {
        switch almacen.faseLista {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02a.t("zona02a.documentosvistadocumentosswift.023"), forma: .lineas)
        case let .error(causa):
            EstadoSinDatos(
                titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.024"),
                causa: ErrorLegible.legible(causa),
                esError: true,
                accion: TextosZona02a.t("zona02a.documentosvistadocumentosswift.022")
            ) {
                Task { await almacen.refrescarLista() }
            }
        case .listo:
            if almacen.colecciones.isEmpty {
                EstadoSinDatos(
                    titulo: TextosZona02a.t("zona02a.documentosvistadocumentosswift.025"),
                    causa: TextosZona02a.t("zona02a.documentosvistadocumentosswift.026"),
                    esError: false,
                    accion: TextosZona02a.t("zona02a.documentosvistadocumentosswift.027")
                ) {
                    abrirPanelRutas()
                }
            } else {
                let ausentes = almacen.coleccionesSinArchivos
                let sueltas = Set(ausentes.count > 1 ? ausentes.map(\.id) : [])
                ForEach(almacen.colecciones.filter { !sueltas.contains($0.id) || $0.id == almacen.coleccionSeleccionadaID }) { col in
                    filaFuente(col)
                }
                if ausentes.count > 1 { resumenAusentes(ausentes) }
            }
        }
    }

    /// Las colecciones que se quedaron sin archivos, juntas: por separado repiten el mismo aviso y tapan las que sirven.
    private func resumenAusentes(_ ausentes: [ColeccionDocumentos]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            DesplegableBrida(TextosZona02a.t("documentos.ausentes", FormatoNumeros.entero(ausentes.count))) {
                ForEach(ausentes) { col in
                    Text(col.nombre).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Text(TextosZona02a.t("documentos.ausentes.ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02a.t("documentos.quitar-ausentes")) { almacen.pedirBorrado(ausentes) }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.borrandoColeccion)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .margenCaja(Estilo.espacioGrupo)
        .cajaBrida()
    }

    /// Tarjeta de una colección: nombre y salud agregada. Sus fuentes se ven al elegirla. La
    /// selección muestra un anillo de foco de 2 pt.
    private func filaFuente(_ col: ColeccionDocumentos) -> some View {
        let activa = almacen.coleccionSeleccionadaID == col.id
        let fuentes = almacen.fuentes(de: col.id)
        let estadoSalud = EvaluadorFuentesDocumentos.estado(coleccion: col, fuentes: fuentes)
        let salud = EvaluadorFuentesDocumentos.salud(estadoSalud)
        let progreso = almacen.progreso(de: col.id)
        let errores = almacen.errores(de: col.id)
        let conError = max(col.archivos?.conError ?? 0, errores.count)

        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Button {
                almacen.coleccionSeleccionadaID = col.id
            } label: {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(col.nombre)
                            .font(Estilo.cuerpo)
                            .foregroundStyle(Estilo.textoEnfasis)
                            .lineLimit(1)
                        Spacer(minLength: Estilo.espacioControl)
                        InsigniaBrida(salud, tono: tonoSalud(estadoSalud))
                    }
                    if col.estado == "indexando", let progreso {
                        HStack(spacing: Estilo.espacioControl) {
                            OrbesPensamiento(activo: true)
                            Text(TextosZona02a.t("documentos.indexando", String(progreso.hechos), String(progreso.total)))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .accessibilityLabel(activa ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.028", String(describing: (col.nombre))) : TextosZona02a.t("zona02a.documentosvistadocumentosswift.029", String(describing: (col.nombre))))

            if activa {
                ForEach(fuentes) { fuente in
                    filaOrigen(fuente)
                }
            }

            if conError > 0 {
                Button(TextosZona02a.t("zona02a.documentosvistadocumentosswift.030", String(describing: (conError)))) {
                    if edicion.erroresAbiertosID == col.id {
                        edicion.erroresAbiertosID = nil
                    } else {
                        edicion.erroresAbiertosID = col.id
                        if errores.isEmpty {
                            Task { await almacen.actualizarEstado(id: col.id) }
                        }
                    }
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .popoverBrida(isPresented: Binding(
                    get: { edicion.erroresAbiertosID == col.id },
                    set: { if !$0 && edicion.erroresAbiertosID == col.id { edicion.erroresAbiertosID = nil } }
                )) {
                    popoverErroresArchivo(coleccion: col, errores: almacen.errores(de: col.id))
                }
                .accessibilityLabel(TextosZona02a.t("documentos.ver-errores", String(conError), col.nombre))
            }

            Button(TextosZona02a.t("comun.borrar")) {
                almacen.pedirBorrado([col])
            }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(col.estado == "indexando" || almacen.borrandoColeccion)
            .accessibilityLabel(TextosZona02a.t("documentos.borrar-coleccion", col.nombre))
        }
        .padding(Estilo.espacioGrupo)
        .background(Estilo.superficie, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(
                activa ? Estilo.acento : Estilo.linea, lineWidth: activa ? Estilo.grosorFoco : Estilo.grosorLinea)
        }
        .accessibilityElement(children: .contain)
    }

    /// Una fuente de la colección: icono, palabra de estado y la ruta como dato
    /// secundario. El color nunca es la única señal.
    private func filaOrigen(_ fuente: FuenteColeccionEstado) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(iconoFuente(fuente))
                .foregroundStyle(colorFuente(fuente))
                .accessibilityHidden(true)
            Text(palabraFuente(fuente))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(colorFuente(fuente))
            Text(fuente.esWeb ? fuente.ruta : URL(fileURLWithPath: fuente.ruta).lastPathComponent)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
                .truncationMode(.middle)
                .tooltipBrida(fuente.ruta)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02a.t("zona02a.documentosvistadocumentosswift.031", String(describing: (palabraFuente(fuente))), String(describing: (fuente.ruta))))
    }

    private func iconoFuente(_ fuente: FuenteColeccionEstado) -> IconoBrida {
        switch fuente.estado {
        case .web: return .abrirFuera
        case .lista: return .aplicado
        case .inaccesible: return .aviso
        case .falta: return .cabeDesconocido
        }
    }

    private func palabraFuente(_ fuente: FuenteColeccionEstado) -> String {
        switch fuente.estado {
        case .web: return TextosZona02a.t("documentos.fuente.web")
        case .lista: return TextosZona02a.t("documentos.fuente.lista")
        case .inaccesible: return TextosZona02a.t("documentos.fuente.inaccesible")
        case .falta: return TextosZona02a.t("documentos.fuente.falta")
        }
    }

    private func colorFuente(_ fuente: FuenteColeccionEstado) -> Color {
        switch fuente.estado {
        case .web, .lista: return Estilo.estadoActivo
        case .inaccesible: return Estilo.estadoTrabajando
        case .falta: return Estilo.estadoError
        }
    }

    private func tonoSalud(_ estado: EvaluadorFuentesDocumentos.SaludColeccionDocumentos) -> InsigniaBrida.Tono {
        switch estado {
        case .lista: return .activo
        case .indexando: return .trabajando
        case .error: return .error
        case .sinComprobar, .origenAusente, .inaccesible, .parcial: return .desconocido
        }
    }

    /// Ingesta de una página web: pegar la dirección y añadirla a una colección con su origen.
    private var filaAnadirURL: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02a.t("documentos.anadir-url"))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(Estilo.textoSecundario)
            HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02a.t("documentos.url.ejemplo"), texto: $edicion.urlNueva)
                    .disabled(almacen.creandoColeccion)
                    .accessibilityIdentifier("documentos-url")
                    .onSubmit { anadirURL() }
                Button(TextosZona02a.t("documentos.anadir-pagina")) { anadirURL() }
                    .buttonStyle(.bridaPrimario)
                    .fixedSize()
                    .disabled(almacen.creandoColeccion
                              || edicion.urlNueva.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .tooltipBrida(TextosZona02a.t("documentos.url.ayuda"))
                    .accessibilityLabel(TextosZona02a.t("documentos.anadir-pagina.etiqueta"))
                    .accessibilityIdentifier("documentos-anadir")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentos-anadir-url")
    }

    private func anadirURL() {
        let texto = edicion.urlNueva
        guard !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await almacen.crearColeccionDesdeURL(texto) {
                edicion.urlNueva = ""
            }
        }
    }

    // MARK: - Conversación y citas clicables

    private var bloqueConversacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            if almacen.mensajes.isEmpty && !almacen.enviando {
                PanelBrida {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        Text(tituloVacioChat)
                            .font(Estilo.cuerpo)
                            .foregroundStyle(Estilo.textoEnfasis)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(detalleVacioChat)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
            } else {
                ForEach(almacen.mensajes) { mensaje in
                    burbujaMensaje(mensaje)
                        .id(mensaje.id)
                }
            }

            if almacen.enviando {
                burbujaEnCurso
            }
        }
    }

    private var tituloVacioChat: String {
        if let col = almacen.coleccionSeleccionada {
            return TextosZona02a.t("zona02a.documentosvistadocumentosswift.032", String(describing: (col.nombre)))
        }
        return TextosZona02a.t("zona02a.documentosvistadocumentosswift.033")
    }

    private var detalleVacioChat: String {
        if almacen.avisoEmbedding != nil {
            return TextosZona02a.t("zona02a.documentosvistadocumentosswift.034")
        }
        if let col = almacen.coleccionSeleccionada, col.estado == "indexando" {
            return TextosZona02a.t("zona02a.documentosvistadocumentosswift.035")
        }
        if almacen.coleccionSeleccionada != nil {
            return TextosZona02a.t("zona02a.documentosvistadocumentosswift.036")
        }
        return TextosZona02a.t("zona02a.documentosvistadocumentosswift.037")
    }

    private func burbujaMensaje(_ mensaje: MensajeDocumento) -> some View {
        let esUsuario = mensaje.rol == .usuario
        return HStack(alignment: .top) {
            if esUsuario { Spacer(minLength: 80) }
            PanelBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(spacing: Estilo.espacioControl) {
                        EtiquetaBrida(esUsuario ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.038") : TextosZona02a.t("zona02a.documentosvistadocumentosswift.039", String(describing: (mensaje.modelo ?? almacen.modelo ?? TextosZona02a.t("documentos.modelo.local")))))
                        if !esUsuario && mensaje.sinDocumentos {
                            InsigniaBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.001"), tono: .neutro)
                        }
                        Spacer(minLength: 0)
                    }

                    if esUsuario {
                        Text(verbatim: mensaje.texto)
                            .font(Estilo.cuerpo)
                            .foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                            .seleccionBrida()
                    } else {
                        VistaMarkdownChatVLM(
                            texto: mensaje.texto,
                            clave: mensaje.id.uuidString,
                            copiado: copiadoID,
                            copiar: copiarTexto
                        )
                    }

                    if !mensaje.citas.isEmpty {
                        bloqueCitas(mensaje.citas)
                    }

                    HStack(spacing: Estilo.espacioMicro) {
                        Button(TextosZona02a.t("comun.copiar")) { copiarTexto(mensaje.id.uuidString, mensaje.texto) }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(esUsuario ? TextosZona02a.t("documentos.copiar-pregunta") : TextosZona02a.t("documentos.copiar-respuesta"))
                        if copiadoID == mensaje.id.uuidString {
                            Text(TextosZona02a.t("documentos.copiado"))
                                .font(Estilo.procedencia)
                                .foregroundStyle(Estilo.estadoActivo)
                        }
                    }
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            if !esUsuario { Spacer(minLength: 80) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(esUsuario ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.040") : TextosZona02a.t("zona02a.documentosvistadocumentosswift.041"))
    }

    private func bloqueCitas(_ citas: [CitaDocumento]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            EtiquetaBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.042"))
                .accessibilityAddTraits(.isHeader)
            ForEach(citas) { cita in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Button(cita.etiquetaCorta) {
                        almacen.abrirCita(cita)
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02a.t("zona02a.documentosvistadocumentosswift.054", String(describing: (cita.esWeb ? (cita.url ?? cita.ruta) : cita.ruta)), String(describing: (cita.fragmento))))
                    .accessibilityLabel(TextosZona02a.t("documentos.abrir-cita", cita.archivo, cita.ubicacionLegible))
                    .accessibilityHint(cita.esWeb
                                       ? TextosZona02a.t("documentos.abrir-cita.web")
                                       : TextosZona02a.t("documentos.abrir-cita.archivo"))

                    if !cita.esWeb {
                        Button(TextosZona02a.t("documentos.mostrar-finder")) {
                            almacen.revelarCitaEnFinder(cita)
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("documentos.mostrar-finder.etiqueta", cita.archivo))
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentos-citas")
    }

    private var burbujaEnCurso: some View {
        HStack(alignment: .top) {
            PanelBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(almacen.consultandoDocumentos ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.043") : TextosZona02a.t("zona02a.documentosvistadocumentosswift.044"))
                    if almacen.respuestaEnCurso.isEmpty {
                        HStack(spacing: Estilo.espacioControl) {
                            OrbesPensamiento(activo: true)
                            Text(almacen.consultandoDocumentos
                                 ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.045")
                                 : TextosZona02a.t("zona02a.documentosvistadocumentosswift.046"))
                                .font(Estilo.ayuda)
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                    } else {
                        VistaMarkdownChatVLM(
                            texto: almacen.respuestaEnCurso,
                            clave: "doc-en-curso",
                            enCurso: true,
                            copiado: copiadoID,
                            copiar: copiarTexto
                        )
                    }
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            Spacer(minLength: 80)
        }
    }

    // MARK: - Estado del envío y compositor fijo abajo

    @ViewBuilder
    private var barraEstadoEnvio: some View {
        if let mensajeError = almacen.errorEnvio {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.error)
                    .foregroundStyle(Estilo.estadoError)
                    .accessibilityHidden(true)
                Text(ErrorLegible.legible(mensajeError))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("documentos.descartar")) { almacen.descartarErrorEnvio() }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .accessibilityLabel(TextosZona02a.t("documentos.descartar.etiqueta"))
            }
            .padding(.horizontal, Estilo.espacioMargen)
            .padding(.vertical, Estilo.espacioControl)
        }
    }

    private var compositor: some View {
        HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
            CampoMultilineaBrida(
                almacen.coleccionSeleccionada != nil
                    ? TextosZona02a.t("zona02a.documentosvistadocumentosswift.047")
                    : TextosZona02a.t("zona02a.documentosvistadocumentosswift.048"),
                texto: $almacen.pregunta
            ) {
                Task { await almacen.enviar() }
            }
            .accessibilityLabel(TextosZona02a.t("documentos.pregunta.etiqueta"))

            if almacen.enviando {
                Button(TextosZona02a.t("comun.detener")) { Task { await almacen.detener() } }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(".", modifiers: .command)
                    .accessibilityLabel(TextosZona02a.t("documentos.detener.etiqueta"))
            } else {
                Button(TextosZona02a.t("documentos.enviar")) { Task { await almacen.enviar() } }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.modelo == nil
                              || almacen.pregunta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(TextosZona02a.t("documentos.enviar.etiqueta"))
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioGrupo)
    }

    // MARK: - Hoja de confirmación de nueva colección (tras NSOpenPanel)

    private var hojaCrearColeccion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02a.t("documentos.nombre-coleccion"))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(Estilo.textoEnfasis)
            CampoTextoBrida(TextosZona02a.t("documentos.nombre-coleccion.indicacion"), texto: $nombreNuevaColeccion)
            Text(TextosZona02a.t("documentos.seleccionados", String(rutasPendientes.count)))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(rutasPendientes.prefix(6), id: \.self) { ruta in
                    Text(ruta)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .tooltipBrida(ruta)
                }
                if rutasPendientes.count > 6 {
                    Text(TextosZona02a.t("documentos.rutas-mas", String(rutasPendientes.count - 6)))
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar")) {
                    mostrandoCrear = false
                    rutasPendientes = []
                    nombreNuevaColeccion = ""
                }
                .buttonStyle(.bridaSecundario)
                Button(TextosZona02a.t("documentos.indexar-local")) {
                    let rutas = rutasPendientes
                    let nombre = nombreNuevaColeccion
                    mostrandoCrear = false
                    rutasPendientes = []
                    nombreNuevaColeccion = ""
                    Task { await almacen.crearColeccion(rutas: rutas, nombre: nombre) }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(rutasPendientes.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 420)
    }

    // MARK: - NSOpenPanel (solo rutas absolutas)

    private func abrirPanelRutas() {
        let panel = NSOpenPanel()
        panel.title = TextosZona02a.t("zona02a.documentosvistadocumentosswift.049")
        panel.prompt = TextosZona02a.t("zona02a.documentosvistadocumentosswift.050")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        guard panel.runModal() == .OK else { return }
        let rutas = ValidadorRutasDocumentos.filtrarAbsolutas(panel.urls)
        guard !rutas.isEmpty else { return }
        rutasPendientes = rutas
        nombreNuevaColeccion = URL(fileURLWithPath: rutas[0]).deletingPathExtension().lastPathComponent
        mostrandoCrear = true
    }

    // MARK: - Popover de errores por archivo

    private func popoverErroresArchivo(coleccion: ColeccionDocumentos, errores: [ErrorArchivoDocumentos]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("documentos.errores.titulo", coleccion.nombre))
                .font(Estilo.fuente(.etiqueta))
                .foregroundStyle(Estilo.textoEnfasis)
            ReglaBrida()
            if errores.isEmpty {
                Text(TextosZona02a.t("documentos.sin-errores"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(errores) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Estilo.espacioMicro) {
                            Text(item.ruta.contains("://")
                                 ? item.ruta
                                 : URL(fileURLWithPath: item.ruta).lastPathComponent)
                                .font(Estilo.fuente(.etiqueta))
                                .foregroundStyle(Estilo.textoEnfasis)
                                .lineLimit(1)
                                .tooltipBrida(item.ruta)
                            InsigniaBrida(etiquetaCodigo(item.codigo), tono: .error)
                        }
                        Text(item.mensaje)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(Estilo.espacioGrupo)
        .frame(minWidth: 280, maxWidth: 420, alignment: .leading)
        .cajaBrida(borde: Estilo.lineaFuerte, grosor: Estilo.grosorLinea)
    }

    // MARK: - Helpers visuales

    /// Códigos del backend en palabras para quien usa la app, sin jerga de archivo.
    private func etiquetaCodigo(_ codigo: String) -> String {
        switch codigo {
        case "vacio": TextosZona02a.t("documentos.codigo.vacio")
        case "extraccion": TextosZona02a.t("documentos.codigo.extraccion")
        case "tamaño": TextosZona02a.t("documentos.codigo.tamano")
        case "tipo": TextosZona02a.t("documentos.codigo.tipo")
        case "red": TextosZona02a.t("documentos.codigo.red")
        case "url": TextosZona02a.t("documentos.codigo.url")
        case "servicio": TextosZona02a.t("documentos.codigo.servicio")
        case "ruta": TextosZona02a.t("documentos.codigo.ruta")
        case "enlace": TextosZona02a.t("documentos.codigo.enlace")
        case "coleccion": TextosZona02a.t("documentos.codigo.coleccion")
        case "entrada": TextosZona02a.t("documentos.codigo.entrada")
        case "limite": TextosZona02a.t("documentos.codigo.limite")
        default: codigo
        }
    }

    private func copiarTexto(_ id: String, _ texto: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        copiadoID = id
    }
}
