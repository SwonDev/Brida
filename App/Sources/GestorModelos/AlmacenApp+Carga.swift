//
//  AlmacenApp+Carga.swift — lecturas vivas e hidratación segura
//
//  La instantánea se decodifica y se ensambla FUERA del hilo principal; solo las
//  asignaciones finales vuelven al actor principal. Los datos guardados nunca se
//  presentan como actuales: mientras se muestra una instantánea el indicador
//  sigue encendido, y si la lectura viva falla se dice por qué y cuándo se guardó.
//

import Foundation
import GestorModelosCore
import OSLog

private let registroEscriturasInstantanea = Logger(
    subsystem: IdentidadBrida.aplicacion, category: "instantaneas-sqlite")

/// Caja `Sendable` del aviso de catálogo. El centro de notificaciones entrega en
/// el hilo principal y la invalidación se ejecuta en `AlmacenApp` (@MainActor).
final class AvisoCatalogoBrida: @unchecked Sendable {
    weak var almacen: AlmacenApp?
}

/// Resultado del trabajo pesado de hidratación. Todos sus campos son `Sendable`:
/// cruza del hilo de fondo al actor principal sin usar `@unchecked Sendable`.
struct InstantaneaPreparada: Sendable {
    let instantanea: InstantaneaLayout
    let estado: RespuestaEstadoApp?
    let motores: RespuestaMotores?
    let actividad: RespuestaActividad?
    let salud: SaludInicio?
    let fuentes: FuentesInventario?
    let filas: [FilaModelo]?
    let datosPanel: DatosPanel?
}

extension AlmacenApp {

    // MARK: - Fallos de escritura de la instantánea

    /// Firma de un fallo de escritura para el log: la de SQLite si la hay.
    nonisolated static func firmaDeFallo(_ error: Error) -> String {
        (error as? AlmacenInstantaneasSQLite.ErrorAlmacen)?.detalle.firma ?? String(describing: error)
    }

    /// Un fallo al guardar o borrar la instantánea ya no se traga: queda en el
    /// log con su firma y, si una prueba inyectó un recogedor, se le entrega.
    func avisarFalloDeEscritura(_ operacion: String, _ firma: String) {
        registroEscriturasInstantanea.error(
            "No se pudo \(operacion, privacy: .public) la instantánea: \(firma, privacy: .public)")
        registrarErrorDeEscritura?(firma)
    }

    // MARK: - Lecturas vivas

    public func cargarInicio() async {
        generacionInicio += 1
        let generacion = generacionInicio
        if inicio.valor == nil { inicio.fase = .cargando } else { inicio.refrescando = true }
        inicio.detalle = nil
        do {
            // Las cuatro lecturas son independientes. En serie sus latencias se
            // sumaban y el primer contenido de Inicio en frío superaba el
            // segundo. En paralelo el coste es la más lenta.
            async let estadoTarea = publicarEstado()
            async let motoresTarea = motoresRecientes.nueva { [cliente] in try await cliente.motores() }
            async let harnessesTarea = cliente.harnesses()
            async let actividadTarea = cliente.actividad()
            async let medidasTarea: Void = leerMedidas()
            let estado = try await estadoTarea
            let (motores, harnesses, actividad) = try await (motoresTarea, harnessesTarea, actividadTarea)
            await medidasTarea
            registrarLectura()
            registrarLectura()
            registrarLectura()

            let disco = try? lector.disco()
            let vigilante = try? lector.vigilante()
            let lecturaAlmacenamientos = LecturaAlmacenamientos.leer(con: lector)
            // El resumen de avisos del vigilante se publica al leerlos, sin sondeo.
            if AvisosSistemaBrida.disponible {
                await NotificacionesBrida.compartidas.sincronizarVigilante(vigilante)
            }
            guard generacion == generacionInicio else { return }
            pruebas = (try? lector.pruebas()) ?? []

            almacenamientos = lecturaAlmacenamientos
            let fuentes = FuentesInicio(
                motores: motores, harnesses: harnesses, actividad: actividad, disco: disco,
                vigilante: vigilante, almacenamientos: lecturaAlmacenamientos.inventario)
            ultimasFuentesInicio = fuentes
            inicio.valor = componerInicio(fuentes, estado: estadoVigente ?? estado)
            await rehacerPanelInicio()
            guard generacion == generacionInicio else { return }
            let marca = MarcaFrescura.desde(
                texto: estado.capturado, fuente: "modelos-control \(estado.fuente)", tipo: .lecturaViva)
            inicio.marca = marca
            // Que no haya modelos no deja vacío Inicio, y no lo dice esta lectura: lo dice el Inventario.
            inicio.fase = fase(para: marca)
            confirmarVivo(&inicio)
            MedicionArranque.registrar("datos-listos", seccion: "inicio", origen: "vivo")

            actualizarInstantanea { snap in
                snap.estado = EstadoAppSeguroDTO(estado)
                snap.motores = MotoresSeguroDTO(motores)
                snap.harnesses = HarnessesSeguroDTO(harnesses)
                snap.actividad = ActividadSeguroDTO(actividad)
                snap.medidas = medidas
                snap.pruebas = pruebas
            }
        } catch {
            guard generacion == generacionInicio else { return }
            aplicarFalloVivo(&inicio, error: error)
        }
    }

