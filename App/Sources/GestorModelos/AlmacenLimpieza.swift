//
//  AlmacenLimpieza.swift — limpieza guiada en la sección Almacenamiento
//
//  La preparación inspecciona el volumen sin selección: cifra espacio,
//  recuperable y la lista de elementos. La persona marca elementos EJECUTABLES
//  (los no ejecutables se muestran con su causa y no se ofertan); «Preparar
//  limpieza» vuelve a llamar con la selección y devuelve la huella que liga la
//  confirmación. La ejecución EXIGE esa huella y nunca ocurre al preparar ni al
//  mostrar la hoja. «Buscar duplicados» lanza el trabajo de verificación de
//  duplicados (local, sin red) y observa su progreso.
//

import Foundation
import GestorModelosCore
import Observation

/// Fases de la lectura de cifras (sin selección).
public enum FaseLimpieza: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    case fallo(String)
}

/// Fases del flujo de preparación/ejecución con huella.
public enum FaseSeleccion: Sendable, Equatable {
    case inactivo
    case preparando
    case listo
    case fallo(String)
}

/// Trabajo de verificación de duplicados.
public struct JobLimpieza: Sendable, Equatable {
    public let jobId: String
    public let estado: EstadoTrabajo
    public let progreso: ProgresoTrabajo?
    public let cancelable: Bool
}

/// Evita desbordamientos si una respuesta defectuosa anuncia tamaños extremos.
func sumarBytesLimpieza(_ valores: [Int?]) -> Int {
    var total = 0
    for valor in valores {
        guard let valor, valor > 0 else { continue }
        let (suma, desbordado) = total.addingReportingOverflow(valor)
        if desbordado { return Int.max }
        total = suma
    }
    return total
}

public enum EstadoBalanceLimpieza: Sendable, Equatable {
    case coincide
    case discrepante
    case sinDatos
}

/// Contrasta lo que ocupaba lo que se quitó con lo que se liberó o acabó en la papelera. Lo omitido y lo que espera a
/// dejar de usarse no cuentan: el resultado ya los nombra.
public struct BalanceLimpieza: Sendable, Equatable {
    public let anunciado: Int?
    public let registrado: Int?

    public var estado: EstadoBalanceLimpieza {
        guard let anunciado, let registrado else { return .sinDatos }
        // Lo liberado se mide en el disco, donde siempre escribe alguien más: solo cuenta una diferencia de peso.
        return Double(registrado) >= Double(anunciado) * 0.9 ? .coincide : .discrepante
    }

    public init(anunciado: Int?, ejecucion: RespuestaLimpiezaEjecutar) {
        self.anunciado = Self.bytesValidos(ejecucion.borrados.map { sumarBytesLimpieza($0.map(\.bytes)) } ?? anunciado)
        // En una misma limpieza puede haber de todo: cada disco tiene su papelera, y un motor se borra del todo.
        let partes = [ejecucion.liberados, ejecucion.enPapelera].compactMap(Self.bytesValidos)
        registrado = partes.isEmpty ? nil : sumarBytesLimpieza(partes)
    }

    private static func bytesValidos(_ valor: Int?) -> Int? {
        guard let valor, valor >= 0 else { return nil }
        return valor
    }
}

@Observable
@MainActor
public final class AlmacenLimpieza {
    /// Umbral explícito compartido por lectura, preparación y ejecución de
    /// `limpieza`.
    public static let diasSinUsoPredeterminado = 30

    /// Backend del gestor; las pruebas lo inyectan con un ejecutor doble.
    public let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida

    // MARK: Lectura de cifras

    public private(set) var fase: FaseLimpieza = .inicial
    /// Respuesta del backend tal cual; nunca rehecha a partir de ella.
    public private(set) var respuesta: RespuestaLimpiezaPreparar?
    @ObservationIgnored private var lectura: Task<Void, Never>?
    /// Motivo legible del último fallo de lectura.
    public private(set) var motivo: String?
    /// Lo de los motores ya se ve y lo de los modelos se está mirando o no se pudo mirar.
    private(set) var modelos: LecturaDeModelos = .hecha

    enum LecturaDeModelos: Equatable {
        case hecha, mirando
        case fallo(String)
    }

    /// Lo que se sabe sin mirar quién usa cada modelo, que es lo que tarda.
    static let tiposDeMotores = ["motor", "version_anterior_motor", "cache_paquetes", "conversaciones"]

    // MARK: Selección y preparación con huella

