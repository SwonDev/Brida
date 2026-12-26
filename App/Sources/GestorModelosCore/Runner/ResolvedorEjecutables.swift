import Foundation
import Darwin

public struct EstadoDependenciaBase: Decodable, Equatable, Sendable {
    public let id: String
    public let estado: String?
    public let estadoVersion: String?
    public let ruta: String?
    public let decision: String?
    public let aviso: String?

    enum CodingKeys: String, CodingKey {
        case id, estado, ruta, decision, aviso
        case estadoVersion = "estado_version"
    }
}

private struct RespuestaEstadoBase: Decodable {
    let dependencias: [EstadoDependenciaBase]
}

private final class SalidaBaseAcotada: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var datos = Data()
    private var excedeLimite = false
    private let limite = 4 * 1024 * 1024

    func agregar(_ bloque: Data) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        guard !excedeLimite else { return }
        guard datos.count + bloque.count <= limite else {
            excedeLimite = true
            datos.removeAll(keepingCapacity: false)
            return
        }
        datos.append(bloque)
    }

    func obtener() -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return excedeLimite ? nil : datos
    }
}

private final class CacheBaseEstado: @unchecked Sendable {
    struct Entrada: Sendable {
        let caduca: Date
        let dependencias: [String: EstadoDependenciaBase]
    }

    private let cerrojo = NSLock()
    private var entradas: [String: Entrada] = [:]

    func vaciar() {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        entradas.removeAll()
    }

    func obtener(_ clave: String, ahora: Date = Date(), cargar: () -> Entrada) -> Entrada {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        if let entrada = entradas[clave], entrada.caduca > ahora {
            return entrada
        }
        entradas.removeValue(forKey: clave)
        let entrada = cargar()
        entradas[clave] = entrada
        return entrada
    }
}

/// Búsqueda común de ejecutables para los procesos de Brida.
public enum ResolvedorEjecutables {
    private static let cacheBaseEstado = CacheBaseEstado()

    /// Tras instalar una herramienta: la siguiente consulta vuelve a mirar qué hay.
    public static func olvidarDependencias() { cacheBaseEstado.vaciar() }

    public static func directorios(path: String?, casa: String) -> [String] {
        let personales = [".local/bin", ".bun/bin"].map {
            URL(fileURLWithPath: casa).appendingPathComponent($0).path
        } + ["/opt/homebrew/bin", "/usr/local/bin"]
        var vistos = Set<String>()
        return ((path ?? "").split(separator: ":").map(String.init) + personales)
            .filter { vistos.insert($0).inserted }
    }