    public func cargarInventario() async { await cargarInventario(conLoReciente: false) }

    /// `conLoReciente` da por bueno lo que otra sección acaba de leer. Al pedir «Actualizar» se pregunta todo.
    func cargarInventario(conLoReciente: Bool) async {
#if !BRIDA_SIN_CAPTURAS
        // Con la semilla de volumen (solo capturas y medición) la lista es la que pidió
        // la prueba. Una lectura viva que llega después la sustituía por el catálogo real
        // (~21 filas) a mitad de la medición y la invalidaba.
        if SemillaCapturaVolumen.incluye("inventario"), inventario.valor != nil { return }
#endif
        generacionInventario += 1
        let generacion = generacionInventario
        if inventario.valor == nil { inventario.fase = .cargando } else { inventario.refrescando = true }
        inventario.detalle = nil
        do {
            // Ninguna depende de otra: en fila sumaban sus esperas.
            async let estadoTarea = conLoReciente ? estadoDeAhora() : publicarEstado()
            async let motoresTarea = Self.lectura { try await conLoReciente ? self.motoresDeAhora() : self.cliente.motores() }
            async let capacidadTarea = try? await (conLoReciente ? capacidadDeAhora() : cliente.capacidad())
            async let multimediaTarea = try? await cliente.benchmarkMultimediaDetalle()
            async let ejecutablesTarea = Self.lectura { try await self.cliente.modelosEjecutables().modelos }
            async let medidasTarea: Void = leerMedidas(conLoReciente: conLoReciente)
            // Lo que está cargado ya se ha publicado: la capacidad tarda varias veces más.
            let estado = try await estadoTarea
            let (motoresLeidos, capacidad, multimedia) = await (motoresTarea, capacidadTarea, multimediaTarea)
            let ejecutablesLeidos = await ejecutablesTarea
            let (motores, ejecutables) = (try? motoresLeidos.get(), try? ejecutablesLeidos.get())
            await medidasTarea
            if motores != nil { registrarLectura() }
            if capacidad != nil { registrarLectura() }
            if multimedia != nil { registrarLectura() }
            if ejecutables != nil { registrarLectura() }
            guard generacion == generacionInventario else { return }
            let historial = (try? lector.pruebas()) ?? []
            pruebas = historial
            let fuentes = FuentesInventario(
                estado: estado, motores: motores?.motores ?? [], capacidad: capacidad,
                multimedia: multimedia, medidas: medidas, pruebas: historial,
                lectura: estadoMedidas.lectura, ejecutables: ejecutables ?? [],
                fichasVinculadas: FichasVinculadas.leer().fichas)
            ultimasFuentesInventario = fuentes
            let filas = InventarioModelos.construir(fuentes)
            // Sin alguna de las lecturas que también traen modelos, una lista vacía no dice que no haya ninguno.
            if filas.isEmpty {
                _ = try motoresLeidos.get()
                _ = try ejecutablesLeidos.get()
            }
#if !BRIDA_SIN_CAPTURAS
            // Con la semilla de volumen la lectura viva no reemplaza la lista.
            if SemillaCapturaVolumen.incluye("inventario") { return }
#endif
            let marca = MarcaFrescura.desde(
                texto: estado.capturado, fuente: "modelos-control \(estado.fuente)", tipo: .lecturaViva)
            inventario.valor = filas
            // El inventario es el conjunto completo de modelos; se indexa y se
            // retiran los que ya no están.
            let modelosSpotlight = ElementoSpotlightBrida.modelos(filas)
            Task { await IndexadorSpotlightBrida.compartido.actualizar(.modelo, elementos: modelosSpotlight) }
            inventario.marca = marca
            inventario.fase = filas.isEmpty ? .vacio : fase(para: marca)
            confirmarVivo(&inventario)
            await rehacerPanelInicio()
            guard generacion == generacionInventario else { return }
            MedicionArranque.registrar("datos-listos", seccion: "inventario", origen: "vivo")

            actualizarInstantanea { snap in
                snap.estado = EstadoAppSeguroDTO(estado)
                if let motores { snap.motores = MotoresSeguroDTO(motores) }
                snap.capacidad = capacidad
                snap.multimedia = multimedia
                snap.ejecutables = ejecutables
                snap.medidas = medidas
                snap.pruebas = historial
            }
        } catch {
            guard generacion == generacionInventario else { return }
            aplicarFalloVivo(&inventario, error: error)
            await rehacerPanelInicio()
        }
    }

