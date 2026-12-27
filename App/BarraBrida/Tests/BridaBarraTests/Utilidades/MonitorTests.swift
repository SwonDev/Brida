import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import BarraBrida

@Suite("El monitor del sistema", .estadoDePruebaPropio)
@MainActor
struct MonitorTests {
    nonisolated private static func contadores(_ instante: Double, programas: UInt64 = 0, sistema: UInt64 = 0, libre: UInt64 = 0, baja: UInt64? = 0,
                                   grafica: Double? = 0.4) -> ContadoresMonitor {
        ContadoresMonitor(instante: instante, procesador: .init(programas: programas, sistema: sistema, libre: libre), grafica: grafica,
                          memoria: MemoriaMonitor(apps: 40, fija: 10, comprimida: 10, cache: 20, total: 120, swap: 0, presion: 1),
                          red: baja.map { .init(entra: $0, sale: 0) }, disco: nil)
    }

    @Test("Los contadores se convierten en uso y en velocidad")
    func muestra() throws {
        let muestra = try #require(MuestraMonitor(de: Self.contadores(10), a: Self.contadores(12, programas: 30, sistema: 10, libre: 160, baja: 4_000)))
        #expect(muestra.programas == 0.15 && muestra.sistema == 0.05)
        #expect(muestra.procesador.map { abs($0 - 0.2) < 1e-9 } == true)
        #expect(muestra.red?.entra == 2_000)
        #expect(muestra.disco == nil, "lo que no se puede leer no sale como cero")
        #expect(muestra.memoria?.usada == 60)
        #expect(MuestraMonitor(de: Self.contadores(10), a: Self.contadores(10)) == nil)
    }

    @Test("Un disco o una red que se desconecta no cuenta como tráfico")
    func desconexion() {
        let muestra = MuestraMonitor(de: Self.contadores(1, baja: 9_000_000), a: Self.contadores(2, baja: 10))
        #expect(muestra?.red?.entra == 0)
    }

    @Test("La última hora guarda el pico de cada minuto y deja hueco donde no se midió")
    func hora() {
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        var hora = HoraMonitor()
        hora.anotar(0.9, ahora: ahora.addingTimeInterval(-3_700))
        hora.anotar(0.2, ahora: ahora.addingTimeInterval(-120))
        hora.anotar(0.7, ahora: ahora)
        hora.anotar(0.3, ahora: ahora)
        let serie = hora.serie(ahora: ahora)
        #expect(serie.count == 10 && serie[9] == 0.7 && serie[8] == nil && serie[7] == 0.2 && serie.compactMap { $0 }.count == 2)
        #expect(hora.serieRelativa(ahora: ahora, minimo: 0)[9] == 1)
        #expect(hora.serieRelativa(ahora: ahora)[9].map { $0 < 0.001 } == true, "casi nada no se dibuja como si estuviera al máximo")
        var entera = HoraMonitor()
        for minuto in 0..<90 { entera.anotar(0.5, ahora: ahora.addingTimeInterval(Double(minuto - 89) * 60)) }
        #expect(entera.serie(ahora: ahora).count == 60 && !entera.serie(ahora: ahora).contains(nil))
        entera = HoraMonitor()
        entera.anotar(0.5, ahora: ahora.addingTimeInterval(-29 * 60))
        #expect(entera.serie(ahora: ahora).count == 30 && entera.serie(ahora: ahora)[0] == 0.5, "empieza en la primera medida")
        #expect(LineaBarra.tramos([nil, 0.1, 0.2, nil, 0.5], en: CGSize(width: 40, height: 10)).map(\.count) == [2, 2])
    }