    public private(set) var seleccion: Set<String> = []
    public private(set) var faseSeleccion: FaseSeleccion = .inactivo
    /// La preparación con la selección vigente: su huella es la única que
    /// admite la ejecución. Se invalida al cambiar la selección.
    public private(set) var preparacionSeleccion: RespuestaLimpiezaPreparar?
    /// Ids rechazados por el backend en la última preparación.
    public private(set) var seleccionInvalida: [String] = []
    /// Selección exacta por la que se pidió la huella vigente. Solo esa tupla
    /// puede ejecutarse: se comprueba de nuevo justo antes de enviar la orden.
    public private(set) var seleccionPreparada: [String] = []
    /// Cambia con cada modificación de la selección; invalida preparaciones en
    /// vuelo, que podrían publicar una huella de una selección ya abandonada.
    private var generacionSeleccion = 0
    /// Resultado de la última ejecución confirmada.
    public private(set) var ejecucion: RespuestaLimpiezaEjecutar?
    public private(set) var ejecucionErrorTexto: String?
    public private(set) var bytesAnunciadosEjecucion: Int?
    public var balanceEjecucion: BalanceLimpieza? {
        guard let ejecucion else { return nil }
        return BalanceLimpieza(anunciado: bytesAnunciadosEjecucion, ejecucion: ejecucion)
    }

    // MARK: Trabajo (duplicados)

    public private(set) var trabajo: JobLimpieza?
    public private(set) var trabajoErrorTexto: String?
    /// Intervalo del observador; acotado a 2 s en producción.
    public var intervaloObservador: TimeInterval = 2
    private var observador: Task<Void, Never>?
    /// Expuesto para que las pruebas verifiquen la cancelación del sondeo.
    public var observadorActivo: Bool { observador != nil }
    /// Impide dos lanzamientos concurrentes del trabajo de duplicados.
    private var lanzando = false
    /// La limpieza es destructiva y tiene una exclusión propia durante la firma.
    public private(set) var ejecutandoLimpieza = false
    /// La vista la fija con la visibilidad del volumen; se vuelve a consultar justo antes de ejecutar.
    var volumenPermiteLimpieza: () -> Bool = { true }

    /// Solo estos repositorios de la caché: la persona pide borrarlos desde su ficha. `nil`: todo lo que se puede limpiar.
    private let repos: [String]?

    public convenience init(cliente: BackendCliente = BackendCliente()) {
        self.init(cliente: cliente, firmador: FirmaBrida.compartida)
    }

    init(cliente: BackendCliente, firmador: any FirmadorConfirmacionesBrida, repos: [String]? = nil) {
        self.repos = repos
        self.cliente = cliente
        self.firmador = firmador
    }

    // MARK: Lectura (sin selección)

    /// Lee «limpieza preparar» (caché de inspección, sin borrar nada).
    /// `conservandoResultado`: se relee tras liberar, sin quitar de la vista lo que se consiguió ni la lista anterior.
    /// La lectura es del almacén, no de la vista: cambia `fase`, y con ella el `.task(id:)` que la pidió, que así se
    /// cancelaba a sí mismo. Quien llega con una en marcha la espera.
    /// `porPartes`: enseña en cuanto lo sabe lo que dejan los motores, y lo de los modelos cuando se haya mirado quién los usa.
    public func cargar(conservandoResultado: Bool = false, porPartes: Bool = false) async {
        if let lectura {
            await lectura.value
            if !conservandoResultado { return }
        }
        let tarea = Task { await leer(conservandoResultado: conservandoResultado, porPartes: porPartes && repos == nil) }
        lectura = tarea
        await tarea.value
        if lectura == tarea { lectura = nil }
    }

    /// Repite solo lo que faltó: lo que ya se ve no se quita.
    func mirarModelos() async {
        guard lectura == nil else { return }
        modelos = .mirando
        let tarea = Task { await leerModelos() }
        lectura = tarea
        await tarea.value
        if lectura == tarea { lectura = nil }
    }

    private func leer(conservandoResultado: Bool, porPartes: Bool) async {
        if !conservandoResultado { fase = .cargando }
        motivo = nil
        modelos = .hecha
        do {
            if porPartes, try await publicarLoDeLosMotores() {
                await leerModelos()
                return
            }
            let respuesta = try await cliente.limpiezaPreparar(
                diasSinUso: Self.diasSinUsoPredeterminado, repos: repos
            )
            publicar(respuesta, conservandoResultado: conservandoResultado)
            // El sobre de error llega con código 0: `decodificar` no lo lanza.
            if case .fallo(let codigo, let mensaje) = respuesta.error {
                // Sin haber elegido dónde guardar los modelos no hay nada que liberar todavía.
                guard codigo != "sin_elegir" else {
                    fase = .vacio
                    return
                }
                motivo = mensaje
                fase = .fallo(mensaje)
                return
            }
            fase = respuesta.elementos.isEmpty ? .vacio : .listo
        } catch {
            let texto = Self.texto(TextosZona02a.t("limpieza.accion.limpieza"), error: error)
            motivo = texto
            fase = .fallo(texto)
        }
    }

