import Foundation
import GestorModelosCore
import Testing

@Suite("Perfiles locales reversibles", .estadoDePruebaPropio)
struct ConfiguracionReversibleJSONCTests {
    private let campos = [
        CampoJSONC(ruta: ["providers", "brida-local", "name"], valor: .cadena("Brida")),
        CampoJSONC(ruta: ["providers", "brida-local", "baseURL"],
                   valor: .cadena("http://127.0.0.1:8792/v1")),
        CampoJSONC(ruta: ["providers", "brida-local", "apiKey"], valor: .cadena("local")),
    ]

    @Test("Hace copia, escribe las claves Brida y restaura el original exacto")
    func aplicaYDeshace() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".config/opencode/opencode.jsonc")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data("""
        {
          // Perfil personal
          "model": "openai/modelo-propio"
        }
        """.utf8)
        try original.write(to: archivo)
        let almacen = temporal.almacen
        let plan = try almacen.preparar(harnessID: "opencode", archivoRelativo: ".config/opencode/opencode.jsonc",
                                        campos: campos)

        #expect(plan.lineasDiff == [
            "+ providers.brida-local.apiKey = [oculto]",
            "+ providers.brida-local.baseURL = \"http://127.0.0.1:8792/v1\"",
            "+ providers.brida-local.name = \"Brida\"",
        ])
        let aplicacion = try almacen.aplicar(plan)
        let rutaRespaldo = try #require(aplicacion.respaldoRelativo)
        #expect(FileManager.default.fileExists(atPath: temporal.home.appending(path: rutaRespaldo).path))
        #expect(String(data: try Data(contentsOf: archivo), encoding: .utf8)?.contains("brida-local") == true)

        let resultado = try almacen.deshacer(harnessID: "opencode")
        #expect(resultado.seRestauroOriginal)
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("Deshacer restaura permisos originales y limpia la copia verificada")
    func restauraPermisosYLimpiaRespaldo() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".config/opencode/opencode.jsonc")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data("{ \"model\": \"personal\" }".utf8)
        try original.write(to: archivo)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: archivo.path)

        let plan = try temporal.almacen.preparar(harnessID: "opencode",
                                                 archivoRelativo: ".config/opencode/opencode.jsonc",
                                                 campos: campos)
        let aplicacion = try temporal.almacen.aplicar(plan)
        let respaldoRelativo = try #require(aplicacion.respaldoRelativo)
        let respaldo = temporal.home.appending(path: respaldoRelativo)
        #expect(FileManager.default.fileExists(atPath: respaldo.path))

        _ = try temporal.almacen.deshacer(harnessID: "opencode")

        let permisos = try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o640)
        #expect(try Data(contentsOf: archivo) == original)
        #expect(!FileManager.default.fileExists(atPath: respaldo.path))
    }

    @Test("Deshacer rechaza una copia alterada sin modificar el perfil conectado")
    func rechazaRespaldoAlterado() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".config/opencode/opencode.jsonc")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("{ \"model\": \"personal\" }".utf8).write(to: archivo)
        let plan = try temporal.almacen.preparar(harnessID: "opencode",
                                                 archivoRelativo: ".config/opencode/opencode.jsonc",
                                                 campos: campos)
        let aplicacion = try temporal.almacen.aplicar(plan)
        let respaldo = temporal.home.appending(path: try #require(aplicacion.respaldoRelativo))
        try Data("contenido alterado".utf8).write(to: respaldo)
        let conectado = try Data(contentsOf: archivo)

        #expect(throws: ErrorConfiguracionReversible.respaldoModificado) {
            try temporal.almacen.deshacer(harnessID: "opencode")
        }
        #expect(try Data(contentsOf: archivo) == conectado)
        #expect(FileManager.default.fileExists(atPath: respaldo.path))
        #expect(try temporal.almacen.tieneRegistro(harnessID: "opencode"))
    }

    @Test("Deshacer conserva preferencias ajenas añadidas después de conectar")
    func deshaceTrasCambioAjeno() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".pi/agent/models.json")
        let almacen = temporal.almacen
        let plan = try almacen.preparar(harnessID: "pi-puro", archivoRelativo: ".pi/agent/models.json", campos: campos)
        _ = try almacen.aplicar(plan)
        let actual = try Data(contentsOf: archivo)
        let editadoPorUsuario = try FusionadorJSONC.fusionar(
            original: actual,
            campos: [CampoJSONC(ruta: ["telemetry"], valor: .booleano(false))]
        )
        try editadoPorUsuario.contenido.write(to: archivo)

        let resultado = try almacen.deshacer(harnessID: "pi-puro")
        let final = try String(contentsOf: archivo, encoding: .utf8)
        #expect(!resultado.seRestauroOriginal)
        #expect(final.contains("\"telemetry\": false"))
        #expect(!final.contains("brida-local"))
    }

    @Test("No aplica un diff si el archivo cambió después de prepararlo")
    func detectaCambioConcurrente() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".pi/agent/models.json")
        let almacen = temporal.almacen
        let plan = try almacen.preparar(harnessID: "pi-puro", archivoRelativo: ".pi/agent/models.json", campos: campos)
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ \"personal\": true }".utf8).write(to: archivo)

        #expect(throws: ErrorConfiguracionReversible.self) { try almacen.aplicar(plan) }
        #expect(try String(contentsOf: archivo, encoding: .utf8) == "{ \"personal\": true }")
    }

    @Test("Rechaza rutas fuera del hogar")
    func rechazaRutaExterna() throws {
        let temporal = try CarpetaTemporal()
        #expect(throws: ErrorConfiguracionReversible.self) {
            try temporal.almacen.preparar(harnessID: "pi-puro", archivoRelativo: "../config.json", campos: campos)
        }
    }

    @Test("Rechaza identificadores que podrían escapar del directorio de copias")
    func rechazaIdentificadorInseguro() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".pi/agent/models.json")
        var observado: ErrorConfiguracionReversible?
        do {
            _ = try temporal.almacen.preparar(harnessID: "../../ajeno", archivoRelativo: ".pi/agent/models.json",
                                              campos: campos)
        } catch let error as ErrorConfiguracionReversible {
            observado = error
        }
        #expect(observado == .rutaRelativaInsegura)
        #expect(!FileManager.default.fileExists(atPath: archivo.path))
    }

    @Test("No sigue enlaces simbólicos en la ruta del perfil")
    func rechazaEnlaceEnDestino() throws {
        let temporal = try CarpetaTemporal()
        let directorioExterno = temporal.home.appending(path: "destino-externo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directorioExterno, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: temporal.home.appending(path: ".config", directoryHint: .isDirectory),
            withDestinationURL: directorioExterno
        )

        var observado: ErrorConfiguracionReversible?
        do {
            _ = try temporal.almacen.preparar(harnessID: "opencode",
                                              archivoRelativo: ".config/opencode/opencode.jsonc",
                                              campos: campos)
        } catch let error as ErrorConfiguracionReversible {
            observado = error
        }
        #expect(observado == .enlaceSimbolico)
        #expect(!FileManager.default.fileExists(atPath: directorioExterno.appending(path: "opencode/opencode.jsonc").path))
    }

    @Test("No escribe una copia de seguridad a través de un enlace simbólico")
    func rechazaEnlaceEnCopias() throws {
        let temporal = try CarpetaTemporal()
        let archivo = temporal.home.appending(path: ".pi/agent/models.json")
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data("{ \"preferencia\": true }".utf8)
        try original.write(to: archivo)

        let appSupport = temporal.home.appending(path: "Library/Application Support/Brida",
                                                 directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let directorioExterno = temporal.home.appending(path: "copias-externas", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directorioExterno, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: appSupport.appending(path: "Backups", directoryHint: .isDirectory),
            withDestinationURL: directorioExterno
        )

        let plan = try temporal.almacen.preparar(harnessID: "pi-puro", archivoRelativo: ".pi/agent/models.json",
                                                 campos: campos)
        #expect(throws: ErrorConfiguracionReversible.self) { try temporal.almacen.aplicar(plan) }
        #expect(try Data(contentsOf: archivo) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directorioExterno.path).isEmpty)
    }
}

private final class CarpetaTemporal {
    let home: URL
    let almacen: ConfiguracionReversibleJSONC

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "o10-config-\(UUID().uuidString)",
                                                                 directoryHint: .isDirectory)
        let appSupport = home.appending(path: "Library/Application Support/Brida", directoryHint: .isDirectory)
        almacen = ConfiguracionReversibleJSONC(
            directorioUsuario: home,
            directorioRespaldo: appSupport.appending(path: "Backups", directoryHint: .isDirectory),
            archivoEstado: appSupport.appending(path: "configuraciones.json")
        )
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }
}
