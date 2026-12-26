import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import BarraBrida

@Suite("Actualizar apps: lo que se ve y se acepta", .estadoDePruebaPropio)
@MainActor
struct ActualizarAppsTests {
    actor HerramientaFalsa: HerramientaApps {
        var busqueda: BusquedaApps
        /// Uno por cada vez que se pide; el último se repite. Sin ninguno, solo cambia lo elegido.
        var planes: [Result<PlanApps, ErrorBrew>]
        var resultados: [String: ResultadoApp]
        var instalador: ResultadoInstalador
        var errorBuscar: ErrorBrew?
        /// Con ella, una actualización no acaba hasta `soltar()`.
        var retiene: Bool
        private var retenida: CheckedContinuation<Void, Never>?
        private(set) var busquedas = 0
        private(set) var planeadas: [[String]] = []
        private(set) var actualizadas: [String] = []
        private(set) var instaladores: [String] = []

        init(_ apps: [AppPendiente] = [], fijadas: [String] = [], tomas: [String] = [], planes: [Result<PlanApps, ErrorBrew>] = [], resultados: [String: ResultadoApp] = [:],
             instalador: ResultadoInstalador = .abierto, errorBuscar: ErrorBrew? = nil, retiene: Bool = false) {
            busqueda = BusquedaApps(apps: apps, fijadas: fijadas, tomas: tomas)
            self.planes = planes
            self.resultados = resultados
            self.instalador = instalador
            self.errorBuscar = errorBuscar
            self.retiene = retiene
        }

        func enMarcha() async { while retenida == nil { await Task.yield() } }
        func soltar() {
            retenida?.resume()
            retenida = nil
        }

        func buscar() async throws -> BusquedaApps {
            busquedas += 1
            if let errorBuscar { throw errorBuscar }
            return busqueda
        }

        func planear(_ apps: [AppPendiente]) async throws -> PlanApps {
            planeadas.append(apps.map(\.nombre))
            if planes.isEmpty { return PlanApps(cambios: apps.map { CambioApp(nombre: $0.nombre, version: "\($0.versionInstalada) → \($0.versionNueva)", bytes: nil) }) }
            return try (planes.count > 1 ? planes.removeFirst() : planes[0]).get()
        }

        func actualizar(_ app: AppPendiente) async -> ResultadoApp {
            actualizadas.append(app.nombre)
            if retiene { await withCheckedContinuation { retenida = $0 } }
            return resultados[app.nombre] ?? .exito
        }

        func abrirInstalador(_ app: AppPendiente) async -> ResultadoInstalador {
            instaladores.append(app.nombre)
            return instalador
        }
    }

    final class Preguntas { var hechas: [PreguntaUtilidad] = [] }

    private func app(_ nombre: String, clase: ClaseApp = .formula, titulo: String? = nil, de instalada: String = "1.0", a nueva: String = "1.1",
                     tamano: Int64? = 12_000_000, admin: Bool = false, sinDetalles: Bool = false) -> AppPendiente {
        AppPendiente(nombre: nombre, clase: clase, titulo: titulo ?? nombre, versionInstalada: instalada, versionNueva: nueva,
                     tamanoDescarga: tamano, requiereAdministrador: admin, sinDetalles: sinDetalles)
    }

    private func montar(_ herramienta: HerramientaFalsa) async -> (UtilidadActualizarApps, Preguntas) {
        let preguntas = Preguntas()
        let utilidad = UtilidadActualizarApps(herramienta: herramienta, preguntar: { preguntas.hechas.append($0) })
        utilidad.arrancar()
        utilidad.buscar()
        await utilidad.esperar()
        return (utilidad, preguntas)
    }

    @Test("Al arrancar, mirar y pasar no se llama a Homebrew")
    func sinRedAlArrancar() async {
        let herramienta = HerramientaFalsa([app("git")])
        let utilidad = UtilidadActualizarApps(herramienta: herramienta)
        utilidad.buscar()
        utilidad.arrancar()
        utilidad.mirar(.pantalla)
        utilidad.mirar(.fila)
        utilidad.pasada()
        await utilidad.esperar()
        #expect(await herramienta.busquedas == 0)
        #expect(utilidad.fase == .sinBuscar && utilidad.perdida == nil)
    }

    @Test("Buscar marca solo lo que se puede actualizar desde aquí")
    func buscar() async {
        let git = app("git"), medico = app("medico", clase: .cask, admin: true), raro = app("raro", clase: .cask, sinDetalles: true), editor = app("editor", clase: .cask)
        let herramienta = HerramientaFalsa([git, medico, raro, editor])
        let utilidad = UtilidadActualizarApps(herramienta: herramienta)
        utilidad.arrancar()
        utilidad.buscar()
        #expect(utilidad.fase == .buscando && utilidad.enCurso)
        utilidad.buscar()
        await utilidad.esperar()
        #expect(await herramienta.busquedas == 1, "pulsar dos veces no lanza dos búsquedas")
        #expect(utilidad.estado == TextosActualizarApps.t("apps.estado.pendientes", 4) && !utilidad.enCurso)
        #expect(utilidad.seleccion == [git.id, editor.id])
        utilidad.alternar(git)
        utilidad.alternar(medico)
        utilidad.alternar(raro)
        #expect(utilidad.seleccion == [editor.id])
    }

