import Foundation
import Testing
@testable import BarraBrida

@Suite("Mantener activo", .estadoDePruebaPropio)
@MainActor
struct MantenerActivoTests {
    @MainActor
    final class EnergiaFalsa: EnergiaMac {
        var pedidos: [(pantalla: Bool, segundos: TimeInterval?)] = []
        var sueltas = 0
        var acepta = true
        var bateria: Int?
        var tieneBateria = false
        var alCambiar: (@MainActor () -> Void)?
        var activo = false
        func mantener(pantalla: Bool, segundos: TimeInterval?, motivo: String) -> Bool {
            pedidos.append((pantalla, segundos))
            activo = acepta
            return acepta
        }
        func soltar() { sueltas += 1; activo = false }
        func vigilarBateria(_ alCambiar: (@MainActor () -> Void)?) { self.alCambiar = alCambiar }
    }

    private final class Reloj { var ahora = Date(timeIntervalSince1970: 1_800_000_000) }
    private let carpeta = CarpetaDePrueba()
    private let energia = EnergiaFalsa()
    private let reloj = Reloj()
    private let safari = AppAbierta(id: "com.apple.Safari", nombre: "Safari")

    private func nueva(abiertas: [AppAbierta] = []) -> UtilidadMantenerActivo {
        let utilidad = UtilidadMantenerActivo(carpeta: carpeta.url, energia: energia, abiertas: { abiertas }, ahora: { [reloj] in reloj.ahora })
        utilidad.arrancar()
        return utilidad
    }

    @Test("Encenderla no mantiene nada despierto: hay que pedirlo")
    func encender() {
        let utilidad = nueva()
        #expect(utilidad.turno == nil && energia.pedidos.isEmpty && energia.alCambiar == nil)
    }

    @Test("El límite lo lleva macOS, y al parar se suelta")
    func porTiempo() {
        let utilidad = nueva()
        utilidad.empezar(minutos: 60)
        #expect(energia.pedidos.last?.segundos == 3_600 && energia.pedidos.last?.pantalla == true && energia.activo)
        utilidad.conPantalla(false)
        #expect(energia.pedidos.last?.pantalla == false && energia.activo)
        utilidad.acabar()
        #expect(!energia.activo && utilidad.turno == nil)
        utilidad.empezar(minutos: nil)
        #expect(energia.pedidos.last?.segundos == nil && energia.activo)
    }

    @Test("Si la barra se relanza, el turno sigue con lo que le quedaba; si ya venció, no vuelve")
    func relanzar() {
        let utilidad = nueva()
        utilidad.empezar(minutos: 60)
        utilidad.parar()
        #expect(!energia.activo)
        reloj.ahora += 1_200
        let siguiente = nueva()
        #expect(energia.pedidos.last?.segundos == 2_400 && energia.activo && siguiente.ajustes.minutos == 60)
        siguiente.parar()
        reloj.ahora += 3_000
        #expect(nueva().turno == nil && !energia.activo)
    }

    @Test("Hasta que se cierre una app: al relanzar solo sigue si está abierta")
    func porApp() {
        let utilidad = nueva(abiertas: [safari])
        utilidad.empezar(hastaCerrar: safari)
        #expect(utilidad.turno?.nombreApp == "Safari" && energia.pedidos.last?.segundos == nil)
        utilidad.parar()
        #expect(nueva(abiertas: [safari]).turno?.app == safari.id)
        #expect(nueva().turno == nil)
    }

    @Test("Con poca batería se para y dice por qué; con corriente, no")
    func bateria() {
        energia.tieneBateria = true
        energia.bateria = 60
        let utilidad = nueva()
        utilidad.empezar(minutos: nil)
        energia.bateria = nil
        energia.alCambiar?()
        #expect(utilidad.turno != nil, "enchufado")
        energia.bateria = 19
        energia.alCambiar?()
        #expect(utilidad.turno == nil && !energia.activo && utilidad.nota?.contains("20") == true && energia.alCambiar == nil)
        utilidad.empezar(minutos: 30)
        #expect(utilidad.turno == nil && !energia.activo)
    }

    @Test("Si macOS no lo acepta, no se dice que está despierto")
    func fallo() {
        energia.acepta = false
        let utilidad = nueva()
        utilidad.empezar(minutos: 30)
        #expect(utilidad.turno == nil && utilidad.nota != nil && utilidad.estado == utilidad.nota)
    }

    @Test("Con macOS de verdad, el aviso aparece y desaparece")
    func deVerdad() {
        let sistema = EnergiaSistema()
        #expect(sistema.mantener(pantalla: false, segundos: 30, motivo: "Prueba de Brida"))
        #expect(EnergiaMacDePrueba.avisosPropios() == 1)
        sistema.soltar()
        #expect(EnergiaMacDePrueba.avisosPropios() == 0)
    }
}
