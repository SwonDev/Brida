//
//  AlmacenDescargas.swift — cola de `descargas`, planes de `planificar` y
//  ejecución de `plan ejecutar`
//
//  Estado UI-bound (@MainActor) de la sección Descargas. La cola se lee bajo
//  demanda; el progreso solo se consulta mientras hay trabajos activos y la
//  ventana está visible. Ninguna descarga ni plan se ejecuta desde esta capa:
//  todo pasa por `BackendCliente` sobre la allowlist (doble en pruebas).
//

import Foundation
import GestorModelosCore
import Observation

struct MuestraVelocidad: Sendable {
    let bytes: Int
    let fecha: Date
}

public enum FaseCola: Sendable, Equatable {
    case inicial, cargando, listo, vacio
    case error(String)
}

public enum EstadoPlanEnCola: Sendable, Equatable {
    case pendiente
    case ejecutando(String)
    case completado, cancelado
    /// Fallo transitorio; Brida reintenta sola dentro de su plazo antes de
    /// declarar la descarga fallida. `intento` es el número de reintento en
    /// curso y `de` el máximo anunciado.
    case reintentando(intento: Int, de: Int)
    /// El fallo solo lo resuelve la persona (aceptar la licencia en Hugging
    /// Face o elegir motor/versión). No es un callejón sin salida: la vista
    /// ofrece la acción que lo resuelve.
    case esperandoAccion(DescargaAccionPendiente)
    case fallido(String)
}

/// Acción que la persona debe dar para que una descarga fallen continúe. Los
/// datos salen del plan y del fallo; la app no inventa mapas de motores ni
/// formatos.
public enum DescargaAccionPendiente: Sendable, Equatable {
    /// Modelo restringido (403): aceptar las condiciones en Hugging Face con
    /// la cuenta vinculada y reintentar.
    case licenciaHF(repo: String)
    /// ACE Music: los pesos de un motor exigen aceptar su licencia local (no es
    /// gated en el Hub). La ficha sale del plan (`licencia_pesos`); Brida nunca la
    /// acepta por la persona. `repo` es el repo de los pesos.
    case licenciaLocal(repo: String)
    /// Ningún motor instalado puede servir el formato del archivo. `formato` es
    /// el que informó el fallo («desconocido» si no lo reconoció); `formatoEsperado`
    /// el que esperaba el plan; el motor y sus datos, los del plan (si lo trajo).
    case sinMotor(formato: String?, formatoEsperado: String?, motorId: String?,
                  motorInstalado: Bool?, motorInstalable: Bool?, repo: String?)
}

/// Plan de `planificar` registrado en la cola de la app, con la huella que
/// calculó el backend.
public struct PlanEnCola: Identifiable, Sendable, Equatable {
    public let id: String
    public let plan: RespuestaPlan
    public let entrada: EntradaPlanCatalogo?
    public let titulo: String
    /// Huella del backend; `nil` si el plan no la trajo (entonces no se puede confirmar).
    public let huellaBackend: String?
    public var estado: EstadoPlanEnCola

    /// Texto para mostrar; nunca una huella inventada por la app.
    public var huella: String { huellaBackend ?? TextosZona02a.t("zona02a.almacendescargasswift.001") }
    public var puedeConfirmar: Bool { plan.planId != nil && !(huellaBackend ?? "").isEmpty }

    public init(id: String, plan: RespuestaPlan, entrada: EntradaPlanCatalogo?,
                titulo: String, huella: String?, estado: EstadoPlanEnCola = .pendiente) {
        self.id = id
        self.plan = plan
        self.entrada = entrada
        self.titulo = titulo
        self.huellaBackend = huella
        self.estado = estado
    }
}

@Observable
@MainActor
public final class AlmacenDescargas {
    let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida
    let ahora: @Sendable () -> Date
    let argumentos: [String]

