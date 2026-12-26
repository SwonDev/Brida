//
//  VistaDescargas.swift — cola de `descargas`, planes de `planificar` y ejecución de `plan ejecutar`;
//  tabla, pausa, cancelación y ajustes
//
//  Un único scroll reúne planes, cola, ejecución y ajustes de transferencia.
//  La cola es una tabla con barra de filtros contraíble (estado, origen y
//  modalidad). El trabajo seleccionado se presenta en el inspector adaptable.
//  La cola se lee al entrar y con «Actualizar»; mientras haya filas activas se
//  relee en silencio, con una sola observación.
//

import GestorModelosCore
import SwiftUI

struct VistaDescargas: View {
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(AlmacenApp.self) private var almacenApp: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @State private var planAConfirmar: PlanEnCola?
    @State private var inspectorTrabajoAbierto = false
    @FocusState private var focoTrabajo: String?
    /// Orden visible de la cola y fila que forma la parada de Tab.
    @State private var filaActiva: String?
    @State private var idsFoco: [String] = []
    @State private var indiceFocoPorID: [String: Int] = [:]
    @State private var enfocadoCaptura = false
    /// Canal para dejar visible la fila enfocada. Lo posee la vista (no el entorno):
    /// el scroll que lo registra es un descendiente de esta vista y el entorno que
    /// él fija no llega hasta aquí.
    @State private var desplazadorFoco = DesplazadorFocoFilasBrida()
    /// La modalidad se toma de lo que `modelos-servicios` declara para el modelo
    /// de la fila.
    @State var servicios = AlmacenServicios()
    @State private var filtroModalidad: ModalidadBrida?
    @State private var filtroEstado: GrupoEstadoDescarga?
    @State private var filtroOrigen: OrigenDescarga?
    @State private var consulta = ""
    @State private var consultaFicha: String?
    @State private var modoVista: ModoVistaBrida = .lista
    @State private var descargaACancelar: Descarga?
    @State private var pedirCancelacion = false
    @State private var ajustes = AlmacenAjustesDescargas()
    @State private var anchoSeccion: CGFloat = 0
    /// Barra de filtros plegada, recordada entre sesiones (el estado persiste).
    @AppStorage("b4.descargas.filtros.plegada") private var barraPlegada = false

    private var trabajoSeleccionado: Descarga? {
        guard let id = descargas.jobSeleccionado else { return nil }
        return descargas.cola.first { $0.id == id }
    }

    private var planesFiltrados: [PlanEnCola] {
        guard consultaFicha == nil else { return [] }
        return descargas.planes.filter {
            ModalidadBrida.coincide(
                claves: ModalidadesDeclaradas.claves(plan: $0, servicios: servicios.servicios),
                con: filtroModalidad)
        }
    }

    private var colaFiltrada: [Descarga] {
        descargas.cola.filter(coincideConFiltros)
    }

    /// Trabajo vivo y trabajo terminado se leen aparte: los terminados no
    /// conservan progreso, velocidad ni restante.
    private var colaActiva: [Descarga] {
        colaFiltrada.filter { !esTerminada($0) }
    }

    private var colaTerminada: [Descarga] {
        PresentacionDescargas.sinFallosResueltos(colaFiltrada.filter(esTerminada), instalados: reposInstalados)
    }

    /// Repositorios con sus pesos en este Mac: un intento fallido de algo que ya está instalado no es un problema.
    private var reposInstalados: Set<String> {
        Set((almacenApp?.inventario.valor ?? []).filter(\.estaEntero).compactMap(\.repo))
    }

    private func esTerminada(_ descarga: Descarga) -> Bool {
        PresentacionDescargas.esCompletada(descarga.estado)
            || PresentacionDescargas.esFallo(descarga.estado)
            || PresentacionDescargas.esCancelada(descarga.estado)
    }

    private func coincideConFiltros(_ descarga: Descarga) -> Bool {
        if let consultaFicha, descarga.id != consultaFicha { return false }
        if let filtroEstado, !filtroEstado.incluye(descarga.estado) { return false }
        if let filtroOrigen, descarga.origen != filtroOrigen { return false }
        let claves = ModalidadesDeclaradas.claves(descarga: descarga, servicios: servicios.servicios)
        return ModalidadBrida.coincide(claves: claves, con: filtroModalidad)
    }

    private var totalEntradas: Int { descargas.planes.count + descargas.cola.count }