    /// Nueva inspección: invalida cualquier preparación o ejecución anterior.
    private func publicar(_ respuesta: RespuestaLimpiezaPreparar, conservandoResultado: Bool) {
        self.respuesta = respuesta
        limpiarSeleccion()
        if !conservandoResultado { limpiarEjecucion() }
    }

    /// `false` si no hay nada que enseñar todavía: entonces se espera a la lista entera.
    private func publicarLoDeLosMotores() async throws -> Bool {
        let respuesta = try await cliente.limpiezaPreparar(tipos: Self.tiposDeMotores, diasSinUso: Self.diasSinUsoPredeterminado)
        guard case .ninguno = respuesta.error, !respuesta.elementos.isEmpty else { return false }
        publicar(respuesta, conservandoResultado: false)
        modelos = .mirando
        fase = .listo
        return true
    }

    /// La lista entera sobre la que ya se ve. Lo que la persona haya elegido mientras tanto sigue elegido si se puede quitar.
    private func leerModelos() async {
        do {
            let entera = try await cliente.limpiezaPreparar(diasSinUso: Self.diasSinUsoPredeterminado)
            if case .fallo(_, let mensaje) = entera.error {
                modelos = .fallo(mensaje)
                return
            }
            respuesta = entera
            let siguen = seleccion.intersection(entera.elementos.filter(\.ejecutable).map(\.id))
            if siguen != seleccion {
                limpiarSeleccion()
                seleccion = siguen
            }
            modelos = .hecha
            fase = entera.elementos.isEmpty ? .vacio : .listo
        } catch {
            modelos = .fallo(Self.texto(TextosZona02a.t("limpieza.accion.limpieza"), error: error))
        }
    }

    // MARK: Selección

    /// Alterna un elemento EJECUTABLE. Los no ejecutables no responden.
    /// Cambiar la selección invalida la huella ya preparada.
    public func alternarSeleccion(id: String) {
        guard let respuesta,
              let elemento = respuesta.elementos.first(where: { $0.id == id }),
              elemento.ejecutable else { return }
        if seleccion.contains(id) {
            seleccion.remove(id)
        } else {
            seleccion.insert(id)
        }
        generacionSeleccion += 1
        preparacionSeleccion = nil
        seleccionPreparada = []
        faseSeleccion = .inactivo
        seleccionInvalida = []
    }

    /// Deja elegido solo lo que está en esa ruta. `false` si la lista no lo tiene o no se puede quitar.
    public func elegirSolo(ruta: String) -> Bool {
        guard let elemento = respuesta?.elementos.first(where: { $0.ruta == ruta && $0.ejecutable }) else { return false }
        limpiarSeleccion()
        alternarSeleccion(id: elemento.id)
        return true
    }

    /// Lee, elige todo lo que se puede quitar y lo deja listo para confirmar. No borra nada.
    func prepararTodo() async {
        await cargar()
        guard fase == .listo else { return }
        for elemento in elementosEjecutables { alternarSeleccion(id: elemento.id) }
        await prepararSeleccion()
    }

    public func limpiarSeleccion() {
        seleccion = []
        generacionSeleccion += 1
        preparacionSeleccion = nil
        seleccionPreparada = []
        faseSeleccion = .inactivo
        seleccionInvalida = []
    }

    // MARK: Preparación con huella