    final class FuenteFalsa: FuenteMonitor, FuenteProgramas {
        let lecturas = Mutex(0)
        let fotos = Mutex(0)
        func contadores() -> ContadoresMonitor {
            let n = lecturas.withLock { $0 += 1; return $0 }
            return MonitorTests.contadores(Double(n) * 2, programas: UInt64(n * 20), libre: UInt64(n * 80))
        }
        func encendidoDesde() -> Date? { nil }
        func foto() -> FotoProcesos {
            let n = fotos.withLock { $0 += 1; return $0 }
            return FotoProcesos(instante: Double(n), gastos: [7: GastoProceso(nanosegundos: UInt64(n) * 1_000_000_000, nanojulios: UInt64(n) * 3_000_000_000, bytes: 50, inicio: 1)])
        }
        func mayores(_ pesos: [Int32: UInt64], cuantos: Int) -> [ProgramaRepartido] {
            pesos.map { ProgramaRepartido(nombre: "P\($0.key)", ruta: "/", peso: $0.value) }
        }
    }

    @Test("Sin nadie mirando solo mide con la pasada de la barra, y los programas ni se leen")
    func soloSiSeMira() async throws {
        let fuente = FuenteFalsa()
        let monitor = UtilidadMonitor(fuente: fuente, programas: fuente, leerBateria: { nil })
        #expect(fuente.lecturas.withLock { $0 } == 0)
        monitor.arrancar()
        monitor.pasada()
        #expect(fuente.lecturas.withLock { $0 } == 2 && monitor.muestra?.programas == 0.2)
        monitor.mirar(.fila)
        try await Task.sleep(for: .milliseconds(80))
        #expect(fuente.lecturas.withLock { $0 } == 3 && fuente.fotos.withLock { $0 } == 0)
        monitor.pasada()
        #expect(fuente.lecturas.withLock { $0 } == 3, "mirándolo ya se mide solo")
        monitor.mirar(.nadie)
        monitor.parar()
        #expect(monitor.muestra == nil && monitor.horas.isEmpty)
        try await Task.sleep(for: .milliseconds(80))
        #expect(fuente.lecturas.withLock { $0 } == 3)
    }

