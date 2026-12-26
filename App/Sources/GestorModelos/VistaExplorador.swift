//
//  VistaExplorador.swift — búsqueda, lista densa, paginación y estados
//
//  La búsqueda es explícita: no se consulta el backend por carácter ni en
//  reposo. La paginación usa solo el cursor opaco devuelto por `explorar`.
//  Campo y filtros van en la zona fija; los estados, arriba a la izquierda de
//  los resultados; la ficha del modelo, en el inspector.
//

import GestorModelosCore
import SwiftUI

/// Textos visibles y etiquetas accesibles de las acciones del estado inicial
/// del Explorador. Cada etiqueta empieza por su texto visible (WCAG
/// 2.5.3) y la explicación va en la pista de accesibilidad.
enum PresentacionEstadoInicialExplorador {
    static var escribirEnElBuscador: String { TextosZona02d.t("explorador.escribir-en-el-buscador") }
    static var buscarSimilaresPorTexto: String { TextosZona02d.t("explorador.buscar-similares-por-texto") }

    static func etiquetaEscribir(proveedor: ProveedorCatalogo) -> String {
        TextosZona02d.t("explorador.escribir-en-el-buscador-de", proveedor.titulo)
    }

    static func pistaEscribir(proveedor: ProveedorCatalogo) -> String {
        TextosZona02d.t("explorador.enfoca-el-campo-de", proveedor.titulo)
    }

    static func etiquetaBuscarSimilares(proveedor: ProveedorCatalogo) -> String {
        TextosZona02d.t("explorador.buscar-similares-por-texto-en", proveedor.titulo)
    }

    static func pistaBuscarSimilares() -> String {
        TextosZona02d.t("explorador.abre-similares-de-civitai")
    }
}

struct VistaContenedorExplorador: View {
    let proveedor: ProveedorCatalogo
    @Environment(AlmacenExplorador.self) private var compartido: AlmacenExplorador?

    var body: some View {
        VistaExplorador(proveedor: proveedor)
            .environment(compartido ?? AlmacenExplorador())
    }
}

struct VistaExplorador: View {
    let proveedor: ProveedorCatalogo
    @Environment(AlmacenExplorador.self) private var almacen
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones
    @State private var consulta = ""
    @State private var filtros = FiltrosExplorador()
    @State private var ordenHF: OrdenHF = .trendingScore
    @State private var fichaAbierta = ArgumentosCaptura.inspectorAbierto() ?? false
    @State private var idSeleccionado: String?
    @State private var posicionFichaHF = ScrollPosition()
    @State private var posicionFichaCivitai = ScrollPosition()
    /// Ancho de la ficha de HF superpuesta en el borde.
    static let anchoFichaHF: CGFloat = 420
    /// Barra de filtros de Hugging Face plegada.
    @State private var barraHFPlegada = false
    @State private var modalidadB21: String? = ArgumentosCaptura.modalidad()
    @State private var focoCampoDeBusqueda = false
    @FocusState private var focoResultado: String?
    @State private var subtipoB21: String?
    /// Modalidad de la consulta de Civitai. La verdad vive en el estado del almacén,
    /// que guarda la lista, el cursor firmado y la modalidad aplicada; la barra la
    /// refleja y cambiarla lanza una búsqueda nueva. `--modalidad-civitai` (solo con
    /// `--seccion`) la fija en la búsqueda de capturas.
    private var modalidadCivitai: Binding<ModalidadBrida?> {
        Binding(
            get: { ModalidadBrida.desdeClave(almacen.estado(proveedor).modalidades.first) },
            set: { buscarAplicando($0) }
        )
    }
    /// Forma y densidad propias del Explorador de Hugging Face, recordadas entre
    /// sesiones como las del Inventario. Arranca en lista, que es la forma del
    /// Hub que la sección ya tenía; la selección y el elemento que encabeza el
    /// scroll sobreviven a la conmutación.
    @State private var modo: ModoVistaBrida = PreferenciaVista.modo(de: "explorador-hf", porDefecto: .lista)
    /// Vista de Civitai: la misma clave que la galería.
    @AppStorage(ModoVistaCivitai.clave) private var modoCivitai = ModoVistaCivitai.valorInicial.rawValue
    /// Pestaña de la zona fija de Civitai: catálogo o búsqueda de similares.
    /// La sección acaba de abrirse y todavía no ha pedido lo popular: está cargando, no esperando a que se escriba.
    @State private var portadaPendiente = !ArgumentosCaptura.esCaptura
    @State private var pestanaCivitai: PestanaCivitai = PestanaCivitai.inicial
    /// La sección no va a pedir lo popular al abrirse: hace falta la guía con su buscador.
    @State private var sinPortada = ArgumentosCaptura.esCaptura
    /// Búsqueda de similares por texto desde el vacío de Civitai.
    @State private var similaresCivitai: BusquedaSimilares?
    @State private var textoSimilaresCivitai = ""
    @State private var barraCivitaiPlegada = false
    @State private var densidad: DensidadVistaBrida = PreferenciaVista.densidad(de: "explorador-hf")
    @State private var arriba: String?
    @State private var ancla: AnclaDesplazamiento?
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento
    /// Dónde está la tarjeta pulsada, para abrir la ficha desde ella y volver.
    @State private var origenFicha = OrigenFicha()
    /// Se abrió con el teclado: aparece en seco.
    @State private var fichaEnSeco = false
    /// Alto del contenido de la zona fija (una o dos líneas de controles).

    /// Solo se descartan las dos exclusiones fijas (`minor` y `poi`+`nsfw`); el
    /// contenido adulto se presenta sin filtro y los recuentos cuadran.
    private var estado: EstadoListado {
        almacen.estado(proveedor).filtradaPorExclusionesContenido().filtradaPorEncaje()
    }

