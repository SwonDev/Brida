import Foundation
import Testing
@testable import BarraBrida

@Suite("Avisos del Mac", .estadoDePruebaPropio)
@MainActor
struct AvisosMacTests {
    @MainActor
    final class FuenteFalsa: FuenteAvisos {
        var actual = MedidaAvisos(memoria: nil, termico: .nominal, bateria: nil, disco: nil)
        var llamadas = 0
        func medir() -> MedidaAvisos {
            llamadas += 1
            return actual
        }
    }

    /// Lo que se ve en la barra de menús.
    @MainActor
    final class BarraFalsa: AvisoEnBarra {
        var alPulsar: (() -> Void)?
        var puestos: [AvisoActivo] = []
        func poner(_ avisos: [AvisoActivo]) { puestos = avisos }
    }

    final class Reloj {
        var ahora = Date(timeIntervalSince1970: 1_800_000_000)
        func pasan(_ segundos: TimeInterval) { ahora = ahora.addingTimeInterval(segundos) }
    }

    private func disco(_ libreGB: Int64, de totalGB: Int64 = 1_000) -> DiscoAvisos { DiscoAvisos(libreBytes: libreGB * 1_000_000_000, totalBytes: totalGB * 1_000_000_000) }

    private func medida(disco: DiscoAvisos? = nil, presion: Int? = nil, usada: Double = 60, total: Double = 128,
                        termico: ProcessInfo.ThermalState = .nominal, bateria: BateriaMonitor? = nil) -> MedidaAvisos {
        MedidaAvisos(memoria: presion.map { MemoriaAvisos(presion: $0, usadaGib: usada, totalGib: total) },
                     termico: termico, bateria: bateria, disco: disco)
    }

    private func montar(_ inicial: MedidaAvisos) -> (utilidad: UtilidadAvisosMac, fuente: FuenteFalsa, barra: BarraFalsa, reloj: Reloj) {
        let fuente = FuenteFalsa(), barra = BarraFalsa(), reloj = Reloj()
        fuente.actual = inicial
        return (UtilidadAvisosMac(fuente: fuente, enBarra: barra, ahora: { reloj.ahora }), fuente, barra, reloj)
    }

    private func activos(_ medida: MedidaAvisos, apurada: TimeInterval = 0) -> [AvisoActivo] { UtilidadAvisosMac.calcular(medida, memoriaApurada: apurada) }

    @Test("Al arrancar mide una vez, sin temporizador; parar lo deja todo limpio, también la barra de menús")
    func vida() {
        let (utilidad, fuente, barra, _) = montar(medida(disco: disco(500), presion: 1, bateria: BateriaMonitor(nivel: 0.8, enchufada: true)))
        utilidad.pasada()
        utilidad.mirar(.pantalla)
        utilidad.mirar(.nadie)
        #expect(fuente.llamadas == 0 && utilidad.tono == .desconocido, "apagada no mide nada")
        utilidad.arrancar()
        #expect(fuente.llamadas == 1 && utilidad.avisos.isEmpty && barra.puestos.isEmpty && utilidad.tono == .activo)
        #expect(utilidad.estado == TextosAvisosMac.t("avisos.estado.sin-avisos"))
        fuente.actual = medida(disco: disco(1))
        utilidad.pasada()
        #expect(barra.puestos == [AvisoActivo(tipo: .disco, gravedad: .critico)])
        utilidad.parar()
        #expect(barra.puestos.isEmpty && utilidad.medida == nil && utilidad.avisos.isEmpty)
        utilidad.pasada()
        #expect(fuente.llamadas == 2, "apagada no vuelve a medir")
    }

    @Test("El disco avisa cuando de verdad falta sitio, sea del tamaño que sea", arguments: [
        (30, 256, nil), (25, 256, .aviso), (12, 256, .critico), (60, 1_000, nil), (49, 1_000, .aviso), (14, 1_000, .critico),
        // El 8 % de 8 TB son 640 GB: ahí no falta sitio.
        (640, 8_000, nil), (49, 8_000, .aviso),
    ] as [(Int64, Int64, GravedadAviso?)])
    func umbralDelDisco(libre: Int64, total: Int64, esperada: GravedadAviso?) {
        #expect(activos(medida(disco: disco(libre, de: total))).first?.gravedad == esperada)
    }

    @Test("La memoria elevada avisa a los 5 minutos seguidos; la crítica, al verla; el rato dormido no cuenta")
    func memoria() {
        let (utilidad, fuente, _, reloj) = montar(medida(presion: 2))
        func pasadas(_ cuantas: Int) { for _ in 0..<cuantas { reloj.pasan(15); utilidad.pasada() } }
        utilidad.arrancar()
        pasadas(19)
        #expect(utilidad.avisos.isEmpty && utilidad.memoriaApurada == 285)
        reloj.pasan(8 * 3600)
        utilidad.pasada()
        #expect(utilidad.avisos.isEmpty && utilidad.memoriaApurada == 0, "el Mac ha dormido: se empieza de nuevo")
        pasadas(20)
        #expect(utilidad.avisos == [AvisoActivo(tipo: .memoria, gravedad: .aviso)])
        #expect(utilidad.estado == TextosAvisosMac.t("avisos.corto.memoria.aviso"))
        pasadas(20)
        #expect(utilidad.memoriaApurada == 600, "lo que lleva de verdad, no el umbral")
        fuente.actual = medida(presion: 1)
        pasadas(1)
        #expect(utilidad.avisos.isEmpty && utilidad.memoriaApurada == nil)
        fuente.actual = medida(presion: 4)
        pasadas(1)
        #expect(utilidad.avisos == [AvisoActivo(tipo: .memoria, gravedad: .critico)])
    }

