import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import BarraBrida

/// Con un `brew` de mentira en una carpeta propia: aquí no se llama nunca al del Mac.
@Suite("Actualizar apps: la conversación con Homebrew", .estadoDePruebaPropio)
@MainActor
struct BrewSistemaTests {
    actor MedidorFalso: MedidorDescarga {
        private(set) var casks: [String] = []
        private(set) var formulas: [String] = []
        func tamanoCask(_ url: URL) async -> Int64? {
            casks.append(url.absoluteString)
            return 40_000_000
        }
        func tamanoFormula(repositorio: String, version: String, etiqueta: String) async -> Int64? {
            formulas.append("\(repositorio)|\(version)|\(etiqueta)")
            return 25_000_000
        }
    }

    @MainActor
    final class Banco {
        let carpeta = CarpetaDePrueba()
        let medidor = MedidorFalso()
        private(set) var abiertos: [URL] = []
        private(set) var revelados: [URL] = []
        var registro: URL { carpeta.url.appendingPathComponent("llamadas.log") }
        var cache: URL { carpeta.url.appendingPathComponent("Library/Caches/Homebrew/downloads", isDirectory: true) }

        /// `ordenes`: lo que hace cada una, en el `case` de un guion de shell.
        func sistema(_ ordenes: String) throws -> BrewSistema {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let brew = carpeta.url.appendingPathComponent("brew")
            try Data("""
            #!/bin/sh
            echo "$* [refresca=$HOMEBREW_FORCE_API_AUTO_UPDATE sudo=$HOMEBREW_NO_SUDO]" >> "$HOME/llamadas.log"
            case "$*" in
            \(ordenes)
            tap) echo homebrew/core; echo ana/cosas ;;
            *) echo "Error: orden inesperada: $*" >&2; exit 1 ;;
            esac
            """.utf8).write(to: brew)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
            return BrewSistema(brew: brew, medidor: medidor, base: ["HOME": carpeta.url.path, "USER": "prueba"],
                               abrir: { self.abiertos.append($0); return true }, revelar: { self.revelados.append($0) })
        }