    public static func buscar(_ nombre: String, path: String?, casa: String,
                              esEjecutable: (String) -> Bool = {
                                  FileManager.default.isExecutableFile(atPath: $0)
                              }) -> String? {
        directorios(path: path, casa: casa).lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent(nombre).path }
            .first(where: esEjecutable)
    }

    /// Ruta del ejecutable externo sin clasificación de dependencias: la búsqueda
    /// común de Brida (PATH e instalaciones habituales). La usan las detecciones
    /// de vídeo cuando el backend aún no publica `base estado`.
    public static func primeraRuta(
        _ nombre: String,
        entorno: [String: String],
        casa: String? = nil,
        esEjecutable: (String) -> Bool = {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    ) -> URL? {
        let home = casa ?? entorno["HOME"] ?? NSHomeDirectory()
        guard let ruta = buscar(nombre, path: entorno["PATH"], casa: home,
                                esEjecutable: esEjecutable) else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    /// Orden de Brida que viaja en la app. Nunca se busca en el PATH ni en `~/.local/bin`, que quedan para las
    /// herramientas ajenas: si falta, el lanzamiento falla con esta ruta.
    public static func ordenPropia(_ nombre: String, recursosBundle: URL? = Bundle.main.resourceURL) -> URL {
        (recursosBundle ?? Bundle.main.bundleURL)
            .appendingPathComponent("backend/bin", isDirectory: true)
            .appendingPathComponent(nombre)
    }

    /// `modelos-control` de la app o, en desarrollo, el que indique `BRIDA_MODELOS_CONTROL`.
    public static func rutaModelosControl(
        recursosBundle: URL? = Bundle.main.resourceURL,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        let indicado = entorno["BRIDA_MODELOS_CONTROL"].flatMap { $0.isEmpty ? nil : $0 }
        return [ordenPropia("modelos-control", recursosBundle: recursosBundle).path, indicado]
            .compactMap(\.self).first(where: esEjecutable)
    }

    public static func dependenciaBase(
        _ id: String,
        recursosBundle: URL? = Bundle.main.resourceURL,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        casa: String? = nil,
        tiempoMaximoS: TimeInterval = 25,
        esEjecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> EstadoDependenciaBase? {
        let home = casa ?? entorno["HOME"] ?? NSHomeDirectory()
        guard let control = rutaModelosControl(recursosBundle: recursosBundle, entorno: entorno,
                                                esEjecutable: esEjecutable) else { return nil }

        let clave = [control, home, entorno["PATH"] ?? ""].joined(separator: "\u{0}")
        let ahora = Date()
        return cacheBaseEstado.obtener(clave, ahora: ahora) {
            guard let datos = ejecutarBaseEstado(control, entorno: entorno, casa: home,
                                                  tiempoMaximoS: tiempoMaximoS),
                  let respuesta = try? JSONDecoder().decode(RespuestaEstadoBase.self, from: datos) else {
                return .init(caduca: ahora.addingTimeInterval(5), dependencias: [:])
            }
            let filas = Dictionary(respuesta.dependencias.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
            return .init(caduca: ahora.addingTimeInterval(60), dependencias: filas)
        }.dependencias[id]
    }

    static func ejecutarBaseEstado(_ control: String, entorno: [String: String], casa: String,
                                   tiempoMaximoS: TimeInterval = 25) -> Data? {
        ejecutarBase(control, argumentos: OrdenBackend.baseEstado.argumentos, entorno: entorno,
                     casa: casa, tiempoMaximoS: tiempoMaximoS)
    }

    /// Ejecuta una orden de `modelos-control` contra el backend de control con la misma
    /// contención de salida, entorno y plazos que `base estado`.
    static func ejecutarBase(_ control: String, argumentos: [String], entorno: [String: String],
                             casa: String, tiempoMaximoS: TimeInterval = 25) -> Data? {
        let proceso = Process()
        let salida = Pipe()
        let terminacion = DispatchSemaphore(value: 0)
        proceso.executableURL = URL(fileURLWithPath: control)
        proceso.arguments = argumentos
        proceso.terminationHandler = { _ in terminacion.signal() }
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = salida
        proceso.standardError = salida
        proceso.environment = [
            "HOME": casa,
            "PATH": entorno["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        for clave in ["BRIDA_MODELOS_CONTROL", "GESTOR_LIB"] {
            if let valor = entorno[clave], !valor.isEmpty { proceso.environment?[clave] = valor }
        }
        let lectorTerminado = DispatchSemaphore(value: 0)
        let acumulador = SalidaBaseAcotada()
        DispatchQueue.global(qos: .utility).async {
            defer { lectorTerminado.signal() }
            let lectura = salida.fileHandleForReading
            while true {
                let bloque = lectura.availableData
                if bloque.isEmpty { break }
                acumulador.agregar(bloque)
            }
        }
        do {
            try proceso.run()
        } catch {
            try? salida.fileHandleForWriting.close()
            _ = lectorTerminado.wait(timeout: .now() + 1)
            return nil
        }
        // El proceso hijo conserva su descriptor; cerrar el del padre permite
        // que el lector reciba EOF cuando termine el backend.
        try? salida.fileHandleForWriting.close()
        let plazo = max(0.01, tiempoMaximoS)
        guard terminacion.wait(timeout: .now() + plazo) == .success else {
            if proceso.isRunning { proceso.terminate() }
            if terminacion.wait(timeout: .now() + 1) == .timedOut, proceso.isRunning {
                _ = Darwin.kill(proceso.processIdentifier, SIGKILL)
                _ = terminacion.wait(timeout: .now() + 1)
            }
            _ = lectorTerminado.wait(timeout: .now() + 1)
            return nil
        }
        guard lectorTerminado.wait(timeout: .now() + 1) == .success,
              proceso.terminationStatus == 0,
              let datos = acumulador.obtener() else { return nil }
        return datos
    }
}