    /// El panel de Inicio sale de varias lecturas que acaban en cualquier orden: siempre se rehace con lo último de todas.
    /// Si algo cambia mientras se compone, manda la composición que se pidió después.
    func rehacerPanelInicio() async {
        guard let salud = inicio.valor else { return }
        let generacion = pedirPanelInicio()
        let (modelos, pruebas, medidas, enMarcha, almacenamiento) = (
            LecturaModelos(inventario), pruebas, medidas, enMarcha, nombreAlmacenamiento)
        let panel = await Task.detached(priority: .userInitiated) {
            DatosPanel.construir(salud: salud, modelos: modelos, pruebas: pruebas, medidas: medidas,
                                 enMarcha: enMarcha, nombreAlmacenamiento: almacenamiento)
        }.value
        ponerPanelInicio(panel, generacion: generacion)
    }

    private static func lectura<Valor: Sendable>(_ leer: @MainActor () async throws -> Valor) async -> Result<Valor, any Error> {
        do { return .success(try await leer()) } catch { return .failure(error) }
    }

    func leerMedidas(conLoReciente: Bool = false) async {
        if conLoReciente, let medidasLeidas, medidasLeidas.duration(to: .now) < LecturaAlEntrar.vigencia { return }
        if let enCurso = lecturaMedidasEnCurso {
            await enCurso.value
            return
        }
        let tarea = Task { await self.leerMedidasAhora() }
        lecturaMedidasEnCurso = tarea
        await tarea.value
        if lecturaMedidasEnCurso == tarea { lecturaMedidasEnCurso = nil }
    }

    private func leerMedidasAhora() async {
        let previa = estadoMedidas.snapshot
        estadoMedidas = .cargando(previa: previa)
        do {
            estadoMedidas = .resultado(try await cliente.medidas())
            medidasLeidas = .now
        } catch {
            estadoMedidas = .error(Self.texto(error), previa: previa)
        }
    }

    // MARK: - Frescura

    /// Quita la procedencia de instantánea solo cuando el dato vivo se ha aplicado.
    func confirmarVivo<V>(_ estado: inout EstadoSeccionDatos<V>) {
        estado.refrescando = false
        estado.desdeInstantanea = false
        estado.errorInstantanea = nil
        estado.horaInstantanea = nil
    }

    /// Un fallo sobre datos guardados NO los convierte en actuales: siguen
    /// señalados como de la última sesión y se muestra el motivo. Una
    /// cancelación no es un fallo de lectura: al volver se relee.
    func aplicarFalloVivo<V>(_ estado: inout EstadoSeccionDatos<V>, error: Error) {
        estado.refrescando = false
        guard estado.desdeInstantanea else {
            estado.fase = .error(Self.texto(error))
            estado.detalle = String(describing: error)
            return
        }
        if Self.esCancelacion(error) {
            estado.errorInstantanea = nil
        } else {
            estado.errorInstantanea = Self.texto(error)
            estado.detalle = String(describing: error)
            estado.fase = .obsoleto
        }
    }

    static func esCancelacion(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let runner = error as? RunnerError, case .cancelado = runner { return true }
        return Task.isCancelled
    }

    /// Publica el resumen de avisos del vigilante al arrancar, aunque la persona
    /// no llegue a abrir Inicio. La deduplicación la hace el publicador.
    func sincronizarAvisosVigilante() async {
        guard AvisosSistemaBrida.disponible else { return }
        await NotificacionesBrida.compartidas.sincronizarVigilante(try? lector.vigilante())
    }

    // MARK: - Hidratación en segundo plano

