import Darwin
import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Servicios de búsqueda y clasificación en la barra", .estadoDePruebaPropio)
struct ServiciosBarraTests {
    private static let registro = #"""
    {"buscador": {"gestion": "servicio", "modelo": {"id": "busca-1", "nombre": "Busca 1"}, "servicio": {"url": "http://127.0.0.1:8737"}},
     "clasificador": {"gestion": "servicio", "modelo": {"id": "clasifica-1"}, "servicio": {"socket": "~/estado/clasifica.sock"}},
     "sin-direccion": {"gestion": "servicio", "modelo": {"id": "otro"}, "servicio": {"mcp": "otro"}},
     "motor": {"gestion": "local", "modelo": {"id": "no"}, "servicio": {"url": "http://127.0.0.1:9000"}}}
    """#

    private func fichas() throws -> [FichaServicioBarra] {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("servicios-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("motores.json")
        try Data(Self.registro.utf8).write(to: archivo)
        return FichaServicioBarra.leer(archivo, home: URL(fileURLWithPath: "/casa"))
    }

    @Test("Salen del registro los que dicen dónde atienden")
    func registro() throws {
        #expect(try fichas() == [
            FichaServicioBarra(id: "busca-1", nombre: "Busca 1", puerto: 8737, socket: nil),
            FichaServicioBarra(id: "clasifica-1", nombre: "clasifica-1", puerto: nil, socket: "/casa/estado/clasifica.sock"),
        ])
    }

    @Test("Cuenta los que están en marcha; el que no se deja medir queda sin dato")
    func enMarcha() throws {
        let fichas = try fichas()
        #expect(FichaServicioBarra.enMarcha(fichas, procesos: ProcesosFake()).isEmpty)
        let medidos = FichaServicioBarra.enMarcha(fichas, procesos: ProcesosFake(huellas: [40: 1.5], pids: [8737: 40]))
        #expect(medidos == [ServicioBarra(id: "busca-1", nombre: "Busca 1", ramGib: 1.5, pid: 40)])
        let ciegos = FichaServicioBarra.enMarcha(fichas, procesos: ProcesosFake(pids: [8737: 40]))
        #expect(ciegos.map(\.ramGib) == [nil])
        #expect(ServiciosBarraVista.memoria(ciegos[0]) == FormatoNumeros.textoCatalogo("formato.sinDato"))
    }

    @Test("Un servicio con puerto y socket sigue en marcha si solo escucha el socket")
    func cuentaPorSocketSiElPuertoNoEscucha() {
        let ficha = FichaServicioBarra(id: "ambos", nombre: "Ambos", puerto: 65_530, socket: "/tmp/ambos.sock")
        let procesos = ProcesosFake(huellas: [77: 2.5], sockets: ["/tmp/ambos.sock": 77])
        let enMarcha = FichaServicioBarra.enMarcha([ficha], procesos: procesos)
        #expect(enMarcha == [ServicioBarra(id: "ambos", nombre: "Ambos", ramGib: 2.5, pid: 77)])
    }

    @Test("Suman en la memoria de la barra; en reposo no cuentan como algo cargado")
    func suma() {
        func con(_ gib: Double?) -> InstantaneaBarra {
            var instantanea = InstantaneaBarra(
                capturado: Date(), modelos: [], sueltos: [SueltoBarra(pid: 7, ramGib: 4, orden: "llama-server", puertos: [])],
                wiredGib: 12, ramTotalGib: 64, descargas: [], avisos: [], historialAvisos: [], detectados: [],
                modelosImagen: [], cuentas: [], discoLibreGib: nil,
                discoTotalGib: nil, actualizandoMotores: false, vigilanteUltima: nil, autopiloto: .vacio, candidatosS120: nil)
            instantanea.servicios = [ServicioBarra(id: "b", nombre: "B", ramGib: gib)]
            return instantanea
        }
        #expect(con(1.5).ramEnModelos == 5.5)
        #expect(con(0).ramEnModelos == 4, "en reposo mide casi cero, y es un dato")
        #expect(con(nil).ramEnModelos == nil && con(nil).ramConocida == 4)
        #expect([0, 0.4, 0.5, nil].map { ServicioBarra(id: "b", nombre: "B", ramGib: $0).ocupaMemoria } == [false, false, true, true])
    }

    @Test("El dueño de un socket de archivo se encuentra sin conectarse a él")
    func socketDeArchivo() throws {
        let ruta = "/tmp/brida-\(getpid())-\(UInt16.random(in: 0...UInt16.max)).sock"
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor); unlink(ruta) }
        var direccion = sockaddr_un()
        direccion.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &direccion.sun_path) { $0.copyBytes(from: ruta.utf8) }
        let enlazado = withUnsafePointer(to: &direccion) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(enlazado == 0 && listen(descriptor, 1) == 0)
        let procesos = ProcesosSistemaBarra(entorno: [:])
        // Un programa que otra prueba esté lanzando justo ahora hereda el socket un instante: se le deja acabar.
        for _ in 0..<50 where procesos.duenoDelSocket(ruta) != getpid() { usleep(20_000) }
        #expect(procesos.duenoDelSocket(ruta) == getpid())
        #expect(procesos.duenoDelSocket(ruta + ".no") == nil)
        #expect(procesos.huellaConHijosGib(getpid()) != nil)
        #expect(procesos.huellaConHijosGib(-1) == nil)
    }
}