    public var cola: [Descarga] = []
    public var faseCola: FaseCola = .inicial
    public var planes: [PlanEnCola] = []
    /// Modo seguro: fijo por la aplicación. Mientras sea verdadero, la confirmación no ejecuta nada.
    public var modoSeguroActivo = false
    public var jobSeleccionado: String?
    public var ejecucion: RespuestaEjecucion?
    public var verificacion: RespuestaTrabajo?
    /// Progreso vivo por trabajo. Cada fila observa solo el suyo: una muestra nueva no repinta la tabla.
    public internal(set) var progreso: [String: ProgresoDescarga] = [:]
    /// Velocidad por trabajo, derivada del progreso vivo (la leen la fila y el inspector).
    public var velocidades: [String: Double] { progreso.compactMapValues(\.velocidad) }
    /// Aviso de la última pausa, reanudación o cancelación de una fila de la cola.
    public var avisoTransferencia: String?
    /// Aviso discreto cuando la relectura silenciosa de la cola falla; la tabla conserva su última lectura.
    public var avisoRelectura: String?
    public var errorAccion: String?

    /// Bandera de visibilidad, la fija la vista desde `scenePhase`.
    var escenaActiva = false
    /// La sección Descargas está en pantalla (`onAppear`/`onDisappear`). El
    /// observador exige ambas: ventana activa y sección visible.
    var vistaVisible = false
    @ObservationIgnored let presencia = PresenciaDeVista()
    var puedeObservar: Bool { escenaActiva && vistaVisible }
    public var observador: Task<Void, Never>?
    /// Espera entre lecturas del observador; las pruebas la acortan.
    public var intervaloObservacion: Duration = .seconds(2)
    var muestras: [String: MuestraVelocidad] = [:]
    /// Bloquea la reentrada mientras se firma y se despacha un plan de `plan
    /// ejecutar`.
    private var ejecutandoConfirmacion = false
    /// Plan cuya confirmación está en vuelo (entre firmar y recibir su trabajo); nil si ninguna.
    var planConfirmandose: String?
    /// Planes cuya cancelación se pidió mientras se confirmaban: su trabajo se cancela en cuanto aparezca.
    var cancelacionesPedidas: Set<String> = []
    /// Motivo del último rechazo al cancelar cada plan; se conserva hasta la siguiente solicitud.
    var avisosCancelacion: [String: String] = [:]

    // Reintento automático de fallos transitorios. Una descarga no muere en
    // «Fallida» sin salida: antes se reintenta sola dentro de plazo, con estado
    // visible. Los plazos son públicos para que la vista y las pruebas los
    // acorten; la contabilidad viaja con el id del plan.
    /// Máximo de reintentos automáticos antes de declarar la descarga fallida.
    public var maxIntentosReintento = 3
    /// Plazo, en segundos desde el primer fallo transitorio, dentro del cual
    /// tiene sentido reintentar.
    public var plazoReintentos: Double = 600
    /// Espera entre un fallo transitorio y su reintento; las pruebas la acortan.
    public var esperaReintento: Duration = .seconds(10)
    /// Gancho de prueba: sustituye la espera antes de cada reintento (sin
    /// dormores fijos en la suite). `nil` usa `esperaReintento`.
    var esperarAntesDeReintentar: (@Sendable () async -> Void)?
    /// Reintentos hechos por plan (sobrevive a la re-planificación: el backend
    /// puede re-emitir el plan con otro identificador).
    var intentosReintento: [String: Int] = [:]
    /// Momento del primer fallo transitorio de cada plan: arranca su plazo.
    var primerFalloReintento: [String: Date] = [:]
    /// Tareas de reintento en vuelo, por plan.
    var tareasReintento: [String: Task<Void, Never>] = [:]

    /// Llamado al completar una descarga HF, con el repo instalado, para que
    /// Recomendados lo retire de la lista. Lo inyecta la app, no el almacen: el
    /// almacen sigue sin depender de sus vistas.
    var alCompletarDescarga: ((String) -> Void)?

    public var hayTrabajosActivos: Bool {
        if let ejecucion, !esEstadoTerminal(ejecucion.estado.rawValue) { return true }
        if let verificacion, !esEstadoTerminal(verificacion.estado.rawValue) { return true }
        return hayFilasActivas
    }

    public convenience init(
        cliente: BackendCliente = BackendCliente(),
        ahora: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(cliente: cliente, ahora: ahora, firmador: FirmaBrida.compartida)
    }

