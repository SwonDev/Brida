//
//  AlmacenBenchmarks.swift — flujo de `benchmark-ejecutar` de benchmarks
//
//  La preparación no ejecuta nada: solo pide la huella y la previsión. La
//  ejecución exige que la persona confirme esa huella en la hoja. El trabajo se
//  consulta solo mientras está activo y el observador se cancela al salir de la
//  pantalla. Ningún temporizador en reposo, ningún benchmark lanzado por abrir
//  la sección.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseBenchmark: Sendable, Equatable {
    case inicial, preparando, esperandoConfirmacion, ejecutando, listo, aplazado, cancelado, error
}

struct MedidaDisponibleBenchmark: Sendable, Equatable, Identifiable {
    let id: String
    let titulo: String
}

/// Vista mínima del trabajo; se construye desde los DTO del backend.
struct JobBenchmark: Sendable, Equatable {
    let jobId: String
    let estado: EstadoTrabajo
    let progreso: ProgresoTrabajo?
    let cancelable: Bool
    /// Motivo que publica el backend cuando aplaza la medición. Nunca se cuenta
    /// como medición hecha.
    let aplazado: String?

    init(jobId: String, estado: EstadoTrabajo, progreso: ProgresoTrabajo?,
         cancelable: Bool, aplazado: String? = nil) {
        self.jobId = jobId
        self.estado = estado
        self.progreso = progreso
        self.cancelable = cancelable
        self.aplazado = aplazado
    }

