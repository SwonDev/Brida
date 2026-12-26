//
//  RegistroMotorTests.swift — registro `motor instalar` sin secretos ni fases
//  inventadas
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Registro estructurado de operaciones de motor", .estadoDePruebaPropio)
@MainActor
struct RegistroMotorTests {
    private func job(cambios: (inout [String: Any]) -> Void = { _ in }) throws -> RespuestaInstalacionDetalle {
        var objeto = try Fixture.objeto("motor_propuesta")
        objeto["job_id"] = "job-b9-registro"
        objeto["estado"] = "probando"
        objeto["rollback"] = ["disponible": true, "estado": "versión anterior conservada"]
        objeto["progreso"] = ["fases": ["descargando", "verificando", "probando"],
                              "pasos": ["hash verificado", "compilación limitada a dos trabajos"]]
        objeto["error"] = NSNull()
        cambios(&objeto)
        return try JSONDecoder().decode(RespuestaInstalacionDetalle.self, from: Fixture.datos(objeto))
    }

    @Test("La semilla de captura decodifica y no lanza ninguna orden")
    func semilla() throws {
        let job = try JSONDecoder().decode(
            RespuestaInstalacionDetalle.self,
            from: Data(SemillaCapturaBarra.registroMotor.utf8))
        #expect(job.jobId == "job-b9-p4b")
        #expect(job.estado == "probando")
    }

    @Test("El registro conserva identidad, fases y vuelta atrás del DTO")
    func registroFiel() throws {
        let resumen = ResumenOperacionMotor(job: try job())
        #expect(resumen.jobId == "job-b9-registro")
        #expect(resumen.motor == "sd-cpp")
        #expect(resumen.estado == "Probando")
        #expect(resumen.eventos.count == 5)
        #expect(resumen.eventos.first?.titulo == "Descargando")
        #expect(resumen.eventos.last?.titulo == "Paso 2")
        #expect(resumen.eventos.last(where: { $0.titulo == "Probando" })?.actual == true)
        #expect(resumen.rollback.contains("Disponible"))
        #expect(resumen.resultado == "En marcha; aún no se sabe cómo ha ido")
        #expect(resumen.causa == nil)
    }

    @Test("Sin horas publicadas no se inventa una cronología")
    func sinHoras() throws {
        let resumen = ResumenOperacionMotor(job: try job())
        #expect(resumen.cronologiaDisponible == false)
        #expect(resumen.eventos.allSatisfy { $0.hora == "Sin dato" })
    }

    @Test("El resultado depende del estado de `motor instalar`, nunca de que el proceso terminara")
    func resultadoSegunContrato() throws {
        let completado = ResumenOperacionMotor(job: try job { $0["estado"] = "completado" })
        #expect(completado.resultado == "Instalación completada según el registro")
        let fallido = ResumenOperacionMotor(job: try job { $0["estado"] = "fallido" })
        #expect(fallido.resultado.contains("versión anterior"))
        let cancelado = ResumenOperacionMotor(job: try job { $0["estado"] = "cancelado" })
        #expect(cancelado.resultado.contains("Cancelación"))
    }

    @Test("Reparar no se ofrece sin operación tipada en el contrato")
    func sinReparacion() throws {
        let resumen = ResumenOperacionMotor(job: try job())
        #expect(resumen.reparacionSoportada == false)
    }

    @Test("Rutas, tokens, variables y comandos se redactan antes de dibujarse")
    func redaccion() throws {
        let texto = "token=abc123 en /Users/usuario-prueba/AI/runtimes con TOKEN=secreto\n$ rm -rf /tmp/x\nlisto"
        let limpio = ResumenOperacionMotor.redactar(texto)
        #expect(!limpio.contains("abc123"))
        #expect(!limpio.contains("/Users/"))
        #expect(!limpio.contains("TOKEN=secreto"))
        #expect(!limpio.contains("rm -rf"))
        #expect(limpio.contains("listo"))

        let conPasoHostil = ResumenOperacionMotor(job: try job { objeto in
            objeto["progreso"] = ["fases": ["descargando"],
                                  "pasos": ["Bearer abc.def en /volumen-simulado/AI/runtimes"]]
        })
        #expect(conPasoHostil.eventos.allSatisfy { !$0.detalle.contains("/Volumes/") })
        #expect(conPasoHostil.eventos.contains { $0.detalle.contains("[redactado]") })
    }

    @Test("La causa del error se muestra redactada y sin convertirse en éxito")
    func causaError() throws {
        let resumen = ResumenOperacionMotor(job: try job { objeto in
            objeto["estado"] = "fallido"
            objeto["error"] = ["codigo": "compilacion",
                               "mensaje": "falló en /Users/usuario-prueba/AI/runtimes; token=xyz"]
        })
        #expect(resumen.causa != nil)
        #expect(resumen.causa?.contains("/Users/") == false)
        #expect(resumen.causa?.contains("xyz") == false)
        #expect(resumen.resultado.contains("Error"))
    }
}
