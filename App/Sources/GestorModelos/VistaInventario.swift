//
//  VistaInventario.swift — lista o rejilla, filtro y ficha
//
//  Zona fija con búsqueda, filtro de modalidad, orden y conmutador de vista.
//  Debajo, un único scroll: rejilla de tarjetas visuales (logo, modalidad,
//  memoria prevista y velocidad) o lista densa con reglas finas. La forma y
//  la densidad se recuerdan por sección; al conmutar se conserva la selección
//  y el elemento que estaba arriba. El rendimiento es el benchmark publicado
//  (`ResumenModelo`); la prueba corta solo aparece atenuada si no hay otro.
//

import GestorModelosCore
import SwiftUI

enum CriterioOrden: String, CaseIterable, Sendable {
    case nombre, motor, estado, ram, rendimiento

    /// Rótulo visible del criterio; el caso interno no depende del idioma.
    var titulo: String {
        switch self {
        case .nombre: TextosZona02d.t("explorador.indicacion-nombre")
        case .motor: TextosZona02d.t("comun.motor")
        case .estado: TextosZona02d.t("harness.columna-estado")
        case .ram: TextosZona02d.t("inventario.criterio-ram")
        case .rendimiento: TextosZona02d.t("inventario.criterio-rendimiento")
        }
    }

    /// Clave de ordenación con ceros a la izquierda para comparar cifras.
    func clave(_ fila: FilaModelo) -> String {
        switch self {
        case .nombre: return AlmacenAliasModelos.compartido.nombreInventario(fila.modelo).nombre
        case .motor: return PresentacionEvento.motorPresentado(fila.modelo.motor) ?? ""
        case .estado: return EstadoFacetaInventario(fila).titulo
        case .ram: return String(format: "%010.2f", fila.memoriaVisibleGib ?? -1)
        case .rendimiento: return String(format: "%010.2f", fila.tokS ?? -1)
        }
    }
}

/// Lo que Inventario calcula a partir de los modelos. Se guarda al salir: sin ella, cada visita dibujaba primero la lista
/// vacía y después, otra vez, la de verdad.
struct ListaInventario {
    let base: [FilaModelo]
    let alias: EstadoAliasModelos
    let modo: ModoVistaBrida
    let facetas: String
    let gestion: AlmacenGestion?
    let ordenadas: [FilaModelo]
    let filas: [FilaModelo]
    let conMedidas: Int
    let piezas: [FilaModelo]
    let origenes: [String: String]
    let datos: [String: DatosFiltroFila]
    let recuentos: [ValorFaceta: Int]
}

