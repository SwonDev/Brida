//
//  AccesoMontajes.swift — tabla de montajes sin tocar volúmenes y sondeo de los de red
//
//  Con el cable desconectado sin desmontar, cualquier `stat`, `statfs` o `resourceValues` sobre un
//  montaje SMB puede quedarse colgado y no hay forma de cancelarlo. Por eso: la tabla se lee con
//  `getfsstat(MNT_NOWAIT)`, que nunca consulta al servidor, y un montaje de red solo se toca después de
//  que su host responda por TCP en 1 s. El backend aplica la misma regla en Python.
//

import Darwin
import Foundation
import Synchronization

/// Dónde vive una ruta: en el disco local, en un volumen de red o en un sitio que no se pudo comprobar.
public enum VolumenLocalidad: Sendable, Equatable {
    case local
    case red
    /// `statfs` no respondió para la ruta ni para sus ancestros: no se sabe, y no se puede afirmar que sea de red.
    case indeterminada
}

/// `true` en local, `false` en red y `nil` si `statfs` no respondió. Mira el ancestro existente más cercano.
public func localidadPorStatfs(_ ruta: String) -> Bool? {
    var info = statfs()
    var actual = URL(fileURLWithPath: ruta).standardizedFileURL
    while true {
        if statfs(actual.path, &info) == 0 {
            return info.f_flags & UInt32(MNT_LOCAL) != 0
        }
        if actual.path == "/" { return nil }
        let padre = actual.deletingLastPathComponent()
        if padre.path == actual.path { return nil }
        actual = padre
    }
}

/// Localidad de la ruta con la sonda indicada. Una ruta inexistente se decide por su ancestro existente.
public func localidadVolumen(
    _ ruta: String,
    sonda: @Sendable (String) -> Bool? = localidadPorStatfs
) -> VolumenLocalidad {
    switch sonda(ruta) {
    case true: return .local
    case false: return .red
    case nil: return .indeterminada
    }
}

/// `true` solo si la ruta está confirmada como local; sin `statfs`, no se considera local.
public func esVolumenLocal(
    _ ruta: String,
    sonda: @Sendable (String) -> Bool? = localidadPorStatfs
) -> Bool {
    localidadVolumen(ruta, sonda: sonda) == .local
}

/// Una entrada de la tabla de montajes, tal como la devuelve el kernel sin preguntar al volumen.
public struct EntradaMontaje: Sendable, Equatable {
    public let tipo: String
    public let puntoMontaje: String
    public let origen: String
    public let libreBytes: Int64
    public let totalBytes: Int64
    /// `false` con `MNT_DONTBROWSE` (Preboot, VM…): no se ofrece como almacenamiento.
    public let navegable: Bool

    public init(tipo: String, puntoMontaje: String, origen: String,
                libreBytes: Int64 = 0, totalBytes: Int64 = 0, navegable: Bool = true) {
        self.tipo = tipo
        self.puntoMontaje = puntoMontaje
        self.origen = origen
        self.libreBytes = libreBytes
        self.totalBytes = totalBytes
        self.navegable = navegable
    }

    public var esDeRed: Bool { IdentificadorVolumen.esDeRed(tipo: tipo) }

    /// Host y puerto a sondear: los del identificador `red:` y, sin puerto explícito, el del protocolo.
    public var extremoRed: (host: String, puerto: UInt16)? {
        guard let identificador = IdentificadorVolumen.deRed(tipo: tipo, origen: origen),
              let separador = identificador.range(of: "://") else { return nil }
        let resto = identificador[separador.upperBound...]
        let autoridad = resto.prefix { $0 != "/" }
        let partes = autoridad.split(separator: ":", omittingEmptySubsequences: false)
        guard let host = partes.first, !host.isEmpty else { return nil }
        if partes.count == 2, let puerto = UInt16(partes[1]) { return (String(host), puerto) }
        switch tipo.lowercased() {
        case "smbfs": return (String(host), 445)
        case "afpfs": return (String(host), 548)
        case "nfs": return (String(host), 2049)
        default: return (String(host), origen.lowercased().hasPrefix("https://") ? 443 : 80)
        }
    }
}

