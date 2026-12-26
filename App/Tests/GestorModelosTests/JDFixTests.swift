import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("JD-fix · entradas externas y herramienta estado", .serialized, .estadoDePruebaPropio)
@MainActor
struct JDFixTests {
    @Test("Abrir enlaces solo prepara el asistente; el clic dispara Civitai")
    func enlacesExternosEsperanAccionExplicita() async throws {
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            throw DobleAlmacenError.sinRespuesta(orden)
        })
        let almacen = AlmacenApp(
            cliente: cliente,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { Date(timeIntervalSince1970: 0) },
            firmador: FirmadorFalsoBrida()
        )
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        almacen.asistente.planAutopiloto = try Fixture.decodificar(PlanAutopiloto.self, "plan_listo_real")
        almacen.asistente.confirmacionPlan = true
        let entradas = [
            "https://huggingface.co/org/modelo",
            "https://civitai.com/models/12345",
            URL(fileURLWithPath: "/tmp/modelo.gguf").absoluteString,
        ]

        for entrada in entradas {
            #expect(EntradaModelosEnrutador.enrutar(entrada, almacen: almacen, estado: estado))
            #expect(almacen.asistente.entrada == entrada)
            #expect(almacen.asistente.entradaExternaPendiente)
            #expect(almacen.asistente.planAutopiloto == nil)
            #expect(!almacen.asistente.confirmacionPlan)
            #expect(registro.snapshot().ordenes.isEmpty)
        }

        let civitai = "https://civitai.com/models/12345"
        #expect(EntradaModelosEnrutador.enrutar(civitai, almacen: almacen, estado: estado))
        #expect(EntradaModelosEnrutador.consumirEntradaPendiente(almacen: almacen, estado: estado))
        #expect(!almacen.asistente.entradaExternaPendiente)

        await esperarConPlazo(cada: .milliseconds(1)) { !registro.snapshot().ordenes.isEmpty }
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes.count == 1)
        guard case let .planificar(entrada) = ordenes.first else {
            Issue.record("El clic no generó el plan Civitai esperado")
            return
        }
        #expect(entrada.contains("\"modelo\":\"12345\""))
    }

    @Test("La herramienta estado consulta y conserva el resumen `autopiloto`, no los logs")
    func herramientaEstadoUsaResumen() async throws {
        let esperado = try Fixture.decodificar(RespuestaEstadoAutopiloto.self, "estado_real")
        let datosAsistencia = Data(#"{"version_contrato":1,"estado":"ok","tarea":"diagnosticar","resumen":"estado","evidencias":[],"propuesta":{"referencia":null,"ids_archivos":[],"motivo":"prueba","incertidumbres":[]},"requiere_confirmacion":true,"error":null,"modelo_id":"modelo-prueba","solicitud_herramienta":{"herramienta":"estado","argumentos":{"objetivo":{"tipo":"motor","id":"acestep"}}}}"#.utf8)
        let registro = Registro()
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .asistir:
                return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datosAsistencia)
            case .autopilotoEstado:
                return try respuestaFixture(orden, "estado_real").get()
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenApp(
            cliente: cliente,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { Date(timeIntervalSince1970: 0) },
            firmador: FirmadorFalsoBrida()
        )
        let estadoApp = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        almacen.inventario.valor = estadoApp.modelos.map { FilaModelo(modelo: $0, medicion: nil) }
        almacen.asistente.modeloConversacion = try #require(almacen.modelosConversacion.first)
        almacen.asistente.entrada = "resumen de estado"
        almacen.asistente.planAutopiloto = try Fixture.decodificar(PlanAutopiloto.self, "plan_listo_real")
        almacen.asistente.confirmacionPlan = true

        await almacen.consultarAsistenteAutopiloto()

        #expect(almacen.asistente.estadoAutopiloto == esperado)
        #expect(almacen.asistente.planAutopiloto == nil)
        #expect(!almacen.asistente.confirmacionPlan)
        #expect(registro.snapshot().ordenes == [.asistir, .autopilotoEstado])
        #expect(!registro.snapshot().ordenes.contains(.autopilotoLeerLogs))
    }
}
