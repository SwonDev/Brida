import Foundation
import Testing
@testable import BarraBrida

@Suite("Poner la ventana en su sitio", .estadoDePruebaPropio)
@MainActor
struct VentanasTests {
    @MainActor
    final class VentanaFalsa: VentanaMac {
        let clave: AnyHashable
        var marco: CGRect?
        var sePuedeMover = true
        var sePuedeCambiarDeTamano = true
        /// Lo más pequeña que se deja ser.
        var minimo = CGSize.zero
        init(_ clave: String, _ marco: CGRect) { self.clave = clave; self.marco = marco }
        func poner(_ nuevo: CGRect) {
            guard sePuedeMover, let actual = marco else { return }
            let tamano = sePuedeCambiarDeTamano ? CGSize(width: max(minimo.width, nuevo.width), height: max(minimo.height, nuevo.height)) : actual.size
            marco = CGRect(origin: nuevo.origin, size: tamano)
        }
    }

    @MainActor
    final class MacFalso: VentanasMac {
        var ventanas: [pid_t: VentanaFalsa] = [:]
        // La principal, con el Dock abajo, y otra a su derecha más pequeña.
        var pantallas = [CGRect(x: 0, y: 30, width: 1_600, height: 900), CGRect(x: 1_600, y: 0, width: 1_000, height: 700)]
        func activa(de pid: pid_t) -> (any VentanaMac)? { ventanas[pid] }
    }

    private let mac = MacFalso()
    private let ventana = VentanaFalsa("a", CGRect(x: 200, y: 130, width: 800, height: 500))

    private func nueva(delante: pid_t? = 7, cerrar: @escaping () -> Void = {}, conVoiceOver: Bool = false, avisar: @escaping @MainActor () -> Void = {}) -> UtilidadVentanas {
        mac.ventanas[7] = ventana
        return UtilidadVentanas(ventanas: mac, acciones: AccionesUtilidades(cerrar: { _ in cerrar() }, appDelante: { delante }),
                                conVoiceOver: { conVoiceOver }, avisar: avisar)
    }

    @Test("Las mitades y los cuartos llenan la zona libre sin pisar la barra de menús ni solaparse")
    func geometria() throws {
        let zona = mac.pantallas[0]
        let marco = try #require(ventana.marco)
        func destino(_ sitio: SitioVentana) throws -> CGRect { try #require(sitio.destino(de: marco, pantallas: mac.pantallas)) }
        #expect(try destino(.maximizar) == zona)
        #expect(try destino(.izquierda) == CGRect(x: 0, y: 30, width: 800, height: 900))
        #expect(try destino(.abajoDerecha) == CGRect(x: 800, y: 480, width: 800, height: 450))
        #expect(try destino(.centro) == CGRect(x: 400, y: 230, width: 800, height: 500))
        for grupo in [[SitioVentana.izquierda, .derecha], [.arriba, .abajo], [.arribaIzquierda, .arribaDerecha, .abajoIzquierda, .abajoDerecha]] {
            let marcos = try grupo.map(destino)
            #expect(marcos.reduce(0) { $0 + $1.width * $1.height } == zona.width * zona.height)
            #expect(marcos.dropFirst().reduce(marcos[0]) { $0.union($1) } == zona)
        }
        // Una zona de medidas impares tampoco se sale.
        let impar = CGRect(x: 0, y: 25, width: 1_441, height: 875)
        for sitio in SitioVentana.allCases { if let d = sitio.destino(de: impar, pantallas: [impar]) { #expect(impar.contains(d), "\(sitio)") } }
    }

    @Test("Actúa en la pantalla donde está la ventana, y pasarla a la otra conserva su parte")
    func pantallas() {
        let utilidad = nueva()
        #expect(utilidad.poner(.derecha) == nil && utilidad.poner(.otraPantalla) == nil)
        #expect(ventana.marco == CGRect(x: 2_100, y: 0, width: 500, height: 700))
        #expect(utilidad.poner(.maximizar) == nil && ventana.marco == mac.pantallas[1])
        #expect(utilidad.poner(.volver) == nil && ventana.marco == CGRect(x: 200, y: 130, width: 800, height: 500), "vuelve al sitio del principio")
        mac.pantallas.removeLast()
        #expect(utilidad.poner(.otraPantalla) != nil && !utilidad.sitios.contains(.otraPantalla))
    }

    @Test("Repetir el mismo sitio la devuelve a como estaba; si la persona la ha movido, cuenta desde ahí")
    func volver() {
        let utilidad = nueva()
        let original = ventana.marco
        _ = utilidad.poner(.maximizar)
        #expect(utilidad.poner(.maximizar) == nil && ventana.marco == original)
        _ = utilidad.poner(.izquierda)
        ventana.marco = CGRect(x: 300, y: 300, width: 400, height: 300)
        #expect(utilidad.poner(.volver) != nil && ventana.marco?.minX == 300)
        _ = utilidad.poner(.arriba)
        #expect(utilidad.poner(.volver) == nil && ventana.marco == CGRect(x: 300, y: 300, width: 400, height: 300))
    }

    @Test("Una ventana que no puede ser tan pequeña no se sale de la pantalla")
    func minima() {
        ventana.minimo = CGSize(width: 1_000, height: 100)
        let utilidad = nueva()
        #expect(utilidad.poner(.derecha) == nil)
        #expect(ventana.marco == CGRect(x: 600, y: 30, width: 1_000, height: 900))
        #expect(utilidad.poner(.derecha) == nil && ventana.marco?.width == 1_000, "y repetir la devuelve")
        ventana.sePuedeCambiarDeTamano = false
        ventana.marco = CGRect(x: 10, y: 40, width: 300, height: 200)
        #expect(utilidad.poner(.derecha) == nil && ventana.marco == CGRect(x: 800, y: 30, width: 300, height: 200))
    }

    @Test("Si no se puede, se dice: en el panel con palabras y con el atajo, con el aviso de macOS")
    func noSePuede() {
        var avisos = 0, cierres = 0
        let utilidad = nueva(cerrar: { cierres += 1 }, avisar: { avisos += 1 })
        ventana.sePuedeMover = false
        utilidad.usar(.maximizar)
        #expect(utilidad.nota != nil && cierres == 0)
        utilidad.hacer("maximizar")
        #expect(avisos == 1)
        ventana.sePuedeMover = true
        utilidad.usar(.maximizar)
        #expect(utilidad.nota == nil && cierres == 1)
        utilidad.hacer("no-existe")
        #expect(avisos == 1)
        #expect(nueva(delante: nil).poner(.maximizar) != nil)
    }

    @Test("Los atajos de fábrica no se repiten, y con VoiceOver encendido no se ponen")
    func atajos() {
        let atajos = nueva().accionesConAtajo
        #expect(Set(atajos.compactMap { $0.deFabrica?.combinacion }).count == SitioVentana.allCases.count)
        #expect(Set(atajos.map(\.nombre)).count == atajos.count)
        #expect(nueva(conVoiceOver: true).accionesConAtajo.allSatisfy { $0.deFabrica == nil })
    }

    @Test("Apagarla olvida dónde estaban las ventanas")
    func apagar() {
        let utilidad = nueva()
        _ = utilidad.poner(.maximizar)
        utilidad.parar()
        #expect(utilidad.poner(.volver) != nil)
    }
}
