import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Paleta, memoria y refresco", .serialized, .estadoDePruebaPropio)
@MainActor
struct PaletaRecientesTests {
    @Test("Inicio y paleta comparten la misma guarda de liberación")
    func guardaCompartida() throws {
        #expect(EstadoLiberacionRAM.compartido === EstadoLiberacionRAM.compartido)
        let panel = try fuente("Sources/GestorModelos/PanelBusquedaVista.swift")
        let inicio = try fuente("Sources/GestorModelos/VistaInicio.swift")
        #expect(panel.contains("@State private var liberacionRAM = EstadoLiberacionRAM.compartido"))
        #expect(inicio.contains("@State private var liberacionRAM = EstadoLiberacionRAM.compartido"))
    }

    @Test("la guarda evita dos liberaciones simultáneas y conserva el resultado")
    func evitaSolapamiento() async {
        var llamadas = 0
        var continuaciones: [CheckedContinuation<RespuestaLiberacionRAM, Never>] = []
        let estado = EstadoLiberacionRAM(ejecutarAccion: {
            llamadas += 1
            return await withCheckedContinuation { continuacion in
                continuaciones.append(continuacion)
            }
        })

        let primera = Task { await estado.ejecutar() }
        await Task.yield()
        let segunda = Task { await estado.ejecutar() }
        await Task.yield()

        #expect(estado.enCurso)
        #expect(llamadas == 1)
        continuaciones.forEach { $0.resume(returning: RespuestaLiberacionRAM(correcto: true, mensaje: "Liberación terminada.")) }
        await primera.value
        await segunda.value
        #expect(estado.resultado == .correcto("Liberación terminada."))
        #expect(!estado.enCurso)
    }

    @Test("tras liberar RAM o aplicar un modelo se actualizan inventario y capacidad")
    func actualizaInventarioTrasAccion() async throws {
        let estadoInicial = try Fixture.datos("estado_app_exito")
        var objetoVacio = try Fixture.objeto("estado_app_exito")
        objetoVacio["modelos"] = [] as [Any]
        let estadoVacio = try Fixture.datos(objetoVacio)
        let registro = RegistroEstados()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            switch orden {
            case .estadoApp:
                let lectura = registro.siguienteEstado()
                let datos = lectura == 1 ? estadoInicial : estadoVacio
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
            case .capacidad, .capacidadConReserva:
                return respuestaFixture(orden, "muestra_capacidad")
            default:
                return nil
            }
        })
        let almacen = AlmacenApp(cliente: cliente, ahora: { ahoraFixtureGlobal })
        let token = UUID()
        almacen.abrirVistaCapacidad(token)
        await almacen.cargarInventario()
        #expect(almacen.inventario.valor?.isEmpty == false)

        await actualizarDatosTrasAccionPaleta(almacen)

        #expect(almacen.inventario.valor?.isEmpty == true)
        #expect(registro.estadosLeidos == 2)
        #expect(almacen.capacidad.valor != nil)
        almacen.cerrarVistaCapacidad(token)
    }

    @Test("las acciones rápidas mantienen la paleta abierta y sus confirmaciones")
    func confirmacionesVivenEnLaPaleta() throws {
        let panel = try fuente("Sources/GestorModelos/PanelBusquedaVista.swift")
        #expect(panel.contains("// Estas acciones muestran confirmación, progreso o resultado dentro"))
        #expect(panel.contains("await actualizarDatosTrasAccionPaleta(almacen)"))
        #expect(panel.contains(".dialogoBrida(\n            TextosZona02b.texto(\"zona02b.panelbusquedavistaswift.001\")"))
        #expect(panel.contains("get: { flujoAccionModelo?.solicitud }"))
    }

    private func fuente(_ ruta: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent(ruta), encoding: .utf8)
    }
}

private nonisolated final class RegistroEstados: @unchecked Sendable {
    private let bloqueo = NSLock()
    private var estados = 0

    var estadosLeidos: Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return estados
    }

    func siguienteEstado() -> Int {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        estados += 1
        return estados
    }
}
