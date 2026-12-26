//
//  ProcesosBarra.swift — estado del sistema sin lanzar procesos
//
//  `estado_menu` evita `ps`, `lsof`, `footprint`, `vm_stat` y `sysctl` en cada
//  pasada. Aquí se usan las mismas fuentes nativas: libproc para la huella
//  física y los sockets en escucha, y sysctl para la memoria. Así el icono y
//  el panel se refrescan sin ningún proceso hijo.
//

import Darwin
import Foundation
import GestorModelosCore

public protocol ProcesosBarra: Sendable {
    func inicio(_ pid: Int32) -> Int64?
    func huellaGib(_ pid: Int32, motor: String?) -> Double?
    func pidsEnEscucha(_ puertos: Set<Int>) -> [Int: Int32]
    var wiredGib: Double { get }
    /// La memoria en uso de todo el Mac, con la cuenta del Monitor de Actividad; nil si no se puede leer.
    var memoriaUsadaGib: Double? { get }
    var ramTotalGib: Double { get }
    var ramTotalGibEntera: Int { get }
    var presion: Int? { get }
    /// Swap usada y total (GiB), de `vm.swapusage`; nil si no se puede leer.
    var swapUsadaGib: Double? { get }
    var swapTotalGib: Double? { get }
    func vivo(_ pid: Int32) -> Bool
    /// Huella de ese proceso solo, sin sus hijos.
    func huellaPropiaGib(_ pid: Int32) -> Double?
    /// El proceso y todo lo que arrancó, desde el líder de su grupo.
    func arbol(_ pid: Int32) -> Set<Int32>
    /// Memoria del proceso con lo que ha arrancado él, sin subir al líder de su grupo.
    func huellaConHijosGib(_ pid: Int32) -> Double?
    /// Quién tiene abierto ese socket de archivo. No se conecta a él.
    func duenoDelSocket(_ ruta: String) -> Int32?
    /// Bytes en RAM de cada archivo de pesos que el proceso mapea; nil si no se deja leer.
    func pesosMapeados(_ pid: Int32) -> [String: UInt64]?
    /// Procesos con un modelo dentro que no son de Brida, y los de Ollama y LM Studio aunque no lo tengan.
    func externos() -> [ProcesoExternoBarra]
    /// El límite que alguien le haya puesto a la gráfica de este Mac (`iogpu.wired_limit_mb`); nil si es el de fábrica.
    var limiteGraficaGib: Double? { get }
}

extension ProcesosBarra {
    /// Los dobles que no leen el sistema dejan la swap sin lectura; el panel oculta la fila.
    public var memoriaUsadaGib: Double? { nil }
    public var swapUsadaGib: Double? { nil }
    public var swapTotalGib: Double? { nil }
    public func huellaPropiaGib(_ pid: Int32) -> Double? { huellaGib(pid, motor: nil) }
    public func arbol(_ pid: Int32) -> Set<Int32> { [pid] }
    public func huellaConHijosGib(_ pid: Int32) -> Double? { huellaPropiaGib(pid) }
    public func duenoDelSocket(_ ruta: String) -> Int32? { nil }
    public func pesosMapeados(_ pid: Int32) -> [String: UInt64]? { nil }
    public func externos() -> [ProcesoExternoBarra] { [] }
    public var limiteGraficaGib: Double? { nil }
}

public struct ProcesosSistemaBarra: ProcesosBarra {
    private let estadoDir: URL
    /// Entorno del que se lee la presión fijada por una prueba aislada.
    private let entorno: [String: String]

    public init(estadoDir: URL = RutasBarra().estadoDir,
                entorno: [String: String] = ProcessInfo.processInfo.environment) {
        self.estadoDir = estadoDir
        self.entorno = entorno
    }

    public func inicio(_ pid: Int32) -> Int64? {
        guard let info = rusage(pid) else { return nil }
        return Int64(bitPattern: info.ri_proc_start_abstime)
    }

    /// La del árbol entero: Magnitude, megakernel, Splash u Ollama escuchan con un proceso ligero y
    /// tienen el modelo en un hijo. Un motor sin hijos da lo mismo que su PID.
    public func huellaGib(_ pid: Int32, motor: String?) -> Double? { suma(arbol(pid)) }

    public func huellaConHijosGib(_ pid: Int32) -> Double? { suma(descendientes(pid)) }

    private func suma(_ pids: Set<Int32>) -> Double? {
        let huellas = pids.compactMap { rusage($0)?.ri_phys_footprint }
        guard !huellas.isEmpty else { return nil }
        return redondear(Double(huellas.reduce(0, +)) / 1_073_741_824, 1)
    }