struct VistaInventario: View {
    private let memoria: MemoriaSecciones
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(GestorVentanasFicha.self) private var gestorFichas
    @State private var actualizaciones: AlmacenActualizaciones
    /// Inventario por elemento (versión, canal y autorización) para la hoja y su recuento.
    @State private var actualizacionesElemento: AlmacenActualizacionesElemento
    @State private var hojaActualizaciones = false
    /// El motor que le falta a un modelo, instalado desde su tarjeta.
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var porBorrar: RepositorioPorBorrar?
    @State private var hojaInstalacion = false
    @State private var loteAbierto: LotePorCompletar?
    @State private var mostrarPuestaEnMarcha = false
    @State private var modeloActualizaciones: String?
    @State private var servicios: AlmacenServicios
    @State private var tokenCapacidad = UUID()
    @State private var consulta = ""
    @State private var criterio: CriterioOrden = .nombre
    @State private var ascendente = true
    /// Facetas combinables (modalidad, motor, estado, tamaño y origen). Se guardan como JSON
    /// en AppStorage: persisten al cambiar de vista y entre sesiones.
    @AppStorage(VistaInventario.claveFacetas) private var facetasGuardadas = ""
    /// Selección múltiple para el lote. En modo selección un clic marca la fila en vez de abrir la ficha.
    @State private var seleccionLote: Set<String> = []
    @State private var modoSeleccion = false
    @State private var lote: LoteInventario?
    /// Filas que tiene cada valor de faceta. Se recalcula al cambiar los datos, no al teclear.
    @State private var recuentosFacetas: [ValorFaceta: Int] = [:]
    @Environment(AlmacenFavoritos.self) private var favoritos
    /// Forma y densidad propias del Inventario, recordadas entre sesiones.
    @State private var modo: ModoVistaBrida
    @State private var densidad: DensidadVistaBrida
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, memoria: MemoriaSecciones? = nil) {
        let memoria = memoria ?? MemoriaSecciones()
        self.memoria = memoria
        _actualizaciones = State(initialValue: memoria.actualizacionesModelos)
        _actualizacionesElemento = State(initialValue: memoria.actualizacionesInventario)
        _servicios = State(initialValue: memoria.servicios)
        self.defaults = defaults
        _modo = State(initialValue: PreferenciaVista.modo(de: "inventario", defaults: defaults, porDefecto: .lista))
        _densidad = State(initialValue: PreferenciaVista.densidad(de: "inventario", defaults: defaults))
        guard let lista = memoria.inventario, lista.modo == PreferenciaVista.modo(de: "inventario", defaults: defaults, porDefecto: .lista),
              lista.facetas == defaults.string(forKey: Self.claveFacetas) ?? "" else { return }
        _filasOrdenadas = State(initialValue: lista.ordenadas)
        _baseOrdenada = State(initialValue: lista.base)
        _filasCached = State(initialValue: lista.filas)
        _conMedidas = State(initialValue: lista.conMedidas)
        _piezas = State(initialValue: lista.piezas)
        _origenPorId = State(initialValue: lista.origenes)
        _datosFiltroPorId = State(initialValue: lista.datos)
        _recuentosFacetas = State(initialValue: lista.recuentos)
        _gestion = State(initialValue: lista.gestion)
        let ids = lista.filas.map(\.id)
        _idsFoco = State(initialValue: ids)
        _indiceFocoPorID = State(initialValue: Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) }))
    }
    private static let claveFacetas = "inventario.facetas"
    /// La barra de filtros puede plegarse; se recuerda entre sesiones.
    @AppStorage("inventario.barraFiltrosPlegada") private var barraPlegada = false
    /// Id del elemento que encabeza el scroll: sobrevive a la conmutación.
    @State private var arriba: String?
    /// Petición viva de desplazamiento; la forma cambia para forzar el salto.
    @State private var ancla: AnclaDesplazamiento?
    @State private var seleccion: String? = ArgumentosCaptura.fichaInicial()
    /// Foco de accesibilidad: al cerrar la ficha vuelve a la tarjeta que la abrió.
    @AccessibilityFocusState private var focoFicha: String?
    /// El FocusState vive en un host descendiente para que cada flecha no
    /// invalide esta vista, que construye la tabla grande.
    @State private var estadoFoco = EstadoFocoInventarioBrida()
    @State private var focoVisualFilas = FocoVisualFilas()
    /// Fila que forma parte de la parada de Tab y que las flechas toman como origen.
    @State private var filaActiva = FilaActivaTecladoBrida()
    /// Ids en el orden visible: mover el foco no vuelve a recorrer 10.000 filas en `body`.
    @State private var idsFoco: [String] = []
    @State private var indiceFocoPorID: [String: Int] = [:]
    @State private var enfocadoCaptura = false
    /// Canal para dejar visible la fila enfocada. Lo posee la vista (no el entorno):
    /// el scroll que lo registra es un descendiente de esta vista y el entorno que
    /// él fija no llega hasta aquí.
    @State private var desplazadorFoco = DesplazadorFocoFilasBrida()
    @State private var ancho = AnchoDeLista.alMontar("inventario", siNoSeSabe: 900)
    /// Lo que queda bajo el pliegue y las demás tarjetas llegan en los fotogramas siguientes al primero.
    @State private var tanda = 1
    /// Cambia al ordenar de otra manera: la lista se vuelve a montar.
    @State private var vezLista = 0
    /// Flujo de una acción de carga lanzada desde la tarjeta o el menú contextual.
    @State private var flujo: FlujoAccionesModelo?
    /// Espacio en disco y operaciones de gestión (eliminar, respaldar, restaurar, mover).
    @State private var gestion: AlmacenGestion?
    @Environment(\.disposicionBrida) private var disposicion
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    /// Filtrar y ordenar 10.000 filas en `body` se repite en cada cambio de
    /// ancho o foco. Se calcula solo cuando cambian los datos o los filtros.
    @State private var filasCached: [FilaModelo] = []
    /// Cuántas de las primeras filas de la rejilla tienen memoria y velocidad. Las demás van detrás, en tarjetas a su medida.
    @State private var conMedidas = 0
    /// Lo que un modelo o un servicio usa por dentro: no es un modelo más, va aparte y en una línea.
    @State private var piezas: [FilaModelo] = []

    /// Filas ya ordenadas por el criterio vigente: cada pulsación de búsqueda o
    /// cambio de faceta solo filtra; no vuelve a ordenar 10.000 filas.
    @State private var filasOrdenadas: [FilaModelo] = []
    /// Los modelos con los que se ordenó: no siempre son los últimos leídos.
    @State private var baseOrdenada: [FilaModelo] = []
    /// Índice de origen declarado por id: el lote de favoritos y los chips lo
    /// consultan sin recorrer las actualizaciones.
    @State private var origenPorId: [String: String] = [:]
    /// Datos de filtro de cada fila, con su texto de búsqueda ya en minúsculas.
    @State private var datosFiltroPorId: [String: DatosFiltroFila] = [:]

    private var filas: [FilaModelo] { filasCached }

    /// Un lote prepara o ejecuta: la operación individual y la ficha esperan.
    private var loteOcupado: Bool { lote?.ocupado ?? false }
    /// Con un lote o con otra carga o parada en marcha, los botones de encender y apagar esperan: pulsarlos no haría nada.
    private var encendidoOcupado: Bool { loteOcupado || flujo.map { $0.fase != .inactivo } ?? false }

    private var facetas: FacetasInventario {
        get { (try? JSONDecoder().decode(FacetasInventario.self, from: Data(facetasGuardadas.utf8))) ?? FacetasInventario() }
        nonmutating set { facetasGuardadas = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    }

    /// Cambia las facetas sobre una copia y la guarda: el almacenamiento no admite mutación in situ.
    private func cambiarFacetas(_ cambio: (inout FacetasInventario) -> Void) {
        var copia = facetas
        cambio(&copia)
        facetas = copia
    }

    private func actualizarFilas() { ponerFilas(calcularFilas()) }

    private typealias FilasCalculadas = (piezas: [FilaModelo], filas: [FilaModelo], conMedidas: Int)

    private func calcularFilas() -> FilasCalculadas {
        // Una sola decodificación de facetas y una sola agrupación por pase.
        let resueltas = facetas.resueltas
        let aguja = consulta.lowercased()
        let incluidas = filasOrdenadas.filter { fila in
            guard let datos = datosFiltroPorId[fila.id] else { return false }
            return FiltroInventario.incluida(datos, consulta: aguja, resueltas: resueltas)
        }
        let reparto = RepartoTarjetasInventario.repartir(incluidas.filter { !$0.esPieza }, enRejilla: modo == .rejilla)
        return (incluidas.filter(\.esPieza), reparto.filas, reparto.conMedidas)
    }

    private func ponerFilas(_ calculadas: FilasCalculadas) {
        // Asignar lo mismo también redibuja la lista entera.
        if piezas != calculadas.piezas { piezas = calculadas.piezas }
        if filasCached != calculadas.filas { filasCached = calculadas.filas }
        if conMedidas != calculadas.conMedidas { conMedidas = calculadas.conMedidas }
        sincronizarFocoFilas()
    }

    // MARK: Foco de teclado

    /// Mantiene el recorrido al día con lo visible: el foco nunca queda en una
    /// fila filtrada fuera y el primer Tab entra por una fila real.
    private func sincronizarFocoFilas() {
        let ids = filasCached.map(\.id)
        if idsFoco != ids {
            idsFoco = ids
            indiceFocoPorID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        }
        // La semilla de 10.000 filas puede actualizarse conservando la fila
        // activa; prepara el medidor antes de cualquier retorno anticipado.
        MedidorTecladoBrida.prepararSiProcede(seccion: "inventario", filas: { idsFoco.count })
        MedidorTecladoBrida.prepararReferenciaSiProcede(filas: { idsFoco.count })
        if let filaActiva = filaActiva.id, idsFoco.contains(filaActiva) {
            enfocarFilaDeCapturaSiProcede()
            return
        }
        filaActiva.id = idsFoco.first
        if estadoFoco.valor != nil { estadoFoco.valor = filaActiva.id }
        enfocarFilaDeCapturaSiProcede()
    }

    /// Solo capturas: deja el foco de teclado en la primera fila para que el
    /// aro se vea sin simular pulsaciones. En la app normal no hace nada.
    private func enfocarFilaDeCapturaSiProcede() {
        guard !enfocadoCaptura, let pedido = ArgumentosCaptura.filaEnfocada(), !idsFoco.isEmpty else { return }
        // La lista puede cambiar tras el primer foco (la semilla de captura sustituye
        // a las filas reales del catálogo): en cada reaplicación se vuelve a elegir
        // la fila destino entre las que hay ahora.
        func destino() -> String? {
            pedido == "primera" ? idsFoco.first : (idsFoco.contains(pedido) ? pedido : idsFoco.first)
        }
        guard let id = destino() else { return }
        enfocadoCaptura = true
        filaActiva.id = id
        FocoCapturaBrida.reaplicar {
            guard let id = destino() else { return }
            filaActiva.id = id
            guard let foco = estadoFoco.binding else { return }
            NavegacionFilasBrida.enfocar(id, foco: foco, activa: &filaActiva.id,
                                         desplazador: desplazadorFoco, visual: focoVisualFilas)
        }
    }

    /// Columnas del recorrido: la lista es de una columna y la rejilla, la suya.
    private var columnasFoco: Int {
        modo == .rejilla ? columnasRejilla : 1
    }

    /// Una flecha mueve el foco entre las filas visibles; en los extremos no
    /// cambia de fila, como una lista nativa.
    private func moverFocoFila(_ direccion: DireccionNavegacionFilas) -> Bool {
        guard let foco = estadoFoco.binding else { return false }
        return moverFocoFila(direccion, foco: foco)
    }

    private func moverFocoFila(_ direccion: DireccionNavegacionFilas,
                               foco: FocusState<String?>.Binding) -> Bool {
        NavegacionFilasBrida.mover(direccion, desde: foco.wrappedValue ?? filaActiva.id, ids: idsFoco,
                                   indicesPorID: indiceFocoPorID, columnas: columnasFoco, foco: foco,
                                   activa: &filaActiva.id, desplazador: desplazadorFoco)
    }

    /// Return abre la ficha de la fila enfocada; Escape vuelve desde la ficha.
    private func abrirFilaEnfocada(_ fila: FilaModelo) {
        seleccionar(fila)
    }

    /// Índices del filtro: una pasada por los datos de cada fuente y ningún
    /// recorrido lineal por fila. Se llama al cambiar inventario, gestión,
    /// servicios o actualizaciones.
    private func reconstruirIndice() {
        var bytes: [String: Int64] = [:]
        if case let .listo(inventario)? = gestion?.inventario {
            bytes.reserveCapacity(inventario.modelos.count)
            for modelo in inventario.modelos {
                if let total = modelo.bytesTotal { bytes[modelo.id] = total }
            }
        }
        var origenes: [String: String] = [:]
        for modelo in actualizaciones.respuesta?.modelos ?? [] {
            if let origen = modelo.origen { origenes[modelo.id] = origen }
        }
        var modalidades: [String: [String?]] = [:]
        for servicio in servicios.servicios where !servicio.id.isEmpty {
            modalidades[servicio.id] = ModalidadesDeclaradas.claves(servicio: servicio)
        }
        var datos: [String: DatosFiltroFila] = [:]
        let filas = todasLasFilas
        datos.reserveCapacity(filas.count)
        for fila in filas {
            let declaradas = fila.modalidades.isEmpty
                ? (modalidades[fila.id] ?? [])
                : fila.modalidades
            datos[fila.id] = DatosFiltroFila(
                id: fila.id,
                // El alias también se busca; el nombre original sigue valiendo.
                nombre: [fila.modelo.nombre, AlmacenAliasModelos.compartido.alias(de: fila.modelo.idBackend)]
                    .compactMap { $0 }.joined(separator: " "),
                claves: declaradas,
                motor: fila.resumen.motorActual, estado: EstadoFacetaInventario(fila),
                bytesEnDisco: bytes[fila.id], origen: origenes[fila.id])
        }
        if origenPorId != origenes { origenPorId = origenes }
        if datosFiltroPorId != datos { datosFiltroPorId = datos }
    }

    /// Ordena la lista completa una vez por criterio y la guarda: el filtro
    /// posterior conserva ese orden sin comparar cadenas en cada pulsación.
    private func reordenar() {
        let criterio = criterio
        let ascendente = ascendente
        let filas = todasLasFilas
        let conClave = filas.map { (fila: $0, orden: EstadoFacetaInventario($0).orden, clave: criterio.clave($0)) }
        let ordenadas = conClave.sorted { a, b in
            // Lo cargado va primero con cualquier criterio y sentido, y detrás los servicios en marcha: es lo que está gastando memoria.
            if a.orden != b.orden { return a.orden < b.orden }
            let comparacion = a.clave.localizedCompare(b.clave)
            return ascendente ? comparacion == .orderedAscending : comparacion == .orderedDescending
        }.map(\.fila)
        if filasOrdenadas != ordenadas { filasOrdenadas = ordenadas }
        if baseOrdenada != filas { baseOrdenada = filas }
    }

    /// Guarda la lista para la próxima visita. Una búsqueda u otro orden no: se vuelve siempre a la lista completa.
    private func recordarLista() {
        guard consulta.isEmpty, criterio == .nombre, ascendente, !baseOrdenada.isEmpty else { return }
        memoria.inventario = ListaInventario(
            base: baseOrdenada, alias: AlmacenAliasModelos.compartido.estado, modo: modo, facetas: facetasGuardadas,
            gestion: gestion, ordenadas: filasOrdenadas, filas: filasCached, conMedidas: conMedidas, piezas: piezas,
            origenes: origenPorId, datos: datosFiltroPorId, recuentos: recuentosFacetas)
    }

    /// Los datos que alimentan el filtro cambiaron: índices, orden y pase.
    private func indiceCambio() {
        reconstruirIndice()
        actualizarFilas()
        actualizarRecuentos()
    }

    /// El cuerpo se parte en dos: una sola cadena de modificadores supera el límite del compilador.
    private var cuerpo: some View {
        contenido
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .task {
                let gestionDisco = gestion ?? AlmacenGestion.para(almacen)
                gestion = gestionDisco
                async let disco: Void = LecturaAlEntrar.leer(gestionDisco) { await gestionDisco.cargarInventario() }
                await almacen.cargarSiHaceFalta(Seccion.inventario)
#if !BRIDA_SIN_CAPTURAS
                SemillaCapturaVolumen.aplicarInventario(almacen)
#endif
                sembrarFiltroCaptura()
                actualizarFilas()
                // Tres lecturas que no dependen unas de otras: en fila sumaban sus esperas.
                async let delCatalogo: Void = LecturaAlEntrar.leer(actualizaciones) { await actualizaciones.cargar() }
                async let porElemento: Void = LecturaAlEntrar.leer(actualizacionesElemento) {
                    await actualizacionesElemento.cargar(.modelo)
                }
                async let enServicio: Void = LecturaAlEntrar.servicios(servicios, almacen)
                _ = await (delCatalogo, porElemento, enServicio)
                reconstruirIndice()
                reordenar()
                actualizarFilas()
                actualizarRecuentos()
                await disco
                await abrirGestionDeCaptura(gestionDisco)
            }
    }

    private var cuerpoDatos: some View {
        cuerpo
            // «Cargar» depende de lo que cabe ahora: se lee al entrar y cada vez que cambia lo que está cargado.
            .onAppear {
                almacen.abrirVistaCapacidad(tokenCapacidad)
                Task { await almacen.cargarCapacidad(conLoReciente: true) }
            }
            .onDisappear {
                almacen.cerrarVistaCapacidad(tokenCapacidad)
                recordarLista()
            }
            .onChange(of: almacen.inventario.valor, initial: true) { _, _ in
                // Al volver, la lista recordada ya es la de estos modelos: no hay nada que rehacer.
                if let lista = memoria.inventario, baseOrdenada == lista.base, lista.base == todasLasFilas,
                   lista.alias == AlmacenAliasModelos.compartido.estado {
                    return sincronizarFocoFilas()
                }
                datosCambiaron()
            }
            .onChange(of: gestion?.inventario) { _, _ in datosCambiaron() }
            .onChange(of: servicios.servicios) { _, _ in indiceCambio() }
            .onChange(of: AlmacenAliasModelos.compartido.estado) { _, _ in datosCambiaron() }
            .onChange(of: consulta) { _, _ in actualizarFilas() }
            .onChange(of: criterio) { _, _ in reordenar(); recolocarFilas(otroOrden: true) }
            .onChange(of: ascendente) { _, _ in reordenar(); recolocarFilas(otroOrden: true) }
            .onChange(of: facetasGuardadas) { _, _ in actualizarFilas() }
    }

    private var cuerpoLote: some View {
        cuerpoDatos
            .onChange(of: lote?.fase) { _, _ in alCambiarLote() }
            .onChange(of: modo) { _, nuevo in
                actualizarFilas()
                // Al conmutar, la selección y el ancla que estaban arriba siguen mandando.
                let destino = AnclaVista.ancla(seleccion: seleccion, arriba: arriba, visibles: filas.map(\.id))
                arriba = destino
                if let destino { ancla = AnclaDesplazamiento(id: destino, destino: nuevo) }
                PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "inventario", defaults: defaults)
            }
            .onChange(of: densidad) { _, _ in
                PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "inventario", defaults: defaults)
            }
            .onChange(of: secciones.filtroInventario, initial: true) { _, pedido in
                guard let pedido, !pedido.isEmpty else { return }
                consulta = pedido
                secciones.filtroInventario = nil
            }
            .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
                guard let pedido, pedido.seccion == "inventario" else { return }
                if let consulta = pedido.consulta { self.consulta = consulta }
                secciones.consumirControl(pedido.id)
            }
            .onChange(of: idsFoco, initial: true) { _, ids in
                if let arriba, !ids.contains(arriba) { self.arriba = ids.first }
                if ArgumentosCaptura.filaEnfocada() != nil, estadoFoco.valor == nil {
                    estadoFoco.valor = ids.first
                }
            }
            .onChange(of: flujo?.resultado?.detalle) { _, detalle in
                guard detalle != nil else { return }
                ancla = AnclaDesplazamiento(id: "resultado-accion", destino: modo)
            }
            .presencia(en: almacen.presenciaInventario,
                       alAparecer: { almacen.alMostrarInventario(escenaActiva: almacen.presenciaInventario.activa) },
                       alCambiarActiva: { almacen.alCambiarEscenaCargas($0) },
                       alIrse: { almacen.alOcultarInventario() })
    }

    var body: some View {
        let _ = MedidorTecladoBrida.contarEvaluacion("VistaInventario")
        HostFocoInventarioBrida(estado: estadoFoco, primeraFila: idsFoco.first,
                                visual: focoVisualFilas) {
            contenidoPrincipal
                .environment(\.desplazadorFocoFilas, desplazadorFoco)
        }
        // El puente del foco ya no va en el body: leerlo aquí reevaluaba toda la lista en
        // cada flecha. Cada fila muestra su aro leyendo su propio foco.
    }

    @ViewBuilder
    private var contenidoPrincipal: some View {
        cuerpoLote
            .hojaBrida(item: Binding(
                get: { flujo?.solicitud },
                set: { if $0 == nil { flujo?.solicitud = nil } }
            ), titulo: tituloConfirmacionFlujo) { solicitud in
                ConfirmacionAccionVista(solicitud: solicitud) { confirmacion in
                    await flujo?.confirmar(confirmacion)
                }
            }
            .environment(actualizaciones)
            .environment(servicios)
            .gestionModelos(gestion)
            .hojaBrida(isPresented: $mostrarPuestaEnMarcha, titulo: TextosZona02d.t("inicio.puesta-en-marcha"),
                       anchoMaximo: 1120, pieFijo: true) { VistaPuestaEnMarcha() }
            .hojaBrida(item: $porBorrar, titulo: TextosZona02d.t("espacio.borrar-titulo")) { elegido in
                BorrarDelDiscoVista(repo: elegido.repo, cliente: almacen.cliente, firmador: almacen.firmador) {
                    Task { await almacen.cargarInventario() }
                }
            }
            .hojaBrida(item: $loteAbierto, titulo: TextosZona02a.t("ejecucion.completar.titulo")) { elegido in
                PanelLoteDescarga(almacen: .compartido(elegido.id)) { Task { await almacen.cargarInventario() } }
            }
            .hojaBrida(isPresented: $hojaInstalacion, titulo: TextosZona02a.t("ejecucion.instalar-motor")) {
                InstalacionMotorVista(instalacion: instalacion, avisos: [])
            }
            .onChange(of: hojaInstalacion) { _, abierta in
                if !abierta { Task { await almacen.cargarInventario() } }
            }
            .hojaBrida(isPresented: $hojaActualizaciones, titulo: TextosZona02d.t("inventario.actualizaciones-titulo"),
                       anchoMaximo: 980) {
                HojaActualizacionesModelo(seleccion: modeloActualizaciones, inventario: todasLasFilas)
            }
            .onChange(of: hojaActualizaciones) { _, abierto in
                guard !abierto else { return }
                // Al cerrar, el badge de `actualizaciones` y el inventario de elementos se releen de la
                // caché del backend.
                Task {
                    await actualizaciones.cargar()
                    await actualizacionesElemento.refrescar(.modelo)
                    // El origen declarado cambió: se rehace el índice antes del pase.
                    reconstruirIndice()
                    actualizarFilas()
                    actualizarRecuentos()
                }
            }
            .cabeceraBrida(subtitulo: TextosZona02d.t("inventario.subtitulo"),
                           marca: almacen.inventario.marca,
                           indicador: IndicadorCabecera.desde(almacen.inventario))
    }

    @ViewBuilder
    private var contenido: some View {
        switch almacen.inventario.fase {
        case .cargando:
            // La barra ya está en su sitio: al llegar los modelos solo cambian los huecos.
            ContenedorSeccion { barraOrden } contenido: {
                EstadoCargando(seccion: TextosZona02d.t("esqueleto.el-inventario"),
                               forma: .deSeccion("inventario", modoInventario: modo),
                               columnas: { _ in ColumnasEsqueleto.desde(columnasInventario) })
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { medido($0) }
            }
        case .error(let motivo):
            EstadoSinDatos(titulo: TextosZona02d.t("inventario.sin-inventario"), causa: motivo, esError: true) {
                Task { await almacen.cargarInventario() }
            }
            .centrado()
            .padding(.horizontal, Estilo.espacioMargen)
        case .vacio:
            EstadoSinDatos(vacio: ContratoVacioBrida(
                titulo: TextosZona02d.t("inicio.sin-modelos-registrados"), ayuda: TextosZona02d.t("inicio.lectura-sin-modelos"),
                icono: IconoBrida.seccion("inventario"),
                accion: AccionEstadoBrida(TextosZona02d.t("inicio.elegir-primer-modelo")) { mostrarPuestaEnMarcha = true }))
                .centrado()
            .padding(.horizontal, Estilo.espacioMargen)
        case .listo, .obsoleto:
            lista
        }
    }

    private func medido(_ nuevo: CGFloat) {
        ancho = nuevo
        AnchoDeLista.anotar(nuevo, de: "inventario")
    }

    private var lista: some View {
        ContenedorSeccion(ancla: ancla) {
            barraOrden
        } contenido: {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if almacen.inventario.fase == .obsoleto, let marca = almacen.inventario.marca {
                    AvisoObsoleto(marca: marca) { Task { await almacen.cargarInventario() } }
                }
                if let enMarcha = almacen.enMarcha {
                    ResumenEnMarchaVista(enMarcha: enMarcha, paraModelosGib: almacen.capacidad.valor?.memoria.paraModelosGib,
                                         leyendoCapacidad: almacen.capacidad.valor == nil && almacen.capacidad.fase == .cargando,
                                         nombre: nombreEnMarcha, abrir: irAFila)
                }
                if let gestion {
                    // El resumen de disco baja al final, como en la maqueta; el
                    // progreso de una operación sigue arriba y nunca se oculta.
                    if fichaSeleccionada?.id != gestion.modeloActivo
                        || fichaSeleccionada == nil || gestion.ocupado {
                        EstadoGestionVista(gestion: gestion)
                    }
                }
                if let motivo = almacen.inventario.errorInstantanea {
                    AvisoInstantanea(motivo: motivo, hora: almacen.inventario.horaInstantanea) {
                        Task { await almacen.cargarInventario() }
                    }
                }
                // El desenlace de Cargar/Parar va junto a los botones que lo
                // provocan y arriba del scroll: antes quedaba detrás del panel
                // de servicios, fuera del viewport y sin aviso.
                if let flujo, let resultado = flujo.resultado {
                    ResultadoAccionModeloVista(
                        resultado: resultado, consultaJob: flujo.consultaJob,
                        consultar: { job in await flujo.consultar(job) })
                        .destinoDesplazamiento("resultado-accion")
                } else if let flujo, flujo.fase != .inactivo {
                    Text(flujo.textoFase)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .accessibilityLabel(flujo.textoFase)
                }
                if let lote {
                    ProgresoLoteVista(lote: lote)
                }
                if filas.isEmpty {
                    if piezas.isEmpty {
                        Text(textoVacioLista)
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    }
                } else {
                    switch modo {
                    case .rejilla: rejilla.id(vezLista)
                    case .lista: tabla.id(vezLista)
                    }
                }
                if tanda > 1, !piezas.isEmpty { listaPiezas }
                if tanda > 1, let gestion {
                    ChipInventario(gestion: gestion,
                                  filas: filas.map { FilaTamanoInventario(id: $0.id, bytes: gestion.bytes(de: $0.id)) })
                }
                // `modelos-servicios` declara los mismos modelos que la tabla:
                // va plegado y al final para no duplicar el catálogo ni
                // esconder la tabla.
                if tanda > 1 { PanelServiciosInventario(modo: modo) }
            }
            .montaPorTandas($tanda, total: TandaMontaje.ultima, vez: vezLista)
            // La hoja del lote cuelga del contenedor estable, no de la vista de
            // progreso: en `.lista` esa vista está vacía y la hoja no se presentaría.
            .hojaBrida(isPresented: Binding(
                get: { confirmandoLote },
                set: { if !$0 { lote?.cerrarPreparacion() } }
            ), titulo: TextosZona02d.t("inventario.confirmar-lote"), anchoMaximo: 600) {
                if let lote, let operacion = lote.operacionActual {
                    HojaLoteInventario(lote: lote, operacion: operacion)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { medido($0) }
            // Esc cierra la ficha. El inspector nativo no lo hace por sí solo.
            .onExitCommand { cerrarFicha() }
        }
        .inspectorAdaptativo(abierto: Binding(
            get: { fichaSeleccionada != nil },
            set: { if !$0 { cerrarFicha() } }
        )) {
            if let fila = fichaSeleccionada {
                InspectorInventario(
                    fila: fila,
                    modelos: todasLasFilas,
                    marca: almacen.inventario.marca,
                    disco: gestion?.modelo(fila.id),
                    capacidad: capacidadDe(fila),
                    medirVelocidad: medirVelocidad(fila),
                    actualizacion: actualizaciones.modelo(id: fila.modelo.id),
                    // El inspector abre la ficha por sí: se quita la primera acción («Abrir en ventana») sin comparar textos.
                    acciones: Array(menuDe(fila).dropFirst()),
                    alAbrirFicha: {
                        gestorFichas.abrir(IdFichaModelo(origen: .inventario, id: fila.id,
                                                         titulo: fila.modelo.nombreVisible))
                    },
                    alAbrirRelacion: { proveedor, id, titulo in
                        let origen: IdFichaModelo.Origen = proveedor == .hf ? .hf : .civitai
                        gestorFichas.abrir(IdFichaModelo(origen: origen, id: IdFichaModelo.clave(id),
                                                         referencia: id, titulo: titulo))
                    })
                    .fichaALaVista(IdFichaModelo(origen: .inventario, id: fila.id, titulo: fila.modelo.nombreVisible))
            }
        }
    }

    /// Capturas: abre (y si se pide, confirma) la hoja de gestión sin el panel de carpetas.
    private func abrirGestionDeCaptura(_ gestion: AlmacenGestion) async {
        guard let pedida = ArgumentosCaptura.gestionPedida() else { return }
        let fila = pedida.id.flatMap { id in todasLasFilas.first { $0.id == id } }
        let nombre = fila?.modelo.nombreVisible ?? pedida.id ?? "respaldo"
        switch pedida.operacion {
        case "eliminar", "eliminar-definitivo":
            await gestion.preparar(.eliminar, id: pedida.id, nombre: nombre,
                                   modo: pedida.operacion == "eliminar" ? .papelera : .definitivo)
        case "respaldar", "mover":
            await gestion.preparar(pedida.operacion == "mover" ? .mover : .respaldar, id: pedida.id,
                                   nombre: nombre, destino: pedida.destino)
        case "restaurar":
            await gestion.preparar(.restaurar, id: nil, nombre: nombre, paquete: pedida.destino)
        default:
            return
        }
        if pedida.confirmar, let solicitud = gestion.solicitud {
            await gestion.confirmar(solicitud, nombreEscrito: solicitud.modeloId ?? "")
        }
    }

    /// Cierra la ficha y devuelve el foco de accesibilidad a su tarjeta.
    private func cerrarFicha() {
        let previa = seleccion
        seleccion = nil
        focoFicha = previa
    }

    private var fichaSeleccionada: FilaModelo? {
        guard let seleccion else { return nil }
        return filas.first { $0.id == seleccion } ?? piezas.first { $0.id == seleccion }
    }

    // MARK: Zona fija

    @ViewBuilder
    private var barraOrden: some View {
        barraOrdenContenido
    }

    /// Barra de una línea: búsqueda, «Filtros (n)», chips y orden; el resto, en «Más».
    @ViewBuilder
    private var barraOrdenContenido: some View {
        VStack(alignment: .leading, spacing: 0) {
            BarraFiltrosBrida(
                consulta: $consulta, indicacion: TextosZona02d.t("filtros.filtrar"), seccion: TextosZona02d.t("inventario.seccion"),
                activos: filtrosActivos, vista: $modo, densidad: $densidad,
                recuento: textoRecuento, plegada: $barraPlegada,
                accionesMasExtra: controlesOrden.accionesMas
            ) {
                controlesOrden
            } filtros: {
                FiltrosFacetadosInventario(
                    facetas: Binding(get: { facetas }, set: { facetas = $0 }),
                    recuentos: recuentosFacetas)
            }
            if !seleccionLote.isEmpty {
                BarraSeleccionInventario(
                    seleccionados: seleccionLote.count,
                    ocultos: SeleccionInventario.ocultosPorFiltro(seleccionLote, visibles: Set((filas + piezas).map(\.id))),
                    ocupado: gestion == nil || (lote?.ocupado ?? false) || (gestion?.ocupado ?? false),
                    alEjecutar: iniciarLote,
                    alLimpiar: { seleccionLote = [] })
            }
        }
    }

    /// Todas las filas sin filtrar: base del recuento que cuadra con la lista.
    private var todasLasFilas: [FilaModelo] { almacen.inventario.valor ?? [] }
    private var modelosDeLaLista: [FilaModelo] { todasLasFilas.filter { !$0.esPieza } }

    private var filtrosActivos: [FiltroActivoBrida] {
        facetas.valores
            .sorted { FiltrosFacetadosInventario.tituloChip(de: $0) < FiltrosFacetadosInventario.tituloChip(de: $1) }
            .map { valor in
                FiltroActivoBrida(id: "\(valor)", titulo: FiltrosFacetadosInventario.tituloChip(de: valor)) {
                    cambiarFacetas { $0.quitar(valor) }
                }
            }
    }

    /// Estado vacío que nombra lo que de verdad oculta filas: la búsqueda, las
    /// facetas o ambas.
    private var textoVacioLista: String {
        MensajeInventarioVacio.texto(
            hayTexto: !consulta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            hayFacetas: !facetas.estaVacio)
    }

    private var textoRecuento: String {
        guard almacen.inventario.fase.sePuedeContar else { return "" }
        let total = modelosDeLaLista.count
        let mostrados = TextosZona02d.cantidad(filas.count, uno: "inventario.modelo-uno",
                                                varios: "inventario.modelo-otros")
        return filas.count == total ? mostrados
            : TextosZona02d.t("x.recuento", mostrados, FormatoNumeros.entero(total))
    }

    private var controlesOrden: ControlesOrdenInventario {
        ControlesOrdenInventario(
            criterio: $criterio, ascendente: $ascendente, modoSeleccion: $modoSeleccion,
            actualizacionesPendientes: actualizacionesElemento.elementos(de: .modelo)
                .filter { $0.estado == "actualizacion" }.count,
            seleccionBloqueada: loteOcupado
        ) {
            modeloActualizaciones = nil
            hojaActualizaciones = true
        }
    }

    // MARK: Rejilla

    private var maximoTokS: Double? { filas.compactMap(\.tokS).max() }
    private var memoriaTotalGib: Double? { almacen.ramTotalGib ?? almacen.inicio.valor?.ramTotalGib }

    /// Modalidades declaradas por el backend para la fila; las capturas
    /// sembradas sin esa declaración caen al servicio de `modelos-servicios`,
    /// nunca al nombre.
    private func clavesModalidad(_ fila: FilaModelo) -> [String?] {
        if !fila.modalidades.isEmpty { return fila.modalidades }
        return ModalidadesDeclaradas.claves(servicio: servicios.servicios.first { $0.id == fila.id })
    }

    /// Modalidad principal para la insignia; nunca deducida del nombre.
    private func claveModalidad(_ fila: FilaModelo) -> String? {
        ModalidadesDeclaradas.primera(clavesModalidad(fila))
    }

    /// Todo lo que el modelo entiende o genera: «Texto · Imagen» si además ve imágenes.
    private func modalidades(_ fila: FilaModelo) -> String {
        PresentacionModalidad.titulo(claves: clavesModalidad(fila), vision: fila.modelo.vision)
    }

    private func encendido(_ fila: FilaModelo) -> EncendidoModelo {
        .de(cargaManual: fila.cargaManual, capacidad: capacidadDe(fila),
            fase: almacen.capacidad.fase, bloqueada: loteOcupado, ejecucion: fila.ejecucion,
            sinMedir: gestion?.sinMedir(de: fila.id), hueco: almacen.huecoMemoria)
    }

    /// Abre el benchmark de su modalidad con el modelo elegido; nil si no se puede medir.
    private func medirVelocidad(_ fila: FilaModelo) -> (() -> Void)? {
        guard let pestana = PestanaBenchmark.paraMedir(
            fila, clave: claveModalidad(fila), sinMedir: gestion?.sinMedir(de: fila.id)) else { return nil }
        return {
            ServicioEnvioA.abrirBenchmark(modeloId: fila.id, pestana: pestana, estado: secciones,
                                          motores: EstadoMotoresCompartido.compartido)
        }
    }

    /// Con un clic: descargar lo que falta de un modelo o instalar la pieza con la que se usa.
    private func arreglo(_ fila: FilaModelo) -> (titulo: String, accion: () -> Void)? {
        guard let ejecucion = fila.ejecucion else { return nil }
        if let lote = ejecucion.lote {   // lo carga una función de Brida: solo lo que le falta, no el repositorio entero
            return (TextosZona02a.t("ejecucion.completar"), { loteAbierto = LotePorCompletar(id: lote) })
        }
        switch ejecucion.estado {
        case .faltanPesos:
            return (TextosZona02a.t("ejecucion.descargar"), {
                almacen.descargar(repo: ejecucion.repo, modalidad: fila.modalidades.first)
            })
        case .faltaMotor:
            guard let motor = ejecucion.motor else { return nil }
            return (TextosZona02a.t("ejecucion.instalar", motor.nombre), {
                hojaInstalacion = true
                Task { await instalacion.preparar(motor.id) }
            })
        default: return nil
        }
    }

    private var rejilla: some View {
        tarjetas
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("inventario.accesible-rejilla"))
        .rotorDeLista(TextosZona02d.t("datos.modelos")) {
            filas.map { EntradaRotorModalidad(id: $0.id, etiqueta: AlmacenAliasModelos.compartido.nombreInventario($0.modelo).nombre) }
        }
    }

    /// Una sola rejilla: las que tienen medidas van primero y las demás siguen en la misma fila, sin huecos.
    private var tarjetas: some View {
        let conDatos = Set(filas.prefix(conMedidas).map(\.id))
        return FilasRecicladas(filas, id: \.id, columnas: columnasRejilla, espacio: Estilo.espacioTarjeta,
                               espacioColumnas: Estilo.espacioTarjeta, altoEstimado: 260) { fila, _ in
                let escueta = !conDatos.contains(fila.id)
                // La clave incluye TODO lo que pinta la tarjeta: si llega una memoria
                // prevista o un rendimiento nuevo, la tarjeta no puede quedarse vieja.
                FilaIgualable(clave: AnyHashable([
                    fila.id, escueta ? "escueta" : "", claveModalidad(fila) ?? "", modalidades(fila), String(maximoTokS ?? 0),
                    String(memoriaTotalGib ?? 0), String(fila.memoriaVisibleGib ?? -1),
                    PresentacionRendimiento.de(fila).linea, fila.modelo.motor ?? "",
                    encendido(fila).motivo ?? "", encendido(fila).puedeCargar ? "carga" : "", encendido(fila).apaga.joined(),
                    PresentacionTarjetaModelo.procedenciaMemoria(
                        fila, capacidad: capacidadDe(fila), medida: almacen.enMarcha?.capturado) ?? "",
                    fila.modelo.contextoVisible ?? "",
                    seleccion == fila.id ? "si" : "no", densidad.rawValue,
                    seleccionLote.contains(fila.id) ? "m" : "",
                    PresentacionTarjetaModelo.disco(gestion?.modelo(fila.id)) ?? "",
                    PresentacionTarjetaModelo.piezasQueFaltan(gestion?.modelo(fila.id)) ?? "", encendidoOcupado ? "ocupado" : "", etiquetaEstado(fila),
                ])) {
                    TarjetaModelo(
                        fila: fila, claveModalidad: claveModalidad(fila), modalidades: modalidades(fila),
                        memoriaTotalGib: memoriaTotalGib, maximoTokS: maximoTokS,
                        elegida: seleccion == fila.id, densidad: densidad, escueta: escueta,
                        estadoCarga: almacen.estadoDeCarga(fila.modelo),
                        encendido: encendido(fila), capacidad: capacidadDe(fila),
                        medida: almacen.enMarcha?.capturado, bloqueada: encendidoOcupado,
                        abrir: { seleccionar(fila) },
                        accion: { accionDeCarga($0, fila: fila) },
                        medirVelocidad: medirVelocidad(fila),
                        reintentarCapacidad: { Task { await almacen.cargarCapacidad() } },
                        arreglo: arreglo(fila),
                        disco: gestion?.modelo(fila.id),
                        volver: cerrarFicha,
                        moverFoco: moverFocoFila
                    )
                }
                .equatable()
                // El aro observa solo el estado de esta fila; no lee FocusState
                // en el body de la rejilla.
                .anilloFocoFilaBrida(id: fila.id, visual: focoVisualFilas)
                .accessibilityFocused($focoFicha, equals: fila.id)
                .overlay(alignment: .topTrailing) { marcaSeleccion(fila) }
                .menuContextualBrida(menuDe(fila))
                .onHover { dentro in
                    RegistroArrastreInventario.compartido.alCambiarHover(
                        fila.id, dentro: dentro, cliente: gestion?.clienteLectura)
                }
                .marcoArrastreBrida(fila.id) { id, marco in
                    RegistroArrastreInventario.compartido.registrarMarco(id, marco)
                } olvidar: { id in
                    RegistroArrastreInventario.compartido.olvidarMarco(id)
                }
        }
        .zonaDeMenusBrida()
    }

    // MARK: Piezas

    /// Una línea por pieza: qué es, de quién y lo que ocupa. Se abre y se gestiona como cualquier otra.
    private var listaPiezas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("inventario.piezas"))
                .accessibilityAddTraits(.isHeader)
            ListaBrida(piezas) { pieza in
                Button { seleccionar(pieza) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        if modoSeleccion {
                            IconoPixel(seleccionLote.contains(pieza.id) ? .casillaMarcada : .casillaVacia)
                                .foregroundStyle(seleccionLote.contains(pieza.id) ? Estilo.acento : Estilo.textoSecundario)
                                .accessibilityHidden(true)
                        }
                        Text(AlmacenAliasModelos.compartido.nombreInventario(pieza.modelo).nombre)
                            .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        Text(PresentacionEjecucion.motivo(pieza.ejecucion) ?? "")
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let disco = PresentacionTarjetaModelo.disco(gestion?.modelo(pieza.id)) {
                            Text(disco).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .menuContextualBrida(menuDe(pieza))
                .tooltipBrida(pieza.modelo.id)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Columnas exactas según el ancho de contenido y la densidad elegida.
    private var columnasRejilla: Int {
        let minimo: CGFloat = densidad == .comoda ? 300 : 248
        return RejillaFilasIguales.columnas(ancho: max(ancho, minimo), minimo: minimo, espacio: Estilo.espacioTarjeta, maximo: 4)
    }

    // MARK: Lista

    private var tabla: some View {
        let columnas = columnasInventario
        return TablaBrida(tabla: "inventario", columnas: columnas, datos: filas, reciclada: true) { fila in
            // La fila de la lista cambia con el ancho (columnas o subtítulo) y con
            // sus datos: todo eso entra en la clave de igualdad.
            FilaIgualable(clave: AnyHashable([
                fila.id, seleccion == fila.id ? "si" : "no",
                seleccionLote.contains(fila.id) ? "m" : "",
                modoSeleccion ? "sel" : "",
                filasApiladas ? "apilada" : "ancha",
                verTipo ? "tipo" : "", verMotor ? "motor" : "", encendidoOcupado ? "ocupado" : "",
                modalidades(fila), PresentacionRendimiento.de(fila).linea,
                etiquetaEstado(fila), PresentacionTarjetaModelo.memoriaDeLista(fila) ?? "",
                tieneActualizacion(fila) ? "actualizacion" : "",
                PresentacionTarjetaModelo.disco(gestion?.modelo(fila.id)) ?? "",
                PresentacionTarjetaModelo.piezasQueFaltan(gestion?.modelo(fila.id)) ?? "", motivoSinCargar(fila) ?? "",
            ])) {
                filaModelo(fila, columnas: columnas)
            }
            .equatable()
            // Mantener el modificador de foco fuera del contenido igualable:
            // cambiar la fila activa no debe volver a construir la fila completa.
            .filaNavegableBrida(id: fila.id,
                                abrir: { abrirFilaEnfocada(fila) },
                                volver: cerrarFicha,
                                mover: { direccion, foco in moverFocoFila(direccion, foco: foco) },
                                enfocable: false)
            .accessibilityIdentifier("fila-inventario")
            // Igual que la rejilla y Descargas, cada aro lee su propio valor
            // derivado de FocusState. Se aplica fuera de Equatable para que Tab
            // actualice el aro sin reconstruir el body de la fila o la tabla.
            .anilloFocoFilaBrida(id: fila.id, visual: focoVisualFilas)
            .onHover { dentro in
                RegistroArrastreInventario.compartido.alCambiarHover(
                    fila.id, dentro: dentro, cliente: gestion?.clienteLectura)
            }
            .marcoArrastreBrida(fila.id) { id, marco in
                RegistroArrastreInventario.compartido.registrarMarco(id, marco)
            } olvidar: { id in
                RegistroArrastreInventario.compartido.olvidarMarco(id)
            }
        }
        .accessibilityLabel(TextosZona02d.t("inventario.accesible-lista"))
    }

    private func seleccionar(_ fila: FilaModelo) {
        if modoSeleccion {
            if seleccionLote.contains(fila.id) { seleccionLote.remove(fila.id) } else { seleccionLote.insert(fila.id) }
            return
        }
        // El cerrojo también cubre la apertura de la ficha desde la lista.
        guard !loteOcupado else { return }
        seleccion = fila.id
        arriba = fila.id
    }

    /// Casilla de la fila marcada para el lote. No intercepta clics: el botón de
    /// la tarjeta o de la fila sigue alternando la selección debajo de la marca.
    @ViewBuilder
    private func marcaSeleccion(_ fila: FilaModelo) -> some View {
        if seleccionLote.contains(fila.id) {
            // 24 pt y sobre la superficie: la marca de 12 pt se perdía en la esquina.
            IconoPixel(.casillaMarcada, tamano: .grande)
                .foregroundStyle(Estilo.acento)
                .padding(Estilo.espacioControl)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// El nombre de su fila (con su alias, si lo tiene) o el que da el gestor si no está en la lista.
    private func nombreEnMarcha(_ modelo: ModeloEnMarcha) -> String {
        todasLasFilas.first { $0.id == modelo.id }
            .map { AlmacenAliasModelos.compartido.nombreInventario($0.modelo).nombre } ?? modelo.nombre
    }

    /// Abre la ficha de un modelo encendido. Si un filtro lo oculta, se quita: se ha pedido ese.
    private func irAFila(_ id: String) {
        guard !loteOcupado, todasLasFilas.contains(where: { $0.id == id }) else { return }
        if !filas.contains(where: { $0.id == id }) {
            consulta = ""
            facetas = FacetasInventario()
            actualizarFilas()
        }
        seleccion = id
        ancla = AnclaDesplazamiento(id: id, destino: modo)
    }

    // MARK: Filtros por faceta

    private func actualizarRecuentos() {
        let conteo = FiltroInventario.recuentos(ids: modelosDeLaLista.map(\.id), datos: datosFiltroPorId)
        if recuentosFacetas != conteo { recuentosFacetas = conteo }
    }

    /// Captura `--filtro-modalidad=<clave>`: deja esa modalidad elegida para ver los chips.
    private func sembrarFiltroCaptura() {
        guard facetas.estaVacio,
              let clave = ArgumentosCaptura.valor("filtro-modalidad"),
              let modalidad = ModalidadBrida.desdeClave(clave) else { return }
        cambiarFacetas { $0.alternar(.modalidad(modalidad.rawValue)) }
    }

    // MARK: Lote

    /// Las filas van a su sitio nuevo: al cambiar el orden y al cargar un modelo, que sube al principio.
    /// Filtrar mientras se escribe no pasa por aquí.
    private func recolocarFilas(otroOrden: Bool = false) {
        let nuevas = calcularFilas()
        let seSigue = RecolocacionLista.seSigue(de: filas.prefix(RecolocacionLista.aLaVista).map(\.id),
                                                a: nuevas.filas.prefix(RecolocacionLista.aLaVista).map(\.id))
        if otroOrden, !seSigue, nuevas.filas.map(\.id) != filas.map(\.id) {
            // Nada de lo que se ve sigue ahí: se dibuja la lista nueva desde el principio, como al abrir la sección.
            // Mover trescientas filas que no se van a ver moverse tardaba casi medio segundo.
            vezLista += 1
            tanda = 1
            return ponerFilas(nuevas)
        }
        MovimientoBrida.animar(MovimientoBrida.movimiento(.estandar, reducir: reducirMovimiento || !seSigue || MovimientoBrida.desdeTeclado)) {
            ponerFilas(nuevas)
        }
    }

    /// Datos de origen nuevos: rehace los índices, refiltra, recuenta y quita de
    /// la selección lo que ya no existe.
    private func datosCambiaron() {
        reconstruirIndice()
        reordenar()
        recolocarFilas()
        actualizarRecuentos()
        let seleccion = SeleccionInventario.conciliar(seleccionLote, existentes: Set(todasLasFilas.map(\.id)))
        if seleccionLote != seleccion { seleccionLote = seleccion }
    }

    /// Tras el lote, la selección queda en lo que falló, se canceló o quedó sin
    /// efecto: el resto sale de ella.
    private func alCambiarLote() {
        guard let lote, case .terminado = lote.fase else { return }
        seleccionLote = Set(lote.resultados
            .filter { $0.estado == .fallido || $0.estado == .cancelado || $0.estado == .sinEfecto }
            .map { $0.elemento.id })
    }

    private var tituloConfirmacionFlujo: String {
        flujo?.solicitud.map { TextosZona02d.t("inventario.confirmar-accion-con", "\($0.operacion.titulo)") } ?? TextosZona02d.t("inventario.confirmar-accion")
    }

    private var confirmandoLote: Bool {
        if case .lista? = lote?.fase { return true }
        return false
    }

    /// Lanza el lote sobre la selección completa, también la que el filtro oculta.
    private func iniciarLote(_ operacion: OperacionLote) {
        // Cerrojo compartido: ni el lote ni las acciones de una sola acción
        // pueden correr en paralelo sobre la gestión del disco.
        guard let gestionDisco = gestion, !(lote?.ocupado ?? false), !gestionDisco.ocupado else { return }
        let elementos = todasLasFilas
            .filter { seleccionLote.contains($0.id) }
            .map { ElementoLote(id: $0.id, nombre: AlmacenAliasModelos.compartido.nombreInventario($0.modelo).nombre) }
        guard !elementos.isEmpty else { return }
        var destino: String?
        if operacion.requiereDestino {
            guard let carpeta = GestionAcciones.elegirCarpeta(
                prompt: operacion == .mover ? TextosZona02d.t("inventario.mover-aqui") : TextosZona02d.t("inventario.respaldar-aqui"),
                mensaje: TextosZona02d.cantidad(elementos.count, uno: "inventario.elegir-destino-uno", varios: "inventario.elegir-destino-otros"),
                inicio: operacion == .mover ? gestionDisco.raizModelos : nil) else { return }
            destino = carpeta.path
        }
        let motor = MotorLoteInventarioReal(almacen: almacen, gestion: gestionDisco, favoritos: favoritos,
                                            filas: todasLasFilas, origenes: origenPorId)
        let nuevo = LoteInventario(motor: motor)
        lote = nuevo
        Task { await nuevo.preparar(operacion, elementos: elementos, destino: destino) }
    }

    // MARK: Acciones de carga

    /// Veredicto de `capacidad` para la fila; sin lectura de capacidad no hay permiso
    /// de carga.
    private func capacidadDe(_ fila: FilaModelo) -> ModeloCapacidad? {
        almacen.capacidad.valor?.modelos.first { $0.id == fila.id }
    }

    /// Menú contextual de la tarjeta y de la fila: abrir, cargar, parar, reiniciar y la ficha.
    private func menuDe(_ fila: FilaModelo) -> [AccionMenuBrida] {
        let estado = almacen.estadoDeCarga(fila.modelo)
        let cargado = estado.estaCargado
        let enCurso = estado.enCurso
        var acciones = [
            AccionMenuBrida(titulo: TextosZona02d.t("inventario.abrir-en-ventana")) {
                gestorFichas.abrir(IdFichaModelo(origen: .inventario, id: fila.id,
                                                 titulo: fila.modelo.nombreVisible))
            }
        ]
        if fila.cargaManual, !enCurso, cargado || EncendidoModelo.sinPesos(gestion?.sinMedir(de: fila.id)) == nil {
            acciones.append(AccionMenuBrida(titulo: cargado ? TextosZona02d.t("estudio.video.reiniciar") : TextosZona02d.t("inventario.cargar"),
                                            habilitada: !encendidoOcupado) {
                accionDeCarga(cargado ? .reiniciar : .cargar, fila: fila)
            })
        }
        if fila.cargaManual, cargado, !enCurso {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.parar"), habilitada: !encendidoOcupado) {
                accionDeCarga(.liberar, fila: fila)
            })
        }
        if TrabajarConModelo.disponible, almacen.modelosConversacion.contains(fila.modelo.idBackend) {
            acciones.append(AccionMenuBrida(titulo: TextosZona02c.t("trabajar.con-el")) {
                TrabajarConModelo.abrir(fila.modelo.idBackend, terminal: preferencias.terminal, estado: secciones, cliente: almacen.cliente)
            })
        }
        acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.actualizaciones-boton")) { abrirActualizaciones(fila) })
        if let repo = fila.repoBorrable {
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.eliminar-del-disco"), destructiva: true) {
                porBorrar = RepositorioPorBorrar(repo: repo)
            })
        } else if let gestion {
            let libre = !gestion.ocupado
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.respaldar"), habilitada: libre) {
                Task { await GestionAcciones.respaldar(fila, gestion) }
            })
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.mover"), habilitada: libre) {
                Task { await GestionAcciones.mover(fila, gestion) }
            })
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.mostrar-en-finder"), habilitada: libre) {
                Task { await GestionAcciones.mostrarEnFinder(fila, gestion) }
            })
            acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("inventario.eliminar-del-disco"), destructiva: true, habilitada: libre) {
                Task { await GestionAcciones.eliminar(fila, gestion) }
            })
        }
        return acciones
    }

    /// Abre la gestión de actualizaciones de UN modelo.
    private func abrirActualizaciones(_ fila: FilaModelo) {
        modeloActualizaciones = fila.id
        hojaActualizaciones = true
    }

    /// Prepara la acción y abre la hoja de confirmación; la firma y el seguimiento
    /// del trabajo los lleva `FlujoAccionesModelo`.
    private func accionDeCarga(_ operacion: OperacionModelo, fila: FilaModelo) {
        // Una acción por vez: la que está en curso manda y no se sustituye a media preparación.
        if let flujo, flujo.fase != .inactivo { return }
        // Tampoco durante un lote: dos progresos sobre el mismo inventario se confunden.
        if lote?.ocupado == true { return }
        let flujo = FlujoAccionesModelo(almacen: almacen, modelo: fila.modelo)
        self.flujo = flujo
        Task { await flujo.preparar(operacion) }
    }

    /// Progresión de columnas de la tabla. El ancho es el del contenido, no el
    /// de la ventana: el inspector lo reduce al abrirse. Con letra grande las
    /// columnas crecen, así que caben menos.
    private var anchoTabla: CGFloat { Estilo.anchoEnPlano(ancho) / Estilo.escalaLetra }
    private var filasApiladas: Bool { ColumnasInventarioVista.apiladas(ancho: anchoTabla) }
    private var verTipo: Bool { ColumnasInventarioVista.muestraTipo(ancho: anchoTabla) }
    private var verMotor: Bool { ColumnasInventarioVista.muestraMotor(ancho: anchoTabla) }

    /// Lo que dice la insignia de la fila.
    private func etiquetaEstado(_ fila: FilaModelo) -> String {
        TextosZona02c.etiquetaCarga(almacen.estadoDeCarga(fila.modelo), servicio: fila.esServicioEnMarcha)
    }

    /// Columnas de la lista: nombre, tipo, motor, memoria, estado y la acción de la fila.
    /// Disco y rendimiento viven en la ficha, no en la tabla.
    private var columnasInventario: [ColumnaTabla<ColumnaInventario>] {
        var columnas: [ColumnaTabla<ColumnaInventario>] = [
            ColumnaTabla(.modelo, TextosZona02d.t("comun.modelo"), ancho: .flexible(minimo: 160)),
        ]
        func fijo(_ columna: ColumnasInventarioVista.Repartida) -> AnchoColumnaTabla {
            .fijo(ColumnasInventarioVista.ancho(columna, tabla: anchoTabla))
        }
        if verTipo { columnas.append(ColumnaTabla(.tipo, TextosZona02d.t("plan-catalogo.tipo"), ancho: fijo(.tipo))) }
        if verMotor { columnas.append(ColumnaTabla(.motor, TextosZona02d.t("comun.motor"), ancho: fijo(.motor))) }
        if !filasApiladas {
            columnas.append(ColumnaTabla(.memoria, TextosZona02d.t("comun.memoria"), ancho: fijo(.memoria), alineacion: .fin))
            // Una cifra pegada a la derecha y un estado a la izquierda se leían como una sola cosa.
            columnas.append(ColumnaTabla(.separacion, "", ancho: .fijo(4)))
        }
        columnas.append(ColumnaTabla(.estado, TextosZona02d.t("harness.columna-estado"), ancho: fijo(.estado)))
        columnas.append(ColumnaTabla(.accion, "", ancho: .fijo(ColumnasInventarioVista.anchoAccion),
                                     alineacion: .fin))
        return columnas
    }

    private nonisolated enum ColumnaInventario: Hashable, Sendable {
        case modelo, tipo, motor, memoria, separacion, estado, accion
    }

    private func filaModelo(_ fila: FilaModelo, columnas: [ColumnaTabla<ColumnaInventario>]) -> some View {
        let inicioFila = CACurrentMediaTime()
        defer { MedidorTecladoBrida.registrarFilaConstruida(inicio: inicioFila) }
        let elegida = seleccion == fila.id
        let marcada = seleccionLote.contains(fila.id)
        return FilaConAroFocoBrida(enfocada: false,
                                   accion: { seleccionar(fila) }) {
            FilaTablaBrida(tabla: "inventario", columnas: columnas) { columna in
                celdaInventario(fila, columna.clave).medirContenidoTabla()
            }
            .padding(.vertical, 6)
            .background {
                // La fila del inspector y la marcada para el lote se distinguen:
                // el tinte de acento es solo de la selección del lote.
                if marcada {
                    Estilo.forma(.control).fill(Estilo.acento.opacity(0.10)).padding(.horizontal, -Estilo.espacioControl)
                }
            }
            .fondoDeFila(elegida && !marcada, vuelo: .alrededor(Estilo.espacioControl, vertical: 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Cada fila es un `Button`, ya parada nativa de Tab; las flechas recorren la lista.
        // Ni el foco ni la fila activa se leen aquí: la fila no debe recalcularse al moverlos.
        .overlay(alignment: .leading) {
            if marcada { Rectangle().fill(Estilo.acento).frame(width: 2).offset(x: -Estilo.espacioControl) }
        }
        // Lo que se dice de la fila va antes que su acción: si la envolviera, el botón se anunciaría con el nombre del modelo.
        .accessibilityLabel([
            AlmacenAliasModelos.compartido.nombreInventario(fila.modelo).nombre, etiquetaEstado(fila),
            TextosZona02d.t("inventario.acc-motor", "\(PresentacionEvento.motorPresentado(fila.resumen.motorActual) ?? TextosZona02d.t("inventario.sin-asignar"))"),
            tipoConocido(fila).map { TextosZona02d.t("inventario.acc-tipo", $0) },
            PresentacionTarjetaModelo.memoriaDicha(fila),
            PresentacionRendimiento.de(fila).linea,
            PresentacionTarjetaModelo.disco(gestion?.modelo(fila.id)),
            PresentacionTarjetaModelo.piezasQueFaltan(gestion?.modelo(fila.id)),
            tieneActualizacion(fila) ? TextosZona02d.t("inventario.actualizacion-disponible-minuscula") : nil,
            motivoSinCargar(fila),
            marcada ? TextosZona02d.t("inventario.marcado-para-lote") : nil,
        ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(elegida || marcada ? [.isSelected] : [])
        .accessibilityHint(TextosZona02d.t("inventario.arrastrar-finder"))
        // La acción vive encima de la fila: un botón dentro de otro botón no recibe clics.
        // Con la primera línea de la fila y hasta el final de su regla.
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) { EnDosTiempos { accionRapida(fila) } }
        .menuContextualBrida(menuDe(fila))
        .tooltipBrida("\(AlmacenAliasModelos.compartido.nombreInventario(fila.modelo).nombre) · \(subtitulo(fila))")
    }

    /// Acción de la fila: cargar el modelo parado y parar el cargado. Mientras
    /// carga, la columna Estado ya lo dice y aquí no se repite.
    @ViewBuilder
    private func accionRapida(_ fila: FilaModelo) -> some View {
        let estado = almacen.estadoDeCarga(fila.modelo)
        if fila.cargaManual, !estado.estaCargado, !estado.enCurso {
            let encendido = encendido(fila)
            // En la fila cabe el verbo; lo que se apaga lo dice la línea bajo el nombre, y otra vez antes de confirmar.
            Button(TextosZona02d.t("inventario.cargar")) { accionDeCarga(.cargar, fila: fila) }
                .buttonStyle(.bridaSecundario)
                .disabled(!encendido.puedeCargar || encendidoOcupado)
                .fixedSize()
                .tooltipBrida(encendido.apaga.isEmpty ? nil : encendido.titulo(""))
                .accessibilityLabel(EtiquetasAccionesModelo.cargar(fila.modelo.nombreVisible, apagando: encendido.apaga))
        } else if fila.cargaManual, estado.estaCargado {
            Button(TextosZona02d.t("inventario.parar")) { accionDeCarga(.liberar, fila: fila) }
                .buttonStyle(.bridaSecundario)
                .disabled(encendidoOcupado)
                .fixedSize()
                .tooltipBrida(encendidoOcupado ? TextosZona02c.t("modelo.encendido.lote") : nil)
                .accessibilityLabel(EtiquetasAccionesModelo.liberar(fila.modelo.nombreVisible))
        } else if let arreglo = arreglo(fila) {
            let titular = fila.modelo.nombreVisible
            // En la fila cabe el verbo; la pieza que se instala la dice el motivo, bajo el nombre.
            Button(fila.ejecucion?.estado == .faltaMotor && fila.ejecucion?.lote == nil ? TextosZona02d.t("comun.instalar") : arreglo.titulo,
                   action: arreglo.accion)
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .accessibilityLabel("\(arreglo.titulo): \(titular)")
        }
    }

    /// Por qué la fila no ofrece «Cargar» ni «Parar», lo tiene apagado o qué se apaga con él: la misma frase que la tarjeta.
    private func motivoSinCargar(_ fila: FilaModelo) -> String? {
        if fila.esServicioEnMarcha { return EncendidoModelo.servicio }
        let estado = almacen.estadoDeCarga(fila.modelo)
        guard !estado.estaCargado, !estado.enCurso else { return nil }
        let encendido = encendido(fila)
        return encendido.puedeCargar && encendido.apaga.isEmpty ? nil : encendido.motivo
    }

    @ViewBuilder
    private func celdaInventario(_ fila: FilaModelo, _ clave: ColumnaInventario) -> some View {
        switch clave {
        case .modelo:
            // Alineación superior: la línea base de la celda es la de su primer texto, no la del icono.
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                if modoSeleccion {
                    // Casilla de la selección del lote junto al nombre, no en la esquina.
                    IconoPixel(seleccionLote.contains(fila.id) ? .casillaMarcada : .casillaVacia)
                        .foregroundStyle(seleccionLote.contains(fila.id) ? Estilo.acento : Estilo.textoSecundario)
                        .accessibilityHidden(true)
                }
                IconoModelo(id: fila.modelo.id, tamano: densidad.ladoIcono, nombre: fila.modelo.nombre)
                    // Sin esto el nombre se apoya en el borde inferior del logo.
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Estilo.espacioMicro }
                    .medirContenidoTabla()
                VStack(alignment: .leading, spacing: 2) {
                    let nombre = AlmacenAliasModelos.compartido.nombreInventario(fila.modelo)
                    HStack(spacing: Estilo.espacioMicro) {
                        Text(nombre.nombre)
                            .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(fila.modelo.nombre)
                        // La precisión y el formato distinguen variantes del
                        // mismo nombre base: sin la insignia, dos filas se ven
                        // iguales en la tabla.
                        ForEach(nombre.insignias, id: \.self) { insignia in
                            EtiquetaDatoModelo(insignia)
                        }
                    }
                    if apiladaOSinTipo, !subtitulo(fila).isEmpty {
                        Text(subtitulo(fila))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(filasApiladas ? 2 : 1).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let motivo = motivoSinCargar(fila) {
                        Text(motivo)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .tipo:
            Text(tipoConocido(fila) ?? "")
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        case .motor:
            let motor = PresentacionEvento.motorPresentado(fila.resumen.motorActual) ?? ""
            Text(motor)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(motor)
        case .memoria:
            Text(PresentacionTarjetaModelo.memoriaDeLista(fila) ?? "")
                .font(Estilo.mono(12)).monospacedDigit()
                .foregroundStyle(fila.modelo.ramGib == nil ? Estilo.textoSecundario : Estilo.texto)
                .lineLimit(1)
                .tooltipBrida(PresentacionTarjetaModelo.memoriaDicha(fila))
        case .separacion:
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        case .estado:
            HStack(spacing: Estilo.espacioControl) {
                ChipEstadoModelo(fila: fila)
                iconoActualizacion(fila)
            }
        case .accion:
            // La pinta `accionRapida` encima de la fila; aquí solo se reserva su columna.
            Color.clear.frame(height: 1)
        }
    }

    /// Sin columna Tipo (o con la fila apilada) el tipo y el motor van bajo el nombre.
    private var apiladaOSinTipo: Bool { filasApiladas || !verTipo }

    // MARK: Actualización

    /// El backend declara una actualización para esta fila (estado «actualizacion»).
    private func tieneActualizacion(_ fila: FilaModelo) -> Bool {
        actualizaciones.modelo(id: fila.modelo.id)?.estado == "actualizacion"
    }

    private func actualizacionTooltip(_ ma: ModeloActualizacion) -> String {
        guard let disponible = ma.disponible else { return TextosZona02d.t("inventario.actualizacion-disponible") }
        if ma.origen == "civitai", let version = disponible.versionId {
            return TextosZona02d.t("inventario.nueva-version", "\(version)")
        }
        if let revision = disponible.revision {
            return TextosZona02d.t("inventario.revision-disponible", "\(String(revision.prefix(10)))")
        }
        return TextosZona02d.t("inventario.actualizacion-disponible")
    }

    /// Solo el icono: la nota de versión completa vive en la ficha, bajo «Más detalles».
    @ViewBuilder
    private func iconoActualizacion(_ fila: FilaModelo) -> some View {
        if let ma = actualizaciones.modelo(id: fila.modelo.id), ma.estado == "actualizacion" {
            IconoPixel(.desactualizado)
                .foregroundStyle(Estilo.estadoTrabajando)
                .tooltipBrida(actualizacionTooltip(ma))
                .accessibilityLabel(TextosZona02d.t("inventario.actualizacion-disponible"))
        }
    }

    /// Segunda línea de la fila: el tipo cuando no hay columna Tipo; tipo y
    /// motor cuando no caben, y la memoria con la fila apilada. Nunca repite una columna visible.
    private func subtitulo(_ fila: FilaModelo) -> String {
        let motor = verMotor ? nil : PresentacionEvento.motorPresentado(fila.resumen.motorActual)
        let memoria = filasApiladas ? PresentacionTarjetaModelo.memoriaDeLista(fila) : nil
        return [tipoConocido(fila), motor, memoria].compactMap { $0 }.joined(separator: " · ")
    }

    /// Qué es el modelo, o nada si nadie lo ha declarado.
    private func tipoConocido(_ fila: FilaModelo) -> String? {
        claveModalidad(fila) == nil ? nil : modalidades(fila)
    }
}

extension FilaModelo {
    /// Un modelo o un servicio la usa por dentro: no se abre ni se enciende por su cuenta.
    var esPieza: Bool { ejecucion?.estado == .pieza }

    /// Tiene lo que llena su tarjeta: cuánta memoria pide y a qué velocidad va.
    var tieneMedidas: Bool { memoriaVisibleGib != nil && PresentacionRendimiento.de(self).origen != .sinDato }
}

/// En la rejilla, las tarjetas con medidas van juntas y las que casi no tienen datos, detrás: en la misma fila medirían
/// igual y quedaría media tarjeta en blanco. En la lista manda el orden elegido.
enum RepartoTarjetasInventario {
    static func repartir(_ filas: [FilaModelo], enRejilla: Bool) -> (filas: [FilaModelo], conMedidas: Int) {
        guard enRejilla else { return (filas, filas.count) }
        let completas = filas.filter(\.tieneMedidas)
        return (completas + filas.filter { !$0.tieneMedidas }, completas.count)
    }
}

/// Progresión de columnas de la tabla del Inventario.
///
/// La tabla conserva lo que decide: nombre, tipo, motor, memoria, estado y la
/// acción. La memoria se queda cuando ya no caben el tipo ni el motor. Disco y
/// rendimiento completos pasan a la ficha. Los umbrales se
/// miden sobre el ancho del contenido, que el inspector reduce.
enum ColumnasInventarioVista {
    enum Repartida { case tipo, motor, memoria, estado }

    /// En una ventana grande, lo que sobra se reparte entre todas: si se lo queda el nombre, el resto de la fila cae lejos de él.
    static func ancho(_ columna: Repartida, tabla: CGFloat) -> CGFloat {
        let (base, parte): (CGFloat, CGFloat) = switch columna {
        case .tipo: (116, 0.26)
        case .motor: (112, 0.22)
        case .memoria: (92, 0.08)
        case .estado: (92, 0.18)
        }
        return (base + max(0, tabla - 1_000) * parte).rounded()
    }

    /// Ancho reservado a la acción de la fila: «Cargar», «Parar», «Descargar» o «Instalar».
    static let anchoAccion: CGFloat = 104
    /// Por debajo de este ancho la fila se reparte en dos líneas.
    static func apiladas(ancho: CGFloat) -> Bool { ancho < 620 }
    static func muestraTipo(ancho: CGFloat) -> Bool { ancho >= 880 }
    static func muestraMotor(ancho: CGFloat) -> Bool { ancho >= 780 }
}

/// Copy del estado vacío del Inventario. Nombra lo que oculta las filas: una
/// búsqueda sin resultados no se arregla borrando «el texto» si lo que filtra
/// es una faceta, ni al revés.
enum MensajeInventarioVacio {
    static func texto(hayTexto: Bool, hayFacetas: Bool) -> String {
        switch (hayTexto, hayFacetas) {
        case (true, true):
            return TextosZona02d.t("inventario.vacio-busqueda-filtros")
        case (true, false):
            return TextosZona02d.t("inventario.vacio-busqueda")
        case (false, true):
            return TextosZona02d.t("inventario.vacio-filtros")
        case (false, false):
            return TextosZona02d.t("inventario.vacio-filtro")
        }
    }
}