    /// No hace trabajo en el hilo principal: lee y decodifica el JSON, reconstruye
    /// las respuestas del contrato y ensambla los modelos de vista en segundo plano.
    func hidratarDesdeInstantanea() async {
        guard !instantaneaBorrada else { return }
        let almacen = cacheLayout
        let almacenAlmacenamiento = cacheAlmacenamiento
        let lector = lector
        let ahora = ahora
        let (preparada, almacenamiento) = await Task.detached(priority: .userInitiated) {
            (
                Self.prepararInstantanea(almacen: almacen, lector: lector, ahora: ahora),
                almacenAlmacenamiento.leer()
            )
        }.value
        guard !Task.isCancelled, !instantaneaBorrada else { return }
        if let preparada { aplicarInstantanea(preparada) }
        if let almacenamiento { aplicarInstantaneaAlmacenamiento(almacenamiento.0, guardada: almacenamiento.1) }
    }

    nonisolated static func prepararInstantanea(
        almacen: InstantaneaLayoutAlmacen,
        lector: any LectorArchivosLocales,
        ahora: @Sendable () -> Date
    ) -> InstantaneaPreparada? {
        guard let datos = almacen.leerDatos(), let snap = almacen.decodificar(datos) else { return nil }
        let estado = snap.estado?.respuesta()
        let motores = snap.motores?.respuesta()
        let actividad = snap.actividad?.respuesta()
        let harnesses = snap.harnesses?.respuesta()
        let pruebas = snap.pruebas ?? []
        let medidas = snap.medidas

        var salud: SaludInicio?
        if let estado, let motores, let actividad, let harnesses {
            salud = EnsambladorSalud.construir(
                estado: estado, motores: motores, harnesses: harnesses,
                actividad: actividad,
                disco: try? lector.disco(), vigilante: try? lector.vigilante(),
                medidas: medidas, pruebas: pruebas, lecturaMedidas: .correcta,
                almacenamientos: LecturaAlmacenamientos.leer(con: lector).inventario)
        }
        var fuentes: FuentesInventario?
        var filas: [FilaModelo]?
        if let estado {
            let construidas = FuentesInventario(
                estado: estado, motores: motores?.motores ?? [], capacidad: snap.capacidad,
                multimedia: snap.multimedia, medidas: medidas, pruebas: pruebas, lectura: .correcta,
                ejecutables: snap.ejecutables ?? [], fichasVinculadas: FichasVinculadas.leer().fichas)
            fuentes = construidas
            filas = InventarioModelos.construir(construidas)
        }
        let datosPanel = salud.map {
            // Una lista vacía de otro día no dice que hoy no haya modelos.
            DatosPanel.construir(salud: $0, modelos: filas.map { $0.isEmpty ? .leyendo : .leidos($0) } ?? .leyendo,
                                 pruebas: pruebas, medidas: medidas)
        }
        return InstantaneaPreparada(
            instantanea: snap, estado: estado, motores: motores, actividad: actividad,
            salud: salud, fuentes: fuentes, filas: filas, datosPanel: datosPanel)
    }

    /// Solo asignaciones: el trabajo caro ya ocurrió fuera del main.
    private func aplicarInstantanea(_ preparada: InstantaneaPreparada) {
        let snap = preparada.instantanea
        ultimaInstantanea = snap
        let hora = snap.guardada
        if let pruebasGuardadas = snap.pruebas { pruebas = pruebasGuardadas }
        if let medidasGuardadas = snap.medidas { estadoMedidas = .cargando(previa: medidasGuardadas) }

        if let motoresGuardados = preparada.motores {
            motoresCatalogo.valor = motoresGuardados
            motoresCatalogo.marca = MarcaFrescura.desde(
                texto: motoresGuardados.capturado, fuente: "modelos-control motores", tipo: .lecturaViva)
            motoresCatalogo.fase = motoresGuardados.motores.isEmpty ? .vacio : .listo
            marcarInstantanea(&motoresCatalogo, hora: hora, seccion: "motores")
        }
        if let capturado = snap.harnesses?.capturado,
           let instancias = snap.harnesses?.instancias.compactMap({ $0.instancia() }) {
            harnesses.valor = Self.ordenarInstancias(instancias)
            harnesses.marca = Self.marca(capturado, fuente: "modelos-control harnesses")
            harnesses.fase = (harnesses.valor?.isEmpty ?? true) ? .vacio : .listo
            marcarInstantanea(&harnesses, hora: hora, seccion: "harnesses")
        }
        if let perfilesGuardados = snap.perfiles?.respuesta() {
            perfiles.valor = perfilesGuardados
            perfiles.fase = perfilesGuardados.perfiles.isEmpty ? .vacio : .listo
            marcarInstantanea(&perfiles, hora: hora, seccion: "perfiles")
        }
        if let estado = preparada.estado {
            ramTotalGib = estado.ramTotalGib
            let marca = MarcaFrescura.desde(
                texto: estado.capturado, fuente: "modelos-control \(estado.fuente)", tipo: .lecturaViva)
            if let salud = preparada.salud {
                inicio.valor = salud
                inicio.marca = marca
                inicio.fase = .listo
                marcarInstantanea(&inicio, hora: hora, seccion: "inicio")
            }
            if let fuentes = preparada.fuentes { ultimasFuentesInventario = fuentes }
#if BRIDA_SIN_CAPTURAS
            let incluirFilas = true
#else
            let incluirFilas = !SemillaCapturaVolumen.incluye("inventario")
#endif
            if let filas = preparada.filas, incluirFilas {
                inventario.valor = filas
                inventario.marca = marca
                inventario.fase = .listo
                marcarInstantanea(&inventario, hora: hora, seccion: "inventario")
            }
        }
        if let datosPanel = preparada.datosPanel { ponerPanelInicio(datosPanel) }
    }

