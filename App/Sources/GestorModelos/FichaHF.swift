//
//  FichaHF.swift — ficha de Hugging Face con pestañas
//
//  Toda la información sale de `explorar` y de los modelos puros. La ficha no
//  descarga nada: «Usar con» solo prepara el plan de `planificar` cuando el
//  backend ya informó si el modelo cabe. Ningún control nativo.
//
//  El inspector lateral necesita el mismo armazón que VistaFichaCatalogo:
//  un único ScrollView con marcos finitos. Anidar `PanelBrida` (que pide
//  `maxHeight: .infinity`) dentro de la columna deja la ventana en blanco.
//

import GestorModelosCore
import SwiftUI

private enum PestanaHF: String, CaseIterable, Identifiable {
    case ficha = "ficha"
    case archivos = "archivos"
    case cuantizaciones = "cuantizaciones"
    case derivados = "derivados"
    case usar = "usar"
    var id: String { rawValue }

    /// Título visible de la pestaña en el idioma activo.
    var titulo: String {
        switch self {
        case .ficha: return TextosZona02a.t("zona02a.fichahfswift.pestana.ficha")
        case .archivos: return TextosZona02a.t("zona02a.fichahfswift.008")
        case .cuantizaciones: return TextosZona02a.t("zona02a.fichahfswift.pestana.cuantizaciones")
        case .derivados: return TextosZona02a.t("zona02a.fichahfswift.pestana.derivados")
        case .usar: return TextosZona02a.t("zona02a.fichahfswift.001")
        }
    }

    /// Solo capturas: `--pestana-hf=usar` abre la pestaña sin clics.
    static func captura(_ valor: String?) -> PestanaHF? {
        switch valor?.lowercased() {
        case "ficha": return .ficha
        case "archivos": return .archivos
        case "cuantizaciones": return .cuantizaciones
        case "derivados": return .derivados
        case "usar", "usar-con": return .usar
        default: return nil
        }
    }
}

struct FichaHF: View {
    let cerrar: () -> Void
    var itemFijado: ItemCatalogo? = nil
    var posicionExterna: Binding<ScrollPosition>? = nil
    @Environment(AlmacenExplorador.self) private var almacen
    @Environment(AlmacenApp.self) private var app
    @Environment(ComparadorModelosAlmacen.self) private var comparador
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var almacenRecomendaciones = AlmacenRecomendados()
    @State private var pestana: PestanaHF = PestanaHF.captura(ArgumentosCaptura.valor("pestana-hf")) ?? .ficha
    @State private var posicionInterna = ScrollPosition()
    /// Techo de `capacidad` para el veredicto de voz y embeddings.
    @State private var memoriaMaquina: MemoriaCapacidad?
    @Environment(AlmacenDescargas.self) private var descargas
    /// El chat compartido con la sección Asistente, para abrirlo con el modelo elegido.
    @State private var chat = AlmacenChatVLM.paraEsteMac()
    /// Fila elegida y su plan. La hoja es la misma que Recomendados.
    @State private var descarga: OpcionDescargaHF?
    @State private var hojaPlan = PlanDescargaFila()
    @State private var generacionDescarga = 0

    private var posicion: Binding<ScrollPosition> { posicionExterna ?? $posicionInterna }
    /// En una ventana propia la ficha muestra su elemento fijado, no el estado compartido.
    private var esFichaFijada: Bool { itemFijado != nil }

    private var item: ItemCatalogo? { itemFijado ?? almacen.ficha.item }
    private var idFicha: IdFichaModelo? {
        guard let item else { return nil }
        return IdFichaModelo(origen: .hf, id: IdFichaModelo.clave(item.id),
                             referencia: item.id, titulo: item.nombre)
    }
    private var flujo: FlujoChatearModelo { .compartido }
    /// Hoja de confirmación del plan del flujo: solo en la ficha de su modelo. Cerrarla sin
    /// confirmar retira el plan y termina el objetivo.
    private func planParaConfirmar(_ item: ItemCatalogo?) -> Binding<PlanEnCola?> {
        Binding(get: { item.flatMap { flujo.pertenece($0) ? flujo.planParaConfirmar(descargas) : nil } },
                set: { if $0 == nil { flujo.hojaCerrada(descargas) } })
    }

    private func entornoFlujo(_ estado: EstadoSecciones) -> EntornoFlujoModelo {
        EntornoFlujoModelo(explorador: almacen, descargas: descargas, chat: chat,
                           estudio: AlmacenEstudio.compartido, estudioVoz: AlmacenEstudioVoz.compartido,
                           estado: estado, motores: EstadoMotoresCompartido.compartido,
                           benchmarks: .compartido, app: app)
    }