    var fueAplazado: Bool {
        guard let aplazado else { return false }
        return !aplazado.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@Observable
@MainActor
final class AlmacenBenchmarks {
    let acciones = AccionesEnVuelo()
    /// Almacén de la sección Motores: el flujo de la ficha y la vista ven la misma medida.
    static let compartido = AlmacenBenchmarks()
    let ejecutor: any EjecutorBackend
    let firmador: any FirmadorConfirmacionesBrida
    /// Aviso de fin de benchmark. Inyectable: crear el centro de avisos en
    /// pruebas sin bundle lanza una excepción de UserNotifications.
    private let avisar: @Sendable (TipoAvisoBrida, String) async -> Void

    var fase: FaseBenchmark = .inicial
    var modelos: [String] = []
    /// Motores del catálogo que pueden servir al modelo elegido.
    private(set) var motoresTexto: [String] = []
    private(set) var compatiblesPorModelo: [String: [String]] = [:]
    var motores: [String] { compatiblesPorModelo[modelo] ?? motoresTexto }
    var modelo: String = "" { didSet { invalidarPreparacionSiCambio(oldValue != modelo) } }
    var motor: String = "" { didSet { invalidarPreparacionSiCambio(oldValue != motor) } }
    var medidas: [String] = ["ttft", "prefill", "decode", "memoria"] {
        didSet { invalidarPreparacionSiCambio(oldValue != medidas) }
    }
    var perfil: String = "completo" { didSet { invalidarPreparacionSiCambio(oldValue != perfil) } }
    var longitudesPrompt: [Int] = [1024, 8192] {
        didSet { invalidarPreparacionSiCambio(oldValue != longitudesPrompt) }
    }
    var profundidadesGeneracion: [Int] = [8192] {
        didSet { invalidarPreparacionSiCambio(oldValue != profundidadesGeneracion) }
    }
    /// `nil` deja el contexto del catálogo; si se elige, viaja a la huella.
    var contexto: Int? {
        didSet { invalidarPreparacionSiCambio(oldValue != contexto) }
    }
    /// La marca de concurrencia del backend: mide aunque otro modelo responda.
    var concurrente: Bool = false {
        didSet { invalidarPreparacionSiCambio(oldValue != concurrente) }
    }
    private(set) var configuracionPendiente = false

    nonisolated static var medidasDisponibles: [MedidaDisponibleBenchmark] {
        [
            MedidaDisponibleBenchmark(id: "ttft", titulo: TextosZona02a.t("zona02a.almacenbenchmarksswift.017")),
            MedidaDisponibleBenchmark(id: "prefill", titulo: TextosZona02a.t("zona02a.almacenbenchmarksswift.018")),
            MedidaDisponibleBenchmark(id: "decode", titulo: TextosZona02a.t("zona02a.almacenbenchmarksswift.001")),
            MedidaDisponibleBenchmark(id: "memoria", titulo: TextosZona02a.t("zona02a.almacenbenchmarksswift.002"))
        ]
    }
    nonisolated static let longitudesPromptPermitidas = [1024, 8192, 32768, 131072]
    nonisolated static let profundidadesGeneracionPermitidas = [0, 8192, 32768, 131072, 245760]
    nonisolated static let contextosPermitidos = [4096, 8192, 16384, 32768, 65536, 131072]

    var preparacion: RespuestaBenchmark?
    var trabajo: JobBenchmark?
    var resultado: EjecucionBenchmark?
    var historial: RespuestaHistorialBenchmark?
    var filtroModelo: String = ""
    var filtroMotor: String = ""
    var filtroModalidadTrabajo: String = ""
    var filtroEstadoTrabajo: String = ""
    /// Hasta cuatro job_id para comparar.
    var seleccionados: [String] = []
    var errorTexto: String?
    /// Motivo del aplazamiento cuando el trabajo terminó aplazado. Se limpia al
    /// preparar o lanzar un benchmark nuevo.
    var aplazadoTexto: String?

    private(set) var observador: Task<Void, Never>?
    @ObservationIgnored let presencia = PresenciaDeVista()
    /// Espera entre lecturas del trabajo; las pruebas la acortan.
    @ObservationIgnored var intervaloObservacion: Duration = .seconds(2)
    private var lanzando = false
    /// Preparación en vuelo: quien la pide espera a esta tarea en vez de recibir un «no se pudo preparar».
    private var tareaPreparacion: Task<Void, Never>?
    private var modeloEnVuelo: String?

    private func invalidarPreparacionSiCambio(_ cambio: Bool) {
        guard cambio, (fase == .esperandoConfirmacion || fase == .preparando) else { return }
        preparacion = nil
        fase = .inicial
        configuracionPendiente = true
    }

    init(
        ejecutor: any EjecutorBackend = BackendProcessRunner(),
        firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
        avisar: @escaping @Sendable (TipoAvisoBrida, String) async -> Void = { tipo, id in
            await NotificacionesBrida.compartidas.avisar(tipo: tipo, id: id)
        }
    ) {
        self.ejecutor = ejecutor
        self.firmador = firmador
        self.avisar = avisar
    }

    /// Modalidades que mide este benchmark. Un modelo de imagen con un motor
    /// de música no es una pareja medible, aunque el backend acepte prepararla.
    nonisolated static let modalidadesTexto: Set<String> = ["texto", "codigo", "multimodal"]

    /// Catálogo cerrado: solo modelos y motores que ya conoce la app, y solo los
    /// de la modalidad del benchmark. El motor por defecto es uno que el backend
    /// declara para el modelo elegido, nunca el primero del catálogo completo.
    func cargarCatalogo(modelos filas: [FilaModelo], motores catalogo: [MotorCatalogo]) {
        let textos = Self.filasDeTexto(filas.filter { $0.ejecucion?.ejecutable != false })
        let deTexto = catalogo.filter { Self.esDeTexto($0.modalidadesDeclaradas) }.map(\.id).sorted()
        // Un catálogo anterior sin modalidades no puede filtrar: se conserva todo.
        let sinClasificar = catalogo.allSatisfy { $0.modalidadesDeclaradas.isEmpty }
        let disponibles = deTexto.isEmpty && sinClasificar ? catalogo.map(\.id).sorted() : deTexto
        var compatibles: [String: [String]] = [:]
        for fila in textos {
            let declarados = fila.modelo.motores + [fila.modelo.motor].compactMap { $0 }
            let propios = disponibles.filter(declarados.contains)
            compatibles[fila.modelo.id] = disponibles.isEmpty ? []
                : (propios.isEmpty ? disponibles : propios)
        }
        motoresTexto = disponibles
        compatiblesPorModelo = compatibles
        modelos = textos.map(\.modelo.id).sorted()
        habituales = Dictionary(textos.compactMap { fila in
            (fila.modelo.motorElegido ?? fila.modelo.motor).map { (fila.modelo.id, $0) }
        }, uniquingKeysWith: { primero, _ in primero })
        if !modelos.contains(modelo) {
            modelo = EleccionModelo.preferido(modelos, cargados: Set(textos.filter(\.modelo.activo).map(\.modelo.id))) ?? ""
        }
        ajustarMotor()
    }

    /// Motor con el que funciona cada modelo en este Mac: el que tiene sentido medir primero.
    private var habituales: [String: String] = [:]

    /// Si el motor elegido no sirve al modelo, se elige el que usa de costumbre o el primero que sí.
    /// Se llama al cambiar de modelo; nunca deja una pareja imposible.
    func ajustarMotor() {
        guard !motores.contains(motor) else { return }
        motor = habituales[modelo].flatMap { motores.contains($0) ? $0 : nil } ?? motores.first ?? ""
    }

    func alternarMedida(_ medida: String) {
        guard Self.medidasDisponibles.contains(where: { $0.id == medida }) else { return }
        if medidas.contains(medida) {
            guard medidas.count > 1 else { return }
            medidas.removeAll { $0 == medida }
        } else {
            let seleccionadas = Set(medidas).union([medida])
            medidas = Self.medidasDisponibles.map(\.id).filter(seleccionadas.contains)
        }
    }

    func alternarLongitudPrompt(_ tokens: Int) {
        guard Self.longitudesPromptPermitidas.contains(tokens) else { return }
        alternar(tokens, en: &longitudesPrompt)
    }

    func alternarProfundidadGeneracion(_ tokens: Int) {
        guard Self.profundidadesGeneracionPermitidas.contains(tokens) else { return }
        alternar(tokens, en: &profundidadesGeneracion)
    }

    private func alternar(_ valor: Int, en seleccion: inout [Int]) {
        if seleccion.contains(valor) {
            guard seleccion.count > 1 else { return }
            seleccion.removeAll { $0 == valor }
        } else {
            seleccion.append(valor)
            seleccion.sort()
        }
    }

    nonisolated static func filasDeTexto(_ filas: [FilaModelo]) -> [FilaModelo] {
        let conTexto = filas.filter { !modalidadesTexto.isDisjoint(with: $0.modalidades) }
        // Un backend que aún no clasifica no debe dejar la pantalla vacía.
        return conTexto.isEmpty ? filas : conTexto
    }

    nonisolated static func esDeTexto(_ modalidades: [String]) -> Bool {
        !modalidadesTexto.isDisjoint(with: modalidades)
    }

    /// Solo capturas: garantiza que el modelo y el motor sembrados aparezcan en
    /// los menús aunque el catálogo real no los publique.
    func sembrarCaptura(modelo id: String, motor motorId: String) {
        if !modelos.contains(id) { modelos.append(id) }
        var opciones = motoresTexto
        if !opciones.contains(motorId) { opciones.append(motorId) }
        motoresTexto = opciones.sorted()
        var propios = compatiblesPorModelo[id] ?? motoresTexto
        if !propios.contains(motorId) { propios.append(motorId) }
        compatiblesPorModelo[id] = propios.sorted()
        modelo = id
        motor = motorId
    }

    // MARK: - Lecturas

    /// Solo lectura: devuelve la huella y la previsión del backend. Si ya hay una preparación en vuelo,
    /// se une a ella (no es un error); si hay una medida activa, su seguimiento no se toca.
    func preparar() async {
        if let enVuelo = tareaPreparacion {
            await enVuelo.value
            // Una preparación en vuelo de este mismo modelo basta; si era de otro, se prepara este.
            if modeloEnVuelo == modelo { return }
        }
        guard !lanzando, !modelo.isEmpty, !motor.isEmpty else { return }
        if let trabajo, !Self.esTerminal(trabajo.estado) { return }
        let tarea = Task { await self.prepararAhora() }
        tareaPreparacion = tarea
        modeloEnVuelo = modelo
        await withTaskCancellationHandler {
            await tarea.value
        } onCancel: {
            tarea.cancel()
        }
        tareaPreparacion = nil
        modeloEnVuelo = nil
    }

    private func prepararAhora() async {
        let modeloPreparado = modelo
        let motorPreparado = motor
        let medidasPreparadas = medidas
        let perfilPreparado = perfil
        let longitudesPreparadas = longitudesPrompt
        let profundidadesPreparadas = medidas.contains("decode") ? profundidadesGeneracion : []
        let contextoPreparado = contexto
        let concurrentePreparado = concurrente
        fase = .preparando
        errorTexto = nil
        aplazadoTexto = nil
        preparacion = nil
        trabajo = nil
        // El resultado anterior no puede seguir pareciendo el de esta medición.
        resultado = nil
        configuracionPendiente = false
        do {
            let respuesta = try await ejecutor.ejecutar(
                .benchmarkEjecutar,
                jsonStdin: try EntradaBenchmark(
                    modeloId: modeloPreparado, motor: motorPreparado,
                    medidas: medidasPreparadas, perfil: perfilPreparado,
                    longitudesPrompt: longitudesPreparadas,
                    profundidadesGeneracion: profundidadesPreparadas.isEmpty ? nil : profundidadesPreparadas,
                    contexto: contextoPreparado,
                    concurrente: concurrentePreparado ? true : nil
                ).datosJSON()
            )
            let preparada = try JSONDecoder().decode(RespuestaBenchmark.self, from: respuesta.datos)
            guard modelo == modeloPreparado, motor == motorPreparado, medidas == medidasPreparadas,
                  perfil == perfilPreparado, longitudesPrompt == longitudesPreparadas,
                  contexto == contextoPreparado, concurrente == concurrentePreparado,
                  (medidas.contains("decode") ? profundidadesGeneracion : []) == profundidadesPreparadas else {
                configuracionPendiente = true
                fase = .inicial
                return
            }
            preparacion = preparada
            fase = .esperandoConfirmacion
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Ejecuta SOLO con la huella que entregó la preparación.
    func confirmar(confirmacion humana: ConfirmacionHumana?) async {
        guard !lanzando, fase == .esperandoConfirmacion,
              let actual = preparacion, let huella = actual.confirmacion?.huella,
              actual.confirmacion?.confirmado != true else { return }
        let modeloConfirmado = modelo
        let motorConfirmado = motor
        let medidasConfirmadas = medidas
        let perfilConfirmado = perfil
        let longitudesConfirmadas = longitudesPrompt
        let profundidadesConfirmadas = medidas.contains("decode") ? profundidadesGeneracion : []
        let contextoConfirmado = contexto
        let concurrenteConfirmado = concurrente
        lanzando = true
        defer { lanzando = false }
        errorTexto = nil
        guard let firma = try? await firmador.firmar(
            accion: AccionFirmableBrida.benchmarkEjecutar.rawValue, huella: huella,
            confirmacion: humana
        ) else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksswift.003")
            fase = .error
            return
        }
        guard fase == .esperandoConfirmacion,
              preparacion?.confirmacion?.huella == huella,
              modelo == modeloConfirmado, motor == motorConfirmado,
              medidas == medidasConfirmadas, perfil == perfilConfirmado,
              longitudesPrompt == longitudesConfirmadas, contexto == contextoConfirmado,
              concurrente == concurrenteConfirmado,
              (medidas.contains("decode") ? profundidadesGeneracion : []) == profundidadesConfirmadas else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksswift.004")
            fase = .error
            return
        }
        do {
            let respuesta = try await ejecutor.ejecutar(
                .benchmarkEjecutar,
                jsonStdin: try EntradaBenchmark(
                    modeloId: modeloConfirmado, motor: motorConfirmado, medidas: medidasConfirmadas,
                    huella: huella, confirmado: true, perfil: perfilConfirmado,
                    longitudesPrompt: longitudesConfirmadas,
                    profundidadesGeneracion: profundidadesConfirmadas.isEmpty ? nil : profundidadesConfirmadas,
                    contexto: contextoConfirmado,
                    concurrente: concurrenteConfirmado ? true : nil,
                    firma: firma
                ).datosJSON()
            )
            let aceptada = try JSONDecoder().decode(RespuestaBenchmark.self, from: respuesta.datos)
            // Sin identificador de trabajo no hay medida que observar: se dice por qué y no se
            // deja la pantalla en «ejecutando» sin nada que seguir.
            guard let jobId = aceptada.jobId else {
                errorTexto = Self.motivoSinTrabajo(aceptada)
                fase = .error
                return
            }
            preparacion = aceptada
            trabajo = JobBenchmark(
                jobId: jobId, estado: Self.estadoInicial(aceptada.estado),
                progreso: aceptada.progreso, cancelable: aceptada.cancelable
            )
            fase = .ejecutando
            iniciarObservador()
        } catch {
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Consulta puntual del trabajo; no crea sondeo en reposo.
    func consultar() async {
        guard let jobId = trabajo?.jobId else { return }
        do {
            let respuesta = try await ejecutor.ejecutar(.trabajoEstado(jobId), jsonStdin: nil)
            if !respuesta.esUnTrabajoAcabadoMal { try respuesta.comprobarSalida() }
            let estado = try JSONDecoder().decode(RespuestaTrabajo.self, from: respuesta.datos)
            let motivoAplazado = Self.motivo(estado.aplazado)
            trabajo = JobBenchmark(jobId: jobId, estado: estado.estado,
                                   progreso: estado.progreso,
                                   cancelable: estado.cancelable ?? false,
                                   aplazado: motivoAplazado)
            if Self.esTerminal(estado.estado) {
                observador = nil   // acaba solo: cancelarlo cortaría la lectura que viene ahora, que es suya
                if motivoAplazado != nil {
                    // Un aplazamiento nunca se presenta como medición hecha.
                    aplazadoTexto = motivoAplazado
                    resultado = nil
                    fase = .aplazado
                } else if estado.estado == .completado {
                    ReproductorSonidos.compartido.reproducir(.benchmarkTerminado)
                    Task { await avisar(.benchmarkTerminado, modelo) }
                    await cargarHistorial(seleccionar: jobId)
                    fase = .listo
                } else if estado.estado == .cancelado {
                    resultado = nil
                    aplazadoTexto = nil
                    fase = .cancelado
                } else {
                    // Fallido o error sin motivo de aplazamiento cierran el
                    // flujo; nunca dejan la pantalla en «ejecutando».
                    errorTexto = Self.textoTerminal(estado)
                    resultado = nil
                    aplazadoTexto = nil
                    fase = .error
                }
            }
        } catch {
            // Se ha dejado de mirar: la medida sigue y no ha fallado nada.
            guard !Task.isCancelled else { return }
            errorTexto = Self.texto(error)
            fase = .error
            detenerObservador()
        }
    }

    /// «Benchmark» desde la ficha: prepara la medida del modelo y la lanza. El clic en
    /// «Benchmark» es la confirmación humana: se firma la huella que devuelve la preparación.
    /// Si la tarea se cancela tras preparar, la medida no se lanza.
    func lanzarDesdeFicha(modelo id: String, inventario: [FilaModelo],
                          motores catalogo: [MotorCatalogo]) async {
        cargarCatalogo(modelos: inventario, motores: catalogo)
        guard modelos.contains(id) else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksswift.006")
            fase = .error
            return
        }
        modelo = id
        ajustarMotor()
        // Sin motor declarado (catálogo de motores aún no cargado) no hay medida posible:
        // se dice, en lugar de salir en silencio como si se hubiera lanzado.
        guard !motor.isEmpty else {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksswift.007")
            fase = .error
            return
        }
        // Una medida activa conserva su seguimiento: no se prepara otra encima ni se reemplaza su estado.
        if let trabajo, !Self.esTerminal(trabajo.estado) {
            errorTexto = TextosZona02a.t("zona02a.almacenbenchmarksswift.008")
            return
        }
        await preparar()
        guard fase == .esperandoConfirmacion, let huella = preparacion?.confirmacion?.huella else {
            if fase != .error, !Task.isCancelled {
                errorTexto = errorTexto ?? TextosZona02a.t("zona02a.almacenbenchmarksswift.009")
                fase = .error
            }
            return
        }
        guard !Task.isCancelled else { return }
        await confirmar(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.benchmarkEjecutar.rawValue, huella: huella))
    }

    func cancelar() async {
        guard trabajo?.cancelable == true, let jobId = trabajo?.jobId else { return }
        await acciones.unaVez(jobId) { await cancelar(jobId) }
    }

    private func cancelar(_ jobId: String) async {
        do {
            let respuesta = try await ejecutor.ejecutar(.trabajoCancelar(jobId), jsonStdin: nil)
            if !respuesta.esUnTrabajoAcabadoMal { try respuesta.comprobarSalida() }
            let estado = try JSONDecoder().decode(RespuestaTrabajo.self, from: respuesta.datos)
            trabajo = JobBenchmark(jobId: jobId, estado: estado.estado,
                                   progreso: estado.progreso,
                                   cancelable: estado.cancelable ?? false)
            fase = .cancelado
            // Cancelar deja el estado limpio: sin preparación pendiente, sin
            // resultado inventado y sin tarea observando.
            detenerObservador()
            resultado = nil
            aplazadoTexto = nil
            preparacion = nil
        } catch {
            errorTexto = Self.texto(error)
        }
    }

    /// Recarga el historial y, si se pide, selecciona la ejecución de ese job.
    /// Una ejecución nueva sustituye a la anterior; nunca se queda la vieja.
    func cargarHistorial(seleccionar jobId: String? = nil) async {
        errorTexto = nil
        do {
            let respuesta = try await ejecutor.ejecutar(.benchmarkHistorial, jsonStdin: nil)
            try respuesta.comprobarSalida()
            let leido = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: respuesta.datos)
            historial = leido
            let completadas = leido.ejecuciones.filter { $0.estado == "completado" && !$0.fueAplazada }
            if let jobId {
                // Si el backend aún no publicó la fila, no se muestra una vieja
                // como si fuera la nueva: se limpia y se dirá sin dato.
                resultado = completadas.first { $0.jobId == jobId }
            } else if resultado == nil {
                // Se prefiere la primera ejecución completada que no fue aplazada.
                resultado = completadas.first
            }
        } catch {
            guard !Task.isCancelled else { return }   // la pantalla ya pide otra
            errorTexto = Self.texto(error)
        }
    }

    /// Al volver, una medida que seguía en marcha se vuelve a seguir.
    func alAparecer() {
        guard fase == .ejecutando, observador == nil, let trabajo, !Self.esTerminal(trabajo.estado) else { return }
        iniciarObservador()
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            while let self, !Task.isCancelled {
                do { try await Task.sleep(for: self.intervaloObservacion) } catch { return }
                await self.consultar()
                if self.trabajo.map({ Self.esTerminal($0.estado) }) ?? true { break }
            }
        }
    }

