//
//  UsoAllowlistTests.swift — verbos de peticiones con allowlist cerrada
//

import Foundation
@testable import GestorModelosCore
import Testing

@Suite("Allowlist de peticiones y aborto", .estadoDePruebaPropio)
struct UsoAllowlistTests {
    @Test("Lectura de peticiones y aborto: formas exactas del CLI real")
    func formasExactas() {
        let lectura = OrdenBackend(argv: ["peticiones"])
        #expect(lectura == .peticiones)
        #expect(lectura?.argumentos == ["peticiones"])
        #expect(lectura?.usaStdinJSON == false)
        #expect(lectura?.usaContratoComun == true)

        let aborto = OrdenBackend(argv: ["abortar-peticion", "omp", "9a9e0959551a"])
        #expect(aborto == .abortarPeticion(instancia: "omp", id: "9a9e0959551a"))
        #expect(aborto?.argumentos == ["abortar-peticion", "omp", "9a9e0959551a"])
        #expect(aborto?.usaStdinJSON == false)
    }

    @Test("No se admiten variantes HTTP ni identificadores inventados")
    func rechazos() {
        for argv in [
            ["peticiones", "--json"],
            ["peticiones", "http", "on"],
            ["abortar-peticion", "omp", "9a9e0959551a", "--json"],
            ["abortar-peticion", "omp", "NO-VÁLIDO"],
            ["abortar-peticion", "omp", "abc"],
            ["abortar-peticion", "$(id)", "9a9e0959551a"],
            ["abortar-peticion", "omp", "9a9e0959551a", "extra"],
        ] {
            #expect(OrdenBackend(argv: argv) == nil)
            #expect(OrdenBackend.esDenegada(argv) == false)
        }
    }

    @Test("La fixture real de peticiones decodifica sin inventar progreso")
    func fixtureReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaPeticiones.self, "peticiones_activa_exito")
        #expect(respuesta.error == .ninguno)
        let peticion = try #require(respuesta.peticiones.first)
        #expect(peticion.id == "9a9e0959551a")
        #expect(peticion.instancia == "omp")
        #expect(peticion.fase == .prefill)
        #expect(peticion.prefillPctEstimado != nil)
        #expect(peticion.ttftS == nil)
        let datos = try Fixture.datos("peticiones_activa_exito")
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(!texto.localizedCaseInsensitiveContains("prompt_text"))
        #expect(!texto.localizedCaseInsensitiveContains("respuesta"))
    }

    @Test("El sobre de error de aborto se convierte en error tipado")
    func errorDeAborto() async throws {
        let datos = try Fixture.datos([
            "version_contrato": 1,
            "error": ["codigo": "no-encontrada", "mensaje": "esa petición ya no está en curso"],
            "abortada": NSNull(),
        ])
        let cliente = BackendCliente(ejecutor: EjecutorDoble { _ in
            .success(RespuestaRunner(orden: .peticiones, codigoSalida: 0, datos: datos))
        })
        do {
            _ = try await cliente.abortarPeticion(
                instancia: "omp", id: "9a9e0959551a",
                confirmacion: ConfirmacionMutacion(objetivo: "omp", valores: ["9a9e0959551a"])
            )
            Issue.record("El error del backend debía lanzarse")
        } catch let error as ErrorBackend {
            #expect(error == .fallo(codigo: "no-encontrada", mensaje: "esa petición ya no está en curso"))
        }
    }

    @Test("Los avisos del vigilante conservan fecha y origen")
    func avisosDelVigilante() {
        let avisos = LectorArchivosLocalesSistema.parsearAvisos([
            "memoria:presion": ["texto": "Presión alta", "desde": 1_795_520_261.0],
            "cache:regresion": ["texto": "Caída de aciertos", "desde": 1_795_520_200.0],
            "roto": ["texto": 17],
        ] as [String: Any])
        #expect(avisos.count == 2)
        #expect(avisos.first?.id == "memoria:presion")
        #expect(avisos.first?.fuente == "vigilante.json")
        #expect(avisos.first?.desde == 1_795_520_261.0)
    }
}
