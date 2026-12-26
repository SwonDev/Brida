import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Capacidad `capacidad`", .serialized, .estadoDePruebaPropio)
@MainActor
struct CapacidadTests {
    @Test("decodifica techos, reservas, curva, KV y combinaciones reales")
    func contratoCapacidad() throws {
        let respuesta = try Fixture.decodificar(RespuestaCapacidad.self, "muestra_capacidad")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.memoria.totalGib == 128)
        #expect(respuesta.memoria.reservas.sistemaGib == 8)
        #expect(respuesta.memoria.reservas.generacion.valor(.video) == 78.6)
        #expect(respuesta.modelos.first?.kvEnUso?.tokens == 9_216)
        #expect(respuesta.modelos.first?.coste(contexto: 65_536) == 48.3)
        #expect(respuesta.combinaciones(para: .imagen).first?.modelos.count == 2)
        #expect(respuesta.combinaciones(para: nil).first?.totalGib == 33)
    }

    @Test("las órdenes `capacidad` son cerradas y el modo de reserva envía solo JSON por stdin")
    func allowlistCapacidad() throws {
        let lectura = try #require(OrdenBackend(argv: ["capacidad", "--json"]))
        #expect(lectura == .capacidad)
        #expect(lectura.argumentos == ["capacidad", "--json"])
        #expect(!lectura.usaStdinJSON)

        let conReserva = try #require(OrdenBackend(argv: ["capacidad", "--json-stdin"]))
        #expect(conReserva == .capacidadConReserva)
        #expect(conReserva.usaStdinJSON)
        #expect(conReserva.limiteStdin == 16 * 1024)

        let calibrar = try #require(OrdenBackend(argv: ["memoria", "calibrar", "--json-stdin"]))
        #expect(calibrar == .memoriaCalibrar)
        #expect(calibrar.usaStdinJSON)
        #expect(OrdenBackend(argv: ["memoria", "calibrar", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["capacidad", "--json", "--refrescar"]) == nil)

        let entrada = try EntradaCapacidad(reserva: .audioVoz).datosJSON()
        let objeto = try #require(JSONSerialization.jsonObject(with: entrada) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["reserva"] as? String == "audio_voz")
    }

    @Test("la preparación no confirma ni firma; la ejecución conserva la huella y los contextos")
    func calibracionFirmada() async throws {
        let registro = RegistroLlamadasCapacidad()
        let cliente = BackendCliente(ejecutor: EjecutorCapacidadFalso(registro: registro))
        let preparada = try await cliente.prepararCalibracionMemoria(modelo: "sense-demo-9b")
        #expect(preparada.estado == "preparado")
        #expect(preparada.confirmacion?.confirmado == false)

        let firma = DatosFirmaBrida(fecha: "2026-11-25T17:00:00Z", nonce: "nonce-demo", valor: "firma-demo")
        let aceptada = try await cliente.confirmarCalibracionMemoria(preparada: preparada, firma: firma)
        #expect(aceptada.estado == "aceptado")
        #expect(aceptada.tipo == "calibrar_memoria")
        #expect(aceptada.jobId == "a1b2c3d4e5f6")

        let llamadas = await registro.leer()
        #expect(llamadas.map(\.orden) == [.memoriaCalibrar, .memoriaCalibrar])
        let primera = try #require(llamadas[0].stdin)
        let primeraJSON = try #require(JSONSerialization.jsonObject(with: primera) as? [String: Any])
        #expect(primeraJSON["modelo"] as? String == "sense-demo-9b")
        #expect(primeraJSON["contextos"] == nil)
        #expect(primeraJSON["confirmacion"] == nil)
        let segunda = try #require(llamadas[1].stdin)
        let segundaJSON = try #require(JSONSerialization.jsonObject(with: segunda) as? [String: Any])
        #expect(segundaJSON["contextos"] as? [Int] == [8_192, 32_768, 131_072])
        let confirmacion = try #require(segundaJSON["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "sha256:calibracion-demo")
        #expect((confirmacion["firma"] as? [String: Any])?["valor"] as? String == "firma-demo")
    }

    @Test("capacidad solo consulta al estar visible y por eventos explícitos")
    func cargaAcotadaALaVisibilidad() async {
        let registro = RegistroLlamadasCapacidad()
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorCapacidadFalso(registro: registro)),
                                 ahora: { ahoraFixtureGlobal })

        await almacen.cargarCapacidad()
        await almacen.cambioMemoriaPorEvento()
        #expect(await registro.leer().isEmpty)
        #expect(almacen.numeroLecturas == 0)

        let token = UUID()
        almacen.abrirVistaCapacidad(token)
        await almacen.cargarCapacidad()
        #expect(await registro.leer().map(\.orden) == [.capacidad])
        #expect(almacen.numeroLecturas == 1)
        almacen.cerrarVistaCapacidad(token)
        await almacen.cambioMemoriaPorEvento()
        await almacen.alVolverAFoco()
        #expect(await registro.leer().map(\.orden) == [.capacidad])
        #expect(almacen.numeroLecturas == 1)
    }
}

private struct LlamadaCapacidad: Sendable {
    let orden: OrdenBackend
    let stdin: Data?
}

private actor RegistroLlamadasCapacidad {
    private var llamadas: [LlamadaCapacidad] = []

    func agregar(_ llamada: LlamadaCapacidad) { llamadas.append(llamada) }
    func leer() -> [LlamadaCapacidad] { llamadas }
}

private struct EjecutorCapacidadFalso: EjecutorBackend, Sendable {
    let registro: RegistroLlamadasCapacidad

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await registro.agregar(LlamadaCapacidad(orden: orden, stdin: jsonStdin))
        let nombre: String
        switch orden {
        case .capacidad, .capacidadConReserva: nombre = "muestra_capacidad"
        case .memoriaCalibrar:
            let objeto = jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            nombre = objeto?["confirmacion"] == nil ? "calibrar_preparado" : "calibrar_aceptado"
        default: throw RunnerError.ordenDenegada
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: try Fixture.datos(nombre))
    }
}

