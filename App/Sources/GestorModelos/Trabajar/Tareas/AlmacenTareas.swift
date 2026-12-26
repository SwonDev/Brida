//
//  AlmacenTareas.swift — las tareas que van en su propia copia, vistas desde la app
//
//  Quién trabaja, quién espera y por qué lo decide `brida agentes tareas`. Aquí se le cuenta qué sesiones hay abiertas y se hace
//  lo que contesta: preparar una copia, abrir OMP en ella o cerrarlo. Cada tarea es una sesión de Trabajar con su mismo
//  identificador.
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class AlmacenTareas {
    /// Todas, también las acabadas, en el orden en que se crearon.
    private(set) var tareas: [TareaBrida] = []
    /// La que más memoria ocupa, cuando el Mac anda justo.
    private(set) var gastaMas: UUID?
    /// Las últimas que se quitaron de la lista, mientras se puedan devolver.
    private(set) var quitadas: [TareaQuitada] = []
    /// Por qué no se han podido poner al día.
    private(set) var fallo: String?
    /// Ya se han leído alguna vez.
    @ObservationIgnored private(set) var leidas = false

    /// Lo que se cuenta fuera de Brida cuando una cambia de fase.
    let avisos: AvisosTareas
    let fichas: FichasTareas
    /// Los programas que trabajan con la cuenta de la persona.
    let cuentas: AlmacenCuentas
    let cliente: AgentesCliente
    @ObservationIgnored private weak var trabajar: AlmacenTrabajar?
    private let cadaCuanto: Duration
    @ObservationIgnored private var vuelta: Task<Void, Never>?
    @ObservationIgnored private var otraVuelta = false
    @ObservationIgnored private var reloj: Task<Void, Never>?
    /// Las copias que se están haciendo y las tareas que se están comprobando: tardan más que una vuelta.
    @ObservationIgnored private var preparando: Set<UUID> = []
    @ObservationIgnored private var repasando: Set<UUID> = []
    /// Lo último que pidió la cola aún no se ha visto hecho.
    @ObservationIgnored private var falta = false
    /// Mientras exista, el Mac no se duerme por falta de uso.
    @ObservationIgnored private var vela: (any NSObjectProtocol)?
    var enVela: Bool { vela != nil }

    init(cliente: AgentesCliente = AgentesCliente(), trabajar: AlmacenTrabajar, cadaCuanto: Duration = .seconds(5), fichas: FichasTareas? = nil,
         cuentas: AlmacenCuentas? = nil) {
        self.cliente = cliente
        self.trabajar = trabajar
        self.cadaCuanto = cadaCuanto
        self.fichas = fichas ?? FichasTareas(cliente: cliente)
        self.cuentas = cuentas ?? AlmacenCuentas(cliente: cliente)
        avisos = AvisosTareas(seMira: { [weak trabajar] id in trabajar?.seMira(tarea: id) ?? false }) { [weak trabajar] aviso in trabajar?.avisar(aviso) }
    }

    func tarea(_ id: UUID?) -> TareaBrida? { tareas.first { $0.id == id } }

    // MARK: Poner al día

    /// Cuenta lo que hay abierto y hace lo que toque. Si ya hay una vuelta en marcha, al acabar da otra: lo que se cuenta ahora puede
    /// ser más nuevo.
    func conciliar() async {
        if let vuelta {
            otraVuelta = true
            return await vuelta.value
        }
        let nueva = Task {
            repeat {
                otraVuelta = false
                await darUnaVuelta()
            } while otraVuelta
            vuelta = nil
            programar()
        }
        vuelta = nueva
        await nueva.value
    }

    /// Al abrir Brida: si no hay ninguna tarea, aquí se acaba. Si no se han podido leer, se vuelve a probar.
    func empezar() async {
        do {
            if !leidas { poner(try await cliente.tareas(.ver)) }
        } catch {
            fallo = ErrorLegible.causa(error)
        }
        await trabajar?.recuperar()
        if tareas.contains(where: { !$0.fase.acabada }) { await conciliar() }
        // Lo que lleva un mes descartado o ya en su sitio. Si no se puede ahora, se hará la próxima vez.
        if !tareas.isEmpty { do { try await cliente.limpiarCopias() } catch {} }
        if !leidas {
            reloj = Task { [weak self, cadaCuanto] in
                do { try await Task.sleep(for: cadaCuanto) } catch { return }
                await self?.empezar()
            }
        }
    }

    private func darUnaVuelta() async {
        guard let trabajar else { return }
        await trabajar.recuperar()
        do {
            let lista = try await cliente.tareas(.conciliar(trabajar.sesionesDeTareas))
            poner(lista)
            fallo = nil
            falta = !lista.acciones.isEmpty
            for accion in lista.acciones { hacer(accion) }
        } catch {
            fallo = ErrorLegible.causa(error)
        }
    }

    private func poner(_ lista: ListaTareas) {
        if tareas != lista.tareas {
            let antes = leidas ? tareas : nil
            tareas = lista.tareas
            // Lo que se contó de lo último que se pidió era de otro momento.
            let fases = Dictionary((antes ?? []).map { ($0.id, $0.fase) }) { primera, _ in primera }
            for tarea in tareas where fases[tarea.id].map({ $0 != tarea.fase }) == true { fichas.remates[tarea.id] = nil }
            avisos.cambian(antes: antes, ahora: tareas)
            fichas.olvidar(salvo: Set(tareas.map(\.id)))
        }
        leidas = true
        gastaMas = lista.gastaMas
        if quitadas != lista.quitadas { quitadas = lista.quitadas }
        velar()
        trabajar?.aclarar { datos(de: $0) }
    }

    /// Quien deja una cola y se va a dormir la quiere hecha por la mañana. De la que ya trabaja se ocupa su cuidador, que sigue con
    /// Brida cerrada.
    private func velar() {
        if !tareas.contains(where: { $0.fase.vaAEmpezar }) {
            if let vela { ProcessInfo.processInfo.endActivity(vela) }
            vela = nil
        } else if vela == nil {
            vela = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                         reason: "Brida: hay tareas en la cola")
        }
    }

    /// Mientras haya alguna que pueda cambiar sola o algo por hacer. Sin nada de eso, Brida no vuelve a preguntar.
    private func programar() {
        reloj?.cancel()
        guard falta || tareas.contains(where: { $0.fase.enMarcha }) else { return }
        reloj = Task { [weak self, cadaCuanto] in
            do { try await Task.sleep(for: cadaCuanto) } catch { return }
            await self?.conciliar()
        }
    }

    private func hacer(_ accion: AccionTarea) {
        guard let trabajar else { return }
        switch accion.accion {
        case .preparar:
            guard preparando.insert(accion.id).inserted else { return }
            Task {
                defer { preparando.remove(accion.id) }
                do {
                    try await cliente.preparar(accion.id)
                } catch {
                    // La tarea queda parada con su causa, y se ve en la vuelta siguiente. Darla ya, si no se ha podido ni apuntar,
                    // sería repetirlo sin parar.
                    return fallo = ErrorLegible.causa(error)
                }
                preparando.remove(accion.id)
                await conciliar()
            }
        case .repasar:
            guard repasando.insert(accion.id).inserted else { return }
            Task {
                do {
                    try await cliente.darPasoDelRepaso(accion.id)
                } catch {
                    // Se vuelve a pedir en la vuelta siguiente. Si no hay manera, la tarea deja de intentarlo y lo dice.
                    repasando.remove(accion.id)
                    return fallo = ErrorLegible.causa(error)
                }
                repasando.remove(accion.id)
                await conciliar()
            }
        case .abrir:
            if let datos = datos(de: accion.id) { trabajar.abrirTarea(datos) }
        case .cerrar:
            Task {
                // Sin pestaña que quitar no hay nada nuevo que contar: si sigue viva, se ve en la vuelta siguiente.
                if await trabajar.cerrarTarea(accion.id) { await conciliar() }
            }
        }
    }

    // MARK: Lo que pide la persona

    /// La pone en la cola. Empieza en cuanto le toque.
    @discardableResult
    func crear(_ nueva: TareaNueva) async throws -> UUID? {
        let hecho = try await cliente.hacer(.crear(nueva))
        await conciliar()
        return hecho.tarea?.id
    }

    func prever(carpeta: String, modelo: String, programa: ProgramaTrabajo = .omp) async throws -> PrevisionTarea {
        try await cliente.prever(carpeta: carpeta, modelo: modelo, programa: programa)
    }

    /// Las de un plan que la persona ha aceptado.
    func crear(_ plan: PlanReparto, comun: TareaNueva) async throws {
        _ = try await cliente.crear(plan, comun: comun)
        await conciliar()
    }

    /// Lo que se pide de una tarea. Con `resultado` si no ha acabado como se esperaba: `choca`, `pregunta`…
    @discardableResult
    func pedir(_ orden: OrdenTareas) async throws -> HechoTarea {
        let hecho = try await cliente.hacer(orden)
        for accion in hecho.acciones ?? [] { hacer(accion) }
        await conciliar()
        return hecho
    }

    func mover(_ id: UUID, antes: UUID?) async throws {
        _ = try await cliente.tareas(.mover(id, antes: antes))
        await conciliar()
    }

    /// Quita de la lista tareas acabadas. Si alguna tiene algo sin llevar no quita ninguna, y las devuelve.
    func quitar(_ ids: [UUID], confirmado: Bool = false) async throws -> [HechoTarea.Pendiente] {
        let hecho = try await cliente.hacer(.quitar(ids, confirmado: confirmado))
        if hecho.resultado != "pregunta" { await conciliar() }
        return hecho.pendientes
    }

    func devolver(_ ids: [UUID]) async throws {
        _ = try await cliente.hacer(.devolver(ids))
        await conciliar()
    }

    private func datos(de id: UUID) -> DatosSesion? {
        tarea(id).map { tarea in
            var datos = DatosSesion(id: tarea.id, carpeta: URL(filePath: tarea.carpeta, directoryHint: .isDirectory),
                                    modelo: tarea.modelo, programa: tarea.programa, pregunta: false)
            datos.nombre = tarea.titulo
            datos.tarea = true
            return datos
        }
    }
}