    /// Resultados HF con el filtro `modelos-servicios` ya aplicado: es la lista
    /// visible y, por tanto, la que decide el ancla al conmutar entre rejilla y
    /// lista.
    private var resultadosHF: [ItemCatalogo] {
        estado.conFiltroB21(modalidad: modalidadB21, subtipo: subtipoB21).items
    }

    /// El inspector no se abre vacío: exige la ficha actualizada y la
    /// selección; `debeMostrar` evita una ficha sin elemento elegido.
    private var fichaVisible: Bool {
        almacen.ficha.item != nil
            && InspectorAdaptativo<EmptyView>.debeMostrar(abierto: fichaAbierta, seleccionado: idSeleccionado)
    }

    /// Se anima lo que se ve, no el clic: la ficha llega un instante después, cuando el almacén la tiene.
    private var animacionFicha: Animation? {
        fichaEnSeco ? nil : TransicionTarjetaFicha.animacion(abierta: fichaVisible, reducir: reducirMovimiento)
    }

    private var bibliotecasHF: [String] { ["gguf", "safetensors", "peft", "mtplx", "ollama"] }

    var body: some View {
        GeometryReader { area in
            let ancho = area.size.width
            // Con la ficha de HF abierta, la superposición ocupa su franja: la barra y la lista se
            // reparten el resto y la barra se compacta antes de quedar bajo el panel.
            let reserva: CGFloat = proveedor == .hf && fichaVisible ? Self.anchoFichaHF : 0
            Group {
                if proveedor == .civitai, fichaVisible {
                    FichaCivitai(cerrar: cerrarFichaAnimado, posicionExterna: $posicionFichaCivitai)
                        .planoDeFicha(.entera)
                        .transition(reducirMovimiento ? .opacity
                            : AnyTransition(DesdeTarjeta(origen: origenFicha.marco)))
                        .zIndex(1)
                } else {
                    zonaBusqueda(ancho: ancho - reserva)
                        .transition(reducirMovimiento ? .opacity : AnyTransition(BajoLaFicha()))
                }
            }
            // Anclado arriba a la izquierda: nada se reparte bajo la barra lateral.
            .frame(width: ancho - reserva, height: area.size.height, alignment: .topLeading)
            // Con otro ancho las tarjetas se recolocan: ya no se sabe adónde volver.
            .onChange(of: ancho) { origenFicha.olvidar() }
        }
        // En Hugging Face solo se mueve la ficha: la lista ocupa ya su ancho nuevo, porque recolocarla en cada
        // fotograma va a tirones.
        .animation(proveedor == .civitai ? animacionFicha : nil, value: fichaVisible)
        .coordinateSpace(.named(TransicionTarjetaFicha.espacio))
        // La ficha de HF es una superposición en el borde, como la de Civitai: el inspector nativo no se
        // presenta en los renders fuera de pantalla, y su panel no tenía ancho propio.
        .overlay(alignment: .trailing) {
            ZStack {
                if proveedor == .hf, fichaVisible {
                    FichaHF(cerrar: cerrarFichaAnimado, posicionExterna: $posicionFichaHF)
                        .frame(maxHeight: .infinity)
                        .planoDeFicha(.alLado)
                        .frame(width: Self.anchoFichaHF)
                        .transition(reducirMovimiento ? .opacity : AnyTransition(EntraDesde(desplazamiento: CGSize(width: Self.anchoFichaHF, height: 0))))
                }
            }
            .animation(animacionFicha, value: fichaVisible)
        }
        // Aparte: la portada no espera a los recomendados, ni un fallo suyo la retrasa.
        .task {
            if proveedor == .hf, let recomendados = app?.recomendados { await LecturaAlEntrar.recomendados(recomendados) }
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            await sembrarCaptura()
#endif
            if estado.fase == .inicial {
                MedicionArranque.registrar(
                    "datos-listos", seccion: proveedor.rawValue, origen: "listo")
                // Se descubre mirando: la sección abre con lo más popular. La lista queda en el almacén, así que
                // volver no la pide otra vez. Sin red, o en una captura, queda la guía con su buscador.
                sinPortada = ArgumentosCaptura.esCaptura || app?.motivoBloqueo(para: .buscarEnLinea) != nil
                if !sinPortada {
                    await almacen.pintarPortada(proveedor, filtros: filtrosDePeticion)
                    buscarAplicando(nil, consultaOverride: "")
                }
            }
            portadaPendiente = false
        }
        // «Contenido para adultos» se cambia en Ajustes o por el Asistente: la lista de antes ya no es la que toca.
        .onChange(of: filtrosDePeticion.contenidoAdultos, initial: true) { _, adultos in
            let pedida = almacen.estado(proveedor)
            guard pedida.fase != .inicial, pedida.filtros.contenidoAdultos != adultos else { return }
            buscarAplicando(ModalidadBrida.desdeClave(pedida.modalidades.first), consultaOverride: pedida.consulta)
        }
        // Filtros restaurados al montar la sección y guardados al cambiar.
        .onAppear {
            filtros = RestauracionBrida.compartida.filtros(para: proveedor)
            // La lista sigue siendo la de esa búsqueda: el campo lo dice, y cambiar un filtro no la pierde.
            if consulta.isEmpty { consulta = almacen.estado(proveedor).consulta }
            if proveedor == .hf,
               let orden = RestauracionBrida.compartida.ordenHFGuardado() { ordenHF = orden }
        }
        .anotaPestana(proveedor == .civitai ? pestanaCivitai.rawValue : nil, de: proveedor.rawValue, en: secciones)
        .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == proveedor.rawValue else { return }
            if proveedor == .civitai, let valor = pedido.pestana,
               let pestaña = PestanaCivitai(rawValue: valor) {
                pestanaCivitai = pestaña
            }
            if let consulta = pedido.consulta {
                self.consulta = consulta
                if !consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    buscarAplicando(ModalidadBrida.desdeClave(almacen.estado(proveedor).modalidades.first),
                                    consultaOverride: consulta)
                }
            } else if proveedor == .civitai {
                self.consulta = ""
            }
            secciones.consumirControl(pedido.id)
        }
        .onChange(of: filtros) { _, nuevas in
            RestauracionBrida.compartida.guardar(filtros: nuevas, para: proveedor)
            volverABuscar()
        }
        .onChange(of: ordenHF) { _, nuevo in
            var copia = filtros
            copia.ordenHF = nuevo
            RestauracionBrida.compartida.guardar(filtros: copia, para: proveedor)
            volverABuscar()
        }
        .onChange(of: estado.items.count) { _, _ in
            validarSeleccion()
            validarAnclaHF()
        }
        .onChange(of: estado.capturado) { _, _ in
            validarSeleccion()
            validarAnclaHF()
        }
        .onChange(of: estado.fase) { _, _ in
            validarSeleccion()
            validarAnclaHF()
        }
        .onChange(of: modalidadB21) { _, _ in
            validarSeleccion()
            validarAnclaHF()
        }
        .onChange(of: subtipoB21) { _, _ in
            validarSeleccion()
            validarAnclaHF()
        }
        .onChange(of: modo) { _, nuevo in
            // Al conmutar, la selección y el ancla que estaban arriba siguen mandando.
            let destino = AnclaVista.ancla(seleccion: idSeleccionado, arriba: arriba,
                                           visibles: resultadosHF.map(\.id))
            arriba = destino
            if let destino { ancla = AnclaDesplazamiento(id: destino, destino: nuevo) }
            PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "explorador-hf")
        }
        .onChange(of: densidad) { _, _ in
            PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "explorador-hf")
        }
        // El subtítulo es la ayuda de la cabecera; `ayuda` es su alias moderno y
        // no hace falta repetirlo.
        .cabeceraBrida(subtitulo: subtituloCabecera)
        .environment(\.origenFicha, origenFicha)
    }

    /// Zona fija de búsqueda y un único scroll de resultados. La columna de
    /// filtros queda fuera de aquí cuando es fija.
    @ViewBuilder
    private func zonaBusqueda(ancho: CGFloat) -> some View {
        ContenedorSeccion(ancla: ancla) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if proveedor == .civitai {
                    barraCivitai(ancho: ancho)
                    if barraCivitaiPlegada { pestanasCivitai }
                } else {
                    barraHF(ancho: ancho)
                }
            }
        } contenido: {
            // La consulta vigente se lee en el campo; el recuento, en la barra.
            contenido
        }
    }

    /// Ayuda de cabecera por proveedor: dice qué hay en la sección y cuál es el
    /// primer paso. En Civitai se nombra la acción que llena el vacío en lugar
    /// del genérico «Sin búsqueda». Es una sola frase, sin jerga.
    private var subtituloCabecera: String {
        proveedor == .hf
            ? TextosZona02d.t("explorador.ayuda-hf")
            : TextosZona02d.t("explorador.ayuda-civitai")
    }

    /// Barra de Civitai: campo, «Filtros» (con la modalidad) y qué se mira, el catálogo o «Similares».
    private func barraCivitai(ancho: CGFloat) -> some View {
        BarraFiltrosBrida(
            consulta: $consulta, indicacion: TextosZona02d.t("explorador.indicacion-nombre"), seccion: TextosZona02d.t("explorador.seccion-civitai"),
            activos: activosCivitai,
            vista: enlaceModoVistaCivitai($modoCivitai, estado: secciones),
            densidad: nil,
            focoBusqueda: $focoCampoDeBusqueda,
            recuento: recuentoCivitai,
            plegada: $barraCivitaiPlegada,
            mostrarVista: true,
            alEnviar: buscar,
            etiquetaBotonBusqueda: TextosZona02d.t("comun.buscar"),
            iconoBotonBusqueda: .buscar,
            etiquetaAccesibleCampo: TextosZona02d.t(
                "explorador.busqueda-en-campo", "\(proveedor.titulo)",
                proveedor == .hf ? TextosZona02d.t("explorador.repo-o-palabra-clave")
                                 : TextosZona02d.t("explorador.nombre-del-modelo")),
            bloqueoBusqueda: .buscarEnLinea,
            orden: { pestanasCivitai },
            filtros: {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    FiltroModalidadCivitaiVista(cargados: estado.items.count, fase: estado.fase,
                                                seleccion: modalidadCivitai)
                        // Con una modalidad elegida el menú sigue vivo aunque no haya resultados.
                        .disabled(estado.items.isEmpty && modalidadCivitai.wrappedValue == nil)
                    FiltrosExploradorVista(
                        proveedor: .civitai, filtros: $filtros,
                        enums: almacen.enumsCivitai,
                        errorEnums: almacen.errorEnums,
                        tareas: estado.items.compactMap(\.tarea),
                        cuantizaciones: estado.items.flatMap(\.cuantizaciones))
                }
            })
    }

    /// Barra de Hugging Face: campo, «Filtros» y el orden.
    private func barraHF(ancho: CGFloat) -> some View {
        BarraFiltrosBrida(
            consulta: $consulta, indicacion: TextosZona02d.t("explorador.indicacion-repo"), seccion: TextosZona02d.t("explorador.seccion-hf"),
            activos: activosHF,
            vista: $modo,
            densidad: $densidad,
            focoBusqueda: $focoCampoDeBusqueda,
            recuento: recuentoHF,
            plegada: $barraHFPlegada,
            mostrarVista: true,
            alEnviar: buscar,
            etiquetaBotonBusqueda: TextosZona02d.t("comun.buscar"),
            iconoBotonBusqueda: .buscar,
            etiquetaAccesibleCampo: TextosZona02d.t(
                "explorador.busqueda-en-campo", "\(proveedor.titulo)",
                proveedor == .hf ? TextosZona02d.t("explorador.repo-o-palabra-clave")
                                 : TextosZona02d.t("explorador.nombre-del-modelo")),
            bloqueoBusqueda: .buscarEnLinea,
            orden: { MenuBrida(TextosZona02d.t("explorador.orden"), opciones: OrdenHF.allCases.map { ($0, $0.titulo) },
                               seleccion: $ordenHF) },
            filtros: {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    FiltroModalidad(modalidad: $modalidadB21, subtipo: $subtipoB21,
                                       vertical: true)
                    ColumnaFiltrosHF(
                        filtros: $filtros,
                        grupos: GrupoTareasHF.agrupar(estado.items),
                        bibliotecas: bibliotecasHF,
                        enPopover: true)
                }
            })
    }

    /// Recuento visible del explorador: solo cuando hay una lista leída o un
    /// recuento con sentido. En el estado inicial no se pinta un «0» suelto:
    /// sin etiqueta, flotaba junto al desplegable.
    private var recuentoHF: String {
        estado.fase == .listo || estado.fase == .cargandoMas
            ? Self.recuento(resultadosHF.count) : ""
    }

    /// Chips de los filtros de Hugging Face activos; cada uno se quita con su icono.
    private var activosHF: [FiltroActivoBrida] {
        var salida: [FiltroActivoBrida] = []
        if let valor = filtros.tarea {
            salida.append(FiltroActivoBrida(id: "tarea", titulo: TextosZona02d.t("explorador.filtro-tarea", "\(valor)")) { filtros.tarea = nil })
        }
        if let valor = filtros.libreria {
            salida.append(FiltroActivoBrida(id: "libreria", titulo: TextosZona02d.t("explorador.filtro-libreria", "\(valor)")) { filtros.libreria = nil })
        }
        if let valor = filtros.licencia {
            salida.append(FiltroActivoBrida(id: "licencia", titulo: TextosZona02d.t("explorador.filtro-licencia", "\(valor)")) { filtros.licencia = nil })
        }
        if let valor = filtros.cuantizacion {
            salida.append(FiltroActivoBrida(id: "cuantizacion", titulo: TextosZona02d.t("explorador.filtro-cuantizacion", "\(valor)")) { filtros.cuantizacion = nil })
        }
        if let valor = filtros.formato {
            salida.append(FiltroActivoBrida(id: "formato", titulo: TextosZona02d.t("explorador.filtro-formato", "\(valor)")) { filtros.formato = nil })
        }
        if let valor = filtros.tamano {
            salida.append(FiltroActivoBrida(id: "tamano", titulo: TextosZona02d.t("explorador.filtro-parametros", valor.titulo())) { filtros.tamano = nil })
        }
        for idioma in filtros.idiomasHF {
            salida.append(FiltroActivoBrida(id: "idioma-\(idioma)", titulo: TextosZona02d.t("voz.idioma", "\(idioma)")) {
                filtros.idiomasHF.removeAll { $0 == idioma }
            })
        }
        for app in filtros.apps {
            salida.append(FiltroActivoBrida(id: "app-\(app)", titulo: TextosZona02d.t("explorador.filtro-app", "\(app)")) {
                filtros.apps.removeAll { $0 == app }
            })
        }
        if filtros.cabeAhora == true {
            salida.append(FiltroActivoBrida(id: "cabe", titulo: TextosZona02d.t("explorador.solo-lo-que-cabe")) { filtros.cabeAhora = nil })
        }
        // La modalidad y el subtipo ahora se eligen en «Filtros»; sus chips los
        // mantienen visibles y quitables en la barra.
        if let clave = modalidadB21, let modo = ModalidadServicio(rawValue: clave) {
            salida.append(FiltroActivoBrida(id: "b21-modalidad", titulo: TextosZona02d.t("insignia-modalidad.modalidad-2", "\(modo.titulo)")) {
                modalidadB21 = nil
                subtipoB21 = nil
            })
        }
        if let subtipo = subtipoB21, let clave = modalidadB21, let modo = ModalidadServicio(rawValue: clave) {
            salida.append(FiltroActivoBrida(id: "b21-subtipo", titulo: TextosZona02d.t("explorador.filtro-subtipo", "\(modo.etiqueta(subtipo))")) {
                subtipoB21 = nil
            })
        }
        return salida
    }

    /// Pestañas de la zona fija de Civitai: el catálogo o «Similares».
    private var pestanasCivitai: some View {
        SelectorBrida(opciones: PestanaCivitai.allCases.map { (valor: $0, titulo: $0.titulo) },
                      seleccion: $pestanaCivitai,
                      etiquetaAccesible: TextosZona02d.t("explorador.etiqueta-pestanas-civitai"))
            .fixedSize()
    }

    /// Chips de los filtros de Civitai activos: cada uno se quita con su icono.
    private var activosCivitai: [FiltroActivoBrida] {
        var salida: [FiltroActivoBrida] = []
        if let valor = filtros.tipoCivitai {
            salida.append(FiltroActivoBrida(id: "tipo", titulo: TextosZona02d.t("explorador.filtro-tipo", "\(valor)")) { filtros.tipoCivitai = nil })
        }
        if let valor = filtros.baseModel {
            salida.append(FiltroActivoBrida(id: "base", titulo: TextosZona02d.t("explorador.filtro-modelo-base", "\(valor)")) { filtros.baseModel = nil })
        }
        if let valor = filtros.checkpoint {
            let titulo = valor == .merge ? TextosZona02d.t("explorador.mezcla") : TextosZona02d.t("explorador.entrenado")
            salida.append(FiltroActivoBrida(id: "checkpoint", titulo: TextosZona02d.t("explorador.filtro-checkpoint", "\(titulo)")) { filtros.checkpoint = nil })
        }
        if let valor = filtros.periodoCivitai {
            salida.append(FiltroActivoBrida(id: "periodo", titulo: TextosZona02d.t("explorador.filtro-periodo", "\(FiltrosExploradorVista.titulo(valor))")) {
                filtros.periodoCivitai = nil
            })
        }
        if let valor = filtros.formato {
            salida.append(FiltroActivoBrida(id: "formato", titulo: TextosZona02d.t("explorador.filtro-formato", "\(valor)")) { filtros.formato = nil })
        }
        if let valor = filtros.tamano {
            salida.append(FiltroActivoBrida(id: "tamano", titulo: TextosZona02d.t("explorador.filtro-tamano", valor.titulo())) { filtros.tamano = nil })
        }
        if !filtros.permisosComerciales.isEmpty {
            salida.append(FiltroActivoBrida(id: "comercial", titulo: TextosZona02d.t("explorador.filtro-uso-comercial", "\(filtros.permisosComerciales.count)")) {
                filtros.permisosComerciales = []
            })
        }
        if filtros.cabeAhora == true {
            salida.append(FiltroActivoBrida(id: "cabe", titulo: TextosZona02d.t("explorador.solo-lo-que-cabe")) { filtros.cabeAhora = nil })
        }
        return salida
    }

    /// Recuento solo cuando hay una lista leída; en el vacío no se pinta un cero.
    private var recuentoCivitai: String {
        estado.fase == .listo ? Self.recuento(estado.items.count) : ""
    }

    private static func recuento(_ total: Int) -> String {
        TextosZona02d.cantidad(total, uno: "inventario.modelo-uno", varios: "inventario.modelo-otros")
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo capturas: `--consulta=<texto>` lanza la búsqueda y, con
    /// `--inspector=abierto`, abre la ficha del primer resultado.
    private func sembrarCaptura() async {
        if SemillaCapturaErrores.aplicarExplorador(proveedor: proveedor, en: almacen) {
            consulta = "qwen"
            return
        }
        if SemillaCapturaFichas.aplicar(proveedor: proveedor, en: almacen) {
            consulta = SemillaCapturaFichas.consulta(proveedor: proveedor)
            idSeleccionado = almacen.ficha.item?.id
            fichaAbierta = ArgumentosCaptura.inspectorAbierto() ?? true
            return
        }
        SemillaCapturaVolumen.aplicarCivitai(almacen)
        guard ArgumentosCaptura.esCaptura, let texto = ArgumentosCaptura.valor("consulta"), !texto.isEmpty else { return }
        consulta = texto
        // Solo capturas: `--modalidad-civitai=<clave>` fija la modalidad de la
        // consulta, que es la que la barra refleja después.
        buscarAplicando(proveedor == .civitai
            ? ModalidadBrida.desdeClave(ArgumentosCaptura.valor("modalidad-civitai")) : nil)
        guard ArgumentosCaptura.inspectorAbierto() == true else { return }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            // `--ficha-indice=<n>` elige otro resultado (por defecto, el primero).
            let indice = ArgumentosCaptura.valor("ficha-indice").flatMap(Int.init) ?? 0
            if estado.fase == .listo {
                // Con `--abrir-ficha` se abre ese resultado exacto; sin él, el de `--ficha-indice`.
                let item: ItemCatalogo? = ArgumentosCaptura.fichaPedida().map { id in
                    estado.items.first { $0.id == id }
                } ?? (estado.items.indices.contains(indice) ? estado.items[indice] : nil)
                if let item {
                    seleccionarFichaInmediato(item)
                    return
                }
            }
        }
    }