    private var recuentosModalidad: [ModalidadBrida: Int] {
        ModalidadBrida.recuentos(
            descargas.planes.map { ModalidadesDeclaradas.claves(plan: $0, servicios: servicios.servicios) }
                + descargas.cola.map { ModalidadesDeclaradas.claves(descarga: $0, servicios: servicios.servicios) }
        )
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        var activos: [FiltroActivoBrida] = []
        if let filtroEstado {
            activos.append(FiltroActivoBrida(id: "estado", titulo: filtroEstado.titulo) { self.filtroEstado = nil })
        }
        if let filtroOrigen {
            activos.append(FiltroActivoBrida(id: "origen", titulo: filtroOrigen.titulo) { self.filtroOrigen = nil })
        }
        if let filtroModalidad {
            activos.append(FiltroActivoBrida(id: "modalidad", titulo: filtroModalidad.titulo) { self.filtroModalidad = nil })
        }
        if let consultaFicha {
            let titulo = descargas.cola.first(where: { $0.id == consultaFicha })
                .map(ResolucionRelacionesFicha.tituloFichaDescarga) ?? TextosZona02c.t("descargas.descarga")
            activos.append(FiltroActivoBrida(id: "ficha", titulo: TextosZona02c.t("descargas.ficha-filtro", titulo)) {
                self.consultaFicha = nil
            })
        }
        return activos
    }

    var body: some View {
        contenidoPrincipal
            .environment(\.desplazadorFocoFilas, desplazadorFoco)
            .escapeBrida { cancelarLoQueSeVe() }
    }

    /// Escape cierra el detalle abierto y, si no hay ninguno, pregunta si se cancela la descarga que tiene el foco. Sin una
    /// elegida no hace nada: cancelar no se ofrece por pulsar la tecla sin querer.
    private func cancelarLoQueSeVe() -> Bool {
        if inspectorTrabajoAbierto || descargas.jobSeleccionado != nil {
            cerrarInspectorYRestaurarFoco()
            return true
        }
        guard let elegida = descargas.cola.first(where: { $0.id == focoTrabajo }), puedeCancelarse(elegida) else { return false }
        descargaACancelar = elegida
        pedirCancelacion = true
        return true
    }

    private func puedeCancelarse(_ descarga: Descarga) -> Bool {
        !PresentacionDescargas.esCompletada(descarga.estado)
            && !PresentacionDescargas.esFallo(descarga.estado)
            && !PresentacionDescargas.esCancelada(descarga.estado)
            && descarga.estado != "pausada"
    }