    // MARK: - Comparación

    var ejecucionesFiltradas: [EjecucionBenchmark] {
        var resultado = historial?.ejecuciones ?? []
        if !filtroModelo.isEmpty { resultado = resultado.filter { $0.modelo == filtroModelo } }
        if !filtroMotor.isEmpty { resultado = resultado.filter { $0.motor == filtroMotor } }
        return resultado
    }

    /// Jobs de todas las modalidades, con su estado real. No se limita a las
    /// medidas de texto de `benchmark-ejecutar`.
    var trabajosFiltrados: [TrabajoHistorialBenchmark] {
        var resultado = historial?.trabajos ?? []
        if !filtroModalidadTrabajo.isEmpty {
            resultado = resultado.filter { ($0.modalidad ?? "") == filtroModalidadTrabajo }
        }
        if !filtroEstadoTrabajo.isEmpty {
            resultado = resultado.filter { $0.estado == filtroEstadoTrabajo }
        }
        return resultado
    }

    var modalidadesTrabajo: [String] {
        Array(Set((historial?.trabajos ?? []).compactMap(\.modalidad))).sorted()
    }

    var estadosTrabajo: [String] {
        Array(Set((historial?.trabajos ?? []).map(\.estado))).sorted()
    }

    /// Agrupación por versión publicada: una serie por modelo · motor · versión
    /// · cuantización, conservando el orden de aparición del historial.
    var gruposPorVersion: [(clave: String, ejecuciones: [EjecucionBenchmark])] {
        var orden: [String] = []
        var porClave: [String: [EjecucionBenchmark]] = [:]
        for ejecucion in ejecucionesFiltradas {
            if porClave[ejecucion.claveVersion] == nil { orden.append(ejecucion.claveVersion) }
            porClave[ejecucion.claveVersion, default: []].append(ejecucion)
        }
        return orden.map { ($0, porClave[$0] ?? []) }
    }

