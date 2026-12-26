//
//  AlmacenHistorial.swift — lectura del historial unificado de operaciones
//
//  Solo lectura contra el contrato real `historial-operaciones --json`:
//  entradas con id/fecha/tipo/resultado/fuente/detalle/reversible, ordenadas
//  de la más reciente a la más antigua. Filtro por tipo y resultado es puro;
//  la app nunca muta el backend desde esta vista y nunca inventa fuentes.
//

import Foundation
import GestorModelosCore
import Observation

// MARK: - Presentación de tipo y resultado

/// Solo la primera letra en mayúscula; lo demás en minúsculas.
nonisolated func capitalizaPrimera(_ texto: String) -> String {
    let limpio = texto.replacingOccurrences(of: "_", with: " ")
    return limpio.prefix(1).uppercased() + limpio.dropFirst()
}

nonisolated enum HistorialPresentacion {
    /// Etiqueta visible del tipo tal cual del backend; los tipos desconocidos
    /// se muestran capitalizados para no ocultarlos.
    static func etiquetaTipo(_ tipo: String) -> String {
        switch tipo.lowercased() {
        case "descarga": TextosZona02a.t("zona02a.almacenhistorialswift.004")
        case "benchmark": TextosZona02a.t("zona02a.almacenhistorialswift.027")
        case "generacion": TextosZona02a.t("zona02a.almacenhistorialswift.001")
        case "instalacion_motor", "instalacion-motor": TextosZona02a.t("zona02a.almacenhistorialswift.005")
        case "desinstalacion_motor": TextosZona02a.t("historial.tipo.motor-desinstalado")
        case "version_app": TextosZona02a.t("historial.tipo.version-app")
        case "verificacion": TextosZona02a.t("zona02a.almacenhistorialswift.006")
        case "migracion": TextosZona02a.t("zona02a.almacenhistorialswift.007")
        case "recomendaciones": TextosZona02a.t("zona02a.almacenhistorialswift.028")
        case "prueba": TextosZona02a.t("zona02a.almacenhistorialswift.008")
        case "ajuste": TextosZona02a.t("zona02a.almacenhistorialswift.029")
        default: PalabrasServicio.texto(tipo)
        }
    }

    /// Etiqueta visible del resultado; desconocidos se conservan tal cual.
    static func etiquetaResultado(_ resultado: String) -> String {
        switch resultado.lowercased() {
        case "completado": TextosZona02a.t("zona02a.almacenhistorialswift.009")
        case "fallido": TextosZona02a.t("zona02a.almacenhistorialswift.030")
        case "en_curso", "ejecutando", "en curso": TextosZona02a.t("zona02a.almacenhistorialswift.003")
        case "aplazado": TextosZona02a.t("zona02a.almacenhistorialswift.031")
        case "cancelado": TextosZona02a.t("zona02a.almacenhistorialswift.032")
        case "info": TextosZona02a.t("zona02a.almacenhistorialswift.010")
        default: PalabrasServicio.texto(resultado)
        }
    }

    /// Tono de la insignia: el resultado decide el color, nunca el tipo.
    static func tonoResultado(_ resultado: String) -> TonoHistorial {
        switch resultado.lowercased() {
        case "completado": return .activo
        case "fallido": return .error
        case "en_curso", "ejecutando", "en curso", "aplazado": return .trabajando
        case "cancelado": return .desconocido
        case "info": return .info
        default: return .desconocido
        }
    }

    /// El contrato no declara `Reversible`: existe solo para ajuste y
    /// migración, y solo cuando el backend lo declare.
    static func esDeshiabro(_ tipo: String) -> Bool {
        let t = tipo.lowercased()
        return t == "ajuste" || t == "migracion"
    }
}

/// Tono de la insignia; los semánticos viven en la vista, los de esta fuente
/// son puros y no conocen SwiftUI.
nonisolated enum TonoHistorial: String, Sendable, Equatable {
    case activo, trabajando, error, desconocido, info
}