    /// Vuelve a llamar con la selección vigente y conserva la huella.
    /// No ejecuta nada.
    public func prepararSeleccion() async {
        guard !seleccion.isEmpty else { return }
        let ids = Array(seleccion).sorted()
        let generacion = generacionSeleccion
        faseSeleccion = .preparando
        preparacionSeleccion = nil
        seleccionPreparada = []
        seleccionInvalida = []
        do {
            let respuesta = try await cliente.limpiezaPreparar(
                diasSinUso: Self.diasSinUsoPredeterminado, seleccion: ids, repos: repos
            )
            // La selección pudo cambiar durante la llamada: esa respuesta ya no
            // sirve y no debe reactivar una huella que nadie confirmó.
            guard generacion == generacionSeleccion, Array(seleccion).sorted() == ids else { return }
            if case .fallo(_, let mensaje) = respuesta.error {
                faseSeleccion = .fallo(mensaje)
                return
            }
            if let invalida = respuesta.seleccionInvalida, !invalida.isEmpty {
                seleccionInvalida = invalida
                faseSeleccion = .fallo(
                    TextosZona02a.t("limpieza.seleccion.rechazada", FormatoNumeros.plural(invalida.count, TextosZona02a.t("limpieza.elemento"), TextosZona02a.t("limpieza.elementos"))))
                return
            }
            guard let huella = respuesta.confirmacion?.huella, !huella.isEmpty else {
                faseSeleccion = .fallo(TextosZona02a.t("limpieza.preparacion.sin-huella"))
                return
            }
            guard respuesta.papelera != nil else {
                faseSeleccion = .fallo(TextosZona02a.t("limpieza.preparacion.sin-modo"))
                return
            }
            preparacionSeleccion = respuesta
            seleccionPreparada = ids
            faseSeleccion = .listo
        } catch {
            faseSeleccion = .fallo(Self.texto(TextosZona02a.t("limpieza.accion.preparacion"), error: error))
        }
    }

    /// Cierra la hoja de confirmación sin ejecutar nada.
    public func cancelarSeleccionPreparacion() {
        preparacionSeleccion = nil
        seleccionPreparada = []
        faseSeleccion = .inactivo
        seleccionInvalida = []
    }

    // MARK: Ejecución (solo con la huella del backend)

    /// Ejecuta SOLO con la huella que el backend entregó al preparar.
    func ejecutarLimpieza(confirmacion humana: ConfirmacionHumana?) async {
        // Revalidación inmediata antes de la orden destructiva: la huella, la
        // fase y la selección deben ser exactamente las que se prepararon.
        guard volumenPermiteLimpieza() else {
            ejecucionErrorTexto = TextosZona02a.t("limpieza.volumen.desconectado")
            return
        }
        guard !ejecutandoLimpieza, faseSeleccion == .listo,
              let preparacion = preparacionSeleccion,
              let huella = preparacion.confirmacion?.huella, !huella.isEmpty,
              !seleccion.isEmpty,
              seleccionPreparada == Array(seleccion).sorted() else { return }
        let ids = seleccionPreparada
        let generacion = generacionSeleccion
        ejecutandoLimpieza = true
        defer { ejecutandoLimpieza = false }
        ejecucionErrorTexto = nil
        do {
            let firma = try await firmador.firmar(
                accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: huella,
                confirmacion: humana
            )
            guard generacion == generacionSeleccion, faseSeleccion == .listo,
                  preparacionSeleccion?.confirmacion?.huella == huella,
                  seleccionPreparada == ids, Array(seleccion).sorted() == ids else {
                ejecucionErrorTexto = TextosZona02a.t("limpieza.seleccion.cambiada")
                return
            }
            guard volumenPermiteLimpieza() else {
                ejecucionErrorTexto = TextosZona02a.t("limpieza.volumen.desconectado")
                return
            }
            let respuesta = try await cliente.limpiezaEjecutar(
                diasSinUso: Self.diasSinUsoPredeterminado,
                seleccion: ids, repos: repos, huella: huella, firma: firma
            )
            if case .fallo(_, let mensaje) = respuesta.error {
                ejecucion = nil
                bytesAnunciadosEjecucion = nil
                ejecucionErrorTexto = mensaje
                return
            }
            bytesAnunciadosEjecucion = preparacion.seleccion?.bytes
            ejecucion = respuesta
            // La ejecución ya incidió en el volumen: la preparación queda invalidada.
            preparacionSeleccion = nil
            seleccionPreparada = []
            faseSeleccion = .inactivo
        } catch {
            ejecucionErrorTexto = Self.texto(TextosZona02a.t("limpieza.accion.limpieza"), error: error)
        }
    }

    /// El inventario de almacenamientos cambió. Lo leído y lo preparado puede ser de un volumen que ya no
    /// está: se descarta y la selección vuelve a cero (una firma en vuelo deja de valer).
    public func invalidarPorCambioDeAlmacenamiento() {
        respuesta = nil
        motivo = nil
        if fase != .cargando { fase = .inicial }
        modelos = .hecha
        limpiarSeleccion()
    }

    public func limpiarEjecucion() {
        ejecucion = nil
        ejecucionErrorTexto = nil
        bytesAnunciadosEjecucion = nil
    }

    // MARK: Trabajo — duplicados