    public func huellaPropiaGib(_ pid: Int32) -> Double? {
        rusage(pid).map { redondear(Double($0.ri_phys_footprint) / 1_073_741_824, 1) }
    }

    public func arbol(_ pid: Int32) -> Set<Int32> {
        descendientes(raizDelGrupo(pid))
    }

    public func duenoDelSocket(_ ruta: String) -> Int32? {
        var datos = stat()
        guard stat(ruta, &datos) == 0, datos.st_mode & S_IFMT == S_IFSOCK else { return nil }
        return todosLosPids().first { pid in
            pid > 0 && sockets(pid).contains { socket in
                guard socket.soi_kind == SOCKINFO_UN else { return false }
                var direccion = socket.soi_proto.pri_un.unsi_addr.ua_sun
                let suya = withUnsafeBytes(of: &direccion.sun_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return suya == ruta
            }
        }
    }

    public func pesosMapeados(_ pid: Int32) -> [String: UInt64]? {
        PesosMapeados.leer(pid)
    }

    public func externos() -> [ProcesoExternoBarra] {
        todosLosPids().compactMap { pid in
            guard pid > 0, pid != getpid(), let ejecutable = ejecutable(pid) else { return nil }
            guard let aplicacion = ExternoBarra.Aplicacion.de(ejecutable: ejecutable) else {
                return conModelo(pid, ejecutable: ejecutable)
            }
            return ProcesoExternoBarra(pid: pid, aplicacion: aplicacion,
                                       llevaModelo: aplicacion == .ollama && argumentos(pid).contains("runner"))
        }
    }

    /// Cualquier otro programa con un modelo dentro, por lo que es y no por cómo se llama: tiene en memoria un archivo de
    /// pesos o una biblioteca de modelos, o es un motor conocido. El servicio usa la misma regla (`programas_ajenos.py`).
    private func conModelo(_ pid: Int32, ejecutable: String) -> ProcesoExternoBarra? {
        let minimo: UInt64 = 512 << 20
        guard let uso = rusage(pid), max(uso.ri_phys_footprint, uso.ri_resident_size) >= minimo,
              !ejecutable.contains("/Brida.app/Contents/") else { return nil }
        let argumentos = argumentos(pid)
        let motor = ProgramaAjeno.motor(([ejecutable] + argumentos.dropFirst().prefix(3)).map {
            $0.split(separator: "/").last.map(String.init) ?? $0
        }.joined(separator: " "))
        let mapa = PesosMapeados.leerTodo(pid)
        guard motor != nil || mapa?.biblioteca == true || (mapa?.pesos.values.reduce(0, +) ?? 0) >= minimo / 2 else { return nil }
        let deBrida = Self.responsable(de: pid).flatMap { self.ejecutable($0) }?.contains("/Brida.app/Contents/") == true
        return ProcesoExternoBarra(
            pid: pid, aplicacion: deBrida ? .brida : .otra(ExternoBarra.nombre(ejecutable: ejecutable, motor: motor, argumentos: argumentos)),
            llevaModelo: true)
    }

    public var limiteGraficaGib: Double? {
        sysctlUInt64("iogpu.wired_limit_mb").flatMap { $0 > 0 ? Double($0) / 1024 : nil }
    }

    public func pidsEnEscucha(_ puertos: Set<Int>) -> [Int: Int32] {
        guard !puertos.isEmpty else { return [:] }
        // El menú de SwiftBar mantiene un caché validado por la marca de
        // inicio. Sirve cuando libproc no lista el proceso (sesiones
        // distintas), y su marca impide aceptar un PID reutilizado.
        var resultado = pidsDeCache(puertos)
        for pid in todosLosPids() where pid > 0 {
            for puerto in puertosEscucha(pid) where puertos.contains(puerto) {
                if resultado[puerto] == nil { resultado[puerto] = pid }
            }
        }
        return resultado
    }

    private func pidsDeCache(_ puertos: Set<Int>) -> [Int: Int32] {
        var resultado: [Int: Int32] = [:]
        for nombre in ["menu-pids.json", "barra-pids.json"] {
            guard let d = JSONBarra.leer(estadoDir.appendingPathComponent(nombre)) as? [String: Any] else {
                continue
            }
            for (clave, valor) in d {
                guard let puerto = Int(clave), puertos.contains(puerto),
                      let datos = valor as? [Any], datos.count >= 2,
                      let pid = JSONBarra.entero(datos[0]),
                      let marca = JSONBarra.entero64(datos[1]),
                      pid > 0, inicio(Int32(pid)) == marca else { continue }
                resultado[puerto] = Int32(pid)
            }
        }
        return resultado
    }

    public var wiredGib: Double {
        guard let paginas = sysctlUInt64("vm.page_wired_count"),
              let tamano = sysctlUInt64("hw.pagesize") else { return 0 }
        return redondear(Double(paginas &* tamano) / 1_073_741_824, 1)
    }

    /// Un derecho del núcleo por proceso: pedirlo en cada lectura dejaría uno más cada vez.
    private static let mac = mach_host_self()

    /// Lo de las apps, lo fijo y lo comprimido. La caché de archivos no cuenta: macOS la suelta en cuanto hace falta.
    public var memoriaUsadaGib: Double? {
        var datos = vm_statistics64()
        var cuantos = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let codigo = withUnsafeMutablePointer(to: &datos) { puntero in
            puntero.withMemoryRebound(to: integer_t.self, capacity: Int(cuantos)) {
                host_statistics64(Self.mac, HOST_VM_INFO64, $0, &cuantos)
            }
        }
        guard codigo == KERN_SUCCESS, let pagina = sysctlUInt64("hw.pagesize") else { return nil }
        let apps = UInt64(datos.internal_page_count) - min(UInt64(datos.internal_page_count), UInt64(datos.purgeable_count))
        let paginas = apps + UInt64(datos.wire_count) + UInt64(datos.compressor_page_count)
        return Double(paginas * pagina) / 1_073_741_824
    }

    public var ramTotalGib: Double {
        guard let bytes = sysctlUInt64("hw.memsize") else { return 0 }
        return redondear(Double(bytes) / 1_073_741_824, 3)
    }

    public var ramTotalGibEntera: Int {
        guard let bytes = sysctlUInt64("hw.memsize") else { return 0 }
        return Int(bytes / 1_073_741_824)
    }

    public var presion: Int? {
        // En una prueba aislada (la misma condición que `RutasBarra`), `BRIDA_PRESION_PRUEBA` fija el
        // nivel; fuera de ella o con otro valor se mide el kernel.
        if let prueba = entorno["GESTOR_PRUEBA"], !prueba.isEmpty, prueba.hasPrefix("/"),
           let fijado = entorno["BRIDA_PRESION_PRUEBA"] {
            switch fijado {
            case "1": return 1
            case "2": return 2
            case "4": return 4
            default: break
            }
        }
        guard let valor = sysctlUInt64("kern.memorystatus_vm_pressure_level") else { return nil }
        return Int(valor & 0xFFFF_FFFF)
    }

    /// Swap usada (GiB), de `vm.swapusage`; nil si el sistema no la reporta.
    public var swapUsadaGib: Double? {
        guard let usada = swapBytes().usada else { return nil }
        return Double(usada) / 1_073_741_824
    }

    /// Swap total (GiB); nil si el sistema no la reporta.
    public var swapTotalGib: Double? {
        guard let total = swapBytes().total else { return nil }
        return Double(total) / 1_073_741_824
    }

    public func vivo(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    func huellaBytes(_ pid: Int32) -> UInt64? { rusage(pid)?.ri_phys_footprint }

    private func rusage(_ pid: Int32) -> rusage_info_v4? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v4()
        let codigo = withUnsafeMutablePointer(to: &info) { puntero in
            puntero.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        return codigo == 0 ? info : nil
    }

    /// `proc_listallpids` devuelve procesos, no bytes: dividir por el tamaño dejaba fuera a casi todos.
    func todosLosPids() -> [Int32] {
        let cuantos = proc_listallpids(nil, 0)
        guard cuantos > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(cuantos) + 64)
        let escritos = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard escritos > 0 else { return [] }
        return Array(pids.prefix(Int(escritos)))
    }

    func ejecutable(_ pid: Int32) -> String? {
        var ruta = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let largo = proc_pidpath(pid, &ruta, UInt32(ruta.count))
        return largo > 0 ? String(decoding: ruta.prefix(Int(largo)), as: UTF8.self) : nil
    }

    /// Los argumentos con los que se lanzó, sin el entorno. Vacío si no se dejan leer.
    func argumentos(_ pid: Int32) -> [String] {
        var consulta: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var tamano = 0
        guard sysctl(&consulta, 3, nil, &tamano, nil, 0) == 0, tamano > 4 else { return [] }
        var datos = [UInt8](repeating: 0, count: tamano)
        guard sysctl(&consulta, 3, &datos, &tamano, nil, 0) == 0, tamano > 4 else { return [] }
        let cuantos = datos.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // Tras el número van la ruta del ejecutable, ceros de relleno y los argumentos, cada uno con su cero.
        let resto = datos[4..<tamano].drop { $0 != 0 }.drop { $0 == 0 }
        return resto.split(separator: 0, maxSplits: max(0, cuantos), omittingEmptySubsequences: false)
            .prefix(max(0, cuantos)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func puertosEscucha(_ pid: Int32) -> [Int] {
        sockets(pid).compactMap { socket in
            guard socket.soi_protocol == IPPROTO_TCP, socket.soi_kind == SOCKINFO_TCP else { return nil }
            let tcp = socket.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            return Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
        }
    }

    /// Los sockets que tiene abiertos un proceso. Vacío si no se deja leer.
    private func sockets(_ pid: Int32) -> [socket_info] {
        var capacidad = 256
        while capacidad <= 65_536 {
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacidad)
            let bytes = Int32(fds.count * MemoryLayout<proc_fdinfo>.stride)
            let escritos = fds.withUnsafeMutableBytes { buffer in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, bytes)
            }
            guard escritos > 0 else { return [] }
            let cuenta = Int(escritos) / MemoryLayout<proc_fdinfo>.stride
            var abiertos: [socket_info] = []
            for indice in 0..<cuenta {
                let fd = fds[indice].proc_fd
                var info = socket_fdinfo()
                let leidos = withUnsafeMutablePointer(to: &info) { puntero in
                    proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, puntero,
                                   Int32(MemoryLayout<socket_fdinfo>.stride))
                }
                guard leidos == Int32(MemoryLayout<socket_fdinfo>.stride) else { continue }
                abiertos.append(info.psi)
            }
            if cuenta < capacidad { return abiertos }
            capacidad *= 2
        }
        return []
    }