/// Fuente de la tabla de montajes. Las pruebas inyectan la suya.
public protocol FuenteMontajes: Sendable {
    func entradas() -> [EntradaMontaje]
}

/// `getfsstat(MNT_NOWAIT)` con un búfer propio (no `getmntinfo`, cuyo búfer estático comparten todos).
public struct TablaMontajesSistema: FuenteMontajes {
    public init() {}

    public func entradas() -> [EntradaMontaje] {
        let cuenta = getfsstat(nil, 0, MNT_NOWAIT)
        guard cuenta > 0 else { return [] }
        let capacidad = Int(cuenta) + 8
        let bufer = UnsafeMutablePointer<statfs>.allocate(capacity: capacidad)
        defer { bufer.deallocate() }
        let leidas = getfsstat(bufer, Int32(MemoryLayout<statfs>.stride * capacidad), MNT_NOWAIT)
        guard leidas > 0 else { return [] }
        return (0..<Int(min(leidas, Int32(capacidad)))).map { indice in
            var copia = bufer[indice]
            let bloque = Int64(copia.f_bsize)
            return EntradaMontaje(
                tipo: leerCadenaCString(&copia.f_fstypename),
                puntoMontaje: leerCadenaCString(&copia.f_mntonname),
                origen: leerCadenaCString(&copia.f_mntfromname),
                libreBytes: Int64(clamping: copia.f_bavail) &* bloque,
                totalBytes: Int64(clamping: copia.f_blocks) &* bloque,
                navegable: copia.f_flags & UInt32(MNT_DONTBROWSE) == 0)
        }
    }
}

/// Cuánto queda y cuánto cabe en un disco ahora mismo. Es la única cifra de espacio de la app: la misma con la que el
/// gestor decide si algo cabe, sin contar lo que macOS podría purgar. Sale de la tabla de montajes: no toca el disco.
public struct EspacioDisco: Sendable, Equatable {
    public let libreBytes: Int64
    public let totalBytes: Int64

    /// El del disco montado en `punto`; nil si no está montado o no da su tamaño.
    public static func ahora(en punto: String, montajes: [EntradaMontaje] = AccesoMontajes.compartido.entradas()) -> EspacioDisco? {
        guard let montaje = montajes.last(where: { $0.puntoMontaje == punto }), montaje.totalBytes > 0 else { return nil }
        return EspacioDisco(libreBytes: min(max(0, montaje.libreBytes), montaje.totalBytes), totalBytes: montaje.totalBytes)
    }

    /// Lo que macOS ocupa ahora y soltaría si hiciera falta sitio. El Finder lo suma a lo disponible. Solo lo da el disco interno.
    public static func purgable(en ruta: String) -> Int64 {
        guard !ruta.hasPrefix("/Volumes/"),
              let valores = try? URL(fileURLWithPath: ruta, isDirectory: true)
                  .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let conPurgable = valores.volumeAvailableCapacityForImportantUsage, let libre = valores.volumeAvailableCapacity
        else { return 0 }
        return max(0, conPurgable - Int64(libre))
    }

    public var fraccionOcupada: Double { Self.fraccionOcupada(libre: Double(libreBytes), total: Double(totalBytes)) }

    /// Las barras de disco y de memoria crecen con lo ocupado. Sin total no hay fracción.
    public static func fraccionOcupada(libre: Double, total: Double) -> Double {
        total > 0 ? min(1, max(0, 1 - libre / total)) : 0
    }
}

/// Sondeo TCP: `true` si `host:puerto` acepta la conexión dentro del plazo.
public typealias SondaTCP = @Sendable (_ host: String, _ puerto: UInt16, _ plazo: TimeInterval) -> Bool

