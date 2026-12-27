//
//  DobleBackend.swift — instalador del ejecutable doble para pruebas del runner
//
//  El script vive en Tests/.../Recursos y se copia a un directorio temporal
//  con permiso de ejecución. Nunca se invoca al modelos-control real.
//

import Foundation
import GestorModelosCore
#if canImport(Darwin)
import Darwin
#endif

enum DobleError: Error { case sinRecurso }

struct DobleBackend: Sendable {
    let directorio: URL
    /// HOME aislado de la propia prueba: se deriva del sandbox temporal, nunca una ruta fija.
    let casaAislada: URL
    let binario: URL
    let marcador: String
    let configuracion: BackendProcessRunner.Configuracion
    let reloj: RelojManual

    init(
        modo: String = "ok",
        jobId: String? = nil,
        estado: String = "ok",
        conError: Bool = false,
        bytes: Int = 100_000,
        retardo: Double = 30,
        limiteTiempo: Duration = .seconds(60),   // el primer arranque de Python en un Mac virtual pasa de 3 s
        limiteBytes: Int = 1_048_576,
        raizTrabajo: URL? = nil,
        relojManual: Bool = false
    ) throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("doble-backend-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        directorio = raiz
        casaAislada = raiz.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: casaAislada, withIntermediateDirectories: true)
        marcador = raiz.appendingPathComponent("evento").path
        binario = raiz.appendingPathComponent("doble-modelos-control")

        let url = Bundle.module.url(forResource: "doble-modelos-control", withExtension: "py",
                                    subdirectory: "Recursos")
            ?? Bundle.module.url(forResource: "doble-modelos-control", withExtension: "py")
        guard let url else { throw DobleError.sinRecurso }
        try FileManager.default.copyItem(at: url, to: binario)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binario.path)

        var cfg: [String: Any] = [
            "modo": modo, "marcador": marcador, "estado": estado,
            "con_error": conError, "bytes": bytes, "retardo": retardo,
        ]
        if let jobId { cfg["job_id"] = jobId }
        try JSONSerialization.data(withJSONObject: cfg).write(
            to: URL(fileURLWithPath: binario.path + ".config.json")
        )

        let reloj = RelojManual()
        self.reloj = reloj
        configuracion = BackendProcessRunner.Configuracion(
            binario: binario,
            entornoBase: [
                "HOME": casaAislada.path, "USER": "usuario-prueba", "TMPDIR": raiz.path,
                "PATH": "/usr/bin", "SECRETO_TOKEN": "token-que-no-debe-filtrarse",
                "LC_ALL": "C",
            ],
            limiteTiempo: limiteTiempo,
            limiteBytesSalida: limiteBytes,
            graciaTerminacion: .milliseconds(100),
            raizTrabajo: raizTrabajo,
            reloj: relojManual ? reloj : RelojSistema()
        )
    }

    func limpiar() { try? FileManager.default.removeItem(at: directorio) }

    func quedanFicheros() -> Bool {
        guard let contenido = try? FileManager.default.contentsOfDirectory(atPath: directorio.path) else { return false }
        return contenido.contains { $0.hasSuffix(".json") }
    }

    private var marcadorInicio: String { marcador + ".iniciado" }

    func fueLanzado() -> Bool { FileManager.default.fileExists(atPath: marcadorInicio) }

    /// Sincronización explícita: sondea sin bloquear el ejecutor hasta que el
    /// hijo escribe el marcador. La pausa de 5 ms deja correr a la tarea del
    /// runner (no inunda la cola del MainActor con 500.000 `Task.yield()`).
    /// Devuelve `false` si se agotó sin verlo: la prueba falla explícitamente.
    func esperarMarcador(_ nombre: String, techo: Double = 10) async -> Bool {
        let ruta = marcador + "." + nombre
        let limite = Date.now.addingTimeInterval(techo)
        while Date.now < limite {
            if FileManager.default.fileExists(atPath: ruta) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return FileManager.default.fileExists(atPath: ruta)
    }

    func esperarInicio() async -> Bool { await esperarMarcador("iniciado") }

    /// `false` si no se escribió el PID o el proceso ya murió.
    func procesoVivo() -> Bool {
        guard let texto = try? String(contentsOfFile: marcadorInicio, encoding: .utf8),
              let pid = Int32(texto.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }
}

struct DiagnosticoDoble: Decodable, Sendable {
    let argv: [String]
    let argv0: String
    let entorno: [String: String]
    let stdinBytes: Int

    enum CodingKeys: String, CodingKey {
        case argv, argv0, entorno
        case stdinBytes = "stdin_bytes"
    }
}

struct SalidaDoble: Decodable, Sendable {
    let versionContrato: Int
    let estado: String
    let error: ErrorContrato?
    let jobId: String?
    let diagnostico: DiagnosticoDoble

    enum CodingKeys: String, CodingKey {
        case estado, error, diagnostico
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }
}
