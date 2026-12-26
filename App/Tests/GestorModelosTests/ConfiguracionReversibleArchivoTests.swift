import Foundation
import GestorModelosCore
import Testing

@Suite("Perfiles independientes y reversibles", .estadoDePruebaPropio)
struct ConfiguracionReversibleArchivoTests {
    @Test("Crea el perfil privado, muestra diff y lo deshace sin tocar otros archivos")
    func aplicarYDeshacerSidecar() throws {
        let sandbox = try SandboxPerfil()
        let servicio = sandbox.servicio
        let ruta = ".config/brida/harnesses/aider.conf.yml"
        let contenido = "model: \"openai/inkling-local\"\n"
        let plan = try servicio.preparar(harnessID: "aider", archivoRelativo: ruta,
                                         contenido: contenido,
                                         lineasDiff: ["--- /dev/null", "+++ b/\(ruta)", "+model: local"])
        #expect(plan.lineasDiff.count == 3)
        #expect(try !servicio.tieneRegistro(harnessID: "aider"))

        let aplicacion = try servicio.aplicar(plan)
        let destino = sandbox.home.appending(path: ruta)
        #expect(aplicacion.archivoRelativo == ruta)
        #expect(try String(contentsOf: destino, encoding: .utf8) == contenido)
        #expect(try servicio.tieneRegistro(harnessID: "aider"))
        let permisos = try FileManager.default.attributesOfItem(atPath: destino.path)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o600)

        let deshacer = try servicio.deshacer(harnessID: "aider")
        #expect(deshacer.archivoRelativo == ruta)
        #expect(!FileManager.default.fileExists(atPath: destino.path))
        #expect(try !servicio.tieneRegistro(harnessID: "aider"))
    }

    @Test("No sobreescribe un archivo previo, aunque el perfil tenga la misma ruta")
    func conservaArchivoAjeno() throws {
        let sandbox = try SandboxPerfil()
        let ruta = ".config/brida/harnesses/continue.yaml"
        let destino = sandbox.home.appending(path: ruta)
        try FileManager.default.createDirectory(at: destino.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data("perfil del usuario\n".utf8)
        try original.write(to: destino)

        do {
            _ = try sandbox.servicio.preparar(harnessID: "continue", archivoRelativo: ruta,
                                              contenido: "perfil Brida\n", lineasDiff: [])
            Issue.record("Se esperaba que el archivo existente se rechazara.")
        } catch ErrorConfiguracionArchivoPerfil.archivoAjeno {
            #expect(try Data(contentsOf: destino) == original)
        }
    }

    @Test("Deshacer detecta ediciones posteriores y conserva el perfil modificado")
    func noRetiraArchivoEditado() throws {
        let sandbox = try SandboxPerfil()
        let ruta = ".config/brida/harnesses/hermes-home/config.yaml"
        let destino = sandbox.home.appending(path: ruta)
        let plan = try sandbox.servicio.preparar(harnessID: "hermes", archivoRelativo: ruta,
                                                 contenido: "model: local\n", lineasDiff: [])
        try sandbox.servicio.aplicar(plan)
        try Data("model: ajuste manual\n".utf8).write(to: destino, options: .atomic)

        do {
            _ = try sandbox.servicio.deshacer(harnessID: "hermes")
            Issue.record("Se esperaba detectar el cambio manual.")
        } catch ErrorConfiguracionArchivoPerfil.perfilModificado {
            #expect(try String(contentsOf: destino, encoding: .utf8) == "model: ajuste manual\n")
        }
    }

    @Test("Rechaza enlaces simbólicos dentro del directorio reservado")
    func rechazaEnlace() throws {
        let sandbox = try SandboxPerfil()
        let externo = sandbox.base.appending(path: "externo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externo, withIntermediateDirectories: true)
        let raiz = sandbox.home.appending(path: ".config/brida", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: raiz.appending(path: "harnesses"), withDestinationURL: externo)

        do {
            _ = try sandbox.servicio.preparar(harnessID: "aider",
                                              archivoRelativo: ".config/brida/harnesses/aider.yml",
                                              contenido: "model: local\n", lineasDiff: [])
            Issue.record("Se esperaba rechazar el enlace simbólico.")
        } catch ErrorConfiguracionArchivoPerfil.enlaceSimbolico {
            #expect(try FileManager.default.contentsOfDirectory(atPath: externo.path).isEmpty)
        }
    }
}

private final class SandboxPerfil {
    let base: URL
    let home: URL
    let servicio: ConfiguracionReversibleArchivo

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "o10-perfil-\(UUID().uuidString)", directoryHint: .isDirectory)
        home = base.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        servicio = ConfiguracionReversibleArchivo(
            hogar: home,
            archivoEstado: home.appending(path: ".config/brida/perfiles-independientes.json")
        )
    }

    deinit { try? FileManager.default.removeItem(at: base) }
}
