//
//  FichaModelo.swift — inspector del modelo seleccionado
//
//  Lista de pares clave–valor con reglas de 1 pt, sin cajas anidadas. El
//  rendimiento es el benchmark publicado de `ResumenModelo`; los tiempos de
//  prompt salen de las medidas publicadas. Identificadores y fechas de
//  captura van plegados en «Procedencia». Acciones al final, bajo demanda.
//
//  «Actualización disponible»: revisión instalada → disponible, archivos
//  cambiados y preparación con huella. El plan se ejecuta SOLO al confirmar en
//  la hoja; la preparación no descarga ni ejecuta nada.
//

import GestorModelosCore
import SwiftUI

struct FichaModelo: View {
    let fila: FilaModelo
    let marca: MarcaFrescura?
    /// Huella de integridad del archivo, disponible bajo demanda.
    var sha256Descarga: String? = nil
    var estadoGrafo: EstadoGrafoFicha? = nil
    var crearFlujo: (AlmacenApp, ModeloSnapshot) -> FlujoAccionesModelo = { FlujoAccionesModelo(almacen: $0, modelo: $1) }
    var crearMejora: (AlmacenApp, ModeloSnapshot, @escaping () async -> Void) -> FlujoMejoraModelo = {
        FlujoMejoraModelo(modelo: $1.idBackend, cliente: $0.cliente, firmador: $0.firmador, alTerminar: $2)
    }
    @Environment(AlmacenApp.self) private var almacen
    @Environment(AlmacenActualizaciones.self) private var actualizaciones
    @Environment(ComparadorModelosAlmacen.self) private var comparador
    @Environment(GestorVentanasFicha.self) private var gestorFichas
    @Environment(AlmacenServicios.self) private var servicios
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(PreferenciasApp.self) private var preferencias: PreferenciasApp?
    @Environment(\.fichaUniversalActiva) private var fichaUniversalActiva
    @Environment(\.fichaEnVentana) private var enVentana
    @Environment(\.relacionesFichaUniversal) private var relacionesFichaUniversal
    @Environment(\.origenFichaUniversal) private var origenFichaUniversal
    /// Lo inyectan el Inventario y la ventana de ficha; sin él no hay bloque «Disco».
    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?

    @State private var planPendiente: PlanPreparado? = nil
    @State private var pestanaRendimiento: PestanaBenchmark = .texto
    @State private var tokenCapacidad = UUID()
    @State private var contextoCapacidadPendiente: Int?
    @State private var puerto: EstadoPuertoModelo?
    @State private var grafoPropio: EstadoGrafoFicha?
    /// Un solo flujo para el mapa y para «Acciones»: comparten confirmación, seguimiento y resultado.
    @State private var flujo: FlujoAccionesModelo?
    @State private var mejora: FlujoMejoraModelo?
    @State private var mostrandoMemoria = false
    @Environment(AlmacenExplorador.self) private var explorador: AlmacenExplorador?
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?

    private var modelo: ModeloSnapshot { fila.modelo }
    /// Modalidad del servicio declarado por el backend, o la de la captura.
    private var modalidadPrueba: (tipo: String, motor: String, pruebaId: String)? {
        let tipo = ArgumentosCaptura.prueba()
            ?? servicios.servicios.first(where: { $0.id == modelo.id })?.modalidad
        guard let tipo, ["embeddings", "decision"].contains(tipo) else { return nil }
        let motor = servicios.servicios.first(where: { $0.id == modelo.id })?.motor ?? modelo.motor ?? ""
        let pruebaId = tipo == "embeddings" ? "embedding-pares-v1" : "decision-ruta-v1"
        return (tipo, motor, pruebaId)
    }
    private var idHechos: String { "modelo:\(modelo.idBackend)" }
    private var comparativa: [RendimientoPublicado] { Rendimiento.comparativa(fila.resumen) }

    var body: some View {
        contenido
            .accessibilityIdentifier("inspector-ficha")
    }

    /// El plan se confirma en la ventana principal, también desde una ficha suelta.
    private var descargar: ((String) -> Void)? {
        secciones.map { secciones in
            { repo in
                secciones.seleccionar(Seccion.inventario)
                almacen.descargar(repo: repo, modalidad: fila.modalidades.first)
            }
        }
    }