/// Entradas consecutivas idénticas en tipo, asunto, resultado y fuente.
nonisolated struct GrupoHistorial: Identifiable, Sendable, Equatable {
    let clave: String
    let entradas: [EntradaHistorialOperaciones]
    // La clave de agrupación puede repetirse si el mismo asunto vuelve a aparecer
    // después de otra operación; la fila necesita un identificador por grupo.
    var id: String { reciente.id }
    var veces: Int { entradas.count }
    var reciente: EntradaHistorialOperaciones { entradas[0] }
    var antigua: EntradaHistorialOperaciones { entradas[entradas.count - 1] }
}

nonisolated struct SolicitudDeshacerHistorial: Identifiable, Sendable, Equatable {
    let entrada: EntradaHistorialOperaciones
    let reversion: ReversionHistorial
    let preparacion: RespuestaReversionHistorial
    let huella: String
    let accionFirmable: String

    var id: String { entrada.id }
}

// MARK: - Lógica pura

nonisolated enum HistorialEdicion {
    /// Orden newest-first por fecha; fecha desconocida al final; desempate por id.
    static func ordenar(_ entradas: [EntradaHistorialOperaciones]) -> [EntradaHistorialOperaciones] {
        // La fecha de cada entrada se lee una vez, no en cada comparación.
        entradas.map { (entrada: $0, fecha: FormatoNumeros.parsearFecha($0.fecha)) }.sorted { a, b in
            switch (a.fecha, b.fecha) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.entrada.id < b.entrada.id
            }
        }.map(\.entrada)
    }

    /// Lo mismo fuera del hilo principal: el historial puede traer miles.
    @concurrent
    static func ordenarAparte(_ entradas: [EntradaHistorialOperaciones]) async -> [EntradaHistorialOperaciones] {
        ordenar(entradas)
    }

    static func filtrar(_ entradas: [EntradaHistorialOperaciones],
                        tipo: String?, resultado: String?) -> [EntradaHistorialOperaciones] {
        entradas.filter { entrada in
            if let tipo, entrada.tipo != tipo { return false }
            if let resultado, entrada.resultado != resultado { return false }
            return true
        }
    }

    /// Búsqueda por texto sobre lo que la fila muestra: asunto, detalle,
    /// objeto, fuente y los nombres visibles de tipo y resultado.
    static func coincide(_ entrada: EntradaHistorialOperaciones, texto: String) -> Bool {
        let consulta = texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !consulta.isEmpty else { return true }
        let campos = [
            entrada.frase ?? "",
            entrada.titulo,
            entrada.detalle ?? "",
            entrada.objeto ?? "",
            entrada.fuente,
            entrada.id,
            HistorialPresentacion.etiquetaTipo(entrada.tipo),
            HistorialPresentacion.etiquetaResultado(entrada.resultado),
        ]
        return campos.contains { $0.lowercased().contains(consulta) }
    }

    /// Agrupa entradas consecutivas que cuentan lo mismo. El servicio publica cientos
    /// de revisiones seguidas; sin
    /// agrupar, el historial útil desaparece entre copias.
    static func agruparRepetidas(_ entradas: [EntradaHistorialOperaciones]) -> [GrupoHistorial] {
        var acumulado: [(clave: String, entradas: [EntradaHistorialOperaciones])] = []
        for entrada in entradas {
            let clave = [entrada.tipo, entrada.frase ?? entrada.titulo, entrada.resultado, entrada.fuente].joined(separator: "|")
            if let ultimo = acumulado.last, ultimo.clave == clave {
                acumulado[acumulado.count - 1].entradas.append(entrada)
            } else {
                acumulado.append((clave, [entrada]))
            }
        }
        return acumulado.map { GrupoHistorial(clave: $0.clave, entradas: $0.entradas) }
    }

    static func conteoPorTipo(_ entradas: [EntradaHistorialOperaciones]) -> [String: Int] {
        var mapa: [String: Int] = [:]
        for entrada in entradas { mapa[entrada.tipo, default: 0] += 1 }
        return mapa
    }

    static func conteoPorResultado(_ entradas: [EntradaHistorialOperaciones]) -> [String: Int] {
        var mapa: [String: Int] = [:]
        for entrada in entradas { mapa[entrada.resultado, default: 0] += 1 }
        return mapa
    }
}