#endif

    /// Elegir un filtro o un orden se nota al momento, sin pulsar «Buscar». Sin una lista delante no hay nada que rehacer, y
    /// los filtros que ya son los suyos (los recuperados al abrir) no la piden otra vez.
    private func volverABuscar() {
        let pedida = almacen.estado(proveedor)
        guard pedida.fase != .inicial, pedida.filtros != filtrosDePeticion else { return }
        buscar()
    }

    private var filtrosDePeticion: FiltrosExplorador {
        var copia = filtros
        if proveedor == .hf { copia.ordenHF = ordenHF }
        return PreferenciasCivitai.compartidas.aplicar(copia, proveedor: proveedor)
    }

    private func buscar() {
        // Repetir la búsqueda conserva la modalidad ya aplicada por el backend.
        buscarAplicando(ModalidadBrida.desdeClave(almacen.estado(proveedor).modalidades.first))
    }

    /// Búsqueda explícita con la modalidad de Civitai elegida (nil = todas).
    private func buscarAplicando(_ modalidad: ModalidadBrida?, consultaOverride: String? = nil) {
        // Con una condición global que impide consultar el proveedor, ni el
        // botón ni Intro ni «Reintentar» lanzan la búsqueda.
        guard app?.motivoBloqueo(para: .buscarEnLinea) == nil else { return }
        fichaAbierta = false
        idSeleccionado = nil
        almacen.cerrarFicha()
        let filtros = filtrosDePeticion
        let modalidades = modalidad.map { [$0.rawValue] } ?? []
        let consultaSolicitada = consultaOverride ?? consulta
        Task {
            await almacen.buscar(proveedor: proveedor, consulta: consultaSolicitada, filtros: filtros,
                                 modalidades: modalidades)
        }
    }

    /// Regla pura de la leyenda: cita la consulta vigente y, en Hugging Face,
    /// añade el recuento visible (Civitai ya lo lleva junto a su modalidad).
    static func leyenda(proveedor: ProveedorCatalogo, consulta: String,
                        fase: FaseExplorador, visibles: Int) -> String? {
        guard fase == .listo || fase == .cargandoMas else { return nil }
        let vigente = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        if vigente.isEmpty {
            return proveedor == .hf
                ? TextosZona02d.t("explorador.tendencias-hf")
                : TextosZona02d.t("explorador.catalogo-civitai")
        }
        let base = TextosZona02d.t("explorador.resultados-para", "\(vigente)")
        guard proveedor == .hf else { return base }
        return TextosZona02d.t("comun.formato-dos-partes", base,
                               TextosZona02d.cantidad(visibles, uno: "explorador.resultado-uno",
                                                      varios: "explorador.resultado-otros"))
    }

    /// Una sola palabra en Civitai: la sugerencia concreta es buscar similares a ella.
    private var palabraSimilaresCivitai: String? {
        guard proveedor == .civitai else { return nil }
        let vigente = estado.consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vigente.isEmpty, !vigente.contains(" ") else { return nil }
        return vigente
    }

    /// Cambia a «Similares» con el texto prellenado y lanza la búsqueda por texto.
    private func abrirSimilaresCivitai(_ palabra: String) {
        guard let plan = PlanSimilaresCivitai.desde(palabra: palabra) else { return }
        pestanaCivitai = plan.pestana
        crearSimilaresCivitai()
        textoSimilaresCivitai = plan.texto
        similaresCivitai?.buscar(consulta: plan.consulta)
    }

    /// Crea la tienda de similares la primera vez que se muestra la pestaña.
    private func crearSimilaresCivitai() {
        guard similaresCivitai == nil, let cliente = app?.cliente else { return }
        similaresCivitai = BusquedaSimilares(cliente: cliente, opciones: OpcionesSimilares(ambitos: ["catalogo"]))
    }

    /// Estado inicial: una guía con icono, frase y la acción primaria real.
    /// En Hugging Face invita a escribir; en Civitai pide un nombre o abre
    /// «Similares» con una búsqueda por texto. Antes solo había un
    /// «Sin consulta» arriba a la izquierda y el resto de la ventana vacío).
    private var estadoInicial: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.buscar, tamano: .grande)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                Text(TextosZona02d.t("explorador.busca-en", proveedor.titulo))
                    .font(Estilo.encabezado)
                    .foregroundStyle(Estilo.texto)
            }
            Text(proveedor == .hf
                ? TextosZona02d.t("explorador.guia-hf")
                : TextosZona02d.t("explorador.guia-civitai"))
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoCuerpo)
                .frame(maxWidth: ContratoUX.anchoAyuda, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(PresentacionEstadoInicialExplorador.escribirEnElBuscador) {
                focoCampoDeBusqueda = true
            }
            .buttonStyle(.bridaPrimario)
            .accessibilityLabel(PresentacionEstadoInicialExplorador.etiquetaEscribir(proveedor: proveedor))
            .accessibilityHint(PresentacionEstadoInicialExplorador.pistaEscribir(proveedor: proveedor))
            if proveedor == .civitai {
                Button(PresentacionEstadoInicialExplorador.buscarSimilaresPorTexto) {
                    crearSimilaresCivitai()
                    pestanaCivitai = .similares
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(PresentacionEstadoInicialExplorador.etiquetaBuscarSimilares(proveedor: proveedor))
                .accessibilityHint(PresentacionEstadoInicialExplorador.pistaBuscarSimilares())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    /// Pestaña «Similares» cuando el catálogo no tiene resultados: el mismo panel, sin catálogo debajo.
    @ViewBuilder
    private var panelSimilaresCivitai: some View {
        if let store = similaresCivitai {
            PanelSimilares(store: store, texto: $textoSimilaresCivitai, mostrarCabecera: false,
                           tarjetaDe: { fila in
                               AnyView(Text(URL(fileURLWithPath: fila.ruta).lastPathComponent)
                                   .font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1))
                           })
        } else {
            Color.clear.frame(height: 1).onAppear { crearSimilaresCivitai() }
        }
    }

    /// El vacío dice qué se descartó: si el proveedor devolvió resultados y
    /// ninguno contiene la consulta, eso es lo que se explica.
    private var detalleVacio: String {
        let vigente = estado.consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vigente.isEmpty, estado.descartados > 0 {
            let recibidos = FormatoNumeros.entero(estado.descartados)
            return TextosZona02d.t(
                estado.descartados == 1 ? "explorador.descartados-uno" : "explorador.descartados-otros",
                recibidos, vigente)
        }
        if vigente.isEmpty { return TextosZona02d.t("explorador.vacio-filtros") }
        return TextosZona02d.t("explorador.vacio-consulta", "\(vigente)")
    }

    /// Recuperación del vacío en orden: primero se retira lo que lo explica.
    private var recuperacionVacio: (titulo: String, ejecutar: () -> Void) {
        let vigente = estado.consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        if proveedor == .hf, CoincidenciaConsulta.esRepoId(vigente) {
            let nombre = String(vigente.split(separator: "/").last ?? "")
            return (TextosZona02d.t("explorador.buscar-por-palabras", "\(nombre)"), {
                consulta = nombre
                buscar()
            })
        }
        if !vigente.isEmpty {
            // Con una palabra y sin filtros, quitar la consulta deja lo popular de ahora.
            let titulo = proveedor == .civitai && !vigente.contains(" ")
                ? TextosZona02d.t("explorador.ver-lo-popular")
                : TextosZona02d.t("explorador.mostrar-catalogo-sin-consulta")
            return (titulo, {
                consulta = ""
                buscar()
            })
        }
        return (TextosZona02d.t("explorador.quitar-filtros"), {
            filtros = FiltrosExplorador()
            buscar()
        })
    }

    private var cargando: some View {
        EstadoCargando(seccion: TextosZona02d.t("explorador.cargando-resultados", "\(proveedor.titulo)"), forma: .deSeccion(proveedor.rawValue))
    }

    @ViewBuilder
    private var contenido: some View {
        switch estado.fase {
        case .inicial:
            if proveedor == .civitai, pestanaCivitai == .similares {
                // La pestaña «Similares» tiene su propio buscador: no depende de
                // la consulta del catálogo, así que también vive en el estado inicial.
                panelSimilaresCivitai
            } else if portadaPendiente {
                cargando
            } else if let motivo = app?.motivoBloqueo(para: .buscarEnLinea) {
                // Sin poder buscar no se invita a buscar: se dice por qué, como en las demás secciones.
                EstadoSinDatos(titulo: TextosZona02d.t("explorador.no-se-pudo-leer-catalogo"), causa: motivo, esError: true,
                               accion: TextosZona02d.t("comun.reintentar"), bloqueo: .buscarEnLinea, refrescar: buscar)
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if sinPortada {
                        estadoInicial
                    } else {
                        // Lo popular ya se está pidiendo: la guía del buscador aparecería un momento para nada.
                        EstadoCargando(seccion: TextosZona02d.t("explorador.cargando-resultados", "\(proveedor.titulo)"),
                                       forma: .deSeccion(proveedor.rawValue))
                    }
                    if proveedor == .hf {
                        recomendado
                    }
                }
            }
        case .cargando:
            cargando
        // Errores: el estado común muestra una causa clara, «Reintentar» y
        // «Copiar diagnóstico»; el texto técnico solo viaja en el diagnóstico.
        case let .requiereCuenta(mensaje), let .noDisponible(mensaje):
            EstadoSinDatos(titulo: TextosZona02d.t("explorador.requiere-cuenta"), causa: mensaje, esError: true,
                           accion: TextosZona02d.t("comun.reintentar"), bloqueo: .buscarEnLinea, refrescar: buscar)
        case let .limite(reintentarEn):
            EstadoSinDatos(titulo: TextosZona02d.t("explorador.limite-peticiones"), causa: textoLimite(reintentarEn), esError: true,
                           accion: TextosZona02d.t("comun.reintentar"), bloqueo: .buscarEnLinea, refrescar: buscar)
        case let .error(mensaje):
            EstadoSinDatos(titulo: TextosZona02d.t("explorador.no-se-pudo-leer-catalogo"), causa: mensaje, esError: true,
                           accion: TextosZona02d.t("comun.reintentar"), bloqueo: .buscarEnLinea, refrescar: buscar)
        case .vacio where proveedor == .civitai && modalidadCivitai.wrappedValue != nil:
            EstadoExplorador(
                titulo: TextosZona02d.t(
                    "explorador.sin-resultados-de",
                    modalidadCivitai.wrappedValue?.titulo ?? TextosZona02d.t("explorador.esta-modalidad")),
                simbolo: .vacio,
                detalle: TextosZona02d.t("explorador.civitai-sin-modalidad", "\(estado.consulta)"),
                accion: TextosZona02d.t("explorador.mostrar-todas"),
                requiereRed: false
            ) {
                modalidadCivitai.wrappedValue = nil
            }
        case .vacio where proveedor == .civitai && pestanaCivitai == .similares:
            panelSimilaresCivitai
        case .vacio:
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EstadoExplorador(
                    titulo: TextosZona02d.t("explorador.sin-resultados"), simbolo: .vacio,
                    detalle: detalleVacio,
                    accion: recuperacionVacio.titulo
                ) {
                    recuperacionVacio.ejecutar()
                }
                if let palabra = palabraSimilaresCivitai {
                    Button(TextosZona02d.t("explorador.buscar-similares", "\(palabra)")) { abrirSimilaresCivitai(palabra) }
                        .buttonStyle(.bridaSecundario)
                }
            }
        case .listo where proveedor == .civitai, .cargandoMas where proveedor == .civitai:
            ResultadosCivitai(estado: estado,
                              cargandoMas: estado.fase == .cargandoMas,
                              similares: pestanaCivitai == .similares,
                              seleccionado: idSeleccionado,
                              focoResultado: $focoResultado,
                              abrir: { item in
                                  seleccionarFicha(item)
                              },
                              abrirInmediato: { item in
                                  seleccionarFichaInmediato(item)
                              },
                              cargarMas: {
                                  Task { await almacen.cargarMas(proveedor: proveedor) }
                              },
                              enfocarFiltro: { focoCampoDeBusqueda = true },
                              cerrarFicha: cerrarFichaAnimado)
        case .listo where proveedor == .hf, .cargandoMas where proveedor == .hf:
            if estado.consulta.isEmpty {
                recomendado
                EtiquetaBrida(TextosZona02a.t("hf.lo-mas-popular"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Estilo.espacioTarjeta)
            }
            ResultadosHF(estado: estado.conFiltroB21(modalidad: modalidadB21, subtipo: subtipoB21),
                         cargandoMas: estado.fase == .cargandoMas,
                         seleccionado: idSeleccionado,
                         modo: modo, densidad: densidad,
                         focoResultado: $focoResultado) { item in
                seleccionarFicha(item)
            } cargarMas: {
                Task { await almacen.cargarMas(proveedor: proveedor) }
            }
        case .listo, .cargandoMas:
            ListaCatalogo(proveedor: proveedor, estado: estado, cargandoMas: estado.fase == .cargandoMas,
                          seleccionado: idSeleccionado, focoResultado: $focoResultado) { item in
                seleccionarFicha(item)
            } cargarMas: {
                Task { await almacen.cargarMas(proveedor: proveedor) }
            }
        }
    }

    /// El modelo que Brida elegiría para este Mac, con su ficha a un clic.
    @ViewBuilder
    private var recomendado: some View {
        if let app, let candidato = app.recomendados.recomendado, let cache = app.recomendados.cache.valor {
            RecomendadoParaEsteMac(
                candidato: candidato, contexto: app.recomendados.contexto, evaluados: cache.evaluados,
                otras: app.recomendados.otrasVersiones(de: candidato),
                descargarOtra: { version in Task { await app.recomendados.abrirPlan(version) } },
                verFicha: {
                    seleccionarFicha(ItemCatalogo(repositorio: candidato.repo,
                                                  nombre: NombreModelo.visible(candidato.repo).nombre))
                },
                verMas: {
                    if let seccion = Seccion.todasPorId["recomendados"] { secciones.seleccionar(seccion) }
                },
                descargar: { Task { await app.recomendados.abrirPlan(candidato) } })
        }
    }

    private func abrirFicha(_ item: ItemCatalogo) async {
        idSeleccionado = item.id
        fichaEnSeco = false
        origenFicha.fijar(item.id)
        fichaAbierta = true
        await almacen.abrirFicha(proveedor: proveedor, item: item)
    }

    private func seleccionarFicha(_ item: ItemCatalogo) {
        idSeleccionado = item.id
        arriba = item.id
        fichaEnSeco = false
        origenFicha.fijar(item.id)
        fichaAbierta = true
        Task { await almacen.abrirFicha(proveedor: proveedor, item: item) }
    }

    /// ⌘Retorno, Espacio y ⌘⇧P abren en seco: el tecleo no se anima. El foco y
    /// la posición vuelven igual que tras un clic.
    private func seleccionarFichaInmediato(_ item: ItemCatalogo) {
        idSeleccionado = item.id
        fichaEnSeco = true
        // Aparece en seco, pero si se cierra con el ratón vuelve a su tarjeta, no a la última que se pulsó.
        origenFicha.fijar(item.id)
        MovimientoBrida.animar(nil) { fichaAbierta = true }
        Task { await almacen.abrirFicha(proveedor: proveedor, item: item) }
    }

    /// Salida corta (0,16 s): la ficha vuelve a la tarjeta y el foco se restaura sin esperar a que acabe
    /// el movimiento. Con Esc se cierra en seco.
    private func cerrarFichaAnimado() {
        fichaEnSeco = MovimientoBrida.desdeTeclado
        fichaAbierta = false
        // La tarjeta recupera el foco al cerrar, como lo hacía el inspector (accesibilidad).
        if let idSeleccionado { focoResultado = idSeleccionado }
    }

    private func validarSeleccion() {
        switch estado.fase {
        case .listo, .cargandoMas, .vacio:
            // En Civitai la modalidad ya viene aplicada por el backend.
            let visibles = proveedor == .hf ? resultadosHF : estado.items
            guard let idSeleccionado, !visibles.contains(where: { $0.id == idSeleccionado }) else { return }
            self.idSeleccionado = nil
            cerrarFichaAnimado()
            almacen.cerrarFicha()
        default:
            break
        }
    }

    private func validarAnclaHF() {
        let ids = resultadosHF.map(\.id)
        if let arriba, !ids.contains(arriba) { self.arriba = ids.first }
    }

    /// Tareas visibles etiquetadas con su modalidad, sin repetir la tarea.
    private static func tareasAgrupadas(_ items: [ItemCatalogo]) -> [(valor: String, titulo: String)] {
        var vistas: Set<String> = []
        var salida: [(String, String)] = []
        for item in items {
            guard let tarea = item.tarea, !tarea.isEmpty, !vistas.contains(tarea) else { continue }
            vistas.insert(tarea)
            salida.append((tarea, TextosZona02d.t(
                "comun.formato-dos-partes",
                item.modalidad ?? TextosZona02d.t("entrada.sin-modalidad"), tarea)))
        }
        return salida.sorted { $0.1 < $1.1 }
    }

    private func textoLimite(_ segundos: Int?) -> String {
        guard let segundos else { return TextosZona02d.t("explorador.limite-sin-segundos") }
        return TextosZona02d.cantidad(segundos, uno: "explorador.limite-segundos-uno",
                                      varios: "explorador.limite-segundos-otros")
    }
}