    var comparadas: [EjecucionBenchmark] {
        let porId = Dictionary(uniqueKeysWithValues: (historial?.ejecuciones ?? []).map { ($0.id, $0) })
        return seleccionados.compactMap { porId[$0] }
    }

    /// Motivo legible de un aplazamiento; `nil` si el trabajo no fue aplazado.
    static func motivo(_ aplazado: AplazadoTrabajo?) -> String? {
        guard let motivo = aplazado?.motivo.trimmingCharacters(in: .whitespacesAndNewlines),
              !motivo.isEmpty else { return nil }
        return motivo
    }

    func alternarSeleccion(_ id: String) {
        if seleccionados.contains(id) {
            seleccionados.removeAll { $0 == id }
        } else if seleccionados.count < 4 {
            seleccionados.append(id)
        }
    }

    // MARK: - Utilidades puras

    static func texto(_ error: Error) -> String {
        if let error = error as? ErrorBackend {
            switch error {
            case let .fallo(codigo, mensaje): return ErrorLegible.legible(codigo: codigo, mensaje: mensaje)
            case let .datosNoValidos(mensaje): return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.almacenbenchmarksswift.011")
            }
        }
        return ErrorLegible.causa(error)
    }

    static func esTerminal(_ estado: EstadoTrabajo) -> Bool {
        [.completado, .fallido, .cancelado, .error].contains(estado)
    }