extension AlmacenTareas: TareasDeTrabajar {
    func datosDeTarea(_ id: UUID) async throws -> DatosSesion? {
        if !leidas { poner(try await cliente.tareas(.ver)) }
        return datos(de: id)
    }

    func haCambiado() { Task { await conciliar() } }

    /// Vuelve a la cola: puede que ahora no quepa. Si ya está trabajando no hace falta pedirlo.
    func seguirTarea(_ id: UUID) async {
        switch tarea(id)?.fase {
        case .parada, .lista: await intentar(.gesto(.seguir, id))
        default: await conciliar()
        }
    }

    func cambiarModelo(deTarea id: UUID, a modelo: String) async { await cambiar(id, a: .omp, modelo) }

    /// A otro modelo o a otro programa. Entre programas no pasa la conversación, y sí lo que haya hecho.
    func cambiar(_ id: UUID, a programa: ProgramaTrabajo, _ modelo: String) async {
        let mismo = tarea(id)?.programa == programa
        let trabajaba = switch tarea(id)?.fase {
        case .preparando, .trabajando, .teEspera, .repasando, .lista: true
        default: false
        }
        // Con su programa abierto no se puede: se para, se cambia y vuelve a la cola con la misma conversación.
        if trabajaba { guard await intentar(.gesto(.parar, id)) else { return } }
        guard await intentar(mismo ? .modelo(id, modelo) : .programa(id, programa, modelo: modelo)), trabajaba else { return }
        await intentar(.gesto(.seguir, id))
    }

    var enMarcha: Int { tareas.count { !$0.fase.acabada } }

    var hayQueEnsenar: Bool { !quitadas.isEmpty || tareas.contains { !$0.fase.acabada || $0.copia != nil } }

    func seCierra(ventana: UUID) { fichas.olvidar(ventana: ventana) }

    var esperan: [UUID] { GruposTareas(tareas).esperan.map(\.id) }

    func hayAlguna(en carpeta: String) -> Bool { tareas.contains { !$0.fase.acabada && CarpetaDeVerdad.son($0.carpeta, carpeta) } }

    @discardableResult
    private func intentar(_ orden: OrdenTareas) async -> Bool {
        do {
            try await pedir(orden)
            return true
        } catch {
            fallo = ErrorLegible.causa(error)
            return false
        }
    }
}

extension AlmacenTareas {
    /// El de la app. Nil si esta copia de Brida no lleva el terminal.
    static var compartido: AlmacenTareas? { AlmacenTrabajar.compartido?.tareas as? AlmacenTareas }
}