    /// Lanza el trabajo de verificación (local, sin red) y lo observa.
    /// No lanza nada si ya hay un trabajo activo.
    public func buscarDuplicados() async {
        guard !lanzando else { return }
        lanzando = true
        defer { lanzando = false }
        guard trabajo == nil || Self.esTerminal(trabajo!.estado) else { return }
        detenerObservador()
        trabajo = nil
        trabajoErrorTexto = nil
        do {
            let respuesta = try await cliente.verificarDuplicados()
            guard let jobId = respuesta.jobId else {
                let mensaje = switch respuesta.error {
                case .fallo(_, let m): m
                case .ninguno: TextosZona02a.t("limpieza.verificacion.sin-trabajo")
                }
                trabajoErrorTexto = mensaje
                return
            }
            trabajo = JobLimpieza(jobId: jobId, estado: respuesta.estado,
                                  progreso: respuesta.progreso,
                                  cancelable: respuesta.cancelable ?? false)
            iniciarObservador()
        } catch {
            trabajoErrorTexto = Self.texto(TextosZona02a.t("zona02a.almacenlimpiezaswift.001"), error: error)
        }
    }

    /// Consulta puntual; no crea sondeo: la llamada la hace el observador.
    public func consultarDuplicados() async {
        guard let jobId = trabajo?.jobId else { return }
        do {
            let respuesta = try await cliente.estadoTrabajo(jobId: jobId)
            trabajo = JobLimpieza(jobId: jobId, estado: respuesta.estado,
                                  progreso: respuesta.progreso,
                                  cancelable: respuesta.cancelable ?? false)
            if Self.esTerminal(respuesta.estado) { detenerObservador() }
        } catch {
            trabajoErrorTexto = Self.texto(TextosZona02a.t("zona02a.almacenlimpiezaswift.003"), error: error)
            // Sin trabajo vivo que sondear: dejar el temporizador corriendo
            // repetiría la misma llamada fallida cada dos segundos.
            detenerObservador()
        }
    }

    /// Cancela el trabajo si el backend lo dice. Después lo detiene.
    public func cancelarDuplicados() async {
        guard trabajo?.cancelable == true, let jobId = trabajo?.jobId else { return }
        detenerObservador()
        do {
            let respuesta = try await cliente.cancelarMantenimiento(jobId: jobId)
            trabajo = JobLimpieza(jobId: jobId, estado: respuesta.estado,
                                  progreso: trabajo?.progreso,
                                  cancelable: respuesta.cancelable ?? false)
        } catch {
            trabajoErrorTexto = Self.texto(TextosZona02a.t("zona02a.almacenlimpiezaswift.002"), error: error)
        }
    }

    public func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    /// Al regresar a la sección, reanuda el sondeo si el trabajo sigue activo.
    public func reeniciarObservadorSiActivo() {
        guard let trabajo, !Self.esTerminal(trabajo.estado), observador == nil else { return }
        iniciarObservador()
    }

    // MARK: Derived para la vista

    /// Solo elementos EJECUTABLES; los no ejecutables se muestran con su causa.
    public var elementosEjecutables: [ElementoLimpiezaContrato] {
        respuesta?.elementos.filter(\.ejecutable) ?? []
    }

    public var elementosSeleccionados: [ElementoLimpiezaContrato] {
        (respuesta?.elementos ?? []).filter { seleccion.contains($0.id) }
    }

    public var bytesSeleccionados: Int {
        sumarBytesLimpieza(elementosSeleccionados.map(\.bytes))
    }

    // MARK: Utilidades

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            while let self, !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(self.intervaloObservador))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self.consultarDuplicados()
                if self.trabajo.map({ Self.esTerminal($0.estado) }) ?? true { break }
            }
        }
    }

    static func esTerminal(_ estado: EstadoTrabajo) -> Bool {
        switch estado {
        case .completado, .fallido, .cancelado, .error: return true
        case .aceptado, .ejecutando, .cancelando: return false
        }
    }

    private static func texto(_ accion: String, error: Error) -> String {
        if let backend = error as? ErrorBackend,
           case let .fallo(_, mensaje) = backend {
            return TextosZona02a.t("limpieza.texto.no-completado", accion, mensaje)
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("limpieza.texto.tardanza", accion)
            case .cancelado: return TextosZona02a.t("limpieza.texto.cancelado", accion)
            case .contratoInvalido: return TextosZona02a.t("descargas.respuesta-formato")
            case .codigoSalida(let codigo): return TextosZona02a.t("limpieza.texto.codigo", accion, String(codigo))
            default: return TextosZona02a.t("descargas.operacion-no-completada")
            }
        }
        return TextosZona02a.t("descargas.operacion-no-completada")
    }
}
