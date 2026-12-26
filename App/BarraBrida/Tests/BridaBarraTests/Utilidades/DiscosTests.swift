import Foundation
import Testing
@testable import BarraBrida

@Suite("Discos: espacio, carpetas y expulsar", .estadoDePruebaPropio)
@MainActor
struct DiscosTests {
    final class MacFalso: DiscosDelMac {
        var discos = [DiscoMac(ruta: "/", nombre: "Macintosh HD", total: 1000, libre: 250, expulsable: false, deRed: false)]
        var fallo: String?
        var expulsados: [String] = []
        private(set) var alCambiar: (() -> Void)?
        private(set) var lecturas = 0
        func leer() async -> [DiscoMac] { lecturas += 1; return discos }
        func expulsar(_ disco: DiscoMac) async -> String? {
            if fallo == nil { expulsados.append(disco.nombre); discos.removeAll { $0.id == disco.id } }
            return fallo
        }
        func vigilar(_ alCambiar: (() -> Void)?) { self.alCambiar = alCambiar }
    }

    private let casa = CasaDePrueba(), mac = MacFalso(), abiertos = AbiertosFalsos(), permisos = PermisosFalsos(), lugares: LugaresDePrueba

    init() { lugares = LugaresDePrueba(casa.lugares) }

    private func nueva(conTodo: Bool = false) -> UtilidadDiscos {
        permisos.estados[.discoEntero] = conTodo ? .concedido : .falta
        let lugares = lugares
        return UtilidadDiscos(casa: casa.casa, lugares: { lugares.leer() }, mac: mac, abiertos: abiertos, papelera: casa.papelera, permisos: permisos) { $0.aceptar() }
    }

    private func entrar(_ ruta: String, _ utilidad: UtilidadDiscos) async {
        utilidad.mirar(.pantalla)
        utilidad.entrar(ruta)
        await utilidad.terminar()
    }

    @Test("Encendida y sin mirarla no lee ni un disco; si no se sabe qué es de Brida, se mira y no se mueve")
    func quieta() async throws {
        casa.archivo("Documents/peli.mov", kb: 100)
        let utilidad = nueva()
        utilidad.arrancar()
        #expect(mac.lecturas == 0 && lugares.veces == 0 && utilidad.discos.isEmpty)
        lugares.perder()
        await entrar(casa.casa + "/Documents", utilidad)
        #expect(utilidad.sinProteger && utilidad.entradas.count == 1 && !utilidad.sePuedeMover(utilidad.entradas[0]))
    }

    @Test("Ordena por lo que ocupa y no entra en lo protegido sin permiso")
    func recorrer() async {
        casa.archivo("Proyectos/a", kb: 4000)
        casa.archivo("poco/a", kb: 100)
        casa.archivo("Documents/a", kb: 9000)
        casa.archivo("Library/Containers/x/a", kb: 5000)
        casa.archivo("Library/Caches/x/a", kb: 500)
        casa.archivo("vacia/a", kb: 0)
        let utilidad = nueva()
        await entrar(casa.casa, utilidad)
        #expect(utilidad.visibles.map { ($0.ruta as NSString).lastPathComponent } == ["Proyectos", "Library", "poco", "Documents"], "lo que no ocupa nada no sale")
        #expect(utilidad.dentro?.titulo == TextosDiscos.t("discos.puerta.casa"))
        #expect(!utilidad.completo && utilidad.entradas.first { $0.ruta == casa.casa + "/Documents" }?.medida == nil)
        #expect(utilidad.entradas.first { $0.ruta == casa.casa + "/Library" }?.medida?.completa == false, "lo de dentro que se salta también se dice")
        utilidad.entrar(casa.casa + "/Documents")
        await utilidad.terminar()
        #expect(utilidad.visibles.map(\.nombre) == ["a"] && utilidad.completo, "si se pide, se mira")
        utilidad.volver()
        await utilidad.terminar()
        #expect(utilidad.camino == [casa.casa])

        let entera = nueva(conTodo: true)
        await entrar(casa.casa, entera)
        #expect(entera.visibles.first?.ruta == casa.casa + "/Documents" && entera.completo)
    }

    @Test("A mano se mueve lo que la persona guarda, no las carpetas de siempre ni lo de las apps")
    func mover() async throws {
        casa.archivo("Documents/peli.mov", kb: 100)
        for ruta in ["Library/Caches/x/a", ".ssh/id", "Brida/AI/m", "Documents/Fotos.photoslibrary/a", "Applications/Una.app/a"] { casa.archivo(ruta, kb: 1) }
        let explorador = ExploradorDiscos(guardas: casa.guardas), ambito = [casa.casa]
        #expect(["Documents", "Library/Caches/x", ".ssh", ".ssh/id", "Documents/Fotos.photoslibrary", "Applications/Una.app"].allSatisfy {
            explorador.veto(casa.casa + "/" + $0, ambito: ambito) == .fuera
        })
        #expect(explorador.veto(casa.casa + "/Brida/AI", ambito: ambito) == .deBrida)
        let utilidad = nueva()
        await entrar(casa.casa + "/Documents", utilidad)
        let peli = try #require(utilidad.entradas.first { $0.nombre == "peli.mov" })
        #expect(utilidad.sePuedeMover(peli))
        utilidad.pedirMover(peli)
        await utilidad.terminar()
        #expect(casa.papelera.movidas == [peli.ruta] && !utilidad.entradas.contains(peli))
    }

    @Test("Expulsar dice lo que contesta macOS, y al irse el disco se sale de él")
    func expulsar() async {
        let usb = DiscoMac(ruta: "/Volumes/USB", nombre: "USB", total: 100, libre: 10, expulsable: true, deRed: false)
        mac.discos.append(usb)
        mac.fallo = "Lo está usando otro programa"
        let utilidad = nueva()
        utilidad.mirar(.pantalla)
        await utilidad.terminar()
        utilidad.expulsar(usb)
        await utilidad.terminar()
        #expect(utilidad.nota == mac.fallo && utilidad.discos.contains(usb) && utilidad.expulsando == nil)
        utilidad.entrar(usb.ruta)
        mac.discos.removeLast()
        mac.alCambiar?()
        await utilidad.terminar()
        #expect(utilidad.camino.isEmpty && utilidad.discos.count == 1)
        casa.archivo("Library/Caches/x/a")
        await entrar(casa.casa + "/Library", utilidad)
        mac.alCambiar?()
        await utilidad.terminar()
        #expect(utilidad.camino.count == 1, "conectar o quitar otro disco no saca de donde se está")
        utilidad.mirar(.nadie)
        #expect(mac.alCambiar == nil, "sin nadie mirando no escucha")
    }
}