    @ViewBuilder
    private var contenidoPrincipal: some View {
        ContenedorSeccion {
            PorPiezas(espacio: Estilo.espacioSeccion) {
                BarraFiltrosBrida(
                    consulta: $consulta, indicacion: TextosZona02c.t("descargas.filtrar"), seccion: TextosZona02c.t("descargas.seccion"),
                    activos: filtrosActivos, vista: $modoVista,
                    // un solo recuento, en el
                    // encabezado de cada bloque; la barra no repite el total.
                    plegada: $barraPlegada,
                    mostrarBusqueda: false, mostrarVista: false,
                    adaptativa: false,
                    limpiar: accionLimpiar
                ) {
                    EmptyView()
                } filtros: {
                    filtrosDescargas
                }
                if let error = descargas.errorAccion { avisoError(ErrorLegible.legible(error)) }
                planesPendientes
                cola
                // Lo secundario empieza plegado: la cola es la tarea de la pantalla.
                DesplegableBrida(TextosZona02c.t("descargas.ajustes-desplegable")) {
                    VistaAjustesDescargas(almacen: ajustes)
                        .padding(.top, Estilo.espacioControl)
                }
                if descargas.ejecucion != nil {
                    DesplegableBrida(TextosZona02c.t("descargas.ejecucion-desplegable")) {
                        PanelEjecucion()
                            .padding(.top, Estilo.espacioControl)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchoSeccion = $0 }
        }
        .inspectorAdaptativo(abierto: Binding(
            get: {
                InspectorAdaptativo<EmptyView>.debeMostrar(
                    abierto: inspectorTrabajoAbierto,
                    seleccionado: trabajoSeleccionado?.id)
            },
            set: { $0 ? abrirInspector() : cerrarInspectorYRestaurarFoco() }
        ), alCerrar: { cerrarInspectorYRestaurarFoco() }) {
            if let descarga = trabajoSeleccionado {
                InspectorDetalleTrabajo(descarga: descarga, quitar: accionQuitar(descarga), cerrar: cerrarInspectorYRestaurarFoco)
            }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02d.t("descargas.subtitulo"),
            lectura: CongelarCaptura.activo ? nil : (descargas.hayTrabajosActivos ? TextosZona02c.t("descargas.en-curso-aviso") : nil),
            demostracion: descargas.conSemilla
        )
        .task {
            await LecturaAlEntrar.descargas(descargas)
            if let almacenApp { await LecturaAlEntrar.servicios(servicios, almacenApp) }
        }
        .onChange(of: secciones?.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "descargas" else { return }
            consultaFicha = pedido.consulta
            secciones?.consumirControl(pedido.id)
        }
        .onChange(of: descargas.cola.map(\.id), initial: true) { _, _ in
            validarSeleccion()
            sincronizarFocoFilas()
            if ArgumentosCaptura.enfocarPrimeraFila(), focoTrabajo == nil {
                focoTrabajo = colaActiva.first?.id
            }
        }
        .onChange(of: descargas.faseCola) { _, _ in validarSeleccion(); sincronizarFocoFilas() }
        .onChange(of: filtroEstado) { _, _ in sincronizarFocoFilas() }
        .onChange(of: filtroOrigen) { _, _ in sincronizarFocoFilas() }
        .onChange(of: filtroModalidad) { _, _ in sincronizarFocoFilas() }
        .onChange(of: consultaFicha) { _, _ in sincronizarFocoFilas() }
        .onAppear { sincronizarFocoFilas() }
        // Al aparecer (o volver a la sección) con la ventana ya activa se reactiva la observación sin esperar un
        // cambio de fase. Fuera de la sección ni el refoco de la ventana reanuda el sondeo.
        .presencia(en: descargas.presencia, alAparecer: { descargas.alMostrarVista(escenaActiva: descargas.presencia.activa) },
                   alCambiarActiva: { descargas.alCambiarEscena($0) },
                   alIrse: { descargas.alOcultarVista() })
        .hojaBrida(item: $planAConfirmar, titulo: TextosZona02c.t("descargas.confirmar-plan")) { plan in
            ConfirmacionPlanVista(plan: plan)
        }
        .dialogoBrida(TextosZona02c.t("descargas.cancelar-pregunta"), isPresented: $pedirCancelacion,
                      mensaje: mensajeCancelacion,
                      confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("descargas.cancelar-confirmar"), destructiva: true) {
                          guard let descarga = descargaACancelar else { return }
                          Task { await descargas.cancelarEnCola(descarga) }
                      },
                      cancelar: TextosZona02c.t("descargas.seguir-descargando"))
    }

    // MARK: Filtros

    private var filtrosDescargas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBrida(TextosZona02c.t("descargas.filtro-estado"))
                    .padding(.bottom, Estilo.espacioMicro)
                FiltroOpcionBrida(titulo: TextosZona02c.t("descargas.filtro-todos"), recuento: descargas.cola.count,
                                  elegida: filtroEstado == nil) { filtroEstado = nil }
                ForEach(GrupoEstadoDescarga.allCases) { grupo in
                    let recuento = descargas.cola.filter { grupo.incluye($0.estado) }.count
                    if recuento > 0 || filtroEstado == grupo {
                        FiltroOpcionBrida(titulo: grupo.titulo, recuento: recuento,
                                          elegida: filtroEstado == grupo) { filtroEstado = grupo }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBrida(TextosZona02c.t("descargas.filtro-origen"))
                    .padding(.bottom, Estilo.espacioMicro)
                FiltroOpcionBrida(titulo: TextosZona02c.t("descargas.filtro-todos"), recuento: descargas.cola.count,
                                  elegida: filtroOrigen == nil) { filtroOrigen = nil }
                ForEach(OrigenDescarga.allCases, id: \.self) { origen in
                    let recuento = descargas.cola.filter { $0.origen == origen }.count
                    if recuento > 0 || filtroOrigen == origen {
                        FiltroOpcionBrida(titulo: origen.titulo, recuento: recuento,
                                          elegida: filtroOrigen == origen) { filtroOrigen = origen }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBrida(TextosZona02c.t("descargas.filtro-modalidad"))
                    .padding(.bottom, Estilo.espacioMicro)
                FiltroOpcionBrida(titulo: TextosZona02c.t("b21.filtro-todas"), recuento: totalEntradas,
                                  elegida: filtroModalidad == nil) { filtroModalidad = nil }
                ForEach(ModalidadBrida.allCases) { modalidad in
                    let recuento = recuentosModalidad[modalidad] ?? 0
                    if recuento > 0 || filtroModalidad == modalidad {
                        FiltroOpcionBrida(titulo: modalidad.titulo, recuento: recuento,
                                          elegida: filtroModalidad == modalidad) { filtroModalidad = modalidad }
                    }
                }
            }
        }
    }

    private var mensajeCancelacion: String {
        guard let descarga = descargaACancelar else { return "" }
        return TextosZona02c.t("descargas.mensaje-cancelacion", PresentacionDescargas.titulo(descarga))
    }

    /// «Limpiar filtros» solo existe mientras hay alguno activo.
    private var accionLimpiar: (() -> Void)? {
        if filtrosActivos.isEmpty { return nil }
        return limpiarFiltros
    }

    private func limpiarFiltros() {
        filtroEstado = nil
        filtroOrigen = nil
        filtroModalidad = nil
        consultaFicha = nil
    }

    // MARK: Secciones

    @ViewBuilder
    private var planesPendientes: some View {
        if !planesFiltrados.isEmpty {
            SeccionDescargas(
                titulo: TextosZona02c.t("descargas.planes-titulo"),
                detalle: FormatoNumeros.plural(planesFiltrados.count, TextosZona02c.t("descargas.plan-uno"), TextosZona02c.t("descargas.plan-otros"))
            ) {
                ListaBrida(planesFiltrados) { plan in
                    FilaPlan(plan: plan) {
                        planAConfirmar = plan
                    } enReanudar: {
                        Task { await descargas.reanudar(plan.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var cola: some View {
        PorPiezas(espacio: Estilo.espacioSeccion) {
            if let aviso = descargas.avisoTransferencia {
                avisoTransferencia(aviso)
            }
            if let aviso = descargas.avisoRelectura {
                Text(aviso)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("avisoRelecturaCola")
            }
            switch descargas.faseCola {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("descargas.cargando-cola"), forma: .descargas,
                               columnas: { _ in ColumnasEsqueleto.desde(columnasTerminadas) })
            case let .error(mensaje):
                EstadoSinDatos(
                    titulo: TextosZona02c.t("cola.error-lectura"),
                    causa: mensaje,
                    esError: true,
                    accion: ContratoUX.reintentar,
                    refrescar: { Task { await descargas.cargarCola() } })
            case .vacio:
                // Sin enlace a otra sección: su entrada ya está en la barra lateral.
                EstadoSinDatos(
                    titulo: TextosZona02c.t("descargas.vacio-titulo"),
                    causa: TextosZona02c.t("descargas.vacio-causa"),
                    esError: false,
                    icono: .descargas)
            case .listo:
                if colaFiltrada.isEmpty {
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("descargas.sin-coincidencias"),
                        causa: TextosZona02c.t("descargas.sin-coincidencias-causa"),
                        esError: false,
                        accion: TextosZona02c.t("descargas.quitar-filtros"),
                        refrescar: limpiarFiltros)
                } else {
                    seccionActivas
                    if !colaTerminada.isEmpty {
                        seccionTerminadas
                    }
                }
            }
        }
    }

    private var seccionActivas: some View {
        SeccionDescargas(
            titulo: TextosZona02c.t("cola.en-curso"),
            detalle: colaActiva.isEmpty ? nil : FormatoNumeros.plural(colaActiva.count, TextosZona02c.t("descargas.descarga-uno"), TextosZona02c.t("descargas.descarga-otros"))
        ) {
            if colaActiva.isEmpty {
                lineaVacia(TextosZona02c.t("descargas.sin-activas"))
            } else {
                tablaCola
            }
        }
    }

    private var seccionTerminadas: some View {
        SeccionDescargas(
            titulo: TextosZona02c.t("descargas.terminadas"),
            detalle: PresentacionDescargas.recuentoTerminadas(colaTerminada)
        ) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                tablaTerminadas
                Button(TextosZona02c.t("descargas.quitar-todas")) { quitar(colaTerminada) }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02c.t("descargas.quitar-ayuda"))
                if let resumen = resumenIntegridad {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.aplicado)
                            .foregroundStyle(Estilo.estadoActivo)
                            .accessibilityHidden(true)
                        Text(resumen)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoActivo)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(resumen)
                }
            }
        }
    }

    /// Solo se afirma cuando todas las huellas declaradas de lo terminado están verificadas.
    private var resumenIntegridad: String? {
        let archivos = colaTerminada.flatMap(\.archivos).filter { $0.sha256Esperado != nil }
        guard !archivos.isEmpty, archivos.allSatisfy(\.sha256Verificado) else { return nil }
        return TextosZona02c.t("descargas.verificacion-completada")
    }

    private func lineaVacia(_ texto: String) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.descargas)
                .foregroundStyle(Estilo.iconoTerciario)
                .accessibilityHidden(true)
            Text(texto)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoSecundario)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioControl)
    }

    private func quitar(_ filas: [Descarga]) {
        if filas.contains(where: { $0.id == descargas.jobSeleccionado }) { cerrarInspectorYRestaurarFoco() }
        Task { await descargas.quitarDeLaLista(filas) }
    }

    /// Nil mientras la descarga sigue en marcha: antes se cancela.
    private func accionQuitar(_ descarga: Descarga) -> (() -> Void)? {
        esTerminada(descarga) ? { quitar([descarga]) } : nil
    }

    /// Lo que se acaba de pedir no ha salido: se dice donde se pidió, no dentro de un panel plegado.
    private func avisoError(_ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02c.t("descargas.error-accesible", texto))
    }

    private func avisoTransferencia(_ aviso: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(TextosZona02c.t("descargas.aviso-accesible", aviso))
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02c.t("comun.cerrar")) { descargas.avisoTransferencia = nil }
                .buttonStyle(.bridaSecundario)
        }
    }

    /// Columnas de la cola. En anchura estrecha, origen, velocidad y tiempo pasan a la celda del modelo.
    private var columnasCola: [ColumnaTabla<ColumnaDescarga>] {
        ColumnasColaDescargas.para(anchoDisponible: Estilo.anchoEnPlano(anchoSeccion) / Estilo.escalaLetra)
    }

    private var tablaCola: some View {
        let columnas = columnasCola
        return TablaBrida(tabla: "descargas", columnas: columnas, datos: colaActiva) { descarga in
            FilaDescargaTabla(
                descarga: descarga,
                columnas: columnas,
                compacta: columnas.count == 3,
                seleccionada: descargas.jobSeleccionado == descarga.id,
                progreso: descargas.progreso[descarga.id] ?? ProgresoDescarga.sinDato,
                ocupada: descargas.ocupada(descarga.id),
                seleccionar: { abrirDetalle(descarga) },
                pausar: { Task { await descargas.pausarOReanudar(descarga) } },
                cancelar: {
                    descargaACancelar = descarga
                    pedirCancelacion = true
                },
                reintentar: { Task { await descargas.reintentar(descarga) } },
                volverFicha: volverDelDetalle,
                moverFoco: moverFocoFila
            )
            .id(descarga.id)
            .focusEffectDisabled()
            .anilloFocoFilaBrida(id: descarga.id, foco: $focoTrabajo)
        }
        .reordenBrida(colaActiva.map(\.id))
        .environment(\.focoFilasBrida, $focoTrabajo)
        .focusSection()
        .accessibilityLabel(TextosZona02c.t("descargas.en-curso-accesible"))
        .accessibilityRotor(TextosZona02c.t("descargas.rotor")) {
            ForEach(colaActiva) { descarga in
                AccessibilityRotorEntry(PresentacionDescargas.titulo(descarga), id: descarga.id)
            }
        }
    }

    private var columnasTerminadas: [ColumnaTabla<ColumnaDescarga>] {
        ColumnasColaDescargas.paraTerminadas(anchoDisponible: Estilo.anchoEnPlano(anchoSeccion) / Estilo.escalaLetra)
    }

    private var tablaTerminadas: some View {
        let columnas = columnasTerminadas
        return TablaBrida(tabla: "descargas-terminadas", columnas: columnas, datos: colaTerminada) { descarga in
            FilaDescargaTabla(
                descarga: descarga,
                columnas: columnas,
                compacta: columnas.count == 3,
                seleccionada: descargas.jobSeleccionado == descarga.id,
                progreso: descargas.progreso[descarga.id] ?? ProgresoDescarga.sinDato,
                tabla: "descargas-terminadas",
                ocupada: descargas.ocupada(descarga.id),
                seleccionar: { abrirDetalle(descarga) },
                pausar: { Task { await descargas.pausarOReanudar(descarga) } },
                cancelar: {
                    descargaACancelar = descarga
                    pedirCancelacion = true
                },
                reintentar: { Task { await descargas.reintentar(descarga) } },
                quitar: accionQuitar(descarga),
                volverFicha: volverDelDetalle,
                moverFoco: moverFocoFila
            )
            .id(descarga.id)
            .focusEffectDisabled()
            .anilloFocoFilaBrida(id: descarga.id, foco: $focoTrabajo)
        }
        .reordenBrida(colaTerminada.map(\.id))
        .environment(\.focoFilasBrida, $focoTrabajo)
        .focusSection()
        .accessibilityLabel(TextosZona02c.t("descargas.terminadas-accesible"))
        .accessibilityRotor(TextosZona02c.t("descargas.terminadas-accesible")) {
            ForEach(colaTerminada) { descarga in
                AccessibilityRotorEntry(PresentacionDescargas.titulo(descarga), id: descarga.id)
            }
        }
    }

    // MARK: Foco de teclado

    private func sincronizarFocoFilas() {
        idsFoco = colaActiva.map(\.id) + colaTerminada.map(\.id)
        indiceFocoPorID = Dictionary(uniqueKeysWithValues: idsFoco.enumerated().map { ($0.element, $0.offset) })
        if let filaActiva, idsFoco.contains(filaActiva) {
            enfocarFilaDeCapturaSiProcede()
            return
        }
        filaActiva = idsFoco.first
        if focoTrabajo != nil { focoTrabajo = filaActiva }
        enfocarFilaDeCapturaSiProcede()
        MedidorTecladoBrida.prepararSiProcede(seccion: "descargas", filas: { idsFoco.count })
    }

    private func enfocarFilaDeCapturaSiProcede() {
        guard !enfocadoCaptura, let pedido = ArgumentosCaptura.filaEnfocada(), !idsFoco.isEmpty else { return }
        // La lista puede cambiar tras el primer foco: cada reaplicación vuelve a elegir
        // la fila destino entre las que hay ahora.
        func destino() -> String? {
            pedido == "primera" ? idsFoco.first : (idsFoco.contains(pedido) ? pedido : idsFoco.first)
        }
        guard let id = destino() else { return }
        enfocadoCaptura = true
        filaActiva = id
        FocoCapturaBrida.reaplicar {
            guard let id = destino() else { return }
            filaActiva = id
            NavegacionFilasBrida.enfocar(id, foco: $focoTrabajo, activa: &filaActiva,
                                         desplazador: desplazadorFoco)
        }
    }

    private func moverFocoFila(_ direccion: DireccionNavegacionFilas) -> Bool {
        NavegacionFilasBrida.mover(direccion, desde: focoTrabajo ?? filaActiva, ids: idsFoco,
                                   indicesPorID: indiceFocoPorID, columnas: 1, foco: $focoTrabajo, activa: &filaActiva,
                                   desplazador: desplazadorFoco)
    }

    /// Escape cierra el detalle y deja el foco en su fila; la app sigue abierta.
    private func volverDelDetalle() {
        cerrarInspectorYRestaurarFoco()
    }

    private func abrirInspector() {
        inspectorTrabajoAbierto = true
    }

    /// Un único punto programa la restauración al siguiente turno de layout.
    /// El guard evita que el setter del inspector y `alCerrar` la dupliquen.
    private func cerrarInspectorYRestaurarFoco() {
        guard inspectorTrabajoAbierto else { return }
        inspectorTrabajoAbierto = false
        guard let id = descargas.jobSeleccionado ?? filaActiva else { return }
        filaActiva = id
        Task { @MainActor in
            await Task.yield()
            focoTrabajo = id
        }
    }

    private func abrirDetalle(_ descarga: Descarga) {
        let id = descarga.id
        descargas.jobSeleccionado = id
        filaActiva = id
        inspectorTrabajoAbierto = true
    }

    private func validarSeleccion() {
        switch descargas.faseCola {
        case .listo, .vacio:
            guard let id = descargas.jobSeleccionado,
                  !descargas.cola.contains(where: { $0.id == id }) else { return }
            descargas.jobSeleccionado = nil
            inspectorTrabajoAbierto = false
        default:
            break
        }
    }
}

extension ProgresoDescarga {
    /// Progreso neutro para filas que aún no tienen muestra: no se observa ni se escribe.
    static let sinDato = ProgresoDescarga()
}