/// Cuándo se permite sondear un montaje de red por TCP.
///
/// Una conexión TCP a un host privado es una operación de red local sujeta a permiso de macOS
/// (TN3179). La app no la necesita para arrancar: solo para usar un almacenamiento compartido que la
/// persona ya configuró. Para no provocar el aviso al iniciar, en producción se difiere.
public enum PoliticaRed: Sendable, Equatable {
    /// Solo se sondea el destino configurado, y solo tras autorizarlo al usarlo o abrirlo (producción).
    case diferido
    /// Se sondean los montajes de red consultados (prueba de integración LAN con `--prueba-red-local`).
    case permitido
    /// No se sondea ningún montaje de red (copia de prueba sin opt-in explícito).
    case bloqueado

    /// Política de esta app según su identidad de bundle y sus argumentos de lanzamiento.
    ///
    /// Una copia de prueba (bundle de la familia `…pruebas`) bloquea toda sonda salvo que reciba el
    /// argumento explícito `--prueba-red-local`. Una variable de entorno heredada nunca activa la sonda.
    public static var predeterminada: PoliticaRed {
        guard AlmacenBrida.esBundleDePruebas(Bundle.main.bundleIdentifier) else { return .diferido }
        return CommandLine.arguments.contains("--prueba-red-local") ? .permitido : .bloqueado
    }
}

/// Resultado de mirar un montaje de red: sondeado accesible, sondeado inaccesible o no sondeado.
///
/// `sinComprobar` no es «accesible»: la app no afirma nada del host porque no lo ha tocado.
public enum EstadoRed: Sendable, Equatable {
    case accesible
    case inaccesible
    case sinComprobar
}

/// Decide si una ruta se puede tocar sin riesgo de colgarse.
public final class AccesoMontajes: Sendable {
    /// La de la app y la barra. Las pruebas crean la suya, con su propia caché.
    public static let compartido = AccesoMontajes(politica: .predeterminada)

    private let fuente: any FuenteMontajes
    private let sonda: SondaTCP
    private let plazo: TimeInterval
    private let vigencia: TimeInterval
    private let ahora: @Sendable () -> Date
    private let politica: PoliticaRed
    private let cache = Mutex<[String: (accesible: Bool, fecha: Date)]>([:])
    private let enCurso = Mutex<Set<String>>([])
    /// Destinos `host:puerto` autorizados explícitamente (el almacenamiento configurado al usarse).
    private let autorizados = Mutex<Set<String>>([])

    public init(fuente: any FuenteMontajes = TablaMontajesSistema(),
                sonda: @escaping SondaTCP = AccesoMontajes.sondaTCP,
                plazo: TimeInterval = 1, vigencia: TimeInterval = 10,
                ahora: @escaping @Sendable () -> Date = Date.init,
                politica: PoliticaRed = .permitido) {
        self.fuente = fuente
        self.sonda = sonda
        self.plazo = plazo
        self.vigencia = vigencia
        self.ahora = ahora
        self.politica = politica
    }

    public func entradas() -> [EntradaMontaje] { fuente.entradas() }

    /// El montaje que contiene `ruta`, por prefijo de texto y componentes. Sin `stat` ni `realpath`.
    public func montaje(de ruta: String) -> EntradaMontaje? {
        guard ruta.hasPrefix("/") else { return nil }
        let destino = URL(fileURLWithPath: ruta).standardizedFileURL.path
        return fuente.entradas()
            .filter { entrada in
                entrada.puntoMontaje == "/" || destino == entrada.puntoMontaje
                    || destino.hasPrefix(entrada.puntoMontaje + "/")
            }
            .max { $0.puntoMontaje.count < $1.puntoMontaje.count }
    }

    /// Autoriza el destino de un montaje para sondearlo. En producción (`diferido`) la app solo sondea lo
    /// que autoriza al usarlo o al abrir su almacenamiento; en `.bloqueado` la lista no habilita nada.
    public func autorizar(_ entrada: EntradaMontaje) {
        guard let extremo = entrada.extremoRed else { return }
        _ = autorizados.withLock { $0.insert("\(extremo.host):\(extremo.puerto)") }
    }

    /// Autoriza el destino del montaje que contiene `ruta`, si lo hay.
    public func autorizar(ruta: String) {
        guard let entrada = montaje(de: ruta) else { return }
        autorizar(entrada)
    }

