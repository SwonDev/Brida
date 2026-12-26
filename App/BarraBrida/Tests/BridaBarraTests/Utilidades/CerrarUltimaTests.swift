import Foundation
import Testing
@testable import BarraBrida

@Suite("Cerrar la app con su última ventana", .estadoDePruebaPropio)
@MainActor
struct CerrarUltimaTests {
    @MainActor
    final class VigiaFalso: VigiaVentanas {
        var alCerrar: ((pid_t) -> Void)?
        var vigiladas: Set<pid_t> = []
        var ventanas: [pid_t: Int] = [:]
        var contesta = true
        func vigilar(_ pid: pid_t) -> Bool {
            if contesta { vigiladas.insert(pid) }
            return contesta
        }
        func dejar(_ pid: pid_t) { vigiladas.remove(pid) }
        func repasar() {}
        func quedanVentanas(_ pid: pid_t) -> Bool { ventanas[pid, default: 0] > 0 }
        func cerrar(_ pid: pid_t) { ventanas[pid, default: 1] -= 1; alCerrar?(pid) }
    }

    @MainActor
    final class AppsFalsas: AppsMac {
        var todas = [AppEnMarcha(pid: 1, id: "com.prueba.visor", nombre: "Visor"), AppEnMarcha(pid: 2, id: "com.prueba.editor", nombre: "Editor"),
                     AppEnMarcha(pid: 3, id: "com.apple.finder", nombre: "Finder")]
        var cerradas: [pid_t] = []
        func abiertas() -> [AppEnMarcha] { todas }
        func cerrar(_ pid: pid_t) { cerradas.append(pid) }
        func nombre(_ id: String) -> String? { nil }
    }

    private let carpeta = CarpetaDePrueba()
    private let vigia = VigiaFalso()
    private let apps = AppsFalsas()
    private let permisos = PermisosFalsos()

    private func nueva() -> UtilidadCerrarUltima {
        let utilidad = UtilidadCerrarUltima(carpeta: carpeta.url, vigia: vigia, apps: apps, permisos: permisos, espera: .milliseconds(20))
        utilidad.arrancar()
        return utilidad
    }

    private func pausa() async throws { try await Task.sleep(for: .milliseconds(120)) }

    @Test("Sin elegir ninguna no vigila nada; elegida una, solo esa, y se recuerda")
    func soloLasElegidas() {
        let utilidad = nueva()
        #expect(vigia.vigiladas.isEmpty)
        utilidad.elegir("com.prueba.visor", true)
        #expect(vigia.vigiladas == [1])
        utilidad.parar()
        #expect(vigia.vigiladas.isEmpty)
        let otra = nueva()
        #expect(otra.elegidas == ["com.prueba.visor"] && vigia.vigiladas == [1])
        otra.elegir("com.prueba.visor", false)
        #expect(vigia.vigiladas.isEmpty)
    }

    @Test("Se cierra con la última ventana, no antes")
    func ultima() async throws {
        vigia.ventanas = [1: 2, 2: 1]
        let utilidad = nueva()
        utilidad.elegir("com.prueba.visor", true)
        vigia.cerrar(1)
        try await pausa()
        #expect(apps.cerradas.isEmpty)
        vigia.cerrar(1)
        vigia.cerrar(2)
        for _ in 0..<500 where apps.cerradas.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(apps.cerradas == [1], "la que no se eligió sigue abierta")
        #expect(utilidad.estado.contains("Visor"))
    }

    @Test("Si abre otra ventana enseguida, o se quita de la lista mientras tanto, no se cierra")
    func seArrepiente() async throws {
        vigia.ventanas = [1: 1, 2: 1]
        let utilidad = nueva()
        utilidad.elegir("com.prueba.visor", true)
        utilidad.elegir("com.prueba.editor", true)
        vigia.cerrar(1)
        vigia.ventanas[1] = 1
        vigia.cerrar(2)
        utilidad.elegir("com.prueba.editor", false)
        try await pausa()
        #expect(apps.cerradas.isEmpty)
    }

    @Test("El Finder y Brida no se pueden elegir")
    func nunca() {
        let utilidad = nueva()
        #expect(utilidad.opciones.map(\.nombre) == ["Editor", "Visor"])
        utilidad.elegir("com.apple.finder", true)
        #expect(utilidad.elegidas.isEmpty)
    }

    @Test("Sin permiso no vigila, y empieza sola en cuanto lo hay o la app contesta")
    func masTarde() {
        permisos.estados[.accesibilidad] = .falta
        let utilidad = nueva()
        utilidad.elegir("com.prueba.visor", true)
        #expect(vigia.vigiladas.isEmpty)
        permisos.estados[.accesibilidad] = .concedido
        vigia.contesta = false
        utilidad.pasada()
        #expect(vigia.vigiladas.isEmpty)
        vigia.contesta = true
        utilidad.pasada()
        #expect(vigia.vigiladas == [1])
        apps.todas.removeFirst()
        utilidad.pasada()
        #expect(vigia.vigiladas == [1], "sin nada pendiente, la pasada no recorre las apps")
        utilidad.mirar(.pantalla)   // lo mismo que hace el aviso de macOS al cerrarse una app
        #expect(vigia.vigiladas.isEmpty)
        #expect(utilidad.opciones.contains { $0.id == "com.prueba.visor" && $0.elegida }, "cerrada sigue en la lista para poder quitarla")
    }

    @Test("Las piezas que AppKit guarda sin enseñar no cuentan como ventanas")
    func piezasOcultas() {
        for (ancho, alto) in [(1_920, 30), (64, 64), (500, 500), (1, 1)] { #expect(!VigiaAccesibilidad.esVentana(CGSize(width: ancho, height: alto))) }
        #expect(VigiaAccesibilidad.esVentana(CGSize(width: 960, height: 760)))
    }
}