    @Test("Cada punto de la última hora mide el mismo rato: abrir el panel no dibuja un pico que no existe")
    func puntosIguales() {
        final class Rafaga: FuenteMonitor {
            let paso = Mutex((instante: 0.0, ocupado: UInt64(0), libre: UInt64(0)))
            func contadores() -> ContadoresMonitor {
                paso.withLock { MonitorTests.contadores($0.instante, programas: $0.ocupado, libre: $0.libre) }
            }
            func encendidoDesde() -> Date? { nil }
            func pasan(_ segundos: Double, ocupado: UInt64, libre: UInt64) {
                paso.withLock { $0 = ($0.instante + segundos, $0.ocupado + ocupado, $0.libre + libre) }
            }
        }
        let fuente = Rafaga()
        let monitor = UtilidadMonitor(fuente: fuente, programas: FuenteFalsa(), leerBateria: { nil })
        monitor.arrancar()
        // Dos segundos al 100 % y doce parado, mirando cada dos.
        for vuelta in 0..<7 {
            fuente.pasan(2, ocupado: vuelta == 0 ? 20 : 0, libre: vuelta == 0 ? 0 : 20)
            monitor.medir()
            if vuelta == 0 { #expect(monitor.muestra?.programas == 1, "la cifra de ahora sí es la de ahora") }
        }
        let puntos = monitor.linea(.procesador).compactMap { $0 }
        #expect(puntos.count == 1 && abs(puntos[0] - 1.0 / 7) < 1e-9, "\(puntos)")
    }

    @Test("La red se cuenta entera, como `netstat`: sin perder lo que no cabe en 32 bits")
    func redEntera() throws {
        let proceso = Process(), tubo = Pipe()
        proceso.executableURL = URL(filePath: "/usr/sbin/netstat")
        proceso.arguments = ["-ibn"]
        proceso.standardOutput = tubo
        try proceso.run()
        let salida = String(decoding: tubo.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        var vistas: Set<Substring> = []
        let suma = salida.split(separator: "\n").reduce(into: UInt64(0)) { suma, linea in
            let campos = linea.split(separator: " ")
            guard linea.hasPrefix("en"), campos.count >= 10, campos[2].hasPrefix("<Link"), vistas.insert(campos[0]).inserted else { return }
            suma += UInt64(campos[campos.count - 5]) ?? 0
        }
        let leida = try #require(FuenteMonitorSistema().contadores().red).entra
        #expect(leida >= suma && leida - suma < 1_000_000_000, "\(leida) frente a \(suma)")
    }

    @Test("La lista dice qué mide y que faltan los procesos de macOS", arguments: GastoMonitor.allCases)
    func nota(gasto: GastoMonitor) {
        let nota = VistaMonitor.nota(gasto)
        #expect(nota.contains(TextosMonitor.t("monitor.nota.cuenta")) && !nota.contains("monitor."))
        #expect(nota.contains(TextosMonitor.t("monitor.nota.procesador")) == (gasto == .procesador))
        #expect(nota.contains(TextosMonitor.t("monitor.nota.energia")) == (gasto == .energia))
    }

    @Test("El gasto de un programa es lo que gastó entre dos fotos del mismo proceso")
    func gasto() {
        func foto(_ instante: Double, _ gastos: [Int32: GastoProceso]) -> FotoProcesos { FotoProcesos(instante: instante, gastos: gastos) }
        let antes = foto(10, [1: .init(nanosegundos: 1_000, nanojulios: 5, bytes: 1, inicio: 1), 2: .init(nanosegundos: 9_000, nanojulios: 5, bytes: 1, inicio: 1)])
        let ahora = foto(12, [1: .init(nanosegundos: 4_000_001_000, nanojulios: 6_000_000_005, bytes: 77, inicio: 1),
                              2: .init(nanosegundos: 10_000, nanojulios: 9, bytes: 88, inicio: 2)])
        #expect(RepartoGasto.pesos(.procesador, de: antes, a: ahora) == [1: 4_000_000_000], "el PID 2 es otro proceso")
        #expect(RepartoGasto.pesos(.memoria, de: antes, a: ahora) == [1: 77, 2: 88])
        #expect(RepartoGasto.valor(4_000_000_000, .procesador, segundos: 2, nucleos: 10) == 0.2, "de todo el Mac, no de un núcleo")
        #expect(RepartoGasto.valor(6_000_000_000, .energia, segundos: 2, nucleos: 10) == 3)
    }

    private static func laGraficaDiceSuUso() throws -> Bool {
        let (ioreg, salida) = (Process(), Pipe())
        ioreg.executableURL = URL(filePath: "/usr/sbin/ioreg")
        ioreg.arguments = ["-r", "-d", "1", "-c", "IOAccelerator"]
        ioreg.standardOutput = salida
        try ioreg.run()
        let texto = String(decoding: salida.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ioreg.waitUntilExit()
        return texto.contains("\"Device Utilization %\"")
    }

    @Test("En este Mac se lee todo, y ahora no se inventa nada")
    func deVerdad() async throws {
        let fuente = FuenteMonitorSistema()
        let antes = fuente.contadores()
        try await Task.sleep(for: .milliseconds(300))
        let muestra = try #require(MuestraMonitor(de: antes, a: fuente.contadores()))
        #expect((0...1).contains(try #require(muestra.procesador)))
        // Un Mac virtual no tiene una GPU que diga cuánto trabaja: ahí no se da ninguna cifra. Lo dice `ioreg`, no el monitor.
        if try Self.laGraficaDiceSuUso() {
            #expect((0...1).contains(try #require(muestra.grafica)))
        } else {
            #expect(muestra.grafica == nil)
        }
        let memoria = try #require(muestra.memoria)
        #expect(memoria.usada > 0 && memoria.usada < memoria.total)
        #expect(antes.red != nil && antes.disco.map { $0.entra > 0 } == true)
        #expect(try #require(fuente.encendidoDesde()) < Date())
        let programas = FuenteProgramasSistema()
        let foto = programas.foto()
        #expect(foto.gastos[getpid()].map { $0.nanosegundos > 0 && $0.bytes > 0 } == true)
        let mayores = RepartoGasto.consumos(.memoria, de: foto, a: foto, fuente: programas, nucleos: 1)
        #expect(mayores.count == RepartoGasto.cuantos && mayores.map(\.valor) == mayores.map(\.valor).sorted(by: >))
    }
}
