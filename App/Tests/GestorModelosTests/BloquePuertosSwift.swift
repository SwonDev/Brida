//
//  BloquePuertosSwift.swift — candado entre procesos para un bloque de puertos de prueba
//
//  El backend reserva sus bloques de puertos con un candado flock por bloque en una carpeta
//  COMPARTIDA por toda la máquina (`/private/tmp/brida-puertos`, ver `puertos_prueba` del
//  paquete). Las suites de vía real de Swift (AjustesMotorTests y ServidorMotorControlTests)
//  antes sólo sondeaban el puerto libre: dos ejecuciones de `swift test` pueden elegir el mismo
//  puerto entre la sonda y el arranque del motor. Este helper toma el mismo cerrojo: un archivo
//  de cerrojo por bloque con flock exclusivo no bloqueante, reintentado hasta un plazo, y se
//  libera al cerrar el descriptor. El SO suelta el cerrojo si el proceso muere, así que un
//  cerrojo olvidado no queda tomado.
//

import Darwin
import Foundation
import GestorModelosCore

/// Error claro al abrir, tomar o esperar el cerrojo de un bloque.
nonisolated struct ErrorBloquePuertosSwift: Error, CustomStringConvertible {
    let mensaje: String
    nonisolated var description: String { mensaje }
}

/// Error de configuración con el mismo texto que el backend cuando un puerto sale del rango legal.
nonisolated struct ErrorConfiguracionPuertosSwift: Error, CustomStringConvertible {
    let mensaje: String
    nonisolated var description: String { mensaje }
}

/// Carpeta de trabajo propia de una prueba, dentro de la raíz temporal (`BRIDA_TMP`). La ruta es la canónica,
/// sin enlaces, porque la carpeta de candados los rechaza. Quien la pide la borra.
nonisolated func carpetaDePrueba(_ nombre: String) throws -> String {
    guard let raiz = BloquePuertosSwift.raizTemporalPruebas else {
        throw ErrorBloquePuertosSwift(mensaje: "sin raíz temporal local de pruebas")
    }
    let carpeta = raiz + "/pruebas-gestor/aislados/\(nombre)-\(getpid())-\(UUID().uuidString.prefix(6))"
    try FileManager.default.createDirectory(atPath: carpeta, withIntermediateDirectories: true)
    guard let canonica = realpath(carpeta, nil) else {
        throw ErrorBloquePuertosSwift(mensaje: "no se pudo canonicalizar \(carpeta) (errno \(errno))")
    }
    defer { free(canonica) }
    return String(cString: canonica)
}