    /// Autoriza los destinos de una lista de rutas (el almacemiento configurado al abrirlo).
    public func autorizarDestinos(entre rutas: [String]) {
        for ruta in rutas { autorizar(ruta: ruta) }
    }

    private func puedeSondear(_ clave: String) -> Bool {
        switch politica {
        case .permitido: return true
        case .bloqueado: return false
        case .diferido: return autorizados.withLock { $0.contains(clave) }
        }
    }

    /// Estado de un montaje: local siempre accesible; de red, sondeado o `sinComprobar` según la política.
    ///
    /// Un resultado de sondeo ya hecho se respeta aunque la consulta actual no esté autorizada: si un uso previo
    /// del destino comprobó que el host no responde, la banda y los listados deben verlo como inaccesible, no
    /// como «sin comprobar». Solo un montaje que nadie ha sondeado queda `sinComprobar`.
    public func estado(_ entrada: EntradaMontaje) -> EstadoRed {
        guard entrada.esDeRed else { return .accesible }
        guard let extremo = entrada.extremoRed else { return .inaccesible }
        let clave = "\(extremo.host):\(extremo.puerto)"
        let momento = ahora()
        if let guardado = cache.withLock({ $0[clave] }),
           momento.timeIntervalSince(guardado.fecha) < vigencia {
            return guardado.accesible ? .accesible : .inaccesible
        }
        // Sin sondeo permitido y sin dato reciente, la app no toca el host: queda sin comprobar.
        guard puedeSondear(clave) else { return .sinComprobar }
        // En el hilo principal no se espera nunca: se responde con lo último sabido y el sondeo se hace en
        // segundo plano para la próxima consulta. Un «accesible» caducado solo vale mientras es reciente
        // (tres vigencias, lo que tarda en llegar el siguiente refresco de la interfaz); más viejo, o sin dato,
        // cuenta como no accesible: un cable desconectado hace minutos no debe tocarse desde la interfaz.
        if Thread.isMainThread {
            sondearEnSegundoPlano(clave: clave, host: extremo.host, puerto: extremo.puerto)
            guard let guardado = cache.withLock({ $0[clave] }) else { return .inaccesible }
            return guardado.accesible && momento.timeIntervalSince(guardado.fecha) < vigencia * 3
                ? .accesible : .inaccesible
        }
        let resultado = sonda(extremo.host, extremo.puerto, plazo)
        cache.withLock { $0[clave] = (resultado, ahora()) }
        return resultado ? .accesible : .inaccesible
    }

    /// Local: sí. De red: solo si su host respondió (o un sondeo reciente lo confirmó); si no está comprobado o
    /// no responde, `false` (fallo cerrado: nunca se toca un montaje de red sin prueba de que responde).
    public func accesible(_ entrada: EntradaMontaje) -> Bool {
        estado(entrada) == .accesible
    }

