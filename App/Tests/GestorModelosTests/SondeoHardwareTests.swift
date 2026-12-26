import Foundation
import GestorModelosCore
import Testing

@Suite("Sondeo de hardware local (sysctl)", .estadoDePruebaPropio)
struct SondeoHardwareTests {
    /// Fuente falsa con las claves que lee el sondeo; lo que no está, el sistema no lo expone.
    private struct FuenteFalsa: FuenteSysctl {
        var cadenas: [String: String] = [:]
        var enteros: [String: Int64] = [:]
        func cadena(_ clave: String) -> String? { cadenas[clave] }
        func entero(_ clave: String) -> Int64? { enteros[clave] }
    }

    @Test("Un Mac Apple Silicon declara chip, memoria en GB y núcleos de rendimiento y eficiencia")
    func sondeoCompleto() throws {
        let fuente = FuenteFalsa(
            cadenas: ["machdep.cpu.brand_string": "Apple M4 Max"],
            enteros: ["hw.memsize": 137_438_953_472, "hw.perflevel0.physicalcpu": 12, "hw.perflevel1.physicalcpu": 4])
        let hardware = try #require(SondeoHardware.leer(fuente))
        #expect(hardware.chip == "Apple M4 Max")
        #expect(hardware.ramGib == 128)
        #expect(hardware.nucleosRendimiento == 12)
        #expect(hardware.nucleosEficiencia == 4)
        #expect(hardware.nucleosTotales == 16)
    }

    @Test("Un dato que el sistema no expone queda en nil y no se inventa")
    func sondeoParcial() throws {
        let fuente = FuenteFalsa(enteros: ["hw.memsize": 34_359_738_368])
        let hardware = try #require(SondeoHardware.leer(fuente))
        #expect(hardware.chip == nil)
        #expect(hardware.ramGib == 32)
        #expect(hardware.nucleosRendimiento == nil)
        #expect(hardware.nucleosTotales == nil)
    }

    @Test("Sin ninguna clave, el sondeo no devuelve hardware")
    func sondeoVacio() {
        #expect(SondeoHardware.leer(FuenteFalsa()) == nil)
    }

    @Test("El sondeo real de este Mac devuelve memoria positiva")
    func sondeoRealDelMac() throws {
        let hardware = try #require(SondeoHardware.leer())
        let ram = try #require(hardware.ramGib)
        #expect(ram > 0)
    }
}
