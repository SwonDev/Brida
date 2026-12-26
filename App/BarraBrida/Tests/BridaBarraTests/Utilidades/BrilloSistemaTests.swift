import CoreGraphics
import Testing
@testable import BarraBrida

/// Pantallas con su perfil de color, que macOS u otra app pueden reescribir.
@MainActor
final class TablasFalsas: TablasGamma {
    var perfiles: [CGDirectDisplayID: TablaGamma]
    var puestas: [CGDirectDisplayID: TablaGamma]
    var ignora = false
    var ilegibles: Set<CGDirectDisplayID> = []
    private(set) var restauraciones = 0

    init(_ perfiles: [CGDirectDisplayID: TablaGamma]) {
        self.perfiles = perfiles
        puestas = perfiles
    }

    func leer(_ pantalla: CGDirectDisplayID) -> TablaGamma? { ilegibles.contains(pantalla) ? nil : puestas[pantalla] }
    func escribir(_ pantalla: CGDirectDisplayID, _ tabla: TablaGamma) -> Bool {
        guard puestas[pantalla] != nil else { return false }
        if !ignora { puestas[pantalla] = tabla }
        return true
    }
    func restaurarPerfiles() {
        restauraciones += 1
        puestas = perfiles
    }
}

@Suite("Brillo: la pantalla vuelve siempre a su tabla", .estadoDePruebaPropio)
@MainActor
struct BrilloSistemaTests {
    private static let srgb = TablaGamma(rojo: [0, 0.5, 1], verde: [0, 0.5, 1], azul: [0, 0.5, 1])
    private static let calido = TablaGamma(rojo: [0, 0.5, 1], verde: [0, 0.45, 0.9], azul: [0, 0.35, 0.7])
    private let tablas = TablasFalsas([1: Self.srgb, 2: Self.calido])
    private let brillo: BrilloSistema

    init() { brillo = BrilloSistema(tablas: tablas) }

    @Test("Mover la luz muchas veces parte siempre de la tabla de antes")
    func noSeAcumula() {
        for nivel in [0.9, 0.5, 0.2, 0.75] { #expect(brillo.atenuar(2, a: nivel)) }
        #expect(tablas.puestas[2]?.esCasi(Self.calido.por(0.75)) == true && tablas.puestas[1] == Self.srgb)
        #expect(brillo.atenuar(2, a: 1))
        #expect(tablas.puestas == tablas.perfiles && tablas.restauraciones == 0)
    }

    @Test("Con otro perfil de color, la luz sigue y al soltar vuelve el perfil nuevo", arguments: [true, false])
    func otroPerfil(macOSReescribe: Bool) {
        #expect(brillo.atenuar(1, a: 0.6))
        tablas.perfiles[1] = Self.calido
        if macOSReescribe { tablas.puestas[1] = Self.calido }
        #expect(brillo.repasar(.color).isEmpty)
        #expect(tablas.puestas[1]?.esCasi(Self.calido.por(0.6)) == true)
        brillo.soltarTodas()
        #expect(tablas.puestas == tablas.perfiles)
    }

    @Test("Si al cambiar las pantallas macOS está fundiendo a negro, ese negro no se toma por la tabla buena")
    func fundidoANegro() {
        #expect(brillo.atenuar(1, a: 0.6))
        tablas.puestas[1] = Self.srgb.por(0.02)
        #expect(brillo.repasar(.disposicion).isEmpty)
        #expect(tablas.puestas[1]?.esCasi(Self.srgb.por(0.6)) == true)
        brillo.soltarTodas()
        #expect(tablas.puestas[1] == Self.srgb)
    }

    @Test("Si nadie ha tocado nada, un aviso de pantallas no restaura ni parpadea")
    func avisoSinCambio() {
        #expect(brillo.repasar(.color).isEmpty && brillo.repasar(.disposicion).isEmpty && brillo.repasar(.pasada).isEmpty)
        #expect(brillo.atenuar(1, a: 0.6))
        #expect(brillo.repasar(.disposicion).isEmpty && brillo.repasar(.pasada).isEmpty)
        #expect(tablas.restauraciones == 0)
    }

    @Test("Si otra app tiñe la pantalla, la pasada atenúa su tabla y al soltar queda la suya")
    func otraApp() {
        #expect(brillo.atenuar(1, a: 0.5))
        tablas.puestas[1] = Self.calido
        #expect(brillo.repasar(.pasada).isEmpty)
        #expect(tablas.puestas[1]?.esCasi(Self.calido.por(0.5)) == true)
        brillo.soltar(1)
        #expect(tablas.puestas[1] == Self.calido && tablas.restauraciones == 0)
    }

    @Test("Al soltar no se pisa lo que otra app acaba de poner")
    func soltarLoAjeno() {
        #expect(brillo.atenuar(1, a: 0.5))
        tablas.puestas[1] = Self.calido
        brillo.soltar(1)
        #expect(tablas.puestas[1] == Self.calido)
    }

    @Test("Una tabla con más rango vuelve igual, sin recortar")
    func rangoAmplio() {
        let amplia = TablaGamma(rojo: [0, 1, 1.6], verde: [0, 1, 1.6], azul: [0, 1, 1.6])
        tablas.perfiles[1] = amplia
        tablas.puestas[1] = amplia
        #expect(brillo.atenuar(1, a: 0.8))
        brillo.soltarTodas()
        #expect(tablas.puestas[1] == amplia)
    }

    @Test("Si macOS dice que sí y no cambia nada, no se da por atenuada")
    func aceptaYNoHaceNada() {
        tablas.ignora = true
        #expect(!brillo.atenuar(1, a: 0.6))
        #expect(brillo.repasar(.color).isEmpty && tablas.restauraciones == 0, "ya no hay nada que repasar")
    }

    @Test("Una pantalla que un momento no se deja leer no pierde su tabla")
    func ilegibleUnMomento() {
        #expect(brillo.atenuar(1, a: 0.6))
        tablas.ilegibles = [1]
        #expect(brillo.repasar(.disposicion).isEmpty)
        tablas.ilegibles = []
        brillo.soltarTodas()
        #expect(tablas.puestas[1] == Self.srgb)
    }
}
