//  ProcesoControl.swift — proceso hijo con terminación forzada y E/S por Pipe.
//  Invariante (@unchecked Sendable): config antes de `iniciar()`; estado mutable
//  bajo `candado`. Ni stdin ni stdout/stderr tocan disco. Escalada a SIGKILL.
//  Cada orden nace en su propio grupo de procesos (`posix_spawn` con pgid 0):
//  la cancelación señala al grupo entero (`kill(-pid, …)`) y el grupo no se da
//  por muerto mientras tenga miembros vivos; ningún hijo que la orden lance
//  queda vivo después de cancelar.

import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public final class ProcesoControl: @unchecked Sendable {
    private enum Fase { case listo, iniciando, corriendo, cancelado, terminado }

    // Darwin importa los tipos opacos de posix_spawn como opcionales; glibc los
    // importa como estructuras concretas. Las funciones de spawn los toman por
    // inout, así que el tipo del estado sigue a la importación de cada plataforma.
    #if canImport(Darwin)
    private typealias Atributos = posix_spawnattr_t?
    private typealias Acciones = posix_spawn_file_actions_t?
    #else
    private typealias Atributos = posix_spawnattr_t
    private typealias Acciones = posix_spawn_file_actions_t
    #endif

    private let candado = NSLock()
    private var fase: Fase = .listo
    private var continuacion: CheckedContinuation<Void, Never>?
    private var cronometro: Task<Void, Never>?
    private var gracia: Duration = .milliseconds(250)
    private var tuberiaEntrada: Pipe?
    private var escritor: EscritorStdin?
    /// Mismo escritor que `escritor`, pero sin soltarlo al iniciar: `cerrar()` delega en él el cierre
    /// del extremo de escritura (único dueño; ver `EscritorStdin`).
    private var escritorEntradaVivo: EscritorStdin?
    private let lector: LectorSalida

    private let binario: URL
    private let argumentos: [String]
    private let entorno: [String: String]

    // Estado del hijo tras `iniciar()`; todo bajo `candado`.
    private var pid: pid_t = 0
    /// El zombi del líder sólo se recoge cuando el grupo está vacío o tras el
    /// SIGKILL; mientras tanto reserva el pgid y permite seguir señalando al grupo.
    private var grupoRecogido = false
    private var estado = Int32(0)
    /// Fuente que avisa de la salida del líder sin recogerlo: no ocupa un hilo
    /// del pool por cada hijo vivo y deja el zombi que reserva el pgid.
    private var fuente: DispatchSourceProtocol?
    /// Cola donde corre el manejador de salida del líder. `.global()` por defecto;
    /// las pruebas inyectan una cola serie para retrasar el manejador.
    private let colaManejador: DispatchQueue
    /// Intervalo del sondeo de recogida; retrocede hasta 1 s como máximo.
    private var intervaloSondeo: TimeInterval = 0.1

    public init(binario: URL, argumentos: [String], entorno: [String: String],
                entrada: Data?, limiteSalida: Int,
                gracia: Duration = .milliseconds(250),
                alProgreso: (@Sendable (ProgresoBackend) -> Void)? = nil,
                colaManejador: DispatchQueue = .global()) throws {
        self.gracia = gracia
        self.colaManejador = colaManejador
        self.binario = binario
        self.argumentos = argumentos
        self.entorno = entorno
        lector = LectorSalida(limite: limiteSalida, alProgreso: alProgreso)
        if let datos = entrada {
            let tuberia = Pipe()
            tuberiaEntrada = tuberia
            let nuevo = EscritorStdin(tuberia: tuberia, datos: datos)
            escritor = nuevo
            escritorEntradaVivo = nuevo
        }
        lector.conectar { [weak self] in self?.terminar() }
    }

    /// `false` si la cancelación llegó antes de `iniciar()`: no se lanza.
    public func iniciar() throws -> Bool {
        candado.lock()
        switch fase {
        case .cancelado, .terminado: candado.unlock(); throw RunnerError.cancelado
        case .iniciando, .corriendo: candado.unlock(); return true
        case .listo: fase = .iniciando
        }
        do { try lanzar() }
        catch { fase = .terminado; candado.unlock(); throw error }
        lector.soltarEscritura()
        let cancelada = fase == .cancelado
        if !cancelada { fase = .corriendo }
        // El hijo vive tras un spawn exitoso, cancelado o no; si fue cancelado,
        // `terminar()` de abajo le manda la señal de inmediato.
        let escritorEntrada = escritor
        escritor = nil
        candado.unlock()
        if cancelada { terminar() }
        escritorEntrada?.escribir { [weak self] in
            guard let self else { return }
            self.candado.lock()
            self.tuberiaEntrada = nil
            self.candado.unlock()
        }
        return !cancelada
    }

    /// Espera despertada por la terminación del hijo; nunca bloquea un hilo.
    public func esperarAsync() async {
        await withCheckedContinuation { continuation in
            candado.lock()
            if fase == .terminado { candado.unlock(); continuation.resume(); return }
            continuacion = continuation
            candado.unlock()
        }
    }

    /// Salida acumulada en memoria (sin ficheros) y bandera de exceso agregado.
    public func salida() async -> (datos: Data, errores: Data, excedido: Bool) {
        await lector.esperar()
        return lector.resultado
    }

    /// Lanza el hijo en su propio grupo de procesos. `posix_spawn` con pgid 0 lo
    /// hace líder del grupo, así que `kill(-pid, …)` alcanza también a los hijos
    /// que la orden lance después; `Process` de Foundation no permite fijar el
    /// grupo y el hijo heredaría el del padre.
    private func lanzar() throws {
        #if canImport(Darwin)
        var atributos: Atributos = nil
        var acciones: Acciones = nil
        #else
        var atributos = Atributos()
        var acciones = Acciones()
        #endif
        guard posix_spawnattr_init(&atributos) == 0,
              posix_spawn_file_actions_init(&acciones) == 0 else {
            throw RunnerError.procesoNoDisponible
        }
        defer {
            posix_spawn_file_actions_destroy(&acciones)
            posix_spawnattr_destroy(&atributos)
        }
        #if canImport(Darwin)
        // CLOEXEC_DEFAULT cierra en el hijo todo descriptor que el spawn no
        // nombre: el hijo solo hereda las tuberías cableadas abajo.
        let banderas = Int16(POSIX_SPAWN_SETPGROUP) | Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #else
        let banderas = Int16(POSIX_SPAWN_SETPGROUP)
        #endif
        // El hijo arranca con las señales despertadas: no hereda la máscara del
        // padre. Foundation ya lo hacía; sin esto un SIGTERM bloqueado en el
        // padre queda enmascarado en el hijo y su handler no se ejecuta.
        var mascara = sigset_t()
        sigemptyset(&mascara)
        guard posix_spawnattr_setflags(&atributos, banderas | Int16(POSIX_SPAWN_SETSIGMASK)) == 0,
              posix_spawnattr_setpgroup(&atributos, 0) == 0,
              posix_spawnattr_setsigmask(&atributos, &mascara) == 0 else {
            throw RunnerError.procesoNoDisponible
        }
        // stdin: el hijo lee de la tubería de entrada. Los extremos opuestos que
        // el padre conserva se cierran en el hijo para que el EOF llegue cuando
        // el padre cierre su extremo de escritura, no antes.
        if let tuberia = tuberiaEntrada {
            try duplicar(&acciones, tuberia.fileHandleForReading.fileDescriptor, STDIN_FILENO)
            try cerrarEnHijo(&acciones, tuberia.fileHandleForReading.fileDescriptor)
            try cerrarEnHijo(&acciones, tuberia.fileHandleForWriting.fileDescriptor)
        } else {
            // Sin entrada el fd 0 del hijo queda abierto a /dev/null, como hace Foundation.
            guard posix_spawn_file_actions_addopen(&acciones, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 else {
                throw RunnerError.procesoNoDisponible
            }
        }
        let tuberias = lector.descriptoresTuberias
        try duplicar(&acciones, tuberias.salidaEscritura, STDOUT_FILENO)
        try cerrarEnHijo(&acciones, tuberias.salidaEscritura)
        try cerrarEnHijo(&acciones, tuberias.salidaLectura)
        try duplicar(&acciones, tuberias.erroresEscritura, STDERR_FILENO)
        try cerrarEnHijo(&acciones, tuberias.erroresEscritura)
        try cerrarEnHijo(&acciones, tuberias.erroresLectura)

        let ruta = binario.path
        var argv = punterosC([ruta] + argumentos)
        var envp = punterosC(entorno.map { par in "\(par.key)=\(par.value)" })
        var hijo: pid_t = 0
        let codigo = argv.withUnsafeMutableBufferPointer { punterosArg -> Int32 in
            envp.withUnsafeMutableBufferPointer { punterosEnt -> Int32 in
                posix_spawn(&hijo, ruta, &acciones, &atributos,
                            punterosArg.baseAddress, punterosEnt.baseAddress)
            }
        }
        liberar(argv)
        liberar(envp)
        guard codigo == 0 else { throw RunnerError.procesoNoDisponible }
        pid = hijo
        // La fuente avisa de la salida del líder sin recogerlo: el zombi reserva
        // el pgid y la cancelación puede seguir señalando al grupo. `self` va
        // fuerte (no hay ciclo permanente: la fuente se suelta al recoger).
        let fuente = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: colaManejador)
        fuente.setEventHandler { [self] in self.alSalirDelLider() }
        self.fuente = fuente
        fuente.resume()
    }

    private func duplicar(_ acciones: inout Acciones, _ origen: Int32, _ destino: Int32) throws {
        guard posix_spawn_file_actions_adddup2(&acciones, origen, destino) == 0 else {
            throw RunnerError.procesoNoDisponible
        }
    }

    private func cerrarEnHijo(_ acciones: inout Acciones, _ descriptor: Int32) throws {
        guard posix_spawn_file_actions_addclose(&acciones, descriptor) == 0 else {
            throw RunnerError.procesoNoDisponible
        }
    }

    private func liberar(_ punteros: [UnsafeMutablePointer<CChar>?]) {
        for caso in punteros { if let puntero = caso { free(puntero) } }
    }

    /// Copia los textos a C strings terminados en `nil`, como pide posix_spawn.
    private func punterosC(_ textos: [String]) -> [UnsafeMutablePointer<CChar>?] {
        var punteros: [UnsafeMutablePointer<CChar>?] = []
        punteros.reserveCapacity(textos.count + 1)
        for texto in textos { punteros.append(strdup(texto)) }
        punteros.append(nil)
        return punteros
    }

    /// Avisa la salida del líder (que queda como zombi) sin recogerlo: lee el
    /// estado con `waitid(WNOWAIT)` —el zombi reserva el pgid— despierta a
    /// `esperarAsync` y, si el grupo ya está vacío, recoge al líder.
    func alSalirDelLider() {
        candado.lock()
        let pidLocal = pid
        candado.unlock()
        var info = siginfo_t()
        let estadoLeido: Int32
        let waitidOK = waitid(P_PID, UInt32(pidLocal), &info, WEXITED | WNOWAIT) == 0
        if waitidOK {
            // CLD_KILLED: si_status es la señal; CLD_EXITED: es el código y va al
            // byte alto, como espera codigoDeEstado. Un waitid fallido deja un
            // estado de fallo que codigoSalida no convierte en 0.
            estadoLeido = info.si_code == CLD_KILLED ? info.si_status : info.si_status << 8
        } else {
            estadoLeido = -1
        }
        candado.lock()
        // Si el manejador de salida llega tarde y la escalada ya recogió al líder,
        // waitid falla con ECHILD; no se pisa el estado real que guardó recogerLider.
        if waitidOK || !grupoRecogido { self.estado = estadoLeido }
        candado.unlock()
        senalTerminado()
        recogerSiGrupoVacio()
        // El grupo puede vaciarse después de la salida del líder (un nieto que aún
        // vive): vigilarGrupo recoge al líder cuando eso ocurra, sin cancelar.
        vigilarGrupo()
    }

    private func senalTerminado() {
        candado.lock()
        fase = .terminado
        let pendiente = continuacion
        continuacion = nil
        candado.unlock()
        // No se cancela el cronómetro: la escalada a SIGKILL sigue vigente aunque
        // el líder ya haya salido, porque puede quedar un nieto vivo.
        escritorEntradaVivo?.cerrar()
        pendiente?.resume()
    }

    /// Recoge al líder sólo cuando el grupo está vacío. El zombi del líder no
    /// cuenta como miembro para `kill(-pid, 0)`, así que «vacío» significa que no
    /// queda ningún miembro vivo que señalar.
    private func recogerSiGrupoVacio() {
        candado.lock()
        let recogido = grupoRecogido
        let pidLocal = pid
        candado.unlock()
        guard !recogido, pidLocal > 0 else { return }
        let codigo = kill(-pidLocal, 0)
        let error = errno
        guard Self.grupoVacio(codigo, error) else { return }  // hay miembros vivos
        recogerLider()
    }

    /// El grupo cuenta como vacío cuando `kill(-pgid, 0)` devuelve -1, sea cual sea
    /// el errno. El errno no cambia el veredicto: ESRCH (grupo inexistente) y EPERM —
    /// el caso zombi, donde el único miembro es el líder ya salido— significan ambos
    /// que no queda ningún miembro vivo. Un EPERM de otro usuario no puede ocurrir:
    /// el grupo propio solo contiene procesos propios. Función pura para probar el
    /// criterio.
    static func grupoVacio(_ codigo: Int32, _ error: Int32) -> Bool {
        codigo != 0
    }

    /// Recoge el zombi del líder y suelta la fuente. Sólo se invoca cuando es
    /// seguro (grupo vacío o tras el SIGKILL): tras la recogida el pgid podría
    /// reciclarse y un señalizado posterior caería sobre un proceso ajeno.
    private func recogerLider() {
        candado.lock()
        guard !grupoRecogido else { candado.unlock(); return }
        let pidLocal = pid
        candado.unlock()
        var estadoRecogido = Int32(0)
        var rc: pid_t = 0
        repeat { rc = waitpid(pidLocal, &estadoRecogido, WNOHANG) } while rc == -1 && errno == EINTR
        // rc == pidLocal: recogido. rc == 0: el líder aún corre (lo recogerá la
        // fuente al salir). rc == -1: ya no hay hijo que recoger.
        if rc != 0 {
            candado.lock()
            grupoRecogido = true
            // El estado recogido aquí es el real: si el manejador de salida llega
            // tarde, waitid ya falló con ECHILD y no debe pisarlo.
            if rc == pidLocal { estado = estadoRecogido }
            let fuenteLocal = fuente
            fuente = nil
            candado.unlock()
            fuenteLocal?.cancel()
            // La escalada a SIGKILL puede recoger al líder antes de que arranque
            // el manejador de salida; sin avisar aquí, `esperarAsync` no despierta
            // nunca. Es idempotente: una segunda llamada no reanuda nada.
            senalTerminado()
        }
    }

    /// Sondea hasta recoger al líder cuando el grupo se vacía tras su salida, sin
    /// que haya una cancelación. El sondeo retiene `self` mientras el grupo tenga
    /// miembros (la misma decisión que la escalada a SIGKILL); al recoger, termina.
    private func vigilarGrupo() {
        sondearGrupo()
    }

    /// Un paso del sondeo: si el líder aún no está recogido, re-programa el
    /// siguiente con `asyncAfter`. Se usa `DispatchQueue` en vez de `Task.sleep`
    /// para no añadir un `try?` nuevo fuera de la lista blanca de `try?`; el
    /// sondeo tampoco necesita un contexto async.
    private func sondearGrupo() {
        if sondearYRecoger() { return }
        candado.lock()
        let intervalo = intervaloSondeo
        intervaloSondeo = ProcesoControl.retrocesoIntervalo(intervalo)
        candado.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + intervalo) { [self] in
            sondearGrupo()
        }
    }

    /// Retroceso del sondeo: duplica el intervalo hasta 1 s como máximo. Función
    /// pura para poder probar el crecimiento y el tope.
    static func retrocesoIntervalo(_ intervalo: TimeInterval) -> TimeInterval {
        min(intervalo * 2, 1.0)
    }

    /// Un paso del sondeo: recoge al líder si el grupo se vació. Devuelve true si
    /// el líder ya fue recogido y el sondeo puede terminar. Es sincrónico porque
    /// usa el candado (NSLock).
    private func sondearYRecoger() -> Bool {
        candado.lock()
        let recogido = grupoRecogido
        candado.unlock()
        if recogido { return true }
        recogerSiGrupoVacio()
        candado.lock()
        let ahora = grupoRecogido
        candado.unlock()
        return ahora
    }

    /// SIGTERM al grupo mientras tenga miembros, también con el líder ya salido;
    /// registra cancelación aunque aún no haya `run()`.
    public func terminar() {
        candado.lock()
        let recogido = grupoRecogido
        let pidLocal = pid
        // La cancelación previa a `iniciar()` se registra aunque aún no haya hijo:
        // `iniciar()` la ve y lanza `cancelado` sin crear el proceso.
        if !recogido, fase != .terminado { fase = .cancelado }
        candado.unlock()
        guard !recogido, pidLocal > 0 else { return }
        // Señal al grupo mientras `kill(-pid, 0)` tenga éxito; no se abandona sólo
        // porque el líder haya salido (puede quedar un nieto vivo).
        if kill(-pidLocal, 0) == 0 { senalAlGrupo(SIGTERM, pidLocal: pidLocal) }
        programarMuerte()
    }

    /// Tras la gracia envía SIGKILL al grupo aunque el líder no haya muerto.
    private func programarMuerte() {
        candado.lock()
        if cronometro != nil || grupoRecogido { candado.unlock(); return }
        let plazo = gracia
        let tarea = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: plazo)
            guard !Task.isCancelled else { return }
            self?.matar()
        }
        cronometro = tarea
        candado.unlock()
    }

    public func matar() {
        candado.lock()
        let recogido = grupoRecogido
        let pidLocal = pid
        candado.unlock()
        guard !recogido, pidLocal > 0 else { return }
        senalAlGrupo(SIGKILL, pidLocal: pidLocal)
        // Tras el SIGKILL el grupo queda detenido: recoge al líder.
        recogerLider()
    }

    /// Señal al grupo entero del hijo. Nació líder de su grupo (pgid 0 al nacer),
    /// así que `kill(-pid, …)` alcanza también a los hijos que él lance.
    private func senalAlGrupo(_ senal: Int32, pidLocal: pid_t) {
        #if canImport(Darwin) || canImport(Glibc)
        kill(-pidLocal, senal)
        #endif
    }

    public var codigoSalida: Int32 {
        candado.lock()
        let estado = self.estado
        candado.unlock()
        return codigoDeEstado(estado)
    }

    /// Misma semántica que ofrecía `Process.terminationStatus`: el código de
    /// salida si el hijo terminó normalmente y el número de la señal si lo
    /// terminaron (medido con Foundation: SIGTERM → 15, SIGKILL → 9, SIGINT → 2).
    private func codigoDeEstado(_ estado: Int32) -> Int32 {
        let señal = estado & 0x7F
        if señal == 0 { return (estado >> 8) & 0xFF }
        return señal
    }

    public func cerrar() {
        lector.cerrar()
        candado.lock()
        escritorEntradaVivo?.cerrar()
        tuberiaEntrada = nil
        candado.unlock()
        // La fuente no se toca aquí: se cancela al recoger al líder (recogerLider).
        // Cancelarla antes de la salida perdería la observación que despierta
        // `esperarAsync` (p. ej. cerrar justo después de iniciar con un hijo que
        // sale al instante).
    }
}