    private var contenido: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                TarjetaFicha {
                    cabecera
                    ResumenRecomendacionFicha(
                        repo: IdentidadModeloRecomendados.repo(deId: modelo.idBackend),
                        candidatos: almacen.recomendados.cache.valor?.candidatos ?? [],
                        errorCache: ResolucionFichaRecomendacion.errorCache(almacen.recomendados.cache.fase),
                        cacheCargando: almacen.recomendados.cacheEnCarga)
                    if let descargar { MejoraDeVersionVista(fila: fila, descargar: descargar) }
                }
                ColumnasQueSeAsientan(minimo: 440, espacio: Estilo.espacioTarjeta) {
                    TarjetaFicha(titulo: TextosZona02a.t("ficha.en-este-mac")) {
                        inventario
                        EjecucionModeloFicha(
                            ejecucion: fila.ejecucion, copias: fila.copias, cliente: almacen.cliente, firmador: almacen.firmador,
                            alCambiar: { Task { await almacen.cargarInventario() } },
                            descargar: descargar,
                            seBorraDesdeAqui: fila.repoBorrable != nil)
                    }
                    medidas
                    TarjetaFicha(titulo: TextosZona02a.t("descripcion.titulo")) {
                        DescripcionModeloVista(fila: fila, modelos: almacen.inventario.valor ?? []) { proveedor, id, titulo in
                            let origen: IdFichaModelo.Origen = proveedor == .hf ? .hf : .civitai
                            gestorFichas.abrir(IdFichaModelo(origen: origen, id: IdFichaModelo.clave(id),
                                                             referencia: id, titulo: titulo))
                        }
                    }
                    if !modelo.motores.isEmpty {
                        TarjetaFicha(titulo: TextosZona02c.t("rendimiento.motor-y-ajustes")) {
                            MotorYAjustesFicha(modelo: modelo.idBackend)
                        }
                    }
                    TarjetaFicha(titulo: TextosZona02a.t("ficha.usarlo")) {
                        AccionesModeloVista(fila: fila, flujo: flujo, contextoSolicitado: $contextoCapacidadPendiente)
                        if let puerto { PuertoModeloVista(modelo: modelo, estado: puerto) }
                        ReglaBrida()
                        PreferenciasModeloVista(fila: fila)
                    }
                    TarjetaFicha(titulo: TextosZona02a.t("ficha.modelo.actualizacion")) { actualizacion }
                    if let prueba = modalidadPrueba {
                        TarjetaFicha {
                            VistaPrueba(tipo: prueba.tipo, motorId: prueba.motor,
                                           pruebaId: prueba.pruebaId, modelo: modelo.id)
                        }
                    }
                    masDatos
                }
                TarjetaFicha(titulo: TextosZona02a.t("ficha.relaciones")) { relaciones }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Estilo.espacioMargen)
        }
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
        // En su ventana, el fondo es el de la ventana entera.
        .background(enVentana ? Color.clear : Estilo.superficie)
        .accessibilityLabel(TextosZona02a.t("ficha.modelo.ficha.etiqueta", modelo.nombreVisible))
        .onAppear {
            almacen.abrirVistaCapacidad(tokenCapacidad)
#if !BRIDA_SIN_CAPTURAS
            if !SemillaCapturaCapacidad.aplicar(almacen) {
                Task { await almacen.cargarCapacidad() }
            }
#else
            Task { await almacen.cargarCapacidad() }
#endif
        }
        .onDisappear { almacen.cerrarVistaCapacidad(tokenCapacidad) }
        .onChange(of: fila.modelo.id, initial: true) { _, _ in
            actualizaciones.cancelarPreparacion()
            actualizaciones.limpiarEjecucion()
            contextoCapacidadPendiente = nil
            puerto = EstadoPuertoModelo(modelo: modelo.idBackend, cliente: almacen.cliente) { [almacen] in
                await almacen.cargarInventario()
            }
            grafoPropio = EstadoGrafoFicha(cliente: almacen.cliente)
            flujo = crearFlujo(almacen, modelo)
            mejora = crearMejora(almacen, modelo) { [almacen] in
                await almacen.cargarInventario()
                await refrescarMapa()
            }
        }
        .onChange(of: cambiosDelMapa) { anterior, nuevo in
            guard anterior.first == nuevo.first else { return }   // es otro modelo: ya se está leyendo el suyo
            Task { await refrescarMapa() }
        }
        .hojaBrida(isPresented: $mostrandoMemoria, titulo: TextosZona02a.t("ficha.mapa.memoria-de", modelo.nombreVisible)) {
            ScrollView {
                PanelCapacidad(modo: .modelo(modelo.id), memoriaPrevistaGib: fila.memoriaPrevistaGib) { contexto in
                    mostrandoMemoria = false
                    contextoCapacidadPendiente = contexto
                }
                .padding(Estilo.margenContenido)
            }
            .barrasBrida()
        }
        .hojaBrida(item: Binding { mejora?.descarga } set: { mejora?.descarga = $0 },
                   titulo: TextosZona02a.t("ficha.mejora.descargar-para", modelo.nombreVisible)) { descarga in
            HojaDescargaMejora(descarga: descarga) { Task { await mejora?.descargar(descarga) } }
        }
        .hojaBrida(item: $planPendiente, titulo: TextosZona02a.t("zona02a.fichamodeloswift.043", modelo.nombreVisible)) { solicitud in
            HojaConfirmacionActualizacion(solicitud: solicitud) { confirmacion in
                Task { await confirmar(solicitud, confirmacion: confirmacion) }
            }
        }
    }

    // MARK: Tarjetas

    /// Todo lo que se ha medido de él, en un solo sitio: lo publicado, lo de cada motor y lo que sale del uso.
    private var medidas: some View {
        TarjetaFicha(titulo: TextosZona02a.t("ficha.hechos.medidas")) {
            if let medir {
                Button(TextosZona02c.t("modelo.medir-velocidad"), action: medir).buttonStyle(.bridaSecundario)
            }
        } contenido: {
            rendimiento
            if !Rendimiento.prompt(modeloId: modelo.id, medidas: almacen.medidas).isEmpty {
                DesplegableBrida(TextosZona02a.t("ficha.mas-medidas")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { usoReal }
                        .padding(.top, Estilo.espacioControl)
                }
            }
        }
    }

    private var medir: (() -> Void)? {
        guard let secciones, let pestana = PestanaBenchmark.paraMedir(
            fila, clave: fila.modalidades.first ?? "texto", sinMedir: gestion?.sinMedir(de: fila.id)) else { return nil }
        return {
            ServicioEnvioA.abrirBenchmark(modeloId: modelo.id, pestana: pestana, estado: secciones,
                                          motores: EstadoMotoresCompartido.compartido)
        }
    }

    /// Una sola: lo que Brida sabe de él y, debajo, los chats y las descargas en los que sale. Las medidas tienen su tarjeta.
    @ViewBuilder
    private var relaciones: some View {
        let idGrafo = fichaUniversalActiva ? origenFichaUniversal?.idGrafo : nil
        if let origenFichaUniversal, let idGrafo, let estadoGrafo {
            RelacionesGrafoFicha(id: idGrafo, origen: origenFichaUniversal, estado: estadoGrafo,
                                 conAprendidoDelUso: false, conMedidas: false, acciones: accionesMapa)
        } else if let grafoPropio {
            RelacionesGrafoFicha(
                id: idHechos,
                origen: IdFichaUniversal(tipo: .modelo, referencia: modelo.idBackend, titulo: modelo.nombreVisible),
                estado: grafoPropio, soloHechos: true, conAprendidoDelUso: false, conMedidas: false,
                acciones: accionesMapa)
                .task(id: idHechos) { await grafoPropio.cargar(idHechos) }
        }
        if fichaUniversalActiva, let origenFichaUniversal {
            OtrasRelacionesFicha(relaciones: relacionesFichaUniversal, origen: origenFichaUniversal,
                                 yaEnElMapa: estadoGrafo?.relacionesGrafo[idGrafo ?? ""] ?? grafoPropio?.relacionesGrafo[idHechos] ?? [])
        }
    }

    /// Lo que casi nadie busca, plegado.
    private var masDatos: some View {
        TarjetaFicha(titulo: TextosZona02a.t("ficha.mas-datos")) {
            // La gestión es de los modelos del catálogo; lo demás se borra desde «En este Mac».
            if let gestion, fila.repoBorrable == nil {
                DesplegableBrida(TextosZona02a.t("zona02a.fichamodeloswift.020")) {
                    GestionModeloVista(fila: fila, gestion: gestion)
                        .padding(.top, Estilo.espacioControl)
                }
            }
            DesplegableBrida(TextosZona02a.t("zona02a.fichamodeloswift.021")) {
                tecnico.padding(.top, Estilo.espacioControl)
            }
            if let sha256Descarga {
                DesplegableBrida(TextosZona02a.t("zona02a.fichamodeloswift.019")) {
                    FilaSHA256Modelo(hash: sha256Descarga)
                        .padding(.top, Estilo.espacioControl)
                }
            }
            DesplegableBrida(TextosZona02a.t("ficha.modelo.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor("ID", modelo.id, anchoClave: 104)
                    FilaClaveValor(TextosZona02a.t("ficha.modelo.rendimiento"), fila.resumen.fuente, anchoClave: 104)
                    FilaClaveValor(TextosZona02a.t("ficha.modelo.lectura"), marca?.resumen() ?? TextosZona02a.t("ficha.modelo.sin-fecha"), anchoClave: 104)
                    Text(TextosZona02a.t("ficha.modelo.medidas-preferidas"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
    }

    private var tecnico: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            bloque(TextosZona02a.t("zona02a.fichamodeloswift.022")) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.023"), NombreModelo.motorPresentable(modelo.motor) ?? TextosZona02a.t("zona02a.fichamodeloswift.001"), anchoClave: 104,
                               ausente: modelo.motor == nil ? DatoAusente(
                                   causa: TextosZona02a.t("zona02a.fichamodeloswift.024"),
                                   accion: accionIr(TextosZona02a.t("zona02a.fichamodeloswift.025"), a: "motores")) : nil)
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.026"), modelo.motorElegido.flatMap { NombreModelo.motorPresentable($0) } ?? TextosZona02a.t("zona02a.fichamodeloswift.027"),
                               anchoClave: 104,
                               ausente: modelo.motorElegido == nil ? DatoAusente(
                                   causa: TextosZona02a.t("zona02a.fichamodeloswift.028"),
                                   accion: accionIr(TextosZona02a.t("zona02a.fichamodeloswift.029"), a: "motores")) : nil)
                // Al actualizar un motor, lo que ya estaba encendido sigue con la versión que tenía.
                if modelo.activo, let version = modelo.versionMotor, let motor = NombreModelo.motorPresentable(modelo.motorElegido ?? modelo.motor) {
                    Text(TextosZona02a.t("ficha.modelo.version-en-marcha", motor, version))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !modelo.motores.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.030"), modelo.motores.compactMap { NombreModelo.motorPresentable($0) }.joined(separator: ", "), anchoClave: 104)
                }
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.031"), modelo.contextoVisible ?? TextosZona02a.t("zona02a.fichamodeloswift.079"),
                               anchoClave: 104,
                               ausente: modelo.contextoVisible == nil ? DatoAusente(
                                   causa: TextosZona02a.t("zona02a.fichamodeloswift.032")) : nil)
                if !modelo.opcionesContexto.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.033"), modelo.opcionesContexto.map(FormatoNumeros.contexto)
                        .joined(separator: ", "), anchoClave: 104)
                }
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.002"), PresentacionInspector.razonamiento(modelo.razonamiento),
                               anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.034"), modelo.vision ? TextosZona02a.t("zona02a.fichamodeloswift.035") : TextosZona02a.t("zona02a.fichamodeloswift.036"), anchoClave: 104)
            }
            ReglaBrida()
            bloque(TextosZona02a.t("zona02a.fichamodeloswift.037")) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.003"), modelo.ramGib.map(FormatoNumeros.gib) ?? TextosZona02a.t("zona02a.fichamodeloswift.079"), anchoClave: 104,
                               ausente: modelo.ramGib == nil ? DatoAusente(
                                   causa: TextosZona02a.t("zona02a.fichamodeloswift.038"),
                                   accion: accionIr(TextosZona02a.t("zona02a.fichamodeloswift.039"), a: "inicio")) : nil)
                if let reposo = modelo.memoriaEnReposo {
                    Text(reposo.alContestar()).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let prevista = fila.memoriaPrevistaGib, modelo.ramGib == nil {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.040"), FormatoNumeros.gib(prevista), anchoClave: 104)
                }
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.041"), modelo.usuarios.isEmpty ? TextosZona02a.t("zona02a.fichamodeloswift.042") : modelo.usuarios.joined(separator: ", "),
                               anchoClave: 104)
            }
            PanelCapacidad(modo: .modelo(modelo.id), memoriaPrevistaGib: fila.memoriaPrevistaGib) { contexto in
                contextoCapacidadPendiente = contexto
            }
        }
    }

    // MARK: Mapa

    /// Lo que cambia el mapa. La memoria o si está trabajando varían a cada lectura y no lo cambian.
    private var cambiosDelMapa: [String?] {
        [modelo.id, modelo.motor, modelo.motorElegido, modelo.motores.joined(separator: ","), "\(modelo.activo)",
         modelo.usuarios.joined(separator: ","), actualizaciones.modelo(id: modelo.id)?.estado,
         "\(flujo?.motoresInstalados ?? 0)"]
    }

    /// Solo el que se ve: en la ventana de fichas, el compartido; en el inspector, el propio.
    private func refrescarMapa() async {
        if fichaUniversalActiva, let estadoGrafo, let id = origenFichaUniversal?.idGrafo {
            await estadoGrafo.refrescar(id)
        } else {
            await grafoPropio?.refrescar(idHechos)
        }
    }

    private var accionesMapa: AccionesMapa {
        var acciones = AccionesMapa()
        acciones.ocupado = flujo?.fase != .inactivo || gestion?.ocupado == true
            || actualizaciones.fasePreparacion == .preparando || mejora?.ocupado == true
        acciones.avisos = avisosDelMapa
        acciones.cambiarMejora = { clase, activar in Task { await mejora?.cambiar(clase, activar: activar) } }
        acciones.usarMotor = { motor in Task { await flujo?.preparar(.motor(motor)) } }
        acciones.instalarMotor = { flujo?.motorPorPreparar = $0 }
        acciones.memoria = { mostrandoMemoria = true }
        acciones.actualizar = { Task { await prepararActualizacion() } }
        acciones.comprobar = { Task { await comprobarActualizaciones() } }
        acciones.medir = medir
        if let secciones, TrabajarConModelo.disponible, almacen.modelosConversacion.contains(modelo.idBackend) {
            acciones.trabajar = {
                TrabajarConModelo.abrir(modelo.idBackend, terminal: preferencias?.terminal ?? .brida, estado: secciones, cliente: almacen.cliente)
            }
        }
        return acciones
    }

    private var principal: AccionPrincipalModelo? {
        AccionPrincipalModelo(fila, sinMedir: gestion?.sinMedir(de: fila.id), secciones: secciones, explorador: explorador,
                              descargas: descargas, app: almacen)
    }

    /// Cómo va lo último que se pidió: el cambio de motor o de carga, la actualización, la comprobación y abrirlo.
    private var avisosDelMapa: [AvisoMapa] {
        var avisos: [AvisoMapa] = []
        if let flujo {
            let asunto: AvisoMapa.Asunto = if case let .motor(motor) = flujo.operacion { .motor(motor) } else { .modelo }
            if flujo.fase != .inactivo {
                avisos.append(AvisoMapa(asunto: asunto, contenido: .fase(flujo.textoFase)))
            } else if let resultado = flujo.resultado {
                avisos.append(AvisoMapa(asunto: asunto, contenido: .resultado(resultado)))
            }
        }
        if let aviso = mejora?.aviso { avisos.append(aviso) }
        switch (actualizaciones.fasePreparacion, actualizaciones.ultimaEjecucion?.error) {
        case (.preparando, _):
            avisos.append(AvisoMapa(asunto: .actualizar, contenido: .fase(TextosZona02a.t("zona02a.fichamodeloswift.014"))))
        case let (.fallo(motivo), _), let (_, .fallo(_, motivo)):
            avisos.append(AvisoMapa(asunto: .actualizar, contenido: .fallo(motivo)))
        case (_, .ninguno):
            avisos.append(AvisoMapa(asunto: .actualizar, contenido: .nota(TextosZona02a.t("ficha.modelo.trabajo-aceptado"))))
        case (_, nil): break
        }
        switch actualizaciones.comprobacion {
        case .comprobando:
            avisos.append(AvisoMapa(asunto: .comprobar, contenido: .fase(TextosZona02a.t("ficha.mapa.comprobando"))))
        case let .nota(texto): avisos.append(AvisoMapa(asunto: .comprobar, contenido: .nota(texto)))
        case let .fallo(motivo): avisos.append(AvisoMapa(asunto: .comprobar, contenido: .fallo(motivo)))
        case .inactivo: break
        }
        let apertura = FlujoChatearModelo.compartido
        if apertura.pertenece(FlujoChatearModelo.instalado(fila)), case let .fallido(motivo) = apertura.fase,
           !avisos.contains(where: { $0.asunto == .modelo }) {
            avisos.append(AvisoMapa(asunto: .modelo, contenido: .fallo(motivo)))
        }
        return avisos
    }

    /// Mira ahora si le falta algo y relee el mapa, también si el estado no ha cambiado: puede haberse renovado la fecha.
    private func comprobarActualizaciones() async {
        await actualizaciones.comprobar(modeloId: modelo.id)
        await refrescarMapa()
        // Lo que no salió bien se anuncia en su fila; el resultado bueno solo cambia la frase del modelo.
        let relaciones = fichaUniversalActiva ? origenFichaUniversal?.idGrafo.flatMap { estadoGrafo?.relacionesGrafo[$0] }
            : grafoPropio?.relacionesGrafo[idHechos]
        if actualizaciones.comprobacion == .inactivo, let resumen = PresentacionMapaModelo.resumen(relaciones ?? []) {
            AccessibilityNotification.Announcement(resumen.texto).post()
        }
    }

    // MARK: Cabecera

    /// Modalidad declarada por el backend y datos reales del inventario para las
    /// modalidades que no tienen benchmark de lenguaje (imagen, vídeo, voz, música, 3D).
    private var inventario: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // Lo medido y lo previsto son dos cifras: cada una con su nombre y solo la primera con su hora.
            ForEach(MemoriaDeFicha.filas(fila, capacidad: almacen.capacidad.valor?.modelos.first { $0.id == modelo.id },
                                         medida: almacen.enMarcha?.capturado)) { dato in
                FilaClaveValor(dato.titulo, dato.valor, anchoClave: 104, ausente: dato.nota.map { DatoAusente(causa: $0) })
            }
            if let desde = modelo.cargadoDesdeVisible {
                Text(desde).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if let publicado = fila.rendimientoPublicado {
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.006"), publicado.texto, anchoClave: 104)
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.007"), publicado.detalle, anchoClave: 104)
            }
        }
    }

    private var cabecera: some View {
        let visible = AlmacenAliasModelos.compartido.aplicar(NombreModelo.visible(modelo.nombre), a: modelo.idBackend)
        return CabeceraFicha(id: modelo.id, nombre: visible.nombre, completo: NombreModelo.visible(modelo.nombre).completo) {
            ChipEstadoModelo(fila: fila)
            if !fila.modalidades.isEmpty {
                ConteoBrida(PresentacionModalidad.titulo(claves: fila.modalidades, vision: modelo.vision))
            }
        } resumen: {
            if ReduccionMovimientoBrida.forzadaPorCaptura {
                // Anotación solo de captura: sin ella, la captura con movimiento reducido
                // no se distingue de la normal.
                Text(TextosZona02a.t("ficha.modelo.movimiento-reducido"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } acciones: {
            let acciones = accionesMapa
            if let principal {
                Button(principal.titulo, action: principal.ejecutar)
                    .buttonStyle(.bridaPrimario)
                    .disabled(acciones.ocupado)
                    .accessibilityLabel(principal.etiqueta)
            }
            Button(TextosZona02a.t("zona02a.fichamodeloswift.004")) {
                comparador.añadir(ComparadorDatos.desdeFila(
                    fila, ramTotalGib: almacen.inicio.valor?.ramTotalGib,
                    guardia: almacen.asistente.guardia))
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02a.t("ficha.modelo.anadir-comparador", modelo.nombreVisible))
            if !fichaUniversalActiva {
                BotonAbrirEnVentana(id: IdFichaModelo(origen: .inventario, id: modelo.id, titulo: modelo.nombreVisible))
            }
        }
    }

    // MARK: Rendimiento

    /// Las medidas que tienen sentido para este modelo: las de sus usos.
    static func pestanasRendimiento(_ modalidades: [String]) -> [PestanaBenchmark] {
        let propias = Set(modalidades.compactMap { PestanaBenchmark.para(clave: $0) })
        return propias.isEmpty ? [.texto] : PestanaBenchmark.allCases.filter(propias.contains)
    }

    private var rendimiento: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("zona02a.fichamodeloswift.086"))
            let pestanas = Self.pestanasRendimiento(fila.modalidades)
            let elegida = pestanas.contains(pestanaRendimiento) ? pestanaRendimiento : pestanas[0]
            if pestanas.count > 1 {
                ScrollView(.horizontal) {
                    SelectorBrida(opciones: pestanas.map { ($0, $0.titulo) },
                                  seleccion: Binding { elegida } set: { pestanaRendimiento = $0 },
                                  etiquetaAccesible: TextosZona02a.t("zona02a.fichamodeloswift.046", modelo.nombreVisible))
                        .fixedSize()
                }
                .barrasBrida()
            }
            if let modalidad = elegida.modalidadMultimedia {
                PanelBenchmarksMultimedia(modalidad: modalidad, modeloFijado: modelo.id)
            } else {
                rendimientoTexto
            }
        }
    }

    /// Pie de la ficha: benchmark publicado con su motor presentado (nunca el id crudo).
    static func textoBenchmarkPublicado(motor: String, fecha: String) -> String {
        TextosZona02a.t("zona02a.fichamodeloswift.047", String(describing: (PresentacionEvento.motorPresentado(motor) ?? motor)), String(describing: (fecha)))
    }

    /// Pie de una medición: motor presentado y fecha.
    static func textoMedicion(motor: String, fecha: String) -> String {
        TextosZona02a.t("zona02a.fichamodeloswift.008", String(describing: (PresentacionEvento.motorPresentado(motor) ?? motor)), String(describing: (fecha)))
    }

    private var rendimientoTexto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let publicado = fila.resumen.publicado {
                Text(publicado.texto)
                    .font(Estilo.tituloVista).foregroundStyle(Estilo.texto).monospacedDigit()
                    .tooltipBrida(Self.textoBenchmarkPublicado(motor: publicado.motor, fecha: publicado.fechaTexto))
                if fila.resumen.lecturaMedidas == .falloConSnapshotPrevio {
                    Text(LecturaMedidas.textoDesactualizadas)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let uso = fila.resumen.usoReal {
                let presentacion = PresentacionRendimiento.de(fila.resumen)
                Text(uso.texto)
                    .font(Estilo.tituloVista).foregroundStyle(Estilo.texto).monospacedDigit()
                Text(presentacion.procedencia ?? presentacion.calificativo ?? "")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let prueba = fila.resumen.orientativo {
                Text(fila.resumen.lecturaMedidas == .falloSinSnapshot
                     ? LecturaMedidas.textoSinMedidas : TextosZona02a.t("ficha.modelo.sin-benchmark"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.textoSecundario)
                Text(TextosZona02a.t("ficha.modelo.prueba-corta", prueba.texto, PresentacionEvento.motorPresentado(prueba.motor) ?? prueba.motor, prueba.fechaTexto))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if fila.resumen.lecturaMedidas == .falloSinSnapshot {
                Text(LecturaMedidas.textoSinMedidas)
                    .font(Estilo.encabezado).foregroundStyle(Estilo.estadoError)
            } else {
                Text(PresentacionTarjetaModelo.sinVelocidad(fila, clave: fila.modalidades.first))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if comparativa.count > 1 { porMotor }
            bloqueos
        }
    }

    private var porMotor: some View {
        let maximo = max(1, comparativa.first?.tokS ?? 1)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(comparativa, id: \.motor) { medida in
                let mejor = Rendimiento.esMasRapido(medida, en: comparativa)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(PresentacionEvento.motorPresentado(medida.motor) ?? medida.motor).font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(medida.texto).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .monospacedDigit().lineLimit(1)
                    }
                    BarraCapacidad(fraccion: medida.tokS / maximo,
                                   tinte: mejor ? Estilo.estadoActivo : Estilo.iconoTerciario, altura: 4)
                }
                .tooltipBrida(medida.detalle)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02a.t("zona02a.fichamodeloswift.009", String(describing: (PresentacionEvento.motorPresentado(medida.motor) ?? medida.motor)), String(describing: (medida.detalle))))
            }
        }
        .padding(.top, Estilo.espacioControl)
    }

    // MARK: Actualización

    /// Panel de actualización: solo lectura + preparación con huella. Ninguna
    /// acción destructiva ni descarga ocurre sin confirmación del backend.
    @ViewBuilder
    private var actualizacion: some View {
        switch actualizaciones.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02a.t("zona02a.fichamodeloswift.048"), forma: .lineas)
        case .fallo(let motivo):
            if ArgumentosCaptura.sinConsultaActualizacion() {
                // Captura sin consulta: nota neutra, sin error ni acción.
                notaActualizacionNeutra
            } else {
                EstadoSinDatos(titulo: TextosZona02a.t("zona02a.fichamodeloswift.049"), causa: motivo, esError: true) {
                    Task { await actualizaciones.cargar() }
                }
            }
        case .vacio where ArgumentosCaptura.sinConsultaActualizacion():
            notaActualizacionNeutra
        case .vacio:
            sinActualizacion(TextosZona02a.t("zona02a.fichamodeloswift.050"))
        case .listo:
            if let ma = actualizaciones.modelo(id: modelo.id) {
                fuenteActualizacion(ma)
            } else if esRecursoDeComfyUI {
                actualizacionDeRecurso
            } else if ArgumentosCaptura.sinConsultaActualizacion() {
                notaActualizacionNeutra
            } else {
                sinActualizacion(TextosZona02a.t("zona02a.fichamodeloswift.052"))
            }
        }
    }

    /// Nada que actualizar no es un fallo: una frase, y volver a mirar por si acaso.
    private func sinActualizacion(_ texto: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("ficha.modelo.actualizacion"))
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02a.t("zona02a.fichamodeloswift.051")) { Task { await actualizaciones.cargar() } }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    /// Etiqueta neutra para capturas sin consulta de actualizaciones: sin error ni acciones.
    private var notaActualizacionNeutra: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            RotuloDeBloque(TextosZona02a.t("ficha.modelo.actualizacion"))
            Text(TextosZona02a.t("ficha.modelo.sin-consulta"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Acción de navegación para un dato ausente.
    private func accionIr(_ titulo: String, a id: String) -> (titulo: String, ejecutar: () -> Void)? {
        guard let seccion = Seccion.todasPorId[id] else { return nil }
        return (titulo, { secciones?.seleccionar(seccion) })
    }

    /// «Al día», o un estado no accionable (sin origen, retirado, cuenta…).
    @ViewBuilder
    private func panelAlDia(_ ma: ModeloActualizacion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("ficha.modelo.actualizacion"))
            Text(textoEstadoActualizacion(ma))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
            if let comprobado = ma.comprobado {
                Text(PresentacionFechas.comprobado(comprobado))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// El estado no accionable lleva el motivo del backend cuando lo hay:
    /// nunca se inventan razones ni se presenta como «al día».
    private func textoEstadoActualizacion(_ ma: ModeloActualizacion) -> String {
        if ma.estado == "al_dia" { return TextosZona02a.t("zona02a.fichamodeloswift.053") }
        if let motivo = ma.motivo, !motivo.isEmpty { return motivo }
        switch ma.estado {
        case "sin_origen": return TextosZona02a.t("zona02a.fichamodeloswift.054")
        case "retirado": return TextosZona02a.t("zona02a.fichamodeloswift.055")
        case "requiere_cuenta": return TextosZona02a.t("zona02a.fichamodeloswift.056")
        case "error": return TextosZona02a.t("zona02a.fichamodeloswift.057")
        default: return TextosZona02a.t("zona02a.fichamodeloswift.058", String(describing: (ma.estado)))
        }
    }

    /// Panel con actualización disponible: revisión instalada → disponible,
    /// archivos cambiados y «Preparar actualización» con huella.
    @ViewBuilder
    private func panelDisponible(_ ma: ModeloActualizacion, disponible: DisponibleActualizacion) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.desactualizado)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .accessibilityHidden(true)
                EtiquetaBrida(TextosZona02a.t("zona02a.fichamodeloswift.010"))
                Spacer(minLength: 0)
            }
            FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.011"), revisionInstalada(ma), anchoClave: 104)
            FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.012"), revisionDisponible(ma, disponible), anchoClave: 104)
            if let cambiaPesos = disponible.cambiaPesos, cambiaPesos {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    IconoPixel(.aviso)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityHidden(true)
                    Text(TextosZona02a.t("ficha.modelo.pesos-nuevos"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if ma.origen == "civitai", let nombre = disponible.nombre {
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.013"), nombre, anchoClave: 104)
            }
            if let archivos = disponible.archivosCambiados, !archivos.isEmpty {
                EtiquetaBrida(TextosZona02a.t("ficha.modelo.archivos-cambiados", String(archivos.count)))
                ForEach(archivos.prefix(20), id: \.self) { archivo in
                    Text(TextosZona02a.t("ficha.modelo.archivo-lista", archivo))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            NotasActualizacionVista(disponible: disponible, origen: ma.origen)
            if ma.aplicable == false {
                actualizacionNoAplicable(ma)
            } else {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("ficha.modelo.preparar-actualizacion")) {
                        Task { await prepararActualizacion() }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(actualizaciones.fasePreparacion == .preparando)
                    .tooltipBrida(TextosZona02a.t("zona02a.fichamodeloswift.059"))
                    if case .preparando = actualizaciones.fasePreparacion {
                        Text(TextosZona02a.t("zona02a.fichamodeloswift.014"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                if case .fallo(let motivo) = actualizaciones.fasePreparacion {
                    Text(motivo)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let resultado = actualizaciones.ultimaEjecucion {
                    resultadoEjecucion(resultado)
                }
            }
        }
        .padding(.top, Estilo.espacioMicro)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("ficha.modelo.actualizacion.disponible", modelo.nombreVisible))
    }

    @ViewBuilder
    private func resultadoEjecucion(_ resultado: RespuestaActualizarModelo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                IconoPixel(iconoEjecucion(resultado))
                    .foregroundStyle(colorEjecucion(resultado))
                    .accessibilityHidden(true)
                Text(tituloEjecucion(resultado)).font(Estilo.mono(13))
                    .foregroundStyle(colorEjecucion(resultado))
            }
            if case .fallo(_, let mensaje) = resultado.error {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(TextosZona02a.t("ficha.modelo.trabajo-aceptado"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, Estilo.espacioControl)
        .accessibilityElement(children: .combine)
    }

    private func iconoEjecucion(_ resultado: RespuestaActualizarModelo) -> IconoBrida {
        switch resultado.error {
        case .ninguno: return .aplicado
        case .fallo: return .error
        }
    }

    private func tituloEjecucion(_ resultado: RespuestaActualizarModelo) -> String {
        switch resultado.error {
        case .ninguno: return TextosZona02a.t("zona02a.fichamodeloswift.060")
        case .fallo: return TextosZona02a.t("zona02a.fichamodeloswift.081")
        }
    }

    private func colorEjecucion(_ resultado: RespuestaActualizarModelo) -> Color {
        switch resultado.error {
        case .ninguno: return Estilo.estadoActivo
        case .fallo: return Estilo.estadoError
        }
    }

    @ViewBuilder
    private func fuenteActualizacion(_ ma: ModeloActualizacion) -> some View {
        if ma.estado == "actualizacion", let disponible = ma.disponible {
            panelDisponible(ma, disponible: disponible)
        } else {
            panelAlDia(ma)
        }
    }

    /// Un recurso de imagen/ComfyUI es un archivo suelto: Brida no lo sustituye en el sitio.
    private var esRecursoDeComfyUI: Bool { modelo.motor == "comfyui" }

    /// La ficha lo dice aunque la última comprobación de actualizaciones sea anterior a los
    /// recursos de imagen: causa y ruta, sin un botón que el backend rechazaría.
    private var actualizacionDeRecurso: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("ficha.modelo.actualizacion"))
            Text(TextosZona02a.t("ficha.modelo.recursos-comfyui"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
            if let explorador = Seccion.todasPorId["hf"] {
                Button(TextosZona02a.t("ficha.modelo.abrir-explorador")) { secciones?.seleccionar(explorador) }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Hay revisión nueva, pero `actualizar-modelo` no la aplica en el sitio: se conserva el
    /// aviso y la ruta.
    @ViewBuilder
    private func actualizacionNoAplicable(_ ma: ModeloActualizacion) -> some View {
        Text(ma.motivoAplicacion ?? TextosZona02a.t("zona02a.fichamodeloswift.061"))
            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
        if let explorador = Seccion.todasPorId["hf"] {
            Button(TextosZona02a.t("ficha.modelo.abrir-explorador")) { secciones?.seleccionar(explorador) }
                .buttonStyle(.bridaSecundario)
        }
    }

    // MARK: Acciones

    /// Prepara el plan (sin ejecutar nada); abre la hoja de confirmación solo
    /// si el backend devuelve un plan con huella.
    private func prepararActualizacion() async {
        await actualizaciones.preparar(modeloId: modelo.id)
        guard case .listo = actualizaciones.fasePreparacion,
              let preparacion = actualizaciones.preparacion else { return }
        planPendiente = PlanPreparado(modeloId: modelo.id, modeloNombre: modelo.nombreVisible,
                                      respuesta: preparacion)
    }

    /// Ejecuta la actualización con la huella del backend. Solo la dispara la persona.
    private func confirmar(_ solicitud: PlanPreparado, confirmacion: ConfirmacionHumana) async {
        guard let huella = solicitud.respuesta.confirmacion?.huella, !huella.isEmpty else { return }
        await actualizaciones.ejecutar(modeloId: solicitud.modeloId, huella: huella, confirmacion: confirmacion)
        if actualizaciones.fasePreparacion == .inactivo {
            await actualizaciones.cargar()
            await refrescarMapa()
        }
    }

    // MARK: Revisiones

    private func revisionInstalada(_ ma: ModeloActualizacion) -> String {
        if ma.origen == "civitai", let versionId = ma.instalado?.versionId {
            return TextosZona02a.t("zona02a.fichamodeloswift.062", String(describing: (versionId)))
        }
        if let revision = ma.instalado?.revision {
            return TextosZona02a.t("zona02a.fichamodeloswift.063", String(describing: (String(revision.prefix(10)))))
        }
        return TextosZona02a.t("zona02a.fichamodeloswift.079")
    }

    private func revisionDisponible(_ ma: ModeloActualizacion, _ disponible: DisponibleActualizacion) -> String {
        if ma.origen == "civitai", let versionId = disponible.versionId {
            return TextosZona02a.t("zona02a.fichamodeloswift.082", String(describing: (versionId)))
        }
        if let revision = disponible.revision {
            return TextosZona02a.t("zona02a.fichamodeloswift.083", String(describing: (String(revision.prefix(10)))))
        }
        return TextosZona02a.t("zona02a.fichamodeloswift.079")
    }

    /// Un único aviso por modelo, con enlace al detalle si el motivo lo trae.
    @ViewBuilder
    private var bloqueos: some View {
        let bloqueados = (modelo.motoresBloqueados ?? [:]).sorted { $0.key < $1.key }
        if let primero = bloqueados.first {
            let nombres = bloqueados.map { PresentacionEvento.motorPresentado($0.key) ?? $0.key }
            let motores = nombres.formatted(.list(type: .and).locale(IdiomaApp.localeActiva))
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.bloqueado).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(bloqueados.count == 1
                     ? TextosZona02a.t("zona02a.fichamodeloswift.087", motores)
                     : TextosZona02a.t("zona02a.fichamodeloswift.088", motores))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .tooltipBrida(bloqueados.count == 1
                        ? TextosZona02a.t("zona02a.fichamodeloswift.064", motores)
                        : TextosZona02a.t("zona02a.fichamodeloswift.065", motores))
                    .accessibilityLabel(TextosZona02a.t("zona02a.fichamodeloswift.066",
                                                        zip(nombres, bloqueados).map { "\($0): \($1.value)" }.joined(separator: ", ")))
                if let url = EnlacesBrida.seguro(
                    EnlacesBrida.ultimaPalabra(primero.value),
                    hosts: ["github.com", "www.github.com", "huggingface.co", "civitai.com"]
                ) {
                    Link(TextosZona02a.t("zona02a.fichamodeloswift.093"), destination: url).font(Estilo.ayuda)
                }
            }
            .padding(.top, Estilo.espacioControl)
        }
    }

    // MARK: Uso real

    @ViewBuilder
    private var usoReal: some View {
        let metricas = Rendimiento.prompt(modeloId: modelo.id, medidas: almacen.medidas)
        ForEach(metricas) { metrica in
            ReglaBrida()
            bloque(titulo(metrica)) {
                if let n = metrica.peticiones {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.067"), FormatoNumeros.entero(n), anchoClave: 104)
                }
                if let ttft = metrica.ttftS {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.068"), TextosZona02a.t("zona02a.fichamodeloswift.089", String(describing: (FormatoNumeros.segundos(ttft)))), anchoClave: 104)
                }
                if let prefill = metrica.prefillP50S {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.069"), TextosZona02a.t("zona02a.fichamodeloswift.090", String(describing: (FormatoNumeros.segundos(prefill)))), anchoClave: 104)
                }
                if let decode = metrica.decodeTokS {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.015"), FormatoNumeros.tokS(decode), anchoClave: 104)
                }
                if let p50 = metrica.promptP50 {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.070"), TextosZona02a.t("zona02a.fichamodeloswift.091", String(describing: (FormatoNumeros.entero(p50)))), anchoClave: 104)
                }
                if let p90 = metrica.promptP90 {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.071"), TextosZona02a.t("zona02a.fichamodeloswift.092", String(describing: (FormatoNumeros.entero(p90)))), anchoClave: 104)
                }
                if let cache = metrica.fraccionConCache {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.072"), FormatoNumeros.porCiento(FormatoNumeros.decimal(cache * 100, fraccion: 0...0)), anchoClave: 104)
                }
                Text(Self.textoMedicion(motor: metrica.motor, fecha: metrica.fecha))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private func titulo(_ metrica: PromptMetrico) -> String {
        switch metrica.tipo {
        case "uso-real-derivado": return TextosZona02a.t("zona02a.fichamodeloswift.084")
        case "benchmark": return TextosZona02a.t("zona02a.fichamodeloswift.073")
        default: return TextosZona02a.t("zona02a.fichamodeloswift.074")
        }
    }

    private func bloque<Contenido: View>(_ titulo: String, @ViewBuilder _ contenido: () -> Contenido) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(titulo)
            contenido()
        }
    }
}

/// Fila visible y accesible con la huella del archivo descargado.
struct FilaSHA256Modelo: View {
    let hash: String

    var body: some View {
        FilaClaveValor("SHA-256", hash, anchoClave: 104)
            .accessibilityIdentifier("ficha-sha256")
    }
}

/// Contexto de una preparación pendiente: la hoja se abre con este objeto tras
/// `actualizaciones.preparar()` cuando el plan llega con huella verificable.
private struct PlanPreparado: Identifiable, Sendable {
    let id = "preparacion"
    let modeloId: String
    let modeloNombre: String
    let respuesta: RespuestaActualizarModelo
}

/// Hoja de confirmación de una actualización: plan exacto, archivos, bytes a
/// descargar, lo que se conserva y la huella del backend. Solo la persona
/// ejecuta; la hoja no lanza nada por sí misma.
private struct HojaConfirmacionActualizacion: View {
    @Environment(\.cerrarBrida) private var dismiss
    let solicitud: PlanPreparado
    let confirmar: (ConfirmacionHumana) async -> Void
    @State private var ejecutando = false

    private var plan: PlanActualizacion? { solicitud.respuesta.plan }
    private var conserva: ConservaActualizacion? { solicitud.respuesta.conserva }
    private var huella: String? { solicitud.respuesta.confirmacion?.huella }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02a.t("ficha.modelo.confirmar-actualizacion"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(solicitud.modeloNombre)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                Text(TextosZona02a.t("plan.ejecutara"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                detalle
            }
            .barrasBrida()
            .scrollEdgeEffectHidden(true, for: .all)
            if ejecutando {
                HStack(spacing: Estilo.espacioControl) {
                    BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 4)
                        .frame(width: 48)
                        .pulsoEsqueleto()
                    Text(TextosZona02a.t("ficha.modelo.actualizando"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cancelar"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(ejecutando)
                    .accessibilityLabel(TextosZona02a.t("ficha.modelo.cancelar-actualizacion"))
                Button(ejecutando ? TextosZona02a.t("ficha.modelo.actualizando") : TextosZona02a.t("ficha.modelo.confirmar-y-actualizar")) {
                    guard !ejecutando else { return }
                    ejecutando = true
                    Task {
                        guard let huella else {
                            dismiss()
                            return
                        }
                        await confirmar(.trasClicExplicito(
                            accion: AccionFirmableBrida.actualizarModeloEjecutar.rawValue, huella: huella
                        ))
                        dismiss()
                    }
                }
                .buttonStyle(.bridaPrimario)
                .keyboardShortcut(.defaultAction)
                .disabled(ejecutando)
                .accessibilityLabel(TextosZona02a.t("ficha.modelo.confirmar-y-actualizar.etiqueta", solicitud.modeloNombre))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 320, idealHeight: 520)
        // Sin etiqueta en el contenedor: se propagaba a los dos botones. La hoja
        // ya se anuncia por `MarcoCapa` («Actualizar «modelo»»).
    }

    @ViewBuilder
    private var detalle: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            if let plan = plan {
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.094"), revisionInstalada(plan), anchoClave: 120)
                FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.085"), revisionDisponible(plan), anchoClave: 120)
                if let cabeAhora = plan.cabeAhora {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.016"), PresentacionCatalogo.cabe(cabeAhora), anchoClave: 120)
                }
                if let motivo = plan.motivoMemoria, !motivo.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.095"), motivo, anchoClave: 120)
                }
            } else {
                Text(TextosZona02a.t("ficha.modelo.sin-plan"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            ReglaBrida()
            archivos
            ReglaBrida()
            conservacion
            if let efectos = solicitud.respuesta.efectos, !efectos.isEmpty {
                ReglaBrida()
                lineaEfectos(efectos)
            }
            ReglaBrida()
            lineaPropagacion
            DesplegableBrida(TextosZona02a.t("ficha.modelo.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    FilaClaveValor(TextosZona02a.t("ficha.modelo.huella"), huella ?? TextosZona02a.t("ficha.modelo.sin-huella"), anchoClave: 120)
                    Text(TextosZona02a.t("ficha.modelo.huella.explicacion"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: Estilo.espacioControl)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var archivos: some View {
        if let plan = plan, !plan.archivos.isEmpty {
            Text(TextosZona02a.t("ficha.modelo.archivos-resumen", String(plan.archivos.count), PresentacionCatalogo.tamano(plan.bytesADescargar)))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            ForEach(Array(plan.archivos.prefix(20).enumerated()), id: \.offset) { _, archivo in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(archivo.nombre ?? TextosZona02a.t("civitai.sin-nombre"))
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(PresentacionCatalogo.tamano(archivo.bytes))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if archivo.reutilizado == true {
                        Text(TextosZona02a.t("zona02a.fichamodeloswift.075"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }
            if plan.archivos.count > 20 {
                Text(TextosZona02a.t("ficha.modelo.mas", FormatoNumeros.plural(plan.archivos.count - 20, TextosZona02a.t("comun.archivo.uno"), TextosZona02a.t("comun.archivo.varios"))))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        } else {
            Text(TextosZona02a.t("ficha.modelo.sin-archivos"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    @ViewBuilder
    private var conservacion: some View {
        EtiquetaBrida(TextosZona02a.t("zona02a.fichamodeloswift.076"))
        if let conserva = conserva {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let contexto = conserva.contexto {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.096"), FormatoNumeros.contexto(contexto), anchoClave: 120)
                }
                if let motor = conserva.motorElegido {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.077"), motor, anchoClave: 120)
                }
                if !conserva.ajustes.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.fichamodeloswift.017"), conserva.ajustes.joined(separator: ", "), anchoClave: 120)
                }
                if conserva.contexto == nil && conserva.motorElegido == nil
                    && conserva.ajustes.isEmpty {
                    Text(TextosZona02a.t("ficha.modelo.sin-ajustes"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        } else {
            Text(TextosZona02a.t("ficha.modelo.sin-conservacion"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }

    @ViewBuilder
    private func lineaEfectos(_ efectos: [String]) -> some View {
        EtiquetaBrida(TextosZona02a.t("zona02a.fichamodeloswift.078"))
        ForEach(efectos, id: \.self) { efecto in
            Text(TextosZona02a.t("zona02a.fichamodeloswift.018", String(describing: (efecto))))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var lineaPropagacion: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            IconoPixel(.informacion)
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            Text(TextosZona02a.t("ficha.modelo.propagacion"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func revisionInstalada(_ plan: PlanActualizacion) -> String {
        if let revision = plan.de.revision {
            return TextosZona02a.t("zona02a.fichamodeloswift.083", String(describing: (String(revision.prefix(10)))))
        }
        if let versionId = plan.de.versionId {
            return TextosZona02a.t("zona02a.fichamodeloswift.082", String(describing: (versionId)))
        }
        return TextosZona02a.t("zona02a.fichamodeloswift.079")
    }

    private func revisionDisponible(_ plan: PlanActualizacion) -> String {
        if let revision = plan.a.revision {
            return TextosZona02a.t("zona02a.fichamodeloswift.083", String(describing: (String(revision.prefix(10)))))
        }
        if let versionId = plan.a.versionId {
            return TextosZona02a.t("zona02a.fichamodeloswift.082", String(describing: (versionId)))
        }
        return TextosZona02a.t("zona02a.fichamodeloswift.079")
    }
}

/// La memoria de un modelo tal como se lee en su ficha: la que usa ahora, si se ha medido, y la que puede llegar a usar.
struct MemoriaDeFicha: Identifiable, Equatable {
    let titulo: String
    let valor: String
    let nota: String?
    var id: String { titulo }

    @MainActor
    static func filas(_ fila: FilaModelo, capacidad: ModeloCapacidad?, medida: Date?, ahora: Date = Date()) -> [MemoriaDeFicha] {
        let nota = PresentacionTarjetaModelo.procedenciaMemoria(fila, capacidad: capacidad, medida: medida, ahora: ahora)
        let enUso = fila.modelo.ramGib.map {
            MemoriaDeFicha(titulo: TextosZona02a.t("ficha.modelo.memoria-en-uso"), valor: FormatoNumeros.gib($0), nota: nota)
        }
        let prevista = fila.memoriaPrevistaGib.map {
            MemoriaDeFicha(titulo: TextosZona02a.t("ficha.modelo.memoria-prevista"), valor: FormatoNumeros.gib($0), nota: enUso == nil ? nota : nil)
        }
        // En reposo, la previsión es la de su carga de ahora, no la de cargarlo otra vez.
        if let enUso, let reposo = fila.modelo.memoriaEnReposo {
            return [enUso, MemoriaDeFicha(titulo: TextosZona02a.t("ficha.modelo.memoria-prevista"), valor: FormatoNumeros.gib(reposo.alUsarGib), nota: nil)]
        }
        // Si ya usa todo lo que puede llegar a usar, decirlo dos veces no añade nada.
        return [enUso, prevista?.valor == enUso?.valor ? nil : prevista].compactMap(\.self)
    }
}