    /// «Chatear», «Generar» o «Benchmark» en un clic, solo los que la modalidad admite.
    @ViewBuilder
    private func accionesObjetivos(item: ItemCatalogo) -> some View {
        let objetivos = ReglasObjetivoModelo.objetivos(modalidad: item.modalidad)
        if let secciones {
            let entorno = entornoFlujo(secciones)
            let nombre = NombreModelo.presentable(item.nombre ?? item.id)
            if Self.admiteObjetivos(item) {
                ForEach(objetivos) { objetivo in
                    botonObjetivo(objetivo, item: item, nombre: nombre, entorno: entorno,
                                  principal: objetivo == objetivos.first)
                }
            }
            // La versión que sí cabe o, si no la hay, el original para quien lo quiera igual.
            if Self.admiteObjetivos(item) || item.encaje?.admiteDescarga == true {
                DescargarCatalogoBoton(proveedor: .hf, item: item, alto: Estilo.altoControl)
            }
            if flujo.ocupado, flujo.pertenece(item) {
                Button(flujo.cancelando ? TextosZona02a.t("zona02a.fichahfswift.050") : TextosZona02a.t("zona02a.fichahfswift.002")) {
                    Task { await flujo.cancelar(entorno: entorno) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(flujo.cancelando)
                .accessibilityLabel(TextosZona02a.t("fh.cancelar-preparacion", nombre))
            }
        }
    }

    /// Lo que hay que saber de esas acciones, debajo de ellas: que no cabe, que no hay dónde usarlo o cómo va.
    @ViewBuilder
    private func estadoObjetivos(item: ItemCatalogo) -> some View {
        if item.encaje?.noCabeNinguna == true, item.instaladoItem != true { AvisoNoCabeEnEsteMac() }
        if let secciones, Self.admiteObjetivos(item) {
            if ReglasObjetivoModelo.objetivos(modalidad: item.modalidad).isEmpty {
                Text(ReglasObjetivoModelo.motivoSinDestino(modalidad: item.modalidad))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                estadoFlujo(item: item, nombre: NombreModelo.presentable(item.nombre ?? item.id), entorno: entornoFlujo(secciones))
            }
        }
    }

    /// «Chatear» descarga lo que falte: no se ofrece con un modelo que no cabe ni con uno que se baja en otra versión.
    static func admiteObjetivos(_ item: ItemCatalogo) -> Bool {
        guard let encaje = item.encaje else { return true }
        return encaje.version == nil && encaje.cabe != false
    }

    /// El primer objetivo de la modalidad es el principal; los demás son secundarios.
    @ViewBuilder
    private func botonObjetivo(_ objetivo: ObjetivoModelo, item: ItemCatalogo, nombre: String,
                               entorno: EntornoFlujoModelo, principal: Bool) -> some View {
        let boton = Button(objetivo.titulo) {
            flujo.iniciar(objetivo, item: item, entorno: entorno)
        }
        .disabled(flujo.ocupado)
        .tooltipBrida(TextosZona02a.t("fh.objetivo.ayuda", objetivo.titulo.lowercased()))
        .accessibilityLabel(TextosZona02a.t("fh.objetivo.con", objetivo.titulo, nombre))
        if principal {
            boton.buttonStyle(.bridaPrimario)
        } else {
            boton.buttonStyle(.bridaSecundario)
        }
    }

    /// Texto de estado con su causa y la siguiente acción. Ninguna fase queda sin explicar.
    @ViewBuilder
    private func estadoFlujo(item: ItemCatalogo, nombre: String, entorno: EntornoFlujoModelo) -> some View {
        if !flujo.pertenece(item) {
            // El flujo es único: si trabaja con otro modelo, esta ficha lo dice en lugar de callar.
            if flujo.ocupado, let otro = flujo.tituloItem {
                textoEstado(TextosZona02a.t("zona02a.fichahfswift.009", String(describing: (NombreModelo.presentable(otro)))))
            }
        } else {
            estadoDelFlujo(item: item, nombre: nombre, entorno: entorno)
        }
    }

    @ViewBuilder
    private func estadoDelFlujo(item: ItemCatalogo, nombre: String, entorno: EntornoFlujoModelo) -> some View {
        switch flujo.faseMostrada(descargas) {
        case .inactivo, .listo:
            EmptyView()
        case let .preparando(objetivo):
            textoEstado(objetivo == .benchmark
                ? TextosZona02a.t("zona02a.fichahfswift.010", String(describing: (nombre)))
                : TextosZona02a.t("zona02a.fichahfswift.011", String(describing: (nombre))))
        case .confirmando:
            textoEstado(TextosZona02a.t("zona02a.fichahfswift.012", String(describing: (nombre))))
        case .ejecutando:
            textoEstado(TextosZona02a.t("zona02a.fichahfswift.013", String(describing: (nombre))))
        case .cancelando:
            textoEstado(TextosZona02a.t("zona02a.fichahfswift.014", String(describing: (nombre))))
        case .cancelado:
            textoEstado(TextosZona02a.t("zona02a.fichahfswift.015"))
        case let .fallido(motivo):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                    Text(motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let enlace = FlujoChatearModelo.enlaceDeCausa(motivo, repo: item.id) {
                    Link(TextosZona02a.t("fh.abrir-hf", nombre), destination: enlace).font(Estilo.ayuda)
                }
                if let objetivo = flujo.ultimoObjetivo {
                    Button(TextosZona02a.t("comun.reintentar")) { flujo.iniciar(objetivo, item: item, entorno: entorno) }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("fh.reintentar-etiqueta", nombre))
                }
            }
        }
        if let aviso = flujo.aviso {
            textoEstado(aviso)
        }
    }

    private func textoEstado(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let item {
                    BarraFichaHF(item: item, cerrar: cerrar)
                    CabeceraFicha(id: item.id, nombre: NombreModelo.visible(item.id).nombre, completo: item.id) {
                        ConteoBrida(PresentacionModalidad.titulo(item.modalidad))
                        InsigniasModeloVista(insignias: InsigniasModelo.desde(id: item.id, nombre: item.nombre,
                                                                              cuantizaciones: item.cuantizaciones))
                        if item.instaladoItem == true { InsigniaBrida(TextosZona02a.t("zona02a.fichahfswift.instalado"), tono: .activo).fixedSize() }
                    } resumen: {
                        ResumenEncajeFicha(item: item, proveedor: .hf)
                        if let aviso = IdiomasModelo.aviso(item.idiomas) {
                            Text(aviso).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } acciones: {
                        accionesObjetivos(item: item)
                        if let idFicha { BotonAbrirEnVentana(id: idFicha) }
                    }
                    estadoObjetivos(item: item)
                    if let candidato = candidatoGGUF(item) { datosGGUF(candidato) }
                    if !esFichaFijada, case let .error(mensaje) = almacen.ficha.fase {
                        EstadoSinDatos(titulo: TextosZona02a.t("zona02a.fichahfswift.016"), causa: mensaje, esError: true,
                                       accion: TextosZona02a.t("zona02a.fichahfswift.003"), bloqueo: .buscarEnLinea) {
                            Task { await almacen.abrirFicha(proveedor: .hf, item: item) }
                        }
                    }
                    PestanasBrida(
                        opciones: PestanaHF.allCases.map { ($0, $0.titulo) },
                        seleccion: $pestana,
                        etiquetaAccesible: TextosZona02a.t("zona02a.fichahfswift.017")
                    )
                    ReglaBrida()
                    if !esFichaFijada, almacen.ficha.fase == .cargando {
                        // Esqueleto con la geometría final: sin saltos al llegar
                        // el árbol, las cuantizaciones o los derivados.
                        EstadoCargando(seccion: TextosZona02a.t("zona02a.fichahfswift.018", String(describing: (NombreModelo.presentable(item.id)))), forma: .lineas)
                    } else {
                        contenido(item: item)
                    }
                } else {
                    // Sin elemento elegido no se pinta una ficha vacía: se dice
                    // qué hacer y se ofrece la salida a los resultados.
                    EstadoSinDatos(
                        titulo: TextosZona02a.t("zona02a.fichahfswift.019"),
                        causa: TextosZona02a.t("zona02a.fichahfswift.020"),
                        esError: false, accion: TextosZona02a.t("zona02a.fichahfswift.004"),
                        refrescar: cerrar, icono: .modeloGenerico
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Estilo.espacioMargen)
        }
        .fichaALaVista(esFichaFijada ? nil : idFicha)
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
        .scrollPosition(posicion)
        .hojaBrida(
            isPresented: Binding(
                get: { descarga != nil },
                set: { if !$0 { cerrarDescarga() } }
            ),
            titulo: TextosZona02a.t("zona02a.fichahfswift.021")
        ) {
            if let item, let opcion = descarga {
                HojaPlan(
                    estado: hojaPlan,
                    fase: hojaPlan.fase,
                    plan: hojaPlan.plan,
                    titulo: "\(NombreModelo.presentable(item.id)) · \(opcion.titulo)",
                    nombreVisible: item.nombre ?? item.id,
                    modalidadClave: item.modalidad,
                    catalogo: app.motoresCatalogo.valor?.motores ?? [],
                    memoria: memoriaMaquina,
                    enlaceLicencia: enlaceLicencia(item),
                    alReintentar: { if let descarga { prepararDescarga(descarga, item: item) } },
                    alCerrar: cerrarDescarga
                )
            }
        }
        .task {
            // Solo capturas: `--desplazarficha=<pt>` baja hasta el README y sus tablas.
            guard ArgumentosCaptura.esCaptura,
                  let y = ArgumentosCaptura.valor("desplazarficha").flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(3))
            posicion.wrappedValue.scrollTo(y: y)
        }
        .task(id: item?.id) {
            guard let item else { return }
            #if DEBUG && !BRIDA_SIN_CAPTURAS
            SemillaCapturaFlujos.aplicar(item: item, descargas: descargas)
            #endif
            // «Benchmark» necesita el inventario y el catálogo de motores; se cargan al abrir la ficha.
            if app.motoresCatalogo.valor == nil { await app.cargarCatalogoMotores() }
            await app.asegurarDatoVivo("inventario")
            if Self.esGGUF(item) { await almacenRecomendaciones.cargarCache() }
            // Motor declarado por `motores` y techo de `capacidad`, solo para
            // voz y embeddings. El catálogo se lee una vez y lo comparte la
            // app.
            guard Self.encajePorModalidad(item) else { return }
            if memoriaMaquina == nil { memoriaMaquina = await app.leerMemoriaParaEncaje() }
        }
        .onDisappear { almacenRecomendaciones.detenerObservador() }
        .hojaBrida(item: planParaConfirmar(item), titulo: TextosZona02a.t("zona02a.fichahfswift.005")) { plan in
            ConfirmacionPlanVista(plan: plan)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("fh.ficha.etiqueta", item?.id ?? TextosZona02a.t("civitai.modelo.generico")))
    }

    private static func esGGUF(_ item: ItemCatalogo) -> Bool {
        item.formatos.contains { $0.localizedCaseInsensitiveContains("gguf") }
            || item.ggufArchitecture != nil || item.ggufContextLength != nil
    }

    private func candidatoGGUF(_ item: ItemCatalogo) -> CandidatoRecomendacion? {
        almacenRecomendaciones.cache.valor?.candidatos.first {
            $0.repo.localizedCaseInsensitiveCompare(item.id) == .orderedSame
        }
    }

    // MARK: - Descarga por fila

    private static func faseHoja(_ estado: EstadoPlanPreparado) -> FaseHojaPlan {
        switch estado.fase {
        case .inicial, .cargando, .cargandoMas:
            return .cargando
        case .listo:
            return .listo
        case let .requiereCuenta(mensaje):
            return .error(mensaje, codigo: "cuenta")
        case let .noDisponible(mensaje):
            return .error(mensaje, codigo: estado.codigo)
        case let .error(mensaje):
            return .error(mensaje, codigo: estado.codigo)
        case let .limite(segundos):
            let espera = segundos.map { TextosZona02a.t("zona02a.fichahfswift.051", String(describing: ($0))) } ?? ""
            return .error(TextosZona02a.t("zona02a.fichahfswift.022", String(describing: (espera))), codigo: "limite")
        case .vacio:
            return .error(TextosZona02a.t("zona02a.fichahfswift.023"), codigo: nil)
        }
    }

    /// Solo se ofrece el enlace cuando el repo declara condiciones: no se
    /// inventa una licencia para un repo abierto.
    private func enlaceLicencia(_ item: ItemCatalogo) -> URL? {
        guard Self.exigeLicencia(item) else { return nil }
        return PresentacionCatalogo.enlace(item, proveedor: .hf)
    }

    private static func exigeLicencia(_ item: ItemCatalogo) -> Bool {
        switch item.gated {
        case .automatico, .manual: return true
        case .abierto, .ausente: return false
        }
    }

    private func prepararDescarga(_ opcion: OpcionDescargaHF, item: ItemCatalogo) {
        generacionDescarga += 1
        let generacion = generacionDescarga
        descarga = opcion
        hojaPlan.fase = .cargando
        hojaPlan.plan = nil
        hojaPlan.titulo = "\(NombreModelo.presentable(item.id)) · \(opcion.titulo)"
        hojaPlan.nombreVisible = item.nombre ?? item.id
        hojaPlan.modalidadClave = item.modalidad
        hojaPlan.enlaceLicencia = enlaceLicencia(item)
        Task {
            let resultado = await almacen.prepararPlan(proveedor: .hf, item: item, archivo: opcion.archivo)
            guard generacion == generacionDescarga else { return }
            hojaPlan.fase = Self.faseHoja(resultado)
            hojaPlan.plan = resultado.respuesta
        }
    }

    private func cerrarDescarga() {
        generacionDescarga += 1
        descarga = nil
        hojaPlan = PlanDescargaFila()
    }

    private func irAlInventario(_ item: ItemCatalogo) {
        guard let secciones, let seccion = Seccion.todasPorId["inventario"] else { return }
        secciones.solicitarControl(seccion: seccion.id,
                                   consulta: PresentacionDescargaHF.consultaInventario(item))
        secciones.seleccionar(seccion)
        cerrar()
    }

    /// Aviso cuando la licencia del candidato recomendado tiene restricción territorial y no se pudo leer la región.
    @ViewBuilder
    private func avisoRegionIncierta(_ item: ItemCatalogo) -> some View {
        if let aviso = VistaRecomendados.avisoLicenciaLegible(candidatoGGUF(item)?.avisoLicencia) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Un aviso único por ficha: la licencia se acepta en el Hub, no aquí.
    @ViewBuilder
    private func avisoLicencia(_ item: ItemCatalogo) -> some View {
        if let enlace = enlaceLicencia(item) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.bloqueado).foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityHidden(true)
                Text(TextosZona02a.t("fh.licencia.exige"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Link(TextosZona02a.t("fh.licencia.aceptar"), destination: enlace)
                    .font(Estilo.ayuda)
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// Lo que Brida leyó del archivo al recomendarlo. Es para quien quiera saber más: va plegado.
    private func datosGGUF(_ candidato: CandidatoRecomendacion) -> some View {
        DesplegableBrida(TextosZona02a.t("zona02a.fichahfswift.024")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) { detalleGGUF(candidato) }
                .padding(.top, Estilo.espacioControl)
        }
    }

    @ViewBuilder
    private func detalleGGUF(_ candidato: CandidatoRecomendacion) -> some View {
        if let cabecera = candidato.ggufCabecera, cabecera.estado == "verificada" {
            FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.027"), cabecera.arquitectura ?? TextosZona02a.t("zona02a.fichahfswift.006"), anchoClave: 154)
            FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.028"), cabecera.contextoMaximo.map(FormatoNumeros.contexto) ?? TextosZona02a.t("zona02a.fichahfswift.045"),
                           anchoClave: 154)
            FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.029"), cabecera.formatoAproximado ?? TextosZona02a.t("zona02a.fichahfswift.045"), anchoClave: 154)
            FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.030"), cabecera.capas.map(FormatoNumeros.entero) ?? TextosZona02a.t("zona02a.fichahfswift.031"),
                           anchoClave: 154)
            if let evaluacion = candidato.cuantizacionesEvaluadas?.first(where: { $0.seleccionada == true }) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.032"), "\(evaluacion.titulo): \(textoEncaje(evaluacion))",
                               anchoClave: 154)
            } else {
                Text(TextosZona02a.t("fh.cuantizacion.sin-seleccion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            evaluaciones(candidato.cuantizacionesEvaluadas ?? [])
            if let alternativa = candidato.alternativaMenor,
               let detalle = textoAlternativa(alternativa) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.033"), detalle, anchoClave: 154)
            }
            if let sha256 = cabecera.sha256 {
                DesplegableBrida(TextosZona02a.t("zona02a.fichahfswift.034")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.035"), cabecera.fuente ?? TextosZona02a.t("zona02a.fichahfswift.045"), anchoClave: 84)
                        FilaClaveValor("SHA-256", String(sha256.prefix(24)) + "…", anchoClave: 84)
                        FilaClaveValor(TextosZona02a.t("zona02a.fichahfswift.036"), cabecera.tensores.map(FormatoNumeros.entero) ?? TextosZona02a.t("zona02a.fichahfswift.045"),
                                       anchoClave: 84)
                    }
                    .padding(.top, Estilo.espacioControl)
                }
            }
        } else if let cabecera = candidato.ggufCabecera {
            Text(cabecera.motivo ?? TextosZona02a.t("zona02a.fichahfswift.037"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
            evaluaciones(candidato.cuantizacionesEvaluadas ?? [])
        } else {
            Text(TextosZona02a.t("fh.gguf.sin-cabecera"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            evaluaciones(candidato.cuantizacionesEvaluadas ?? [])
        }
    }

    @ViewBuilder
    private func evaluaciones(_ evaluaciones: [CuantizacionEvaluadaRecomendacion]) -> some View {
        if evaluaciones.isEmpty {
            Text(TextosZona02a.t("fh.evaluaciones.vacio"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            DesplegableBrida(TextosZona02a.t("fh.compatibilidad")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(evaluaciones) { evaluacion in
                        FilaClaveValor(evaluacion.titulo, textoEncaje(evaluacion), anchoClave: 104)
                    }
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
    }

    private func textoEncaje(_ evaluacion: CuantizacionEvaluadaRecomendacion) -> String {
        let cabe = switch evaluacion.cabe {
        case .some(true): TextosZona02a.t("zona02a.fichahfswift.046")
        case .some(false): TextosZona02a.t("zona02a.fichahfswift.047")
        case .none: TextosZona02a.t("zona02a.fichahfswift.038")
        }
        let contexto = evaluacion.contexto.map { TextosZona02a.t("zona02a.fichahfswift.039", String(describing: (FormatoNumeros.contexto($0)))) }
        let memoria = evaluacion.memoriaGib.map { FormatoNumeros.gib($0) }
        return ([cabe] + [contexto, memoria].compactMap { $0 }).joined(separator: " · ")
    }

    private func textoAlternativa(_ alternativa: AlternativaMenorRecomendacion) -> String? {
        guard let cuantizacion = alternativa.cuantizacion, !cuantizacion.isEmpty else { return nil }
        var partes = [cuantizacion]
        if let bytes = alternativa.bytes { partes.append(FormatoNumeros.bytes(bytes)) }
        if let tokS = alternativa.tokSRef, tokS > 0 {
            partes.append(TextosZona02a.t("zona02a.fichahfswift.053", String(describing: (FormatoNumeros.tokS(tokS)))))
        }
        return partes.joined(separator: " · ")
    }

    @ViewBuilder
    private func contenido(item: ItemCatalogo) -> some View {
        switch pestana {
        case .ficha: ficha(item: item)
        case .archivos: archivos(item: item)
        case .cuantizaciones: cuantizaciones(item: item)
        case .derivados: derivados(item: item)
        case .usar: usar(item: item)
        }
    }

    @ViewBuilder
    private func ficha(item: ItemCatalogo) -> some View {
        if let autor = item.autorHF, !autor.isEmpty {
            Text(TextosZona02a.t("fh.por-autor", autor)).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        }
        avisoRegionIncierta(item)
        EvidenciaVista(item: item)
        let lineas = MarkdownSaneado.lineas(item.modelCardMarkdown)
        if lineas.isEmpty {
            Text(TextosZona02a.t("fh.ficha.sin-contenido"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        } else {
            LectorMarkdownBrida(lineas: lineas)
        }
    }

    @ViewBuilder
    private func archivos(item: ItemCatalogo) -> some View {
        let resumen = PresentacionArbolHF.resumen(item.entradasArbolHF)
        EtiquetaBrida(TextosZona02a.t("zona02a.fichahfswift.040"))
        HStack(spacing: Estilo.espacioControl) {
            Text(verbatim: resumen.linea)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        if item.arbolCompletoHF == false {
            Text(TextosZona02a.t("fh.arbol.recortado"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        avisoLicencia(item)
        ReglaBrida()
        // En un repo MLX o de safetensors la única descarga real es la carpeta
        // completa. Va en su propia fila, con el total del repositorio, para que
        // ninguna fila de archivo enseñe un tamaño que no le corresponde.
        if !PresentacionDescargaHF.esGGUF(item) {
            let completa = PresentacionDescargaHF.opcionRepositorio(item: item)
            FilaDescargaHF(
                titulo: completa.titulo,
                ruta: item.id,
                detalle: PresentacionDescargaHF.resumen(completa, item: item),
                estado: PresentacionDescargaHF.estado(completa, item: item),
                esCarpeta: true,
                descargar: { prepararDescarga(completa, item: item) },
                verInventario: { irAlInventario(item) }
            )
            ReglaBrida()
        }
        let grupos = item.arbolAgrupadoHF
        if grupos.isEmpty {
            Text(TextosZona02a.t("fh.arbol.sin-datos"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        } else {
            // Las filas viven en `LazyVStack`: un repo de 500 archivos solo
            // construye las visibles y el despliegue no bloquea el hilo principal.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(grupos) { grupo in
                    EtiquetaBrida(grupo.titulo)
                        .padding(.top, Estilo.espacioGrupo)
                        .padding(.bottom, Estilo.espacioControl)
                    ForEach(grupo.entradas) { entrada in
                        let opcion = PresentacionDescargaHF.opcion(entrada: entrada, item: item)
                        let accion: (() -> Void)? = opcion.map { elegida in
                            { prepararDescarga(elegida, item: item) }
                        }
                        FilaArbolHF(
                            entrada: entrada,
                            detalle: PresentacionDescargaHF.resumen(entrada: entrada, opcion: opcion, item: item),
                            estado: opcion.map { PresentacionDescargaHF.estado($0, item: item) } ?? .descargar,
                            descargar: accion,
                            verInventario: { irAlInventario(item) }
                        )
                        ReglaBrida()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cuantizaciones(item: ItemCatalogo) -> some View {
        EtiquetaBrida(TextosZona02a.t("fh.cuantizaciones.titulo"))
        Text(TextosZona02a.t("fh.cuantizaciones.agrupadas"))
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        avisoLicencia(item)
        ReglaBrida()
        let grupos = item.cuantizacionesAgrupadasHF
        if grupos.isEmpty {
            Text(TextosZona02a.t("fh.cuantizaciones.vacio"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(grupos) { grupo in
                    EtiquetaBrida(grupo.titulo)
                        .padding(.top, Estilo.espacioGrupo)
                    ForEach(grupo.nombres) { cuantizacion in
                        let opcion = PresentacionDescargaHF.opcion(cuantizacion: cuantizacion.nombre, item: item)
                        let accion: (() -> Void)? = opcion.map { elegida in
                            { prepararDescarga(elegida, item: item) }
                        }
                        FilaCuantizacionHF(
                            cuantizacion: cuantizacion,
                            detalle: opcion.map { PresentacionDescargaHF.resumen($0, item: item) }
                                ?? TextosZona02a.t("zona02a.fichahfswift.041"),
                            estado: opcion.map { PresentacionDescargaHF.estado($0, item: item) } ?? .descargar,
                            descargar: accion,
                            verInventario: { irAlInventario(item) }
                        )
                        ReglaBrida()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func derivados(item: ItemCatalogo) -> some View {
        EtiquetaBrida(TextosZona02a.t("fh.derivados.titulo"))
        Text(TextosZona02a.t("fh.derivados.agrupados")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        ReglaBrida()
        let grupos = item.derivadosAgrupadosHF
        if grupos.isEmpty {
            Text(TextosZona02a.t("fh.derivados.vacio"))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
        } else {
            ForEach(grupos) { grupo in
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(grupo.titulo)
                    ForEach(grupo.repos, id: \.self) { repo in
                        Text(verbatim: repo).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        ReglaBrida()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func usar(item: ItemCatalogo) -> some View {
        let catalogo = app.motoresCatalogo.valor?.motores ?? []
        let plan = almacen.plan.respuesta
        let encaje = plan?.clasificacion?.encaje
        let porModalidad = Self.encajePorModalidad(item)
        let estadoMotor = MotorPorModalidad.estado(
            item: item, catalogo: catalogo, encaje: encaje, motor: plan?.motor)
        // Con un plan preparado, la memoria sale del plan (encaje o
        // compatibilidad), igual que en la confirmación. La memoria prevista de
        // `motores` solo cubre el estado anterior al plan: así la misma ficha y
        // la confirmación no dan veredictos distintos para el mismo plan.
        let prevista = plan == nil ? estadoMotor.motorDeclarado?.memoriaPrevistaGib : nil
        let veredicto = MotorPorModalidad.memoria(
            modalidadClave: item.modalidad, juicio: plan?.encaje ?? item.encaje,
            encaje: encaje, compatibilidad: plan?.compatibilidad,
            memoria: memoriaMaquina, previstaGib: prevista,
            publicado: item.cabeAhora, publicadoMotivo: item.motivoEncajeVisible)
        let listo = MotorPorModalidad.permitePlanificar(item) && almacen.plan.fase != .cargando
        EtiquetaBrida(TextosZona02a.t("fh.usar.con"))
        Text(TextosZona02a.t("fh.usar.propuesta"))
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        ReglaBrida()
        if porModalidad {
            // Un plan sin motor ya explica el rechazo debajo: aquí solo el motor y su memoria.
            BloqueMotorPlan(estado: estadoMotor, memoria: veredicto,
                            prepararInstalacion: nil, verMotores: irAMotores,
                            muestraMotivo: plan?.estado != .noDisponible,
                            muestraMemoria: plan?.estado != .noDisponible)
        } else {
            FilaClaveValor(TextosZona02a.t("fh.motor.recomendado"), Self.motorRecomendado(item), anchoClave: 140)
            FilaClaveValor(TextosZona02a.t("fh.cabe.ahora"),
                           item.encaje.map(PresentacionEncaje.veredicto) ?? PresentacionCatalogo.cabe(item.cabeAhora),
                           anchoClave: 140)
            if item.cabeAhora == nil {
                Text(PresentacionEncaje.explicacion(item.encaje) ?? TextosZona02a.t("fh.cabe.desconocido"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        FlujoBrida(espacio: Estilo.espacioControl) {
            Button(TextosZona02a.t("zona02a.fichahfswift.007")) {
                comparador.añadir(ComparadorDatos.desdeItem(
                    item, proveedor: .hf, ramTotalGib: app.inicio.valor?.ramTotalGib,
                    guardia: app.asistente.guardia))
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("fh.anadir-comparador", item.nombre ?? item.id))
            Button {
                Task { await almacen.planificar(proveedor: .hf, item: item) }
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.planificarDescarga)
                    Text(TextosZona02a.t("fh.planificar"))
                }
            }
            .buttonStyle(.bridaPrimario)
            .disabled(!listo)
            .tooltipBrida(listo ? TextosZona02a.t("fh.planificar.ayuda-ok") : TextosZona02a.t("fh.planificar.ayuda-falta"))
            .accessibilityLabel(TextosZona02a.t("fh.planificar.etiqueta", NombreModelo.presentable(item.nombre ?? item.id)))
        }
        ReglaBrida()
        // La modalidad sale del propio elemento publicado por `explorar`: el
        // plan no adivina y la insignia coincide con la de la ficha. En voz y
        // embeddings el motor ya está arriba: el plan no lo repite.
        VistaPlanCatalogo(plan: almacen.plan, modalidadClave: item.modalidad,
                          catalogo: catalogo, memoria: memoriaMaquina,
                          mostrarMotor: !porModalidad, cerrar: cerrar,
                          tituloLegible: item.nombre)
            .task {
                // Solo capturas: `--planificar` prepara el plan (solo `planificar`, no
                // descarga nada).
                guard ArgumentosCaptura.esCaptura, ArgumentosCaptura.valor("planificar") != nil,
                      almacen.plan.fase == .inicial, MotorPorModalidad.permitePlanificar(item) else { return }
                try? await Task.sleep(for: .seconds(2))
                await almacen.planificar(proveedor: .hf, item: item)
            }
    }

    /// Voz, música y embeddings no calculan la KV de chat: el plan publica su
    /// encaje y la ficha muestra el motor y su memoria declarados.
    private static func encajePorModalidad(_ item: ItemCatalogo) -> Bool {
        MotorPorModalidad.esModalidadSinKV(item.modalidad)
    }

    /// La instalación y el estado de los motores viven en su sección.
    private var irAMotores: (() -> Void)? {
        guard let secciones else { return nil }
        return {
            if let seccion = Seccion.todasPorId["motores"] { secciones.seleccionar(seccion) }
        }
    }

    /// Sugerencia explicable a partir de los formatos publicados por
    /// `explorar`; nunca se presenta como capacidad confirmada del equipo.
    private static func motorRecomendado(_ item: ItemCatalogo) -> String {
        if item.formatos.contains(where: { $0.uppercased().contains("GGUF") }) {
            return TextosZona02a.t("zona02a.fichahfswift.048")
        }
        if let libreria = item.libraryName, !libreria.isEmpty { return TextosZona02a.t("zona02a.fichahfswift.049", String(describing: (libreria))) }
        return TextosZona02a.t("zona02a.fichahfswift.042")
    }
}

/// Una entrada del árbol con su tamaño y, si el backend lo publicó, su último
/// commit. La acción de descarga la pinta `FilaDescargaHF`.
private struct FilaArbolHF: View {
    let entrada: EntradaArbolHF
    let detalle: String?
    let estado: EstadoDescargaHF
    let descargar: (() -> Void)?
    let verInventario: (() -> Void)?

    var body: some View {
        FilaDescargaHF(
            titulo: entrada.nombre,
            ruta: entrada.ruta,
            detalle: detalle ?? (entrada.tipo == "directory" ? TextosZona02a.t("zona02a.fichahfswift.043") : TextosZona02a.t("zona02a.fichahfswift.044")),
            estado: estado,
            esCarpeta: entrada.tipo == "directory",
            secundaria: entrada.tipo == "file" ? entrada.ultimoCommit.flatMap(Self.commit) : nil,
            descargar: descargar,
            verInventario: verInventario
        )
    }

    /// «6dd44a1f · upload weights · 18/09/24 08:22»; sin dato no se pinta nada.
    static func commit(_ commit: CommitArbolHF) -> String? {
        let campos = [
            commit.id.map { String($0.prefix(8)) },
            TextoBackendSaneado.linea(commit.titulo, maximoCaracteres: 120),
            FormatoNumeros.fecha(texto: commit.fecha),
        ].compactMap { $0 }
        return campos.isEmpty ? nil : campos.joined(separator: " · ")
    }
}

/// Cuantización con su tamaño, encaje y destino; la acción la pinta
/// `FilaDescargaHF` para que las dos pestañas se vean igual.
private struct FilaCuantizacionHF: View {
    let cuantizacion: CuantizacionPresentadaHF
    let detalle: String?
    let estado: EstadoDescargaHF
    let descargar: (() -> Void)?
    let verInventario: (() -> Void)?

    var body: some View {
        FilaDescargaHF(
            titulo: cuantizacion.nombre,
            ruta: cuantizacion.nombre,
            detalle: detalle,
            estado: estado,
            descargar: descargar,
            verInventario: verInventario
        )
    }
}

/// Volver, guardar y abrir aparte: lo que no es del modelo, en su propia línea.
private struct BarraFichaHF: View {
    let item: ItemCatalogo
    let cerrar: () -> Void
    @Environment(\.fichaEnVentana) private var enVentana

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            // En su ventana no hay resultados a los que volver.
            if !enVentana {
                Button(action: cerrar) {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.muestraAnterior)
                        Text(TextosZona02a.t("comun.resultados"))
                    }
                }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(TextosZona02a.t("comun.volver-resultados"))
            }
            Spacer(minLength: 0)
            FavoritosBoton(proveedor: .hf, modeloId: item.id,
                           titulo: NombreModelo.etiqueta(item.id).titulo, modalidad: item.modalidad)
        }
    }
}

// MARK: - Pestañas

/// Pestañas en una sola línea, siempre. Las que no caben van a «Más», y si la abierta es una de ellas ocupa el último sitio
/// a la vista: nunca queda escondida la que se está leyendo.
struct PestanasBrida<Valor: Hashable>: View {
    let opciones: [(valor: Valor, titulo: String)]
    @Binding var seleccion: Valor
    let etiquetaAccesible: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...max(1, opciones.count)).reversed(), id: \.self) { linea($0) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(etiquetaAccesible)
    }

    /// Qué pestañas se ven cuando caben `caben`, por su posición. Función pura (pruebas).
    static func aLaVista(_ caben: Int, de total: Int, elegida: Int) -> [Int] {
        guard caben < total else { return Array(0..<total) }
        return elegida < caben ? Array(0..<caben) : Array(0..<(caben - 1)) + [elegida]
    }

    private func linea(_ caben: Int) -> some View {
        let elegida = opciones.firstIndex { $0.valor == seleccion } ?? 0
        let vista = Self.aLaVista(caben, de: opciones.count, elegida: elegida)
        return HStack(spacing: Estilo.espacioControl) {
            HStack(spacing: 1) { ForEach(vista, id: \.self) { boton(opciones[$0]) } }
                .background { if conReglas { Estilo.forma(.control).fill(Estilo.lineaFuerte) } else { CaraControl() } }
                .overlay { if conReglas { Estilo.forma(.control).strokeBorder(Estilo.bordeControl, lineWidth: 1).allowsHitTesting(false) } }
            if vista.count < opciones.count {
                MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: opciones.indices.filter { !vista.contains($0) }.map { otra in
                    AccionMenuBrida(titulo: opciones[otra].titulo) { seleccion = opciones[otra].valor }
                }, alinearMenuDerecha: true)
            }
        }
    }

    /// En los estilos de relleno no hay reglas entre celdas: todas comparten la cara del control.
    private var conReglas: Bool { !CaraControl.sinBorde(Estilo.ficha.panel) }

    private func boton(_ opcion: (valor: Valor, titulo: String)) -> some View {
        let elegida = opcion.valor == seleccion
        return Button { seleccion = opcion.valor } label: {
            Text(opcion.titulo)
                .font(Estilo.fuente(.boton))
                .foregroundStyle(elegida ? Estilo.textoElegido() : Estilo.textoEnfasis)
                .fixedSize()
                .padding(.horizontal, Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, minHeight: Estilo.altoControl)
                .fondoElegido(elegida, reposo: conReglas ? Estilo.superficie : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
    }
}