/// Cerrojo de un bloque de diez puertos (`base`...`base+9`), en la carpeta compartida.
nonisolated final class BloquePuertosSwift: @unchecked Sendable {
    /// Resolución de una carpeta de trabajo: la ruta elegida o el error que impide usarla.
    struct ResolucionCarpetaPuertos: Sendable, Equatable {
        let ruta: String
        let error: String?
    }

    /// Candados compartidos por toda la máquina: dos copias del repositorio usan las mismas bases de
    /// puertos (8890, 9390, 9400…), así que una carpeta por checkout no los excluiría entre sí.
    static let carpetaCandadosCompartida = "/private/tmp/brida-puertos"

    /// Sandboxes de prueba compartidos cuando el checkout no está en un disco local.
    static let raizTemporalPruebasCompartida = "/private/tmp/brida-pruebas"

    /// Raíz temporal del checkout (`<repo>/tmp`), derivada del archivo fuente, nunca de una ruta fija.
    static let raizTemporalCheckout: String = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // GestorModelosTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // App
        .deletingLastPathComponent() // raíz del checkout
        .appendingPathComponent("tmp")
        .resolvingSymlinksInPath().path

    private static let resolucionGlobal = resolverCarpetaCandados()

    /// Carpeta de candados, con el mismo orden y la misma regla que
    /// `gestor_modelos.puertos_prueba.carpeta_candados()`:
    /// 1. `BRIDA_PUERTO_LOCK_DIR`, si está definida y es local (si es de red: error claro, sin crear nada).
    /// 2. `/private/tmp/brida-puertos`, compartida y local siempre.
    ///
    /// La ruta se inspecciona con `lstat` sin canonicalizar antes: cualquier componente que sea un enlace
    /// simbólico se rechaza (resolverlo ocultaría justo el enlace que hay que rechazar).
    static func resolverCarpetaCandados(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        sonda: @Sendable (String) -> Bool? = localidadPorStatfs
    ) -> ResolucionCarpetaPuertos {
        let ruta: String
        let origen: String
        if let indicada = entorno["BRIDA_PUERTO_LOCK_DIR"], !indicada.isEmpty {
            ruta = indicada
            origen = "BRIDA_PUERTO_LOCK_DIR"
        } else {
            ruta = carpetaCandadosCompartida
            origen = "carpeta compartida de candados"
        }
        if let error = componentesSinEnlaces(ruta) {
            return ResolucionCarpetaPuertos(ruta: ruta, error: error)
        }
        return resolverLocalidad(ruta, origen: origen, sonda: sonda)
    }

    /// Raíz de los sandboxes de prueba, sin candados: `BRIDA_TMP`; si no, `tmp/` del checkout cuando
    /// es local; si no, `/private/tmp/brida-pruebas`. Nunca un volumen de red ni la carpeta de datos.
    static func resolverRaizTemporalPruebas(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        sonda: @Sendable (String) -> Bool? = localidadPorStatfs
    ) -> ResolucionCarpetaPuertos {
        if let temporal = entorno["BRIDA_TMP"], !temporal.isEmpty {
            // La raíz de sandboxes no necesita el rechazo de enlaces del candado: aquí no hay exclusión entre
            // procesos y se mantiene la resolución de enlaces de siempre.
            let ruta = URL(fileURLWithPath: temporal).resolvingSymlinksInPath().path
            return resolverLocalidad(ruta, origen: "BRIDA_TMP", sonda: sonda)
        }
        if esVolumenLocal(raizTemporalCheckout, sonda: sonda) {
            return ResolucionCarpetaPuertos(ruta: raizTemporalCheckout, error: nil)
        }
        return ResolucionCarpetaPuertos(ruta: raizTemporalPruebasCompartida, error: nil)
    }

    /// Raíz temporal de las pruebas o `nil` cuando la ruta elegida no se puede usar.
    static var raizTemporalPruebas: String? {
        let resolucion = resolverRaizTemporalPruebas()
        return resolucion.error == nil ? resolucion.ruta : nil
    }

    /// Rechaza `ruta` si algún componente existente es un enlace simbólico o si un tramo intermedio no es un
    /// directorio. Se inspecciona con `lstat`, sin canonicalizar antes: resolver el enlace ocultaría justo lo
    /// que hay que rechazar. Los componentes que aún no existen se crean después.
    static func componentesSinEnlaces(_ ruta: String) -> String? {
        var parcial = ""
        for componente in (ruta as NSString).pathComponents {
            if componente == "/" {
                parcial = "/"
                continue
            }
            parcial = (parcial as NSString).appendingPathComponent(componente)
            var info = stat()
            if lstat(parcial, &info) != 0 {
                if errno == ENOENT { return nil }
                let causa = errno
                return "no se pudo comprobar la carpeta de candados \(ruta): \(parcial) "
                    + "(errno \(causa): \(String(cString: strerror(causa))))"
            }
            let tipo = info.st_mode & S_IFMT
            if tipo == S_IFLNK {
                return "la carpeta de candados \(ruta) pasa por el enlace simbólico \(parcial); "
                    + "por seguridad no se usa"
            }
            if tipo != S_IFDIR {
                return "la carpeta de candados \(ruta) tiene un componente que no es un directorio: \(parcial)"
            }
        }
        return nil
    }

    /// Una sola validación para las dos carpetas. Distingue red de «no se pudo comprobar»: un `statfs`
    /// que falla no autoriza a decir que la ruta es de red.
    private static func resolverLocalidad(_ ruta: String, origen: String,
                                          sonda: @Sendable (String) -> Bool?) -> ResolucionCarpetaPuertos {
        switch localidadVolumen(ruta, sonda: sonda) {
        case .local:
            return ResolucionCarpetaPuertos(ruta: ruta, error: nil)
        case .red:
            return ResolucionCarpetaPuertos(
                ruta: ruta,
                error: "la carpeta \(ruta) (de \(origen)) está en un volumen de red: un candado no puede "
                    + "vivir ahí; define BRIDA_PUERTO_LOCK_DIR en el disco local")
        case .indeterminada:
            return ResolucionCarpetaPuertos(
                ruta: ruta,
                error: "no se pudo comprobar si \(ruta) (de \(origen)) está en un volumen local: `statfs` "
                    + "no respondió; define BRIDA_PUERTO_LOCK_DIR en el disco local")
        }
    }

    /// Crea la carpeta con modo 0700 si falta y, si ya existe, exige que sea un directorio real (no un
    /// enlace) del usuario actual con modo exacto 0700: otro usuario, un enlace o permisos más abiertos
    /// podrían redirigir o exponer los candados. No corrige en silencio una carpeta existente. Devuelve el
    /// mensaje de error o `nil`.
    ///
    /// `uidEsperado` se inyecta solo desde las pruebas para simular un propietario ajeno sin privilegios;
    /// en producción vale siempre `getuid()`. `antesDeCrear` también es solo de pruebas: se ejecuta una vez,
    /// con la carpeta todavía sin publicar en `ruta`, para simular a otro proceso que gana la carrera. En
    /// producción vale `nil`.
    static func prepararCarpetaCompartida(_ ruta: String, uidEsperado: uid_t = getuid(),
                                          antesDeCrear: (() -> Void)? = nil) -> String? {
        var info = stat()
        if lstat(ruta, &info) != 0,
           let error = publicarCarpetaPrivada(ruta, antesDeCrear: antesDeCrear) {
            return error
        }
        return validarCarpetaExistente(ruta, uidEsperado: uidEsperado)
    }

    /// Publica en `ruta` una carpeta que ya es 0700, sea cual sea el umask: se crea al lado con `mkdtemp`, se
    /// fija el modo con `chmod` y se renombra con `RENAME_EXCL`. Así `ruta` nunca existe con otro modo (ni
    /// siquiera un instante, que otro proceso rechazaría) y lo que ya esté ahí no se sustituye: lo juzga
    /// después la validación estricta.
    private static func publicarCarpetaPrivada(_ ruta: String, antesDeCrear: (() -> Void)?) -> String? {
        func fallo(_ causa: Int32) -> String {
            "no se pudo preparar la carpeta de candados \(ruta) (errno \(causa): \(String(cString: strerror(causa))))"
        }
        var destino = ruta
        while destino.count > 1 && destino.hasSuffix("/") { destino.removeLast() }
        do {
            try FileManager.default.createDirectory(
                atPath: (destino as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        } catch {
            return "no se pudo preparar la carpeta de candados \(ruta): \(error)"
        }
        var plantilla = Array((destino + ".nueva-XXXXXX").utf8CString)
        let creada: String? = plantilla.withUnsafeMutableBufferPointer { bytes in
            guard let base = bytes.baseAddress, mkdtemp(base) != nil else { return nil }
            return String(cString: base)
        }
        guard let temporal = creada else { return fallo(errno) }
        defer { rmdir(temporal) } // Tras publicarla ya no existe; solo limpia cuando no se llegó a publicar.
        guard chmod(temporal, 0o700) == 0 else { return fallo(errno) }
        antesDeCrear?()
        guard renamex_np(temporal, destino, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else { return fallo(errno) }
        return nil
    }

    /// Exige que `ruta` exista como directorio real del usuario actual y con modo exacto 0700.
    private static func validarCarpetaExistente(_ ruta: String, uidEsperado: uid_t) -> String? {
        var info = stat()
        guard lstat(ruta, &info) == 0 else {
            let causa = errno
            return "no se pudo comprobar la carpeta de candados \(ruta) (errno \(causa): "
                + "\(String(cString: strerror(causa))))"
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            return "la carpeta de candados \(ruta) existe pero no es un directorio"
        }
        guard info.st_uid == uidEsperado else {
            return "la carpeta de candados \(ruta) pertenece a otro usuario (uid \(info.st_uid)); "
                + "por seguridad no se usa"
        }
        let modo = info.st_mode & 0o7777
        guard modo == 0o700 else {
            return "la carpeta de candados \(ruta) tiene permisos \(String(modo, radix: 8)); "
                + "por seguridad debe ser 0700"
        }
        return nil
    }

    static let tamanoBloque = 10
    static let puertoMinimo = 1024
    static let puertoMaximo = 65535

    /// Comprueba la base alineada y que quepan todos los bloques completos antes de tocar candados o sockets.
    static func validarConfiguracionPuertos(base: Int, bloques: Int) throws {
        guard base >= puertoMinimo && base <= puertoMaximo else {
            throw ErrorConfiguracionPuertosSwift(
                mensaje: "configuración de puertos: el puerto \(base) está fuera del rango legal "
                    + "\(puertoMinimo)–\(puertoMaximo)")
        }
        guard base % tamanoBloque == 0 else {
            throw ErrorBloquePuertosSwift(
                mensaje: "configuración de puertos: la base \(base) debe ser múltiplo de "
                    + "\(tamanoBloque) para no solapar bloques")
        }
        guard bloques > 0 else {
            throw ErrorConfiguracionPuertosSwift(mensaje: "el número de bloques debe ser al menos 1: \(bloques)")
        }

        let (extensionBloques, desbordaMultiplicacion) = tamanoBloque.multipliedReportingOverflow(by: bloques)
        guard !desbordaMultiplicacion else {
            throw ErrorConfiguracionPuertosSwift(
                mensaje: "configuración de puertos: el puerto \(Int.max) está fuera del rango legal "
                    + "\(puertoMinimo)–\(puertoMaximo)")
        }
        let (ultimo, desbordaSuma) = base.addingReportingOverflow(extensionBloques - 1)
        guard !desbordaSuma && ultimo <= puertoMaximo else {
            let puertoInvalido = desbordaSuma ? Int.max : ultimo
            throw ErrorConfiguracionPuertosSwift(
                mensaje: "configuración de puertos: el puerto \(puertoInvalido) está fuera del rango legal "
                    + "\(puertoMinimo)–\(puertoMaximo)")
        }
    }

    /// Defensa final antes de convertir el puerto al tipo de 16 bits que recibe `bind()`.
    static func puertoEnRango(_ puerto: Int) -> Bool {
        puertoMinimo <= puerto && puerto <= puertoMaximo
    }

    let base: Int
    let archivo: String

    /// Descriptor del archivo de cerrojo; -1 una vez liberado.
    private var descriptor: Int32

    private init(base: Int, archivo: String, descriptor: Int32) {
        self.base = base
        self.archivo = archivo
        self.descriptor = descriptor
    }

    deinit { liberar() }

    /// Toma el cerrojo del bloque `base`. Solo reintenta contención real hasta el plazo; los fallos
    /// de apertura y los errores permanentes de flock se informan en cuanto ocurren.
    static func reservar(base: Int, esperaSegundos: TimeInterval = 30,
                         carpeta: String? = nil,
                         antesDeCrear: (() -> Void)? = nil) async throws -> BloquePuertosSwift {
        let archivo = "\(try Self.carpetaPreparada(carpeta, base: base, antesDeCrear: antesDeCrear))/bloque-\(base).lock"

        let limite = Date().addingTimeInterval(max(0, esperaSegundos))
        while true {
            let fd = open(archivo, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                let causa = errno
                throw ErrorBloquePuertosSwift(
                    mensaje: "no se pudo abrir el cerrojo \(archivo) (errno \(causa): \(String(cString: strerror(causa))))")
            }

            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                // Identidad del archivo: si el cerrojo se retiró y otro lo recreó, este
                // candado no protege a nadie; se descarta y se reintenta con el vigente.
                if identidadEnRutaCoincide(archivo: archivo, descriptor: fd) {
                    return BloquePuertosSwift(base: base, archivo: archivo, descriptor: fd)
                }
                close(fd)
            } else {
                let causa = errno
                close(fd)
                guard causa == EWOULDBLOCK || causa == EAGAIN || causa == EINTR else {
                    throw ErrorBloquePuertosSwift(
                        mensaje: "no se pudo tomar el cerrojo \(archivo) con flock (errno \(causa): \(String(cString: strerror(causa))))")
                }
            }

            let restante = limite.timeIntervalSinceNow
            guard restante > 0 else { break }
            try await Task.sleep(for: .nanoseconds(Int64(min(0.25, restante) * 1_000_000_000)))
        }
        throw ErrorBloquePuertosSwift(
            mensaje: "el bloque de puertos \(base)-\(base + Self.tamanoBloque - 1) está ocupado por otro proceso "
                + "(cerrojo \(archivo)); se agotó la espera de \(Int(max(0, esperaSegundos))) s")
    }

    /// Carpeta de candados lista para usar con una base alineada. `propia` es la carpeta de una prueba del
    /// mecanismo; sin ella, la compartida de la máquina. Las dos pasan por la misma resolución y la misma
    /// creación; una base desalineada falla antes de crear nada.
    private static func carpetaPreparada(_ propia: String?, base: Int,
                                         antesDeCrear: (() -> Void)? = nil) throws -> String {
        try validarConfiguracionPuertos(base: base, bloques: 1)
        let resolucion = propia.map { resolverCarpetaCandados(entorno: ["BRIDA_PUERTO_LOCK_DIR": $0]) }
            ?? resolucionGlobal
        if let error = resolucion.error {
            throw ErrorBloquePuertosSwift(mensaje: error)
        }
        if let error = prepararCarpetaCompartida(resolucion.ruta, antesDeCrear: antesDeCrear) {
            throw ErrorBloquePuertosSwift(mensaje: error)
        }
        return resolucion.ruta
    }

    /// Confirma que el descriptor sigue apuntando al archivo que existe bajo esa ruta.
    static func identidadEnRutaCoincide(archivo: String, descriptor: Int32) -> Bool {
        var statEnRuta = stat()
        var statAbierto = stat()
        return stat(archivo, &statEnRuta) == 0
            && fstat(descriptor, &statAbierto) == 0
            && statEnRuta.st_dev == statAbierto.st_dev
            && statEnRuta.st_ino == statAbierto.st_ino
    }

    /// Suelta el cerrojo del bloque. Seguro de llamar varias veces; el SO también lo suelta si el
    /// proceso muere sin llamarlo.
    func liberar() {
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
    }

    /// Reserva el primer bloque libre de un rango de candidatas: recorre las bases desde `desde`
    /// en pasos de `tamanoBloque` y acepta la primera cuyo cerrojo se pueda tomar y cuyos diez
    /// puertos estén libres, la misma comprobación que hace `puertos_prueba.reservar` del backend.
    /// Un bloque tomado por otro proceso se salta en vez de esperarse: un titular puede
    /// conservarlo durante minutos (pruebas largas u otras suites) y esperar solo alargaría la
    /// ejecución. Si ningún bloque de las `candidatos` candidatas está libre, lo informa con
    /// `ErrorBloquePuertosSwift`.
    static func reservarLibre(desde base: Int, candidatos: Int,
                              carpeta: String? = nil) async throws -> BloquePuertosSwift {
        try validarConfiguracionPuertos(base: base, bloques: candidatos)
        let candados = try Self.carpetaPreparada(carpeta, base: base)

        for paso in 0..<candidatos {
            let candidata = base + paso * Self.tamanoBloque
            let archivo = "\(candados)/bloque-\(candidata).lock"
            // Una candidata que no se pueda tomar (otro proceso la tiene, el archivo se
            // sustituyó o no se puede abrir) se salta: la asignación necesita cualquier bloque
            // libre, no una base concreta.
            guard let descriptor = try Self.tomarCerrojoSinEspera(archivo) else { continue }
            if Self.bloquePuertosLibres(candidata) {
                return BloquePuertosSwift(base: candidata, archivo: archivo, descriptor: descriptor)
            }
            close(descriptor) // Puertos ocupados: al soltar el cerrojo, su titular actual puede continuar.
        }
        throw ErrorBloquePuertosSwift(
            mensaje: "ninguno de los \(candidatos) bloques candidatos desde la base \(base) está libre "
                + "(cerrojos en \(candados))")
    }

    /// Toma el cerrojo de `archivo` sin esperar. Devuelve el descriptor, o `nil` si la candidata
    /// debe saltarse (otro proceso lo tiene, el archivo se sustituyó o no se puede abrir). Los
    /// errores permanentes de flock se informan. Refleja a `puertos_prueba._tomar_candado` del
    /// backend.
    private static func tomarCerrojoSinEspera(_ archivo: String) throws -> Int32? {
        let fd = open(archivo, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            if identidadEnRutaCoincide(archivo: archivo, descriptor: fd) { return fd }
            close(fd)
            return nil
        }
        let causa = errno
        close(fd)
        guard causa == EWOULDBLOCK || causa == EAGAIN || causa == EINTR else {
            throw ErrorBloquePuertosSwift(
                mensaje: "no se pudo tomar el cerrojo \(archivo) con flock (errno \(causa): \(String(cString: strerror(causa))))")
        }
        return nil
    }

    /// True si los diez puertos del bloque se pueden usar (ningún servicio vivo los ocupa).
    /// Refleja a `puertos_prueba._bloque_libre` del backend.
    private static func bloquePuertosLibres(_ base: Int) -> Bool {
        guard puertoEnRango(base), base <= puertoMaximo - tamanoBloque + 1 else { return false }
        for puerto in base..<min(base + tamanoBloque, puertoMaximo + 1) where !puertoDisponible(puerto) {
            return false
        }
        return true
    }

    /// Enlaza un puerto para una prueba y deja el socket abierto: el puerto queda ocupado hasta
    /// cerrar el descriptor. Si el puerto está en TIME_WAIT (lo dejó una ejecución reciente), lo
    /// enlaza con SO_REUSEADDR: el socket sigue ocupando el puerto y una sonda de bind estricto
    /// (como la que usa `preparar`) lo encontrará en uso. Devuelve el descriptor, o `nil` si el
    /// puerto no se puede ocupar.
    static func enlazarPuertoDePrueba(_ puerto: Int) -> Int32? {
        guard puertoEnRango(puerto) else { return nil }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        if enlazar(descriptor, puerto: puerto, reutilizable: false) { return descriptor }
        guard enlazar(descriptor, puerto: puerto, reutilizable: true) else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// True si 127.0.0.1:<puerto> está disponible: un bind estricto tiene éxito, o el puerto está
    /// en TIME_WAIT (lo dejó una ejecución reciente) y nadie escucha. Refleja a
    /// `puertos_prueba._puerto_libre` del backend.
    private static func puertoDisponible(_ puerto: Int) -> Bool {
        guard puertoEnRango(puerto) else { return false }
        // Un bind sin conexión no deja TIME_WAIT, así que la sonda se cierra enseguida.
        if enlazarSonda(puerto, reutilizable: false) { return true }
        guard enlazarSonda(puerto, reutilizable: true) else { return false }
        // El puerto aceptó el bind, pero un connect decide: rechazado significa TIME_WAIT
        // (reutilizable); aceptado significa que hay un servicio vivo escuchando.
        let conexion = socket(AF_INET, SOCK_STREAM, 0)
        guard conexion >= 0 else { return false }
        var direccion = Self.direccion(puerto: puerto)
        let conectado = withUnsafePointer(to: &direccion) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(conexion, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(conexion)
        if conectado == 0 { return false }
        return errno == ECONNREFUSED
    }

    /// Enlaza un descriptor ya abierto a un puerto; con `reutilizable` activa SO_REUSEADDR antes.
    private static func enlazar(_ descriptor: Int32, puerto: Int, reutilizable: Bool) -> Bool {
        guard puertoEnRango(puerto) else { return false }
        if reutilizable {
            var uno: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &uno, socklen_t(MemoryLayout<Int32>.size))
        }
        var direccion = Self.direccion(puerto: puerto)
        return withUnsafePointer(to: &direccion) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    /// Sondea un puerto con un socket que se cierra enseguida de enlazarlo.
    private static func enlazarSonda(_ puerto: Int, reutilizable: Bool) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        let enlazado = enlazar(descriptor, puerto: puerto, reutilizable: reutilizable)
        close(descriptor)
        return enlazado
    }

    private static func direccion(puerto: Int) -> sockaddr_in {
        var direccion = sockaddr_in()
        direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        direccion.sin_family = sa_family_t(AF_INET)
        direccion.sin_port = in_port_t(UInt16(puerto).bigEndian)
        direccion.sin_addr.s_addr = inet_addr("127.0.0.1")
        return direccion
    }
}