    private func sondearEnSegundoPlano(clave: String, host: String, puerto: UInt16) {
        guard enCurso.withLock({ $0.insert(clave).inserted }) else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let resultado = sonda(host, puerto, plazo)
            cache.withLock { $0[clave] = (resultado, ahora()) }
            _ = enCurso.withLock { $0.remove(clave) }
        }
    }

    /// Sondea fuera del hilo principal los montajes de red que la política permite, para que la siguiente
    /// consulta desde la interfaz ya tenga respuesta. En producción solo sondea los destinos autorizados
    /// (el almacenamiento que se abre); en una copia de prueba sin opt-in no sondea nada.
    public func precalentar() async {
        let red = entradas().filter { entrada in
            guard let extremo = entrada.esDeRed ? entrada.extremoRed : nil else { return false }
            return puedeSondear("\(extremo.host):\(extremo.puerto)")
        }
        guard !red.isEmpty else { return }
        await Task.detached(priority: .userInitiated) { [self] in
            for entrada in red { _ = accesible(entrada) }
        }.value
    }

    /// `true` si `ruta` está en un montaje que se puede tocar. Sin montaje que la contenga, `false`.
    public func rutaAccesible(_ ruta: String) -> Bool {
        guard let entrada = montaje(de: ruta) else { return false }
        return accesible(entrada)
    }

    /// Estado de la ruta: `.accesible` para local; para red, `sinComprobar` si la política no la sondeó.
    /// Sin montaje que la contenga, `nil`.
    public func estado(deRuta ruta: String) -> EstadoRed? {
        guard let entrada = montaje(de: ruta) else { return nil }
        return estado(entrada)
    }

    /// Conexión TCP en un hilo aparte. Ni `getaddrinfo` (DNS caído) ni `connect` pueden retener a quien
    /// llama más del plazo: si se agota, se devuelve `false` y el hilo termina por su cuenta.
    public static let sondaTCP: SondaTCP = { host, puerto, plazo in
        let caja = CajaSonda()
        DispatchQueue.global(qos: .utility).async {
            caja.fijar(conectar(host: host, puerto: puerto, plazo: plazo))
        }
        guard caja.listo.wait(timeout: .now() + plazo + 0.2) == .success else { return false }
        return caja.valor
    }

    private static func conectar(host: String, puerto: UInt16, plazo: TimeInterval) -> Bool {
        var pistas = addrinfo()
        pistas.ai_family = AF_UNSPEC
        pistas.ai_socktype = SOCK_STREAM
        var lista: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(puerto), &pistas, &lista) == 0, let primera = lista else { return false }
        defer { freeaddrinfo(lista) }
        var actual: UnsafeMutablePointer<addrinfo>? = primera
        while let direccion = actual {
            let socketFD = socket(direccion.pointee.ai_family, direccion.pointee.ai_socktype,
                                  direccion.pointee.ai_protocol)
            if socketFD >= 0 {
                defer { close(socketFD) }
                _ = fcntl(socketFD, F_SETFL, fcntl(socketFD, F_GETFL) | O_NONBLOCK)
                var noSenal: Int32 = 1
                setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSenal, socklen_t(MemoryLayout<Int32>.size))
                let codigo = connect(socketFD, direccion.pointee.ai_addr, direccion.pointee.ai_addrlen)
                if codigo == 0 { return true }
                if errno == EINPROGRESS {
                    var espera = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
                    if poll(&espera, 1, Int32(plazo * 1000)) == 1 {
                        var fallo: Int32 = 0
                        var largo = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &fallo, &largo) == 0, fallo == 0 {
                            return true
                        }
                    }
                }
            }
            actual = direccion.pointee.ai_next
        }
        return false
    }
}

/// Resultado de un sondeo que puede llegar después de que quien espera se haya ido.
private final class CajaSonda: Sendable {
    private let resultado = Mutex<Bool?>(nil)
    let listo = DispatchSemaphore(value: 0)

    func fijar(_ valor: Bool) {
        resultado.withLock { $0 = valor }
        listo.signal()
    }

    var valor: Bool { resultado.withLock { $0 } ?? false }
}

/// Ejecuta `trabajo` fuera del hilo de quien llama y devuelve `nil` si no termina en `segundos`. Un
/// syscall colgado no se puede cancelar: el hilo queda ocupado, pero quien espera sigue.
public func conPlazo<T: Sendable>(_ segundos: TimeInterval,
                                  _ trabajo: @escaping @Sendable () -> T) async -> T? {
    await withCheckedContinuation { (continuacion: CheckedContinuation<T?, Never>) in
        let unaVez = ContinuacionUnica(continuacion: continuacion)
        DispatchQueue.global(qos: .utility).async { unaVez.reanudar(trabajo()) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + segundos) { unaVez.reanudar(nil) }
    }
}

private final class ContinuacionUnica<T: Sendable>: Sendable {
    private let continuacion: CheckedContinuation<T?, Never>
    private let resuelto = Mutex(false)

    init(continuacion: CheckedContinuation<T?, Never>) {
        self.continuacion = continuacion
    }

    func reanudar(_ valor: T?) {
        let primero = resuelto.withLock { hecho -> Bool in
            defer { hecho = true }
            return !hecho
        }
        if primero { continuacion.resume(returning: valor) }
    }
}