    @Test("Todo al día y los fallos de búsqueda")
    func alDiaYFallos() async {
        #expect(await montar(HerramientaFalsa()).0.fase == .alDia)
        #expect(await montar(HerramientaFalsa(errorBuscar: .sinRed)).0.fase == .fallo(TextosActualizarApps.t("apps.error.sin-red")))
        #expect(await montar(HerramientaFalsa(errorBuscar: .sinBrew)).0.fase == .fallo(TextosActualizarApps.t("apps.error.sin-brew")))
        #expect(await montar(HerramientaFalsa(errorBuscar: .fallo(""))).0.fase == .fallo(TextosActualizarApps.t("apps.fallo.buscar")))
    }

    @Test("Antes de aceptar se ve todo lo que cambia, también lo que no se eligió, y cuánto baja")
    func confirmacion() async throws {
        let git = app("git", de: "2.97.0", a: "2.98.0", tamano: 25_000_000), editor = app("editor", clase: .cask, titulo: "Editor", tamano: 40_000_000)
        let plan = PlanApps(cambios: [CambioApp(nombre: "git", version: "2.97.0 → 2.98.0", bytes: nil), CambioApp(nombre: "editor", version: "1.0 → 1.1", bytes: nil),
                                      CambioApp(nombre: "pcre2", version: "10.45", bytes: 5_000_000), CambioApp(nombre: "tig", version: "2.5 → 2.6", bytes: nil)],
                            compila: ["tig"])
        let herramienta = HerramientaFalsa([git, editor], planes: [.success(plan)])
        let (utilidad, preguntas) = await montar(herramienta)
        utilidad.pedirActualizar()
        #expect(utilidad.fase == .preparando && utilidad.enCurso)
        await utilidad.esperar()
        #expect(await herramienta.planeadas == [["git", "editor"]])
        #expect(await herramienta.actualizadas.isEmpty, "preguntar no toca nada")
        let pregunta = try #require(preguntas.hechas.first)
        #expect(pregunta.titulo == TextosActualizarApps.t("apps.confirmar.titulo", 2) && !pregunta.destructiva)
        for trozo in ["git: 2.97.0 → 2.98.0 · " + FormatoNumeros.bytes(25_000_000), "Editor: 1.0 → 1.1", TextosActualizarApps.t("apps.confirmar.arrastra"),
                      "pcre2: 10.45 · " + FormatoNumeros.bytes(5_000_000), "tig: 2.5 → 2.6 · " + TextosActualizarApps.t("apps.tamano.sin-medir"),
                      TextosActualizarApps.t("apps.confirmar.total.parcial", FormatoNumeros.bytes(70_000_000), 1), TextosActualizarApps.t("apps.confirmar.compila", "tig"),
                      TextosActualizarApps.t("apps.confirmar.dependientes"), TextosActualizarApps.t("apps.confirmar.abiertas")] {
            #expect(pregunta.texto.contains(trozo), "\(trozo)")
        }
        #expect(utilidad.fase == .pendientes)
        pregunta.aceptar()
        await utilidad.esperar()
        #expect(await herramienta.actualizadas == ["git", "editor"])
        #expect(utilidad.fase == .terminado(actualizadas: 2, total: 2) && utilidad.apps.isEmpty)
        #expect(utilidad.estado == TextosActualizarApps.t("apps.nota.resumen.todas", 2))
    }

    @Test("Con muchas elegidas se enseñan todas")
    func confirmacionLarga() {
        let muchas = (1...30).map { app("programa\($0)") }
        let texto = UtilidadActualizarApps.texto(muchas, PlanApps())
        #expect(muchas.allSatisfy { texto.contains($0.titulo + ": 1.0 → 1.1") })
    }

    @Test("Si al aceptar el plan ya es otro, se vuelve a preguntar con el nuevo")
    func planCambiado() async throws {
        let git = app("git")
        let uno = PlanApps(cambios: [CambioApp(nombre: "git", version: "1.0 → 1.1", bytes: nil)])
        let otro = PlanApps(cambios: uno.cambios + [CambioApp(nombre: "nuevo", version: "3", bytes: nil)])
        let herramienta = HerramientaFalsa([git], planes: [.success(uno), .success(otro)])
        let (utilidad, preguntas) = await montar(herramienta)
        utilidad.pedirActualizar()
        await utilidad.esperar()
        preguntas.hechas.last?.aceptar()
        await utilidad.esperar()
        #expect(await herramienta.actualizadas.isEmpty)
        try #require(preguntas.hechas.count == 2)
        #expect(preguntas.hechas[1].titulo == TextosActualizarApps.t("apps.confirmar.titulo.otra-vez", 1))
        #expect(preguntas.hechas[1].texto.contains("nuevo: 3"))
        preguntas.hechas.last?.aceptar()
        await utilidad.esperar()
        #expect(await herramienta.actualizadas == ["git"])
    }