    private func descendientes(_ pid: Int32) -> Set<Int32> { conDescendientes([pid]) }

    /// Esos procesos y todo lo que han arrancado, con un solo recorrido.
    func conDescendientes(_ raices: Set<Int32>) -> Set<Int32> {
        var hijos: [Int32: [Int32]] = [:]
        for proceso in todosLosPids() where proceso > 0 {
            var info = proc_bsdinfo()
            let leidos = withUnsafeMutablePointer(to: &info) { puntero in
                proc_pidinfo(proceso, PROC_PIDTBSDINFO, 0, puntero, Int32(MemoryLayout<proc_bsdinfo>.stride))
            }
            guard leidos == Int32(MemoryLayout<proc_bsdinfo>.stride) else { continue }
            hijos[Int32(info.pbi_ppid), default: []].append(proceso)
        }
        var vistos: Set<Int32> = []
        var pendientes = Array(raices)
        while let actual = pendientes.popLast() {
            guard vistos.insert(actual).inserted else { continue }
            pendientes.append(contentsOf: hijos[actual] ?? [])
        }
        return vistos
    }

    private func raizDelGrupo(_ pid: Int32) -> Int32 {
        let lider = getpgid(pid)
        guard lider > 1, lider != pid, vivo(lider), descendientes(lider).contains(pid) else { return pid }
        return lider
    }

