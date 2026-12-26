//
//  ContratosTrabajosTests.swift — `plan ejecutar`, `motor instalar` y `trabajo`
//  y pruebas de rechazo del contrato común
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Planes, motor y trabajos", .estadoDePruebaPropio)
struct ContratoTrabajosTests {
    @Test("`plan ejecutar` conserva job_id de la cola y propagación desconocida")
    func ejecucion() throws {
        let respuesta = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        #expect(respuesta.jobId == "desc-91")
        #expect(respuesta.estado == .descargando)
        #expect(respuesta.propagacion.estado == .desconocido)
        #expect(respuesta.propagacion.iniciadaPorApp == false)
        #expect(respuesta.cancelable)
        #expect(respuesta.error == .ninguno)
    }

    @Test("`motor instalar` con fase preparado, hash y sin confirmación")
    func instalacion() throws {
        let respuesta = try Fixture.decodificar(RespuestaInstalacion.self, "instalacion_exito")
        #expect(respuesta.motor == "sd-cpp")
        #expect(respuesta.estado == .preparado)
        #expect(respuesta.sha256Esperado?.count == 64)
        #expect(respuesta.sha256Verificado == false)
        #expect(respuesta.rollback.disponible == false)
        #expect(respuesta.error == .ninguno)
    }

    @Test("`trabajo` progreso en bytes y propagación no_aplica")
    func trabajoVerificacion() throws {
        let respuesta = try Fixture.decodificar(RespuestaTrabajo.self, "trabajo_exito")
        #expect(respuesta.tipo == .verificarModelo)
        #expect(respuesta.estado == .completado)
        #expect(respuesta.progreso?.unidad == "bytes")
        #expect(respuesta.progreso?.hechos == respuesta.progreso?.total)
        #expect(respuesta.propagacion?.estado == .noAplica)
        #expect(respuesta.error == .ninguno)
    }

    @Test("`trabajo` probar_pendientes nunca afirma propagación completada sin señal")
    func trabajoPropagacion() throws {
        let respuesta = try Fixture.decodificar(RespuestaTrabajo.self, "trabajo_propagacion_desconocida")
        #expect(respuesta.tipo == .probarPendientes)
        #expect(respuesta.propagacion?.estado == .desconocido)
        #expect(respuesta.propagacion?.destinos.contains("harnesses locales") == true)
    }

    @Test("Envolvente de error real conserva estado y código")
    func errorEnvolvente() throws {
        var objeto = try Fixture.objeto("error_envolvente")
        objeto["version_contrato"] = 1
        let trabajo = try JSONDecoder().decode(EnvolventeError.self, from: Fixture.datos(objeto))
        #expect(trabajo.estado == "error")
        #expect(trabajo.error == .fallo(codigo: "orden", mensaje: "error interno de preparación"))
    }
}

@Suite("Contrato común — claves obligatorias y tolerancia declarada", .estadoDePruebaPropio)
struct ContratoComunTests {
    @Test("error ausente se rechaza: la clave debe estar, aunque valga null")
    func errorObligatorio() throws {
        var objeto = try Fixture.objeto("estado_app_exito")
        objeto.removeValue(forKey: "error")
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
        }
    }

    @Test("version_contrato distinto de 1 se rechaza")
    func versionRechazada() throws {
        var objeto = try Fixture.objeto("estado_app_exito")
        objeto["version_contrato"] = 2
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
        }
    }

    @Test("Clave declarada ausente se rechaza, aunque admita null")
    func clavesDeclaradasObligatorias() throws {
        // ram_gib, plan_id y cabe_ahora deben estar presentes, aunque valgan null.
        let casos: [(String, String, String)] = [
            ("estado_app_exito", "modelos", "ram_gib"),
            ("plan_exito", "plan_id", "plan_id"),
            ("hf_buscar_exito", "items", "cabe_ahora"),
        ]
        for (fixture, clave, nombre) in casos {
            var objeto = try Fixture.objeto(fixture)
            if clave == "modelos" || clave == "items" {
                guard var lista = objeto[clave] as? [[String: Any]], !lista.isEmpty else {
                    throw FixtureError.faltaFixture(fixture)
                }
                lista[0].removeValue(forKey: nombre)
                objeto[clave] = lista
            } else {
                objeto.removeValue(forKey: clave)
            }
            let datos = try Fixture.datos(objeto)
            switch fixture {
            case "estado_app_exito":
                // Una ficha mala no tira la lista: se rechaza ella y siguen las demás; si no queda ninguna, sí falla.
                let modelos = try #require(objeto[clave] as? [[String: Any]])
                #expect(throws: DecodingError.self) {
                    try JSONDecoder().decode(ModeloSnapshot.self, from: Fixture.datos(modelos[0]))
                }
                if modelos.count > 1 {
                    #expect(try JSONDecoder().decode(RespuestaEstadoApp.self, from: datos).modelos.count == modelos.count - 1)
                }
                objeto[clave] = [modelos[0]]
                #expect(throws: DecodingError.self) {
                    try JSONDecoder().decode(RespuestaEstadoApp.self, from: Fixture.datos(objeto))
                }
            case "plan_exito":
                #expect(throws: DecodingError.self) { try JSONDecoder().decode(RespuestaPlan.self, from: datos) }
            default:
                #expect(throws: DecodingError.self) { try JSONDecoder().decode(RespuestaExplorar.self, from: datos) }
            }
        }
    }

    @Test("gated=true se rechaza; solo false, auto, manual o null")
    func gatedBooleanoInvalido() throws {
        var objeto = try Fixture.objeto("hf_buscar_exito")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            throw FixtureError.faltaFixture("hf_buscar_exito.items")
        }
        items[0]["gated"] = true
        objeto["items"] = items
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        }
    }

    @Test("cabe_ahora desconocido permanece null, nunca false")
    func desconocidoNoEsNoCabe() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        #expect(respuesta.items.allSatisfy { $0.cabeAhora == nil })
        #expect(respuesta.items.allSatisfy { $0.compatibilidadFuente == nil })
    }
}