    /// `argumentos` solo alimenta la semilla de capturas (`--descargas-semilla`); en uso normal no se usa.
    /// Lo que ya se ha pedido y no ha acabado, por fila o por plan. Cancelar lleva clave propia:
    /// nunca se pierde porque haya otra cosa en marcha.
    let acciones = AccionesEnVuelo()
    static let claveCancelar = "cancelar"
    static let claveVerificar = "verificar"
    static func claveCancelar(_ id: String) -> String { "cancelar:\(id)" }
    func ocupada(_ id: String) -> Bool { acciones.enVuelo(id) || acciones.enVuelo(Self.claveCancelar(id)) }

    init(
        cliente: BackendCliente,
        ahora: @escaping @Sendable () -> Date = Date.init,
        firmador: any FirmadorConfirmacionesBrida,
        argumentos: [String] = CommandLine.arguments
    ) {
        self.cliente = cliente
        self.firmador = firmador
        self.ahora = ahora
        self.argumentos = argumentos
    }

    /// Con semilla de capturas la cola es la muestra fija: ni se lee el backend ni se observa.
    var conSemilla: Bool {
#if BRIDA_SIN_CAPTURAS
        false
#else
        SemillaCapturaDescargas.activa(en: argumentos)
#endif
    }

    /// Lectura puntual de la cola de `descargas` (botón «Actualizar» o entrada
    /// a la vista).
    public func cargarCola() async {
        // Una cola ya leída sigue a la vista mientras llega la nueva; volver no la cambia por un indicador.
        if cola.isEmpty, faseCola != .vacio { faseCola = .cargando }
#if !BRIDA_SIN_CAPTURAS
        // Solo capturas (`--descargas-semilla=real`): cola de muestra en lugar de `modelos-control`.
        if let semilla = SemillaCapturaDescargas.cola(en: argumentos) {
            cola = semilla.filas
            for descarga in semilla.filas { _ = progresoDe(descarga.id) }
            for (id, velocidad) in semilla.velocidades { progresoDe(id).velocidad = velocidad }
            faseCola = semilla.filas.isEmpty ? .vacio : .listo
            MedicionArranque.registrar("datos-listos", seccion: "descargas", origen: "semilla")
            return
        }
#endif
        do {
#if !BRIDA_SIN_CAPTURAS
            if SemillaCapturaRed.activa() {
                await SemillaCapturaRed.esperarLatencia()
                if SemillaCapturaRed.falla(.descargas) { throw SemillaCapturaRed.errorDescargas }
            }
#endif
            let valor = try await cliente.colaDescargas()
            cola = valor
            faseCola = valor.isEmpty ? .vacio : .listo
            actualizarVelocidades()
            await sincronizarAvisosDescargasEnCurso()
            // Si hay trabajos en curso la observación sigue viva aunque nadie lo haya pedido aún.
            if puedeObservar, hayTrabajosActivos, observador == nil { iniciarObservador() }
MedicionArranque.registrar("datos-listos", seccion: "descargas", origen: "vivo")
        } catch {
            faseCola = .error(Self.texto(error))
        }
    }

    /// Un plan preparado en Explorador o Recomendados entra aquí sin ejecutarse.
    public func registrarPlan(
        _ plan: RespuestaPlan, entrada: EntradaPlanCatalogo? = nil, titulo: String? = nil
    ) {
        let id = plan.planId ?? "plan-\(UUID().uuidString.prefix(8))"
        let origen = plan.entrada.origen
        // ACE Music: si el plan exige aceptar la licencia local de los pesos, entra esperando
        // esa acción; la persona la ve y la acepta, y Brida nunca lo hace por su cuenta.
        var estado = EstadoPlanEnCola.pendiente
        if plan.estado == .requiereAceptacion, let repo = plan.licenciaPesos?.repo {
            estado = .esperandoAccion(.licenciaLocal(repo: repo))
        }
        let registro = PlanEnCola(
            id: id, plan: plan, entrada: entrada,
            titulo: titulo ?? TituloPlanCatalogo.titulo(
                nombre: nil, valorEntrada: plan.entrada.valor, origen: origen,
                respaldo: origen.lowercased() == "civitai" ? TextosZona02a.t("zona02a.almacendescargasswift.002") : TextosZona02a.t("zona02a.almacendescargasswift.003")),
            huella: plan.huella, estado: estado
        )
        if let i = planes.firstIndex(where: { $0.id == id }) {
            planes[i] = registro
        } else {
            planes.append(registro)
        }
    }