        func llamadas() -> [String] { ((try? String(contentsOf: registro, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    }

    private func pendiente(_ nombre: String, _ clase: ClaseApp = .formula, de: String = "1.0", a: String = "1.1", admin: Bool = false) -> AppPendiente {
        AppPendiente(nombre: nombre, clase: clase, titulo: nombre, versionInstalada: de, versionNueva: a, requiereAdministrador: admin)
    }

    private func error(_ tarea: () async throws -> some Any) async -> ErrorBrew? {
        do { _ = try await tarea(); return nil } catch { return error as? ErrorBrew }
    }

    // MARK: Buscar

    @Test("Buscar refresca el catálogo y cuenta de cada una lo que hace falta para decidir")
    func buscar() async throws {
        let banco = Banco()
        let sistema = try banco.sistema(#"""
        "outdated --json=v2") echo '==> Downloading Homebrew API data'; cat <<'J'
        {"formulae":[{"name":"git","installed_versions":["2.97.0"],"current_version":"2.98.0_1","pinned":false},
                     {"name":"ana/cosas/util","installed_versions":["1"],"current_version":"2","pinned":false},
                     {"name":"fija","installed_versions":["1"],"current_version":"2","pinned":true},
                     {"name":"--force","installed_versions":["1"],"current_version":"2","pinned":false}],
         "casks":[{"name":"medico","installed_versions":["1"],"current_version":"2"},{"name":"editor","installed_versions":["5"],"current_version":"6"},
                  {"name":"raro","installed_versions":["5"],"current_version":"6"}]}
        J
        ;;
        "info --json=v2 --formula ana/cosas/util git") cat <<'J'
        {"formulae":[{"name":"git","full_name":"git","desc":"Control","bottle":{"stable":{"rebuild":2,"files":{"arm64_golden_gate":{"url":"https://ghcr.io/v2/homebrew/core/git/blobs/sha256:a"}}}}},
                     {"name":"util","full_name":"ana/cosas/util","desc":"Lo de Ana"}],"casks":[]}
        J
        ;;
        "info --json=v2 --cask editor medico raro") echo "Error: Cask 'raro' is unreadable" >&2; exit 1 ;;
        "info --json=v2 --cask editor") echo '{"formulae":[],"casks":[{"token":"editor","name":["Editor"],"desc":"Textos","url":"https://example.com/e.dmg","artifacts":[{"app":["E.app"]}]}]}' ;;
        "info --json=v2 --cask medico") echo '{"formulae":[],"casks":[{"token":"medico","name":["Médico"],"desc":"","url":"file:///etc/passwd","artifacts":[{"pkg":["M.pkg"]}]}]}' ;;
        "info --json=v2 --cask raro") exit 1 ;;
        """#)
        let busqueda = try await sistema.buscar()
        #expect(busqueda.fijadas == ["fija"] && busqueda.tomas == ["ana/cosas"])
        #expect(busqueda.apps.map(\.nombre) == ["--force", "ana/cosas/util", "git", "editor", "medico", "raro"])
        func una(_ nombre: String) throws -> AppPendiente { try #require(busqueda.apps.first { $0.nombre == nombre }) }
        #expect(try una("git").tamanoDescarga == 25_000_000 && una("git").descripcion == "Control")
        #expect(try una("ana/cosas/util").descripcion == "Lo de Ana" && una("ana/cosas/util").titulo == "ana/cosas/util", "se ve de dónde viene")
        #expect(try una("editor").seElige && una("editor").titulo == "Editor" && una("editor").tamanoDescarga == 40_000_000)
        #expect(try una("medico").requiereAdministrador && una("medico").urlCask == nil)
        #expect(try una("raro").sinDetalles && !una("raro").seElige, "sin saber qué instala no se ofrece")
        #expect(try una("--force").sinDetalles)
        // La versión con su revisión y las veces que se ha vuelto a empaquetar; solo direcciones web.
        #expect(await banco.medidor.formulas == ["homebrew/core/git|2.98.0_1-2|arm64_golden_gate"])
        #expect(await banco.medidor.casks == ["https://example.com/e.dmg"])
        let llamadas = banco.llamadas()
        #expect(llamadas.first == "outdated --json=v2 [refresca=1 sudo=1]")
        #expect(llamadas.dropFirst().allSatisfy { $0.hasSuffix("[refresca= sudo=1]") && !$0.contains("--force") && !$0.hasPrefix("upgrade") })
    }

    @Test("Sin red, roto, ocupado o ausente: se dice, y nunca «al día»")
    func buscarConFallos() async throws {
        func fallo(_ orden: String) async throws -> ErrorBrew? {
            let sistema = try Banco().sistema("\"outdated --json=v2\") \(orden) ;;")
            return await error { try await sistema.buscar() }
        }
        #expect(try await fallo(#"echo 'Warning: packages.json: update failed, falling back to cached version.' >&2; echo '{"formulae":[],"casks":[]}'"#) == .sinRed)
        #expect(try await fallo("echo 'curl: (6) Could not resolve host: formulae.brew.sh' >&2; exit 1") == .fallo(TextosActualizarApps.t("apps.error.sin-red")))
        #expect(try await fallo("echo 'Error: A `brew upgrade` process has already locked /opt/x.' >&2; exit 1") == .fallo(TextosActualizarApps.t("apps.error.ocupado")))
        #expect(try await fallo("echo '{\"otra\":1}'") == .ilegible)
        #expect(try await fallo("echo 'esto no es JSON'") == .ilegible)
        #expect(try await fallo("echo 'Error: algo raro' >&2; echo 'Consejo final' >&2; exit 1") == .fallo(TextosActualizarApps.t("apps.error.brew-dice", "algo raro")))
        let ausente = BrewSistema(brew: nil, medidor: MedidorFalso())
        #expect(await error { try await ausente.buscar() } == .sinBrew)
        #expect(await ausente.actualizar(pendiente("git")) == .fallo(detalle: TextosActualizarApps.t("apps.error.sin-brew")))
        let sinPermiso = BrewSistema(brew: URL(fileURLWithPath: "/etc/hosts"), medidor: MedidorFalso())
        #expect(await error { try await sinPermiso.buscar() } == .noArranco)
        #expect(await sinPermiso.actualizar(pendiente("git")) == .fallo(detalle: TextosActualizarApps.t("apps.error.no-arranca")))
    }

    @Test("Cancelar la búsqueda detiene a brew sin esperar a que termine")
    func cancelacion() async throws {
        let banco = Banco(), sistema = try banco.sistema("\"outdated --json=v2\") sleep 60 ;;")
        let tarea = Task { await error { try await sistema.buscar() } }
        for _ in 0..<1000 where banco.llamadas().isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(!banco.llamadas().isEmpty)
        let cancelada = ContinuousClock.now
        tarea.cancel()
        #expect(await tarea.value == .cancelado)
        #expect(ContinuousClock.now - cancelada < .seconds(30))
    }

    @Test("Solo vuelven a brew los nombres con forma de nombre")
    func nombres() {
        for bueno in ["git", "python@3.14", "gtk+3", "ana/cosas/util", "1password", "font-a.b_c"] { #expect(AppPendiente.nombreValido(bueno), "\(bueno)") }
        for malo in ["", "--force", "-f", "/tmp/x.rb", "../x", "a/../b", "a//b", "a/b/c/d", "a b", "a;b", "$(x)", "https://x.y/z", "a\n--force", "git\u{202E}"] {
            #expect(!AppPendiente.nombreValido(malo), "\(malo)")
        }
    }

    // MARK: Planear

    @Test("El plan cuenta lo que Homebrew instala o actualiza de más, con el formato de su ensayo")
    func planear() async throws {
        let banco = Banco()
        let sistema = try banco.sistema(#"""
        "upgrade --dry-run --formula git python@3.14") cat <<'T'
        ==> Would upgrade 2 outdated packages:
        ==> Would install 1 dependency:
        pcre2 10.45 (2.4MB)
        ==> Would upgrade 2 dependencies:
        gettext  0.25 -> 0.26  (9.1MB)
        openssl  3.5 -> 3.6
        ==> Would upgrade 2 requested outdated packages
        git      2.97.0 -> 2.98.0      (24.7MB)
        python3  3.14.0 -> 3.14.1      (15MB)
        ==> Would upgrade 1 dependent
        tig 2.5 -> 2.6 (512KB)
        ==> 1 Pinned formula
        node 24 -> 25
        ==> 1 homebrew/core formula that would build from source
        tig
        T
        ;;
        "upgrade --dry-run --cask editor") echo '==> Would upgrade 1 outdated package:'; echo 'editor 5 -> 6' ;;
        """#)
        // Una fórmula instalada con su otro nombre sale con ese.
        let elegidas = [pendiente("git", de: "2.97.0", a: "2.98.0"), pendiente("python@3.14", de: "3.14.0", a: "3.14.1"), pendiente("editor", .cask, de: "5", a: "6")]
        let plan = try await sistema.planear(elegidas)
        #expect(plan.arrastra(elegidas) == [
            CambioApp(nombre: "pcre2", version: "10.45", bytes: 2_400_000), CambioApp(nombre: "gettext", version: "0.25 → 0.26", bytes: 9_100_000),
            CambioApp(nombre: "openssl", version: "3.5 → 3.6", bytes: nil), CambioApp(nombre: "tig", version: "2.5 → 2.6", bytes: 512_000),
        ])
        #expect(plan.cambio(de: elegidas[1])?.bytes == 15_000_000 && plan.compila == ["tig"])
        #expect(banco.llamadas().allSatisfy { $0.contains("--dry-run") })
    }

    @Test("Un plan que no cuadra con lo enseñado, o que no se entiende, no sirve")
    func planQueNoCuadra() async throws {
        func fallo(_ salida: String) async throws -> ErrorBrew? {
            let sistema = try Banco().sistema("\"upgrade --dry-run --formula git\") \(salida) ;;")
            return await error { try await sistema.planear([pendiente("git")]) }
        }
        #expect(try await fallo("echo '==> Would upgrade 1 requested outdated package'; echo 'git 1.0 -> 1.1'") == nil)
        #expect(try await fallo("echo '==> Would upgrade 1 requested outdated package'; echo 'git 1.0 -> 1.2'") == .haCambiado)
        #expect(try await fallo("true") == .haCambiado)
        #expect(try await fallo("echo 'Todo distinto: git 1.0 -> 1.1'") == .haCambiado)
        #expect(try await fallo("echo 'Error: roto' >&2; exit 1") == .fallo(TextosActualizarApps.t("apps.error.brew-dice", "roto")))
        let sistema = try Banco().sistema("")
        #expect(await error { try await sistema.planear([pendiente("medico", .cask, admin: true)]) } == .ilegible)
    }

    // MARK: Actualizar

    @Test("Actualiza una a una, y dice por qué no ha podido")
    func actualizar() async throws {
        let banco = Banco()
        let sistema = try banco.sistema(#"""
        "upgrade --formula git"|"upgrade --cask editor") echo hecho ;;
        "upgrade --cask 1password") echo "Error: Failed to download resource 1password" >&2; exit 1 ;;
        "upgrade --cask conpaquete") echo "Error: conpaquete: Failure while executing; sudo is unavailable or disabled by HOMEBREW_NO_SUDO." >&2; exit 1 ;;
        "upgrade --cask protegida") echo "Error: Cannot upgrade '/Applications/P.app' because your terminal does not have App Management permissions." >&2; exit 1 ;;
        "upgrade --formula llena") echo "Error: No space left on device @ dir_s_mkdir" >&2; exit 1 ;;
        """#)
        #expect(await sistema.actualizar(pendiente("git")) == .exito)
        #expect(await sistema.actualizar(pendiente("editor", .cask)) == .exito)
        #expect(await sistema.actualizar(pendiente("1password", .cask)) == .fallo(detalle: TextosActualizarApps.t("apps.error.sin-red")), "«password» no es pedir administrador")
        #expect(await sistema.actualizar(pendiente("conpaquete", .cask)) == .requiereAdministrador)
        #expect(await sistema.actualizar(pendiente("protegida", .cask)) == .fallo(detalle: TextosActualizarApps.t("apps.error.gestion-apps")))
        #expect(await sistema.actualizar(pendiente("llena")) == .fallo(detalle: TextosActualizarApps.t("apps.error.sin-sitio")))
        let antes = banco.llamadas().count
        #expect(await sistema.actualizar(pendiente("medico", .cask, admin: true)) == .requiereAdministrador)
        #expect(banco.llamadas().count == antes, "la que necesita administrador ni se intenta")
    }

    @Test("Una instalación en marcha no se corta: termina aunque se cancele, y escribe sin que nadie la lea")
    func noSeCorta() async throws {
        let banco = Banco()
        let sistema = try banco.sistema(#"""
        "upgrade --cask editor") trap 'echo cortada >> "$HOME/final"' TERM; echo empieza; sleep 0.6; i=0
          while [ $i -lt 3000 ]; do echo "una línea bastante larga para llenar una tubería que nadie lee $i"; i=$((i+1)); done
          echo entera >> "$HOME/final" ;;
        """#)
        let tarea = Task { await sistema.actualizar(pendiente("editor", .cask)) }
        for _ in 0..<200 where banco.llamadas().isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        tarea.cancel()
        #expect(await tarea.value == .exito)
        #expect(try String(contentsOf: banco.carpeta.url.appendingPathComponent("final"), encoding: .utf8) == "entera\n")
    }

    // MARK: Instalador

    @Test("Solo se abre un instalador que esté de verdad en la caché de Homebrew")
    func instalador() async throws {
        let banco = Banco()
        let sistema = try banco.sistema(#"""
        "fetch --cask "*) ;;
        "--cache --cask "*) cat "$HOME/ruta" ;;
        """#)
        func abrir(_ ruta: String) async throws -> ResultadoInstalador {
            try Data(ruta.utf8).write(to: banco.carpeta.url.appendingPathComponent("ruta"))
            return await sistema.abrirInstalador(pendiente("medico", .cask, admin: true))
        }
        func crear(_ nombre: String, en carpeta: URL) throws -> URL {
            let url = carpeta.appendingPathComponent(nombre)
            try Data("x".utf8).write(to: url)
            return URL(fileURLWithPath: try #require(LugaresMac.real(url.path)))
        }
        let paquete = try crear("abc--M.pkg", en: banco.cache), imagen = try crear("abc--M.dmg", en: banco.cache), fuera = try crear("malo.pkg", en: banco.carpeta.url)
        #expect(try await abrir(paquete.path + "\n") == .abierto)
        #expect(try await abrir(imagen.path) == .revelado)
        let enlace = banco.cache.appendingPathComponent("enlace.pkg")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: fuera)
        let noEsta = ResultadoInstalador.fallo(TextosActualizarApps.t("apps.instalador.no-esta"))
        for ruta in ["", fuera.path, enlace.path, banco.cache.path, banco.cache.path + "/../../../../malo.pkg", banco.cache.path + "/nada.pkg", paquete.path + "\n" + fuera.path] {
            #expect(try await abrir(ruta) == noEsta, "\(ruta)")
        }
        #expect(banco.abiertos == [paquete] && banco.revelados == [imagen])
        #expect(await sistema.abrirInstalador(pendiente("git")) == .fallo(TextosActualizarApps.t("apps.instalador.solo-cask")))
    }

    // MARK: Entorno y lectores

    @Test("El entorno es propio: sin administrador, sin refrescar por su cuenta y sin nada heredado")
    func entorno() {
        let entorno = BrewSistema.entorno(desde: ["HOME": "/tmp/casa", "PATH": "/malo", "LANG": "fr", "SECRETO": "no", "SUDO_ASKPASS": "/x", "HOMEBREW_FORCE_API_AUTO_UPDATE": "1"])
        #expect(entorno["HOME"] == "/tmp/casa" && entorno["PATH"] == "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" && entorno["LANG"] == "en_US.UTF-8")
        for clave in ["HOMEBREW_NO_SUDO", "HOMEBREW_NO_AUTO_UPDATE", "HOMEBREW_NO_ANALYTICS", "HOMEBREW_NO_UPGRADE_QUIT_CASKS"] { #expect(entorno[clave] == "1") }
        for clave in ["SECRETO", "SUDO_ASKPASS", "HOMEBREW_FORCE_API_AUTO_UPDATE"] { #expect(entorno[clave] == nil) }
    }

    @Test("Lo que necesita administrador se sabe antes de intentarlo", arguments: [
        (#"[{"app":["E.app"]}]"#, false), (#"[{"app":["E.app"]},{"uninstall":[{"launchctl":"a.b","quit":"a.b"}]}]"#, false), (#"[{"pkg":["M.pkg"]}]"#, true),
        (#"[{"installer":[{"manual":"I.app"}]}]"#, true), (#"[{"keyboard_layout":["T.bundle"]}]"#, true), (#"[{"app":["E.app"]},{"uninstall":[{"pkgutil":"a.b"}]}]"#, true),
    ])
    func administrador(artefactos: String, esperado: Bool) {
        #expect(BrewJSON.casks(#"{"casks":[{"token":"x","artifacts":\#(artefactos)}]}"#)["x"]?.requiereAdministrador == esperado)
        #expect(BrewJSON.casks(#"{"casks":[{"token":"x"}]}"#).isEmpty, "sin la lista de lo que instala no se sabe")
    }

    @Test("El tamaño de una botella se lee del índice por su etiqueta")
    func tamanos() {
        #expect(TamanoBrew.repositorioGhcr(URL(string: "https://ghcr.io/v2/homebrew/core/foo/bar/blobs/sha256:abc")!) == "homebrew/core/foo/bar")
        for mala in ["https://example.com/v2/homebrew/core/git/blobs/x", "https://ghcr.io/v2/homebrew/core/git"] { #expect(TamanoBrew.repositorioGhcr(URL(string: mala)!) == nil) }
        func etiqueta(_ claves: [String]) -> String? { TamanoBrew.etiquetaPreferida(claves, arquitectura: "arm64") }
        #expect(etiqueta(["arm64_golden_gate", "arm64_tahoe", "x86_64_tahoe"]) == "arm64_golden_gate")
        #expect(etiqueta(["all"]) == "all" && etiqueta(["arm64_linux", "x86_64_tahoe"]) == nil && etiqueta(["arm64_linux", "arm64_nuevo"]) == "arm64_nuevo")
        func indice(_ referencias: [(String, String)]) -> Data {
            let filas = referencias.map { #"{"annotations":{"org.opencontainers.image.ref.name":"\#($0.0)","sh.brew.bottle.size":"\#($0.1)"}}"# }
            return Data(#"{"manifests":[\#(filas.joined(separator: ","))]}"#.utf8)
        }
        let normal = indice([("2.98.0.arm64_linux", "3"), ("2.98.0.arm64_tahoe_beta", "4"), ("2.98.0.arm64_tahoe", "24694539")])
        #expect(TamanoBrew.manifiesto(normal, etiqueta: "arm64_tahoe") == 24_694_539)
        #expect(TamanoBrew.manifiesto(normal, etiqueta: "arm64_sonoma") == nil)
        #expect(TamanoBrew.manifiesto(indice([("2.98.0.arm64_tahoe.2", "7")]), etiqueta: "arm64_tahoe") == 7)
        #expect(TamanoBrew.manifiesto(Data(#"{"layers":[{"size":100},{"size":200}]}"#.utf8), etiqueta: "arm64_tahoe") == 300)
        #expect(TamanoBrew.manifiesto(Data("roto".utf8), etiqueta: "arm64_tahoe") == nil)
    }
}
