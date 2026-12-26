import Foundation
import Testing
@testable import GestorModelos

/// Ejecuta el script real del empaquetado sobre un paquete mínimo con el MCP del repositorio y
/// comprueba el resultado con el código que usa la app.
@Suite("Manifiesto del paquete: una versión y tres huellas", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct ManifiestoPaqueteBridaTests {
    private static let version = "7.8.9"
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func paquete() throws -> URL {
        let gestor = FileManager.default
        let raiz = EntornoActualizacion.raizTemporal
            .appendingPathComponent("manifiesto-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Brida.app", isDirectory: true)
        for relativo in ["Contents", "Contents/Library/LoginItems/BridaBarra.app/Contents",
                         "Contents/PlugIns/BridaWidget.appex/Contents",
                         "Contents/PlugIns/BridaCompartir.appex/Contents"] {
            try declarar(Self.version, en: raiz.appendingPathComponent(relativo))
        }
        let recursos = raiz.appendingPathComponent("Contents/Resources")
        let backend = recursos.appendingPathComponent("backend/gestor_modelos")
        try gestor.createDirectory(at: backend, withIntermediateDirectories: true)
        try Data("\(Self.version)\n".utf8).write(to: backend.appendingPathComponent("RELEASE_VERSION"))
        try Data("print('ñ')\n".utf8).write(to: backend.appendingPathComponent("órdenes.py"))
        try gestor.createSymbolicLink(atPath: backend.appendingPathComponent("enlace").path,
                                      withDestinationPath: "órdenes.py")
        try gestor.copyItem(at: Self.app.appendingPathComponent("mcp/brida_mcp"),
                            to: recursos.appendingPathComponent("brida_mcp"))
        return raiz
    }

    private func declarar(_ version: String, en contents: URL) throws {
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func script(_ argumentos: String...) throws -> EjecutorProcesoBrida.Resultado {
        try EjecutorProcesoBrida.ejecutar("/usr/bin/python3", argumentos: [
            "-I", "-B", Self.app.appendingPathComponent("scripts/manifiesto_paquete.py").path,
        ] + argumentos)
    }

    private func fallos(_ app: URL, version: String = version) -> [String] {
        ManifiestoPaqueteBrida.fallos(recursos: app.appendingPathComponent("Contents/Resources"), versionApp: version)
    }

    private func borrar(_ app: URL) { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }

    @Test("Dos empaquetados del mismo contenido dan el mismo manifiesto y la app lo acepta")
    func reproducible() throws {
        let uno = try paquete(), otro = try paquete()
        defer { borrar(uno); borrar(otro) }
        // El índice de la Ayuda sale distinto en cada compilación con las mismas páginas.
        for app in [uno, otro] {
            let ayuda = app.appendingPathComponent("Contents/Resources/Brida.help/Contents/Resources/es.lproj")
            try FileManager.default.createDirectory(at: ayuda, withIntermediateDirectories: true)
            try Data(UUID().uuidString.utf8).write(to: ayuda.appendingPathComponent("search.helpindex"))
            try Data("página".utf8).write(to: ayuda.appendingPathComponent("index.html"))
            let generado = try script("generar", app.path, "--version", Self.version)
            #expect(generado.codigo == 0, "\(generado.salida)")
            #expect(try script("verificar", app.path).codigo == 0)
            #expect(fallos(app).isEmpty)
        }
        let ruta = "Contents/Resources/manifiesto-brida.json"
        let datos = try Data(contentsOf: uno.appendingPathComponent(ruta))
        #expect(try datos == Data(contentsOf: otro.appendingPathComponent(ruta)))
        let huellas = try JSONDecoder().decode(ManifiestoPaqueteBrida.self, from: datos).sha256
        #expect(Set(huellas.keys) == ["app", "backend", "mcp"])
        #expect(huellas.values.allSatisfy { $0.count == 64 })

        try Data("otra página".utf8).write(to: uno.appendingPathComponent(
            "Contents/Resources/Brida.help/Contents/Resources/es.lproj/index.html"))
        try #require(try script("generar", uno.path, "--version", Self.version).codigo == 0)
        let cambiadas = try JSONDecoder().decode(
            ManifiestoPaqueteBrida.self, from: Data(contentsOf: uno.appendingPathComponent(ruta))).sha256
        #expect(cambiadas["app"] != huellas["app"])
        #expect(cambiadas["backend"] == huellas["backend"] && cambiadas["mcp"] == huellas["mcp"])
    }

    @Test("El empaquetado falla si una sola parte dice otra versión", arguments: [
        "Contents", "Contents/Library/LoginItems/BridaBarra.app/Contents",
        "Contents/PlugIns/BridaWidget.appex/Contents", "Contents/PlugIns/BridaCompartir.appex/Contents",
        "backend", "mcp",
    ])
    func versionDistinta(parte: String) throws {
        let app = try paquete()
        defer { borrar(app) }
        let recursos = app.appendingPathComponent("Contents/Resources")
        switch parte {
        case "backend":
            try Data("7.8.8\n".utf8).write(to: recursos.appendingPathComponent("backend/gestor_modelos/RELEASE_VERSION"))
        case "mcp":
            let modulo = recursos.appendingPathComponent("brida_mcp/version.py")
            let texto = try String(contentsOf: modulo, encoding: .utf8)
            let cambiado = texto.replacingOccurrences(of: "VERSION = version_brida()", with: "VERSION = \"7.8.8\"")
            try #require(cambiado != texto)
            try Data(cambiado.utf8).write(to: modulo)
        default:
            try declarar("7.8.8", en: app.appendingPathComponent(parte))
        }
        let resultado = try script("generar", app.path, "--version", Self.version)
        #expect(resultado.codigo == 1)
        #expect(resultado.salida.contains("7.8.8"), "\(resultado.salida)")
        #expect(!FileManager.default.fileExists(atPath: recursos.appendingPathComponent("manifiesto-brida.json").path))
    }

    @Test("Un archivo cambiado, añadido o sin su permiso rompe la huella de su parte", arguments: ["backend", "brida_mcp"])
    func contenidoAlterado(carpeta: String) throws {
        let app = try paquete()
        defer { borrar(app) }
        try #require(try script("generar", app.path, "--version", Self.version).codigo == 0)
        let raiz = app.appendingPathComponent("Contents/Resources/\(carpeta)")
        let original = ManifiestoPaqueteBrida.huellaArbol(raiz)
        let nuevo = raiz.appendingPathComponent("nuevo.py")
        try Data("1".utf8).write(to: nuevo)
        let añadido = ManifiestoPaqueteBrida.huellaArbol(raiz)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nuevo.path)
        let ejecutable = ManifiestoPaqueteBrida.huellaArbol(raiz)
        #expect(Set([original, añadido, ejecutable]).count == 3)
        #expect(try script("verificar", app.path).codigo == 1)
        #expect(fallos(app).count == 1)
    }

    @Test("La app rechaza un paquete sin manifiesto o de otra versión")
    func rechazoEnLaApp() throws {
        let app = try paquete()
        defer { borrar(app) }
        #expect(fallos(app) == [TextosZona02a.t("actualizacion.manifiesto.ilegible")])
        try #require(try script("generar", app.path, "--version", Self.version).codigo == 0)
        #expect(fallos(app, version: "7.8.8").count == 1)
    }

    @Test("La autocomprobación previa a instalar incluye el manifiesto")
    func conexion() throws {
        let fuente = try String(contentsOf: Self.app.appendingPathComponent(
            "Sources/GestorModelos/AutocomprobacionInstalacion.swift"), encoding: .utf8)
        let comprobar = try #require(fuente.range(of: "static func comprobar() -> [String] {"))
        let cuerpo = fuente[comprobar.upperBound...].prefix { $0 != "}" }
        #expect(cuerpo.contains("\n        fallos += comprobarManifiesto()\n"))
    }

    @Test("El número de compilación sale de la fecha UTC del commit, no del día en que se empaqueta")
    func numeroDeCompilacion() throws {
        let repositorio = EntornoActualizacion.raizTemporal.appendingPathComponent("commit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repositorio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repositorio) }
        let guion = """
        set -euo pipefail
        ROOT="$1"; unset BUILD_NUMBER
        git -C "$ROOT" init -q
        GIT_COMMITTER_DATE=2025-03-01T23:30:00-0500 git -C "$ROOT" -c user.name=p -c user.email=p@example.org \
            -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m prueba
        eval "$(sed -n '/^if \\[ -z "\\${BUILD_NUMBER:-}" \\]/,/^fi$/p' "$2")"
        printf '%s' "$BUILD_NUMBER"
        """
        let resultado = try EjecutorProcesoBrida.ejecutar("/bin/bash", argumentos: [
            "-c", guion, "prueba", repositorio.path, Self.app.appendingPathComponent("empaquetar.sh").path])
        #expect(resultado.codigo == 0)
        #expect(resultado.salida == "2025.03.02")
    }

    @Test("La app, el empaquetado y los dos MCP toman la versión del mismo archivo")
    func fuenteUnica() throws {
        let repo = Self.app.deletingLastPathComponent()
        let version = try String(contentsOf: repo.appendingPathComponent("backend/gestor_modelos/RELEASE_VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
        let mcp = try EjecutorProcesoBrida.ejecutar("/usr/bin/python3", argumentos: [
            "-I", "-B", "-c", "import sys; sys.path.insert(0, sys.argv[1]); from brida_mcp.version import VERSION; print(VERSION)",
            Self.app.appendingPathComponent("mcp").path,
        ])
        #expect(mcp.salida.trimmingCharacters(in: .whitespacesAndNewlines) == version)
        for (ruta, lectura) in [("App/empaquetar.sh", "VERSION=\"$(cat \"$BACKEND_ORIGEN/gestor_modelos/RELEASE_VERSION\")\""),
                                ("backend/rust/brida-ordenes/src/mcp/brida/servidor.rs", "gestor_modelos/RELEASE_VERSION"),
                                ("App/mcp/brida_mcp/servidor.py", "\"version\": VERSION")] {
            #expect(try String(contentsOf: repo.appendingPathComponent(ruta), encoding: .utf8).contains(lectura))
        }
    }
}