    /// «Descargar» en una hoja que ya enseña qué se baja y cuánto ocupa: ese clic es la confirmación.
    /// Si al plan aún le falta algo (aceptar una licencia, su huella), espera en Descargas.
    func descargar(_ plan: RespuestaPlan, titulo: String?) async {
        registrarPlan(plan, entrada: Self.entrada(desde: plan), titulo: titulo)
        guard let registro = planes.first(where: { $0.id == plan.planId }), registro.puedeConfirmar,
              registro.estado == .pendiente, let huella = registro.huellaBackend else { return }
        await confirmarYEjecutar(registro.id, confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: huella))
    }

    /// Confirmación explícita de la persona: solo aquí se llama a `plan
    /// ejecutar`.
    func confirmarYEjecutar(_ planId: String, confirmacion: ConfirmacionHumana?) async {
        errorAccion = nil
        guard !modoSeguroActivo else {
            errorAccion = ModoSeguro.motivoBloqueo()
            return
        }
        guard !ejecutandoConfirmacion else { return }
        guard let i = planes.firstIndex(where: { $0.id == planId }) else { return }
        guard let idBackend = planes[i].plan.planId, !idBackend.isEmpty, idBackend == planId else {
            errorAccion = TextosZona02a.t("zona02a.almacendescargasswift.004")
            return
        }
        // Solo la huella del backend vale; sin ella no se lanza ninguna orden.
        guard planes[i].puedeConfirmar else {
            errorAccion = Self.textoConfirmacionRechazada
            return
        }
        let huella = planes[i].huellaBackend
        ejecutandoConfirmacion = true
        planConfirmandose = planId
        defer {
            ejecutandoConfirmacion = false
            planConfirmandose = nil
            // Una cancelación pedida durante la firma no puede sobrevivir a esta confirmación: si la firma
            // o la comprobación fallan, el reintento no debe cancelarse solo.
            cancelacionesPedidas.remove(planId)
        }
        guard let huella, let firma = try? await firmador.firmar(
            accion: AccionFirmableBrida.planEjecutar.rawValue, huella: huella,
            confirmacion: confirmacion
        ) else {
            errorAccion = TextosZona02a.t("zona02a.almacendescargasswift.005")
            return
        }
        guard let indice = indiceVigente(planId, huella: huella),
              planes[indice].plan.planId == idBackend else {
            errorAccion = TextosZona02a.t("zona02a.almacendescargasswift.006")
            return
        }
        do {
            let salida = try await cliente.ejecutarPlan(
                planId: idBackend, huella: huella, firma: firma,
                operacionId: planes[indice].plan.operacionId)
            // Tras el `await` el plan pudo sustituirse (reanudar): se vuelve a
            // localizar por id y solo se marca si sigue siendo el confirmado.
            if let j = indiceVigente(planId, huella: huella) {
                // Sin trabajo abierto el plan no puede quedar «pendiente»: no hay nada que volver a confirmar.
                planes[j].estado = salida.jobId.map { .ejecutando($0) }
                    ?? .fallido(TextosZona02a.t("zona02a.almacendescargasswift.007"))
            }
            ejecucion = salida
            jobSeleccionado = salida.jobId
            actualizarVelocidades(salida)
            // Cancelación pedida mientras se confirmaba: el trabajo recién creado se para ya, sin esperar
            // al sondeo de quien lo muestra. El aviso de un rechazo queda en `avisosCancelacion`.
            if cancelacionesPedidas.remove(planId) != nil, let job = salida.jobId {
                avisosCancelacion[planId] = await cancelar(jobId: job)
            }
            await cargarCola()
            if puedeObservar { iniciarObservador() }
        } catch {
            errorAccion = Self.texto(error)
            cancelacionesPedidas.remove(planId)
            if let j = indiceVigente(planId, huella: huella) {
                planes[j].estado = .fallido(Self.texto(error))
            }
        }
    }

    private func indiceVigente(_ planId: String, huella: String?) -> Int? {
        guard let j = planes.firstIndex(where: { $0.id == planId }),
              planes[j].huellaBackend == huella else { return nil }
        return j
    }

}