    @Test("Sin plan no se pregunta ni se actualiza, y se dice por qué")
    func sinPlan() async {
        let herramienta = HerramientaFalsa([app("git")], planes: [.failure(.haCambiado)])
        let (utilidad, preguntas) = await montar(herramienta)
        utilidad.pedirActualizar()
        await utilidad.esperar()
        #expect(preguntas.hechas.isEmpty && utilidad.fase == .pendientes)
        #expect(utilidad.falloDelPlan == TextosActualizarApps.t("apps.error.ha-cambiado"))
        #expect(await herramienta.actualizadas.isEmpty)
    }

    @Test("Un fallo a mitad se queda con su motivo y las demás siguen; lo que pide administrador, con su instalador")
    func fallosYAdministrador() async throws {
        let a = app("a"), b = app("b"), c = app("c", clase: .cask, titulo: "C"), d = app("d")
        let herramienta = HerramientaFalsa([a, b, c, d], resultados: ["b": .fallo(detalle: "motivo"), "c": .requiereAdministrador])
        let (utilidad, preguntas) = await montar(herramienta)
        utilidad.pedirActualizar()
        await utilidad.esperar()
        preguntas.hechas.last?.aceptar()
        await utilidad.esperar()
        #expect(await herramienta.actualizadas == ["a", "b", "c", "d"])
        #expect(utilidad.fase == .terminado(actualizadas: 2, total: 4) && utilidad.estado == TextosActualizarApps.t("apps.nota.resumen.parcial", 2, 4))
        #expect(utilidad.apps.map(\.nombre) == ["b", "c"] && utilidad.seleccion == [b.id])
        #expect(utilidad.fallos == [b.id: "motivo", c.id: TextosActualizarApps.t("apps.fallo.administrador", "C")])
        utilidad.abrirInstalador(try #require(utilidad.apps.last))
        await utilidad.esperar()
        #expect(await herramienta.instaladores == ["c"])
        #expect(utilidad.nota == TextosActualizarApps.t("apps.instalador.abierto", "C") && utilidad.instaladorEnCurso == nil && utilidad.fallos[c.id] == nil)
    }

    @Test("El instalador se enseña en el Finder o dice por qué no")
    func instalador() async {
        let c = app("c", clase: .cask, titulo: "C", admin: true)
        let (revela, _) = await montar(HerramientaFalsa([c], instalador: .revelado))
        revela.abrirInstalador(c)
        await revela.esperar()
        #expect(revela.nota == TextosActualizarApps.t("apps.instalador.revelado", "C"))
        let (falla, _) = await montar(HerramientaFalsa([c], instalador: .fallo("motivo")))
        falla.abrirInstalador(c)
        await falla.esperar()
        #expect(falla.nota == nil && falla.fallos[c.id] == "motivo")
    }

    @Test("Apagarla a mitad avisa de que la que está en marcha termina, y no empieza ninguna más")
    func apagarAMitad() async {
        let herramienta = HerramientaFalsa([app("a"), app("b")], retiene: true)
        let (utilidad, preguntas) = await montar(herramienta)
        utilidad.pedirActualizar()
        await utilidad.esperar()
        preguntas.hechas.last?.aceptar()
        await herramienta.enMarcha()
        #expect(utilidad.perdida == TextosActualizarApps.t("apps.apagar", "a"))
        utilidad.parar()
        #expect(utilidad.fase == .sinBuscar && utilidad.apps.isEmpty && utilidad.perdida == nil)
        await herramienta.soltar()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await herramienta.actualizadas == ["a"])
        preguntas.hechas.last?.aceptar()
        await utilidad.esperar()
        #expect(await herramienta.actualizadas == ["a"], "apagada, un sí pendiente no hace nada")
    }

    @Test("Los textos están en los tres idiomas y con sus plurales")
    func textos() {
        let es = Locale(identifier: "es"), en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(TextosActualizarApps.t("apps.estado.pendientes", 1, locale: es) == "1 actualización disponible")
        #expect(TextosActualizarApps.t("apps.estado.pendientes", 2, locale: zh) == "有 2 个可用更新")
        #expect(TextosActualizarApps.t("apps.confirmar.titulo", 1, locale: es) == "¿Instalar 1 actualización?")
        #expect(TextosActualizarApps.t("apps.confirmar.titulo", 2, locale: en) == "Install 2 updates?")
        #expect(TextosActualizarApps.t("apps.confirmar.total.parcial", "1 MB", 1, locale: es) == "Baja al menos 1 MB; 1 falta por medir.")
        #expect(TextosActualizarApps.t("apps.nota.resumen.parcial", 1, 3, locale: es) == "Instalada 1 de 3")
        #expect(TextosActualizarApps.t("apps.nota.resumen.parcial", 2, 3, locale: es) == "Instaladas 2 de 3")
        #expect(TextosActualizarApps.t("apps.nota.resumen.parcial", 2, 3, locale: zh) == "已安装 3 个中的 2 个")
    }
}