    /// Motivo que el backend dio al no lanzar la medida; nunca un aviso vacío.
    static func motivoSinTrabajo(_ respuesta: RespuestaBenchmark) -> String {
        if case let .fallo(codigo, mensaje) = respuesta.error, !mensaje.isEmpty {
            return ErrorLegible.legible(codigo: codigo, mensaje: mensaje)
        }
        return TextosZona02a.t("zona02a.almacenbenchmarksswift.012")
    }

    /// Mensaje de un final sin medición. El error del backend manda; si no
    /// llegó, se nombra el estado sin inventar una causa.
    static func textoTerminal(_ estado: RespuestaTrabajo) -> String {
        if case let .fallo(codigo, mensaje) = estado.error, !mensaje.isEmpty {
            return ErrorLegible.legible(codigo: codigo, mensaje: mensaje)
        }
        switch estado.estado {
        case .fallido: return TextosZona02a.t("zona02a.almacenbenchmarksswift.013")
        case .cancelado: return TextosZona02a.t("zona02a.almacenbenchmarksswift.014")
        case .error: return TextosZona02a.t("zona02a.almacenbenchmarksswift.015")
        default: return TextosZona02a.t("zona02a.almacenbenchmarksswift.016")
        }
    }

    private static func estadoInicial(_ texto: String) -> EstadoTrabajo {
        EstadoTrabajo(rawValue: texto) ?? .aceptado
    }
}