/// Estado inicial o vacío: arriba a la izquierda de los resultados. Los
/// errores usan `EstadoSinDatos`, con causa clara y diagnóstico copiable.
private struct EstadoExplorador: View {
    let titulo: String
    let simbolo: IconoBrida
    let detalle: String
    var accion: String?
    /// Las acciones locales (p. ej. «Mostrar todas») no dependen de la red.
    var requiereRed = true
    var ejecutar: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(simbolo)
                    .foregroundStyle(Estilo.iconoTerciario)
                    .accessibilityHidden(true)
                Text(titulo)
                    .font(Estilo.encabezado)
                    .foregroundStyle(Estilo.texto)
            }
            Text(detalle)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoCuerpo)
                .frame(maxWidth: 560, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let accion, let ejecutar {
                Group {
                    if requiereRed {
                        Button(accion, action: ejecutar).deshabilitadaPorCondicion(.buscarEnLinea)
                    } else {
                        Button(accion, action: ejecutar)
                    }
                }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .padding(.top, Estilo.espacioMicro)
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }
}

/// Pestañas de la zona fija de Civitai: el catálogo o la búsqueda de similares.
enum PestanaCivitai: String, CaseIterable, Identifiable, Hashable {
    case catalogo, similares

    var id: String { rawValue }

    /// `--pestana=similares` solo en capturas: abre la pestaña de búsqueda de similares.
    static var inicial: PestanaCivitai {
        ArgumentosCaptura.valor("pestana").flatMap(PestanaCivitai.init(rawValue:)) ?? .catalogo
    }

    var titulo: String {
        switch self {
        case .catalogo: TextosZona02d.t("semantica.ambito.catalogo")
        case .similares: TextosZona02d.t("explorador.similares")
        }
    }
}