    @Test("El calor y la batería avisan con sus umbrales")
    func calorYBateria() {
        #expect(activos(medida(termico: .fair)).isEmpty)
        #expect(activos(medida(termico: .serious)) == [AvisoActivo(tipo: .calor, gravedad: .aviso)])
        #expect(activos(medida(termico: .critical)) == [AvisoActivo(tipo: .calor, gravedad: .critico)])
        for (nivel, enchufada, esperada) in [(0.5, false, nil), (0.15, false, .aviso), (0.08, false, .critico), (0.05, true, nil)] as [(Double, Bool, GravedadAviso?)] {
            #expect(activos(medida(bateria: BateriaMonitor(nivel: nivel, enchufada: enchufada))).first?.gravedad == esperada)
        }
    }

    @Test("Siempre en el mismo orden, con el estado y el tono del más grave")
    func ordenYEstado() {
        let (utilidad, _, barra, _) = montar(medida(disco: disco(5), presion: 4, termico: .serious, bateria: BateriaMonitor(nivel: 0.15, enchufada: false)))
        utilidad.arrancar()
        #expect(utilidad.avisos.map(\.tipo) == [.disco, .memoria, .calor, .bateria])
        #expect(utilidad.avisos.map(\.gravedad) == [.critico, .critico, .aviso, .aviso])
        #expect(utilidad.tono == .error && utilidad.estado == TextosAvisosMac.t("avisos.estado.varios", 4))
        #expect(barra.puestos == utilidad.avisos)
    }

    @Test("No insiste: visto una vez, solo vuelve si empeora o si ha pasado una hora sin darse")
    func noInsiste() {
        let (utilidad, fuente, barra, reloj) = montar(medida(disco: disco(40)))
        let poco = AvisoActivo(tipo: .disco, gravedad: .aviso), casiLleno = AvisoActivo(tipo: .disco, gravedad: .critico)
        func pasada(_ gb: Int64, tras segundos: TimeInterval = 15) { fuente.actual = medida(disco: disco(gb)); reloj.pasan(segundos); utilidad.pasada() }
        utilidad.arrancar()
        #expect(barra.puestos == [poco])
        pasada(40, tras: 7200)
        #expect(barra.puestos == [poco], "sigue hasta que se ve")
        barra.alPulsar?()
        #expect(barra.puestos.isEmpty)
        pasada(40)
        #expect(barra.puestos.isEmpty)
        // Va y viene alrededor del umbral.
        for _ in 0..<10 { pasada(51); pasada(49) }
        #expect(barra.puestos.isEmpty)
        pasada(10)
        #expect(barra.puestos == [casiLleno], "ha empeorado")
        utilidad.mirar(.fila)
        #expect(barra.puestos.isEmpty, "la fila de la utilidad ya lo dice")
        utilidad.mirar(.nadie)
        pasada(40)
        pasada(10)
        #expect(barra.puestos.isEmpty)
        pasada(400)
        pasada(400, tras: 3600)
        pasada(40)
        #expect(barra.puestos == [poco], "una hora bien, y otra vez")
    }

    @Test("Al pulsar el aviso se abre la utilidad")
    func alPulsar() {
        let carpeta = CarpetaDePrueba(), barra = BarraFalsa(), fuente = FuenteFalsa()
        fuente.actual = medida(disco: disco(5))
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: PermisosFalsos(), atajos: AtajosFalsos()) { id, entorno in
            id == .avisosMac ? UtilidadAvisosMac(fuente: fuente, enBarra: barra, abrir: entorno.mostrar) : nil
        }
        var abierto = false
        almacen.alPedirPanel = { abierto = true }
        almacen.arrancar()
        almacen.encender(.avisosMac)
        #expect(!barra.puestos.isEmpty)
        barra.alPulsar?()
        #expect(abierto && almacen.enUtilidades && almacen.pantallaVisible == .utilidad(.avisosMac) && barra.puestos.isEmpty)
    }

    @Test("Los textos están en los tres idiomas y con sus plurales")
    func textos() {
        let es = Locale(identifier: "es"), en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(TextosAvisosMac.t("avisos.estado.varios", 2, locale: es) == "2 avisos")
        #expect(TextosAvisosMac.t("avisos.estado.varios", 2, locale: en) == "2 alerts")
        #expect(TextosAvisosMac.t("avisos.estado.sin-avisos", locale: zh) == "一切正常")
        #expect(TextosAvisosMac.t("avisos.corto.bateria.critico", locale: en) == "Battery almost empty")
        #expect(TextosAvisosMac.t("avisos.corto.disco.aviso", locale: zh) == "磁盘空间不足")
        #expect(TextosAvisosMac.t("avisos.disco.valor", "10 GB", "100 GB", locale: en) == "10 GB free of 100 GB")
        #expect(TextosAvisosMac.t("avisos.memoria.valor", "60", "128 GB", locale: zh) == "已用 60，共 128 GB")
    }

    @Test("La lectura del disco del sistema da cifras coherentes")
    func discoSistema() throws {
        let lectura = try #require(FuenteAvisosSistema.disco(en: FileManager.default.temporaryDirectory))
        #expect(lectura.totalBytes > 0)
        #expect(lectura.libreBytes >= 0 && lectura.libreBytes <= lectura.totalBytes)
    }
}
