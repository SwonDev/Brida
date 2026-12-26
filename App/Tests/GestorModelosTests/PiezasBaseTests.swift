import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

private actor EjecutorPiezasFalso: EjecutorBackend {
    private var piezas: [String]
    private let instalar: String?

    /// `piezas` se responde en orden; la última se repite.
    init(piezas: [String], instalar: String? = nil) {
        self.piezas = piezas
        self.instalar = instalar
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let salida: String
        if case .baseInstalar = orden {
            guard let instalar else { throw ErrorBackend.datosNoValidos("sin salida") }
            salida = instalar
        } else {
            salida = piezas.count > 1 ? piezas.removeFirst() : piezas[0]
        }
        // El backend sale con 1 cuando la instalación falla y aun así responde.
        return RespuestaRunner(orden: orden, codigoSalida: 1, datos: Data(salida.utf8))
    }
}

@Suite("Herramientas que faltan en este Mac", .estadoDePruebaPropio)
@MainActor
struct PiezasBaseTests {
    private nonisolated static func piezas(ffmpeg: Bool, apple: Bool) -> String {
        """
        {"version_contrato":1,"estado":"ok","error":null,"piezas":[\
        {"id":"ffmpeg","instalada":\(ffmpeg),"version":"9.1","bytes":57164381,"licencia":"GPL"},\
        {"id":"bun","instalada":false,"version":"1.4","bytes":22000000,"licencia":"MIT"},\
        {"id":"herramientas-apple","instalada":\(apple),"version":null,"bytes":null,"licencia":null}]}
        """
    }

    private nonisolated static func instalacion(_ resultado: String?, error: String = "null") -> String {
        let valor = resultado.map { "\"\($0)\"" } ?? "null"
        return #"{"version_contrato":1,"estado":"ok","pieza":"x","resultado":\#(valor),"error":\#(error)}"#
    }

    private func almacen(_ piezas: String..., instalar: String? = nil) -> AlmacenPiezasBase {
        AlmacenPiezasBase(cliente: BackendCliente(ejecutor: EjecutorPiezasFalso(piezas: piezas, instalar: instalar)))
    }

    @Test("Las órdenes sobreviven a la ida y vuelta de su argv")
    func argumentos() {
        for (orden, argv) in [(OrdenBackend.basePiezas, ["base", "piezas", "--json"]),
                              (.baseInstalar(pieza: "ffmpeg"), ["base", "instalar", "ffmpeg", "--json"]),
                              (.basePreparar(pieza: "omp"), ["base", "preparar", "omp", "--json"])] {
            #expect(orden.argumentos == argv)
            #expect(OrdenBackend(argv: argv) == orden)
        }
    }

    @Test("El modo seguro mira qué falta, pero no instala nada")
    func modoSeguro() {
        #expect(ModoSeguro.bloqueaOrden(.baseInstalar(pieza: "ffmpeg")))
        #expect(ModoSeguro.bloqueaOrden(.basePreparar(pieza: "omp")))
        #expect(!ModoSeguro.bloqueaOrden(.basePiezas))
    }

    @Test("Solo se ofrece lo que falta y sirve a la persona")
    func faltantes() async {
        let nada = almacen(Self.piezas(ffmpeg: true, apple: true))
        #expect(nada.faltantes.isEmpty)
        await nada.comprobar()
        #expect(nada.faltantes.isEmpty)

        let todo = almacen(Self.piezas(ffmpeg: false, apple: false))
        await todo.comprobar()
        #expect(todo.faltantes == [PiezaBase.ffmpeg, PiezaBase.herramientasApple])
        #expect(todo.bytes[PiezaBase.ffmpeg] == 57_164_381)
    }

    @Test("Instalar una herramienta la quita de lo que falta")
    func instala() async {
        let piezas = almacen(Self.piezas(ffmpeg: false, apple: true), instalar: Self.instalacion("instalada"))
        await piezas.comprobar()
        await piezas.instalar(PiezaBase.ffmpeg)
        #expect(piezas.fases[PiezaBase.ffmpeg] == .lista)
        #expect(piezas.faltantes.isEmpty)
    }

    @Test("Un fallo enseña el texto del backend y sigue ofreciéndose")
    func falla() async {
        let piezas = almacen(Self.piezas(ffmpeg: false, apple: true), instalar: Self.instalacion(
            nil, error: #"{"codigo":"pieza_red","mensaje":"Sin conexión"}"#))
        await piezas.comprobar()
        await piezas.instalar(PiezaBase.ffmpeg)
        #expect(piezas.fases[PiezaBase.ffmpeg] == .error("Sin conexión"))
        #expect(piezas.faltantes == [PiezaBase.ffmpeg])
    }

    @Test("Las herramientas de Apple no se dan por instaladas hasta comprobarlo")
    func apple() async {
        let piezas = almacen(Self.piezas(ffmpeg: true, apple: false), Self.piezas(ffmpeg: true, apple: false),
                             Self.piezas(ffmpeg: true, apple: true), instalar: Self.instalacion("instalador_abierto"))
        await piezas.comprobar()
        await piezas.instalar(PiezaBase.herramientasApple)
        #expect(piezas.fases[PiezaBase.herramientasApple] == .instaladorAbierto)
        await piezas.comprobar()
        #expect(piezas.fases[PiezaBase.herramientasApple] == .instaladorAbierto)
        await piezas.comprobar()
        #expect(piezas.fases[PiezaBase.herramientasApple] == .lista)
    }
}