    private func sysctlUInt64(_ nombre: String) -> UInt64? {
        var valor: UInt64 = 0
        var tamano = MemoryLayout<UInt64>.size
        let codigo = withUnsafeMutablePointer(to: &valor) { puntero in
            sysctlbyname(nombre, puntero, &tamano, nil, 0)
        }
        return codigo == 0 ? valor : nil
    }

    /// `vm.swapusage`: total, disponible y usado en bytes (struct xsw_usage).
    private func swapBytes() -> (usada: UInt64?, total: UInt64?) {
        var valores = [UInt64](repeating: 0, count: 8)
        var tamano = MemoryLayout<UInt64>.size * 8
        let codigo = valores.withUnsafeMutableBufferPointer { buffer in
            sysctlbyname("vm.swapusage", buffer.baseAddress, &tamano, nil, 0)
        }
        // En macOS 27 el struct de `vm.swapusage` ocupa 32 bytes y pedir 24 devuelve
        // ENOMEM; se pide 64 como el backend. Orden documentado por `procesos.py`:
        // total en el índice 0 y usado en el índice 2.
        guard codigo == 0, tamano >= MemoryLayout<UInt64>.size * 3 else { return (nil, nil) }
        return (valores[2], valores[0])
    }

    private func redondear(_ valor: Double, _ decimales: Int) -> Double {
        let factor = pow(10.0, Double(decimales))
        return (valor * factor).rounded() / factor
    }
}
