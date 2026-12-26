import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Una sola barra de menús", .estadoDePruebaPropio)
struct InstanciaUnicaBarraTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private static let carpetas = [URL(fileURLWithPath: "/prueba/Applications", isDirectory: true)]
    private static let instalada = "/prueba/Applications/Brida.app/Contents/Library/LoginItems/BridaBarra.app"

    private func barra(_ pid: pid_t, _ segundos: Double?, en ruta: String = instalada) -> InstanciaAyudante {
        InstanciaAyudante(pid: pid, inicio: segundos.map(base.addingTimeInterval), ruta: URL(fileURLWithPath: ruta))
    }

    private func decidir(_ propia: InstanciaAyudante, _ todas: [InstanciaAyudante]) -> RelevoBarra {
        relevo(propia: propia, instancias: todas, carpetasApps: Self.carpetas)
    }

    @Test("La que arranca cierra a las anteriores")
    func cierraALaAnterior() {
        let vieja = barra(900, 0), otra = barra(100, 5), nueva = barra(200, 60)
        let todas = [vieja, otra, nueva]
        #expect(decidir(nueva, todas) == .seguir(cerrando: [900, 100]))
        #expect(decidir(vieja, todas) == .salir)
        #expect(decidir(nueva, [nueva]) == .seguir(cerrando: []))
    }

    @Test("Arranquen como arranquen, siempre queda exactamente una")
    func quedaUna() {
        let casos = [
            [barra(1, 0), barra(2, 0)], [barra(2, 0), barra(1, 3)], [barra(1, 0), barra(2, 0), barra(3, 0)],
            [barra(1, 9), barra(2, 0, en: "/tmp/copia/Brida.app/BridaBarra.app")],
            [barra(1, 0), barra(2, 9, en: "/tmp/copia/Brida.app/BridaBarra.app")],
            [barra(1, 0, en: "/tmp/a/BridaBarra.app"), barra(2, 9, en: "/tmp/b/BridaBarra.app")],
        ]
        for todas in casos {
            let siguen = todas.filter { decidir($0, todas) != .salir }
            #expect(siguen.count == 1, "\(todas)")
            #expect(decidir(siguen[0], todas) == .seguir(cerrando: todas.map(\.pid).filter { $0 != siguen[0].pid }))
        }
    }

    @Test("Una copia que no está instalada nunca cierra a la instalada")
    func copiaSuelta() {
        let instalada = barra(1, 0), interior = "Contents/Library/LoginItems/BridaBarra.app"
        for ruta in ["/prueba/Applications/Brida.app.respaldo-20261223/\(interior)", "/prueba/otra/Brida.app/\(interior)"] {
            let copia = barra(2, 60, en: ruta)
            #expect(decidir(copia, [instalada, copia]) == .salir)
            #expect(decidir(instalada, [instalada, copia]) == .seguir(cerrando: [2]))
        }
    }

    @Test("Una que ya no existe no cuenta")
    func yaCerrada() {
        #expect(decidir(barra(2, 0), [barra(1, nil), barra(2, 0)]) == .seguir(cerrando: []))
    }

    @Test("La hora de arranque la da el kernel, también para lo que no lanza el Finder")
    func horaDelKernel() throws {
        let hijo = Process()
        hijo.executableURL = URL(fileURLWithPath: "/bin/sleep")
        hijo.arguments = ["30"]
        try hijo.run()
        defer { hijo.terminate() }
        let propio = try #require(DatosProceso.inicio(getpid())), suyo = try #require(DatosProceso.inicio(hijo.processIdentifier))
        #expect(propio < suyo && abs(suyo.timeIntervalSinceNow) < 30)
        #expect(DatosProceso.inicio(pid_t.max) == nil)
    }
}