    private func aplicarInstantaneaAlmacenamiento(_ instantanea: InstantaneaAlmacenamiento, guardada: Date) {
        guard let respuesta = instantanea.respuesta(), respuesta.error == .ninguno,
              respuesta.volumen != nil else { return }
        almacenamiento.valor = respuesta
        almacenamiento.marca = Self.marca(respuesta.calculado, fuente: "modelos-control almacenamiento")
        almacenamiento.fase = .obsoleto
        almacenamiento.desdeInstantanea = true
        almacenamiento.refrescando = false
        almacenamiento.errorInstantanea = nil
        almacenamiento.horaInstantanea = guardada
        MedicionArranque.registrar("instantanea-aplicada", seccion: "almacenamiento", origen: "instantanea")
        MedicionArranque.registrar("datos-listos", seccion: "almacenamiento", origen: "instantanea")
    }

    private func marcarInstantanea<V>(_ estado: inout EstadoSeccionDatos<V>, hora: Date, seccion: String) {
        estado.desdeInstantanea = true
        estado.refrescando = false
        estado.errorInstantanea = nil
        estado.horaInstantanea = hora
        MedicionArranque.registrar("instantanea-aplicada", seccion: seccion, origen: "instantanea")
    }

    /// Retira de la instantánea los campos de catálogo y motores antes del refresco.
    /// Conserva perfiles, harnesses y actividad.
    /// Si vence el plazo de espera, retorna y la invalidación pendiente puede completarse después.
    public func invalidarInstantaneaDeCatalogo() async {
        let almacen = cacheLayout
        await invalidarInstantaneaDeCatalogo(leerDelDisco: {
            await Task.detached(priority: .utility) {
                almacen.leerDatos().flatMap { almacen.decodificar($0) }
            }.value
        })
    }

    /// En pruebas se inyecta la lectura para fijar el orden durante el arranque.
    func invalidarInstantaneaDeCatalogo(
        leerDelDisco: () async -> InstantaneaLayout?
    ) async {
        if invalidacionEnCurso {
            invalidacionPendiente = true
            await esperarInvalidacionConPlazo()
            guard !instantaneaBorrada else { return }
            return
        }
        invalidacionEnCurso = true
        defer {
            invalidacionEnCurso = false
            invalidacionPendiente = false
            for id in Array(esperaInvalidacion.keys) { terminarEsperaInvalidacion(id) }
        }

        // Las peticiones que llegan durante la escritura requieren otra pasada para no perder la invalidación.
        repeat {
            invalidacionPendiente = false
            guard !instantaneaBorrada else { break }
            await ejecutarInvalidacionCatalogo(leerDelDisco: leerDelDisco)
            guard !instantaneaBorrada else { break }
        } while invalidacionPendiente
    }

    private func esperarInvalidacionConPlazo() async {
        await withCheckedContinuation { continuacion in
            let id = UUID()
            esperaInvalidacion[id] = continuacion
            timeoutsInvalidacion[id] = Task { [weak self] in
                if let esperarPlazoInvalidacionDePrueba = self?.esperarPlazoInvalidacionDePrueba {
                    await esperarPlazoInvalidacionDePrueba()
                } else {
                    try? await Task.sleep(for: .seconds(3))
                }
                guard !Task.isCancelled else { return }
                self?.terminarEsperaInvalidacion(id)
            }
        }
    }