// MARK: - Almacén (solo lectura)

@Observable
@MainActor
final class AlmacenHistorial {
    enum Fase: Sendable, Equatable {
        case inicial, cargando, listo, error
    }

    var fase: Fase = .inicial
    /// Entradas ya ordenadas por fecha (más reciente primero).
    var entradas: [EntradaHistorialOperaciones] = []
    /// Cuántas hay; nil hasta saberlo o si no se pudo leer.
    var cuantas: Int? { fase == .listo ? entradas.count : nil }
    /// Fecha de la lectura del contrato; la usa la vista para la marca de agua.
    var capturado: String?
    /// `true` cuando el backend recortó el listado (nunca se muestran datos
    /// truncados sin decirlo).
    var truncado: Bool = false
    var detalle: String?

    var filtroTipo: String?
    var filtroResultado: String?
    /// Búsqueda de texto sobre asunto, detalle, objeto, fuente y tipo.
    var busqueda: String = ""
    /// Entradas que la lista muestra; «Mostrar más» sube el límite.
    var limiteVisibles: Int = 40

    // Inspector de trabajo: consulta puntual, nunca sondeo ni cancelación.
    var trabajoDetalleId: String?
    var trabajoDetalle: RespuestaTrabajo?
    var trabajoDetalleError: String?
    var trabajoDetalleFase: FaseTrabajo = .inicial

    // Preparación, confirmación firmada y seguimiento puntual `trabajo`.
    var preparandoReversionId: String?
    var solicitudDeshacer: SolicitudDeshacerHistorial?
    var resultadoReversionId: String?
    var resultadoReversion: String?
    var trabajoReversion: RespuestaTrabajo?
    var ejecutandoReversionId: String?
    private var seguimientoReversion: Task<Void, Never>?

    enum FaseTrabajo: Sendable, Equatable {
        case inicial, cargando, listo, error
    }

    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida

    init(ejecutor: any EjecutorBackend = BackendProcessRunner(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.cliente = BackendCliente(ejecutor: ejecutor)
        self.firmador = firmador
    }

    init(cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida) {
        self.cliente = cliente
        self.firmador = firmador
    }

    /// La injección por semilla no lanza nada: sobrescribe lo que acaba de
    /// leerse para las capturas. No se usa en uso normal.
    func aplicarSemilla(_ entradas: [EntradaHistorialOperaciones], capturado: String?, detalle: String? = nil) {
        self.entradas = HistorialEdicion.ordenar(entradas)
        self.capturado = capturado
        self.truncado = false
        self.detalle = detalle
        self.fase = .listo
        limpiarFiltros()
        cerrarTrabajo()
    }

    func aplicarErrorSemilla(_ detalle: String) {
        self.entradas = []
        self.capturado = nil
        self.truncado = false
        self.detalle = detalle
        self.fase = .error
        limpiarFiltros()
        cerrarTrabajo()
    }

    var entradasFiltradas: [EntradaHistorialOperaciones] {
        HistorialEdicion.filtrar(entradas, tipo: filtroTipo, resultado: filtroResultado)
            .filter { HistorialEdicion.coincide($0, texto: busqueda) }
    }

    var conteoPorTipo: [String: Int] { HistorialEdicion.conteoPorTipo(entradas) }
    var conteoPorResultado: [String: Int] { HistorialEdicion.conteoPorResultado(entradas) }

    /// Tipos y resultados presentes en los datos, en orden de frecuencia.
    var tiposPresentes: [(tipo: String, cantidad: Int)] {
        conteoPorTipo.sorted { a, b in
            a.value > b.value || (a.value == b.value && a.key < b.key)
        }.map { (tipo: $0.key, cantidad: $0.value) }
    }

    var resultadosPresentes: [(resultado: String, cantidad: Int)] {
        conteoPorResultado.sorted { a, b in
            a.value > b.value || (a.value == b.value && a.key < b.key)
        }.map { (resultado: $0.key, cantidad: $0.value) }
    }

    var hayFiltrosActivos: Bool {
        filtroTipo != nil || filtroResultado != nil
            || !busqueda.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func limpiarFiltros() {
        filtroTipo = nil
        filtroResultado = nil
        busqueda = ""
        limiteVisibles = 40
    }

    /// Sube la página en bloques de 40 sin releer el backend.
    func mostrarMas() { limiteVisibles += 40 }

    /// Lectura solo-lectura del contrato unificado; nunca lanza nada.
    func cargar() async {
        // Lo ya leído sigue a la vista mientras llega lo nuevo.
        if entradas.isEmpty { fase = .cargando }
        detalle = nil
        trabajoDetalle = nil
        trabajoDetalleId = nil
        trabajoDetalleError = nil
        trabajoDetalleFase = .inicial
        do {
            let respuesta = try await cliente.historialOperaciones()
            entradas = await HistorialEdicion.ordenarAparte(respuesta.entradas)
            capturado = respuesta.capturado
            truncado = respuesta.truncado
            if let error = respuesta.error, case let .fallo(_, mensaje) = error {
                fase = .error
                detalle = TextosZona02a.t("zona02a.almacenhistorialswift.011", String(describing: (mensaje)))
                return
            }
            fase = .listo
        } catch {
            fase = .error
            detalle = TextosZona02a.t("zona02a.almacenhistorialswift.012", String(describing: (mensajeDeError(error))))
        }
    }

    /// Consulta puntual de un trabajo declarado en una entrada; solo lectura.
    func cargarTrabajo(_ jobId: String) async {
        guard Self.idTrabajoValido(jobId) else {
            trabajoDetalleError = TextosZona02a.t("zona02a.almacenhistorialswift.013")
            trabajoDetalleFase = .error
            return
        }
        trabajoDetalleId = jobId
        trabajoDetalle = nil
        trabajoDetalleError = nil
        trabajoDetalleFase = .cargando
        do {
            let respuesta = try await cliente.estadoTrabajo(jobId: jobId)
            trabajoDetalle = respuesta
            trabajoDetalleFase = .listo
        } catch {
            trabajoDetalleError = mensajeDeError(error)
            trabajoDetalleFase = .error
        }
    }

    func cerrarTrabajo() {
        trabajoDetalleId = nil
        trabajoDetalle = nil
        trabajoDetalleError = nil
        trabajoDetalleFase = .inicial
    }

    func prepararDeshacer(_ entrada: EntradaHistorialOperaciones) async {
        guard entrada.reversible == true, let reversion = entrada.reversibilidad,
              reversion.requiereConfirmacion == true, let verbo = reversion.verbo else {
            informarReversion(entrada.id, TextosZona02a.t("zona02a.almacenhistorialswift.014"))
            return
        }
        preparandoReversionId = entrada.id
        resultadoReversionId = nil
        resultadoReversion = nil
        solicitudDeshacer = nil
        defer { preparandoReversionId = nil }
        do {
            let preparacion: RespuestaReversionHistorial
            if verbo == "autopiloto revertir" {
                // El contrato vigente no tiene preparación separada para esta
                // ruta; usa la huella del plan que publicó el historial.
                guard let huella = reversion.entrada?.confirmacion?.huella, !huella.isEmpty else {
                    informarReversion(entrada.id, TextosZona02a.t("zona02a.almacenhistorialswift.015"))
                    return
                }
                preparacion = RespuestaReversionHistorial(
                    estado: "preparado", de: entrada.detalle,
                    efectos: [reversion.descripcion ?? TextosZona02a.t("zona02a.almacenhistorialswift.016")],
                    confirmacion: HuellaReversionHistorial(huella: huella))
            } else {
                preparacion = try await cliente.prepararReversion(reversion)
            }
            guard preparacion.estado == "preparado", let huella = preparacion.huella, !huella.isEmpty else {
                let causa = preparacion.error?.mensaje ??
                    (preparacion.estado == "no_disponible" ? TextosZona02a.t("zona02a.almacenhistorialswift.017") :
                     TextosZona02a.t("zona02a.almacenhistorialswift.018", String(describing: (preparacion.estado))))
                informarReversion(entrada.id, causa)
                return
            }
            guard let accion = Self.accionFirmable(verbo: verbo, reversion: reversion) else {
                informarReversion(entrada.id, TextosZona02a.t("zona02a.almacenhistorialswift.019"))
                return
            }
            solicitudDeshacer = SolicitudDeshacerHistorial(
                entrada: entrada, reversion: reversion, preparacion: preparacion,
                huella: huella, accionFirmable: accion)
        } catch {
            informarReversion(entrada.id, TextosZona02a.t("zona02a.almacenhistorialswift.020", String(describing: (Self.textoSeguro(error)))))
        }
    }

    func ejecutarDeshacer(_ solicitud: SolicitudDeshacerHistorial,
                          confirmacion humana: ConfirmacionHumana) async {
        guard solicitudDeshacer == solicitud, ejecutandoReversionId == nil,
              humana.autoriza(accion: solicitud.accionFirmable, huella: solicitud.huella) else { return }
        ejecutandoReversionId = solicitud.id
        defer { ejecutandoReversionId = nil }
        resultadoReversionId = solicitud.id
        resultadoReversion = TextosZona02a.t("zona02a.almacenhistorialswift.021")
        do {
            let firma = try await firmador.firmar(
                accion: solicitud.accionFirmable, huella: solicitud.huella, confirmacion: humana)
            guard solicitudDeshacer == solicitud, ejecutandoReversionId == solicitud.id else {
                if resultadoReversionId == solicitud.id {
                    resultadoReversionId = nil
                    resultadoReversion = nil
                }
                return
            }
            resultadoReversion = TextosZona02a.t("zona02a.almacenhistorialswift.022")
            let respuesta = try await cliente.ejecutarReversion(
                solicitud.reversion, huella: solicitud.huella, firma: firma)
            solicitudDeshacer = nil
            if let jobId = respuesta.jobId, !jobId.isEmpty {
                trabajoDetalleId = jobId
                trabajoReversion = nil
                resultadoReversion = TextosZona02a.t("zona02a.almacenhistorialswift.023")
                seguirReversion(jobId)
            } else {
                resultadoReversion = Self.resumen(respuesta)
                if respuesta.estado == "revertido" || respuesta.estado == "completado"
                    || respuesta.estado == "aplicado" || respuesta.estado == "parcial" {
                    await cargar()
                }
            }
        } catch {
            solicitudDeshacer = nil
            informarReversion(solicitud.id, TextosZona02a.t("zona02a.almacenhistorialswift.024", String(describing: (Self.textoSeguro(error)))))
        }
    }

    func cancelarPreparacionDeshacer() {
        solicitudDeshacer = nil
    }

    func reanudarSeguimientoReversion() {
        guard let jobId = trabajoDetalleId, trabajoReversion?.estado != .completado,
              trabajoReversion?.estado != .fallido, trabajoReversion?.estado != .cancelado else { return }
        seguirReversion(jobId)
    }

    func detenerSeguimientoReversion() {
        seguimientoReversion?.cancel()
        seguimientoReversion = nil
    }

    private func seguirReversion(_ jobId: String) {
        detenerSeguimientoReversion()
        seguimientoReversion = Task { [weak self] in
            var fallos = 0
            while !Task.isCancelled {
                do {
                    let estado = try await self?.cliente.estadoTrabajo(jobId: jobId)
                    guard let self, let estado else { return }
                    self.trabajoReversion = estado
                    self.resultadoReversion = Self.resumenTrabajo(estado)
                    if [.completado, .fallido, .cancelado, .error].contains(estado.estado) {
                        if estado.estado == .completado { await self.cargar() }
                        break
                    }
                    fallos = 0
                } catch {
                    fallos += 1
                    self?.resultadoReversion = TextosZona02a.t("zona02a.almacenhistorialswift.025")
                    if fallos >= 8 { break }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.seguimientoReversion = nil
        }
    }

    private func informarReversion(_ id: String, _ mensaje: String) {
        resultadoReversionId = id
        resultadoReversion = mensaje
    }

    private static func accionFirmable(verbo: String, reversion: ReversionHistorial) -> String? {
        switch verbo {
        case "motor-revertir": return AccionFirmableBrida.motorRevertir.rawValue
        case "actualizar-modelo revertir": return AccionFirmableBrida.actualizarModeloRevertir.rawValue
        case "limpieza restaurar": return AccionFirmableBrida.limpiezaRestaurar.rawValue
        case "generaciones restaurar": return AccionFirmableBrida.generacionesRestaurar.rawValue
        case "autopiloto revertir": return AccionFirmableBrida.autopilotoRevertir.rawValue
        case "ajuste":
            guard let nombre = reversion.argumentos?.first,
                  let accion = AccionFirmableBrida.desdeNombre("ajuste.\(nombre)") else { return nil }
            return accion
        default: return nil
        }
    }

    private static func resumen(_ respuesta: RespuestaReversionHistorial) -> String {
        if let error = respuesta.error?.mensaje, !error.isEmpty { return error }
        if respuesta.estado == "no_disponible" { return TextosZona02a.t("historial.reversion.no-disponible") }
        if respuesta.estado == "parcial" {
            return TextosZona02a.t("historial.reversion.parcial", FormatoNumeros.plural(respuesta.restaurados.count, TextosZona02a.t("historial.reversion.elemento-restaurado"), TextosZona02a.t("historial.reversion.elementos-restaurados")), String(respuesta.fallos.count))
        }
        if respuesta.estado == "revertido" {
            let motores = respuesta.motores?.sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value)" }.joined(separator: " · ")
            return motores.map { TextosZona02a.t("historial.migracion.revertida-con", $0) } ?? TextosZona02a.t("historial.migracion.revertida")
        }
        if respuesta.estado == "completado" {
            return TextosZona02a.t("historial.reversion.completada", FormatoNumeros.plural(respuesta.restaurados.count, TextosZona02a.t("historial.reversion.elemento-devuelto"), TextosZona02a.t("historial.reversion.elementos-devuelto")))
        }
        if respuesta.estado == "aplicado" { return TextosZona02a.t("historial.ajuste.aplicado") }
        if respuesta.estado == "aceptado", let jobId = respuesta.jobId {
            return TextosZona02a.t("historial.trabajo.aceptado")
        }
        return TextosZona02a.t("historial.reversion.estado", PalabrasServicio.texto(respuesta.estado))
    }

    private static func resumenTrabajo(_ trabajo: RespuestaTrabajo) -> String {
        let estado = PalabrasServicio.texto(trabajo.estado.rawValue)
        if let progreso = trabajo.progreso, let hechos = progreso.hechos, let total = progreso.total, total > 0 {
            return TextosZona02a.t("zona02a.almacenhistorialswift.026", String(describing: (estado)), String(describing: (FormatoNumeros.entero(hechos))), String(describing: (FormatoNumeros.entero(total))), String(describing: (PalabrasServicio.unidad(progreso.unidad ?? "")))).trimmingCharacters(in: .whitespaces)
        }
        return [estado, trabajo.progreso?.unidad.map { PalabrasServicio.unidad($0) }].compactMap { $0 }.joined(separator: " · ")
    }

    private static func textoSeguro(_ error: Error) -> String {
        String(ErrorLegible.causa(error).replacingOccurrences(of: "\n", with: " ").prefix(240))
    }

    private static func idTrabajoValido(_ valor: String) -> Bool {
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return !valor.isEmpty && valor.count <= 64
            && valor.unicodeScalars.allSatisfy { permitidos.contains($0) }
    }

    private func mensajeDeError(_ error: Error) -> String {
        // Nunca se imprime la ruta interna ni un payload del backend: solo la
        // causa legible; el detalle técnico queda fuera de la vista.
        ErrorLegible.causa(error)
    }
}