    private func terminarEsperaInvalidacion(_ id: UUID) {
        guard let continuacion = esperaInvalidacion.removeValue(forKey: id) else { return }
        timeoutsInvalidacion.removeValue(forKey: id)?.cancel()
        continuacion.resume()
    }

    private func ejecutarInvalidacionCatalogo(
        leerDelDisco: () async -> InstantaneaLayout?
    ) async {
        guard !instantaneaBorrada else { return }
        let almacen = cacheLayout
        guard almacen.activa else { return }
        let base: InstantaneaLayout?
        if let enMemoria = ultimaInstantanea {
            base = enMemoria
        } else {
            let leida = await leerDelDisco()
            guard !instantaneaBorrada else { return }
            // Mientras leíamos del disco pudo llegar una lectura viva y dejar
            // una copia más nueva en memoria: esa manda; la base antigua no
            // debe pisar sus perfiles, harnesses ni actividad.
            base = ultimaInstantanea ?? leida
        }
        guard var snap = base else { return }
        let teniaCatalogo = snap.estado != nil || snap.motores != nil || snap.capacidad != nil
            || snap.multimedia != nil || snap.medidas != nil
        guard teniaCatalogo else { return }
        snap.estado = nil
        snap.motores = nil
        snap.capacidad = nil
        snap.multimedia = nil
        snap.ejecutables = nil
        snap.medidas = nil
        snap.guardada = ahora()
        ultimaInstantanea = snap
        generacionInstantanea += 1
        let generacion = generacionInstantanea
        let copia = snap
        if let escritorInstantaneaDePrueba {
            await escritorInstantaneaDePrueba(copia, generacion)
        } else {
            await Task.detached(priority: .utility) { [weak self] in
                do {
                    try await almacen.escribir(copia, generacion: generacion)
                } catch {
                    let firma = AlmacenApp.firmaDeFallo(error)
                    await self?.avisarFalloDeEscritura("guardar", firma)
                }
            }.value
        }
        guard !instantaneaBorrada else { return }
    }

    /// Tras una gestión de disco (eliminar, respaldar, restaurar, mover) la copia
    /// guardada ya no sirve: se invalida y después se relee el catálogo vivo.
    public func cambiarCatalogoDeModelos() async {
        await invalidarInstantaneaDeCatalogo()
        await cargarInventario()
    }

    /// Actualiza la copia en memoria y envía la escritura al actor con una
    /// generación nueva. La codificación ocurre en segundo plano, nunca en el main.
    func actualizarInstantanea(_ cambios: (inout InstantaneaLayout) -> Void) {
        guard !instantaneaBorrada else { return }
        var snap = ultimaInstantanea ?? InstantaneaLayout(guardada: ahora())
        cambios(&snap)
        snap.guardada = ahora()
        ultimaInstantanea = snap
        generacionInstantanea += 1
        let almacen = cacheLayout
        let copia = snap
        let generacion = generacionInstantanea
        Task.detached(priority: .utility) { [weak self] in
            do {
                try await almacen.escribir(copia, generacion: generacion)
            } catch {
                let firma = AlmacenApp.firmaDeFallo(error)
                await self?.avisarFalloDeEscritura("guardar", firma)
            }
        }
    }

    private func fase(para marca: MarcaFrescura) -> FaseSeccion {
        marca.esObsoleta(ahora: ahora()) ? .obsoleto : .listo
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return ErrorLegible.legible(mensaje, respaldo: TextosZona02a.t("zona02a.almacenappcargaswift.001"))
        }
        if let backend = error as? ErrorBackend, case let .datosNoValidos(mensaje) = backend {
            return ErrorLegible.legible(mensaje, respaldo: TextosZona02a.t("zona02a.almacenappcargaswift.002"))
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenappcargaswift.003")
            case .cancelado: return TextosZona02a.t("zona02a.almacenappcargaswift.004")
            case .contratoInvalido: return TextosZona02a.t("zona02a.almacenappcargaswift.005")
            case .codigoSalida(let codigo): return TextosZona02a.t("zona02a.almacenappcargaswift.006", String(describing: (codigo)))
            default: return TextosZona02a.t("zona02a.almacenappcargaswift.007")
            }
        }
        return TextosZona02a.t("zona02a.almacenappcargaswift.002")
    }
}
