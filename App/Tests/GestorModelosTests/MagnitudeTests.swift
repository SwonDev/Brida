import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("`magnitude` Magnitude — DTO y salidas reales", .estadoDePruebaPropio)
struct MagnitudeTests {
    private func fixture(_ nombre: String) throws -> Data {
        let entrada = try ConformidadContratos.entrada(nombre)
        return try Data(contentsOf: ConformidadContratos.url(entrada))
    }

    @Test("El catálogo conserva cuantizaciones y estados de aceleración publicados")
    func catalogoMagnitude() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaCatalogoMagnitude.self,
            from: fixture("catalogo-recomendados")
        )

        #expect(respuesta.estado == "ok")
        #expect(respuesta.modelos.count == 2)
        #expect(respuesta.modelos[0].id == "qwen3.8-flash-next")
        #expect(respuesta.modelos[0].cuantizaciones.first?.formato == "Q2_0")
        #expect(respuesta.modelos[0].aceleradores.first?.estado == "declarado")
        #expect(respuesta.modelos[0].aceleradores.first?.medido == false)
    }

    @Test("El descubrimiento GGUF se declara de solo lectura y conserva la ruta")
    func ggufLocales() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaGGUFLocales.self,
            from: fixture("gguf-locales")
        )

        #expect(respuesta.soloLectura)
        #expect(respuesta.truncado == false)
        #expect(respuesta.modelos.count == 1)
        #expect(respuesta.modelos[0].nombre == "modelo-prueba-Q4_K_M.gguf")
        #expect(respuesta.modelos[0].cuantizacion == "Q4_K_M")
        #expect(respuesta.modelos[0].ruta.hasSuffix("modelo-prueba-Q4_K_M.gguf"))
    }

    @Test("La recomendación decodifica cabecera GGUF, escalera `capacidad` y alternativa menor")
    func recomendacionConGGUF() throws {
        let respuesta = try JSONDecoder().decode(
            CacheRecomendaciones.self,
            from: fixture("magnitude-recomendaciones")
        )
        let candidato = try #require(respuesta.candidatos.first { $0.repo == "ccore/CCORE-Web-Coder-4B" })
        let cabecera = try #require(candidato.ggufCabecera)

        #expect(cabecera.estado == "verificada")
        #expect(cabecera.arquitectura == "qwen35")
        #expect(cabecera.contextoMaximo == 262_144)
        #expect(cabecera.formatoAproximado == "F16")
        #expect(cabecera.capas == nil)
        #expect(candidato.cuantizacionesEvaluadas?.first?.contexto == 262_144)
        #expect(candidato.cuantizacionesEvaluadas?.first?.cabe == true)
        #expect(candidato.alternativaMenor?.cuantizacion == "Q4_K_M")
        #expect(respuesta.objetivo?.profundidad == 32_768)
        #expect(respuesta.disco?.bytes == 2_147_483_648)
        #expect(respuesta.catalogoMagnitude?.count == 2)
    }

    @Test("Capacidad expone el margen adaptativo sin recalcular la presión")
    func margenDinamico() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaCapacidad.self,
            from: fixture("magnitude-capacidad")
        )

        #expect(respuesta.margenMemoria?.presion == "normal")
        #expect(respuesta.margenMemoria?.sistemaGib == 8)
        #expect(respuesta.margenMemoria?.techoSeguroGib == 96)
    }

    @Test("La UI solo afirma reanudación verificada si hay rangos y tamaño de tramo")
    func reanudacionVerificada() {
        let rangos = ArchivoDescarga(
            nombre: "modelo.gguf", bytesTotal: 4_194_304, bytesHechos: 2_097_152,
            sha256Esperado: "abc", sha256Verificado: false, reanudable: true,
            trozoBytes: 1_048_576, transferencia: .rangos
        )
        let sinMetadatosDeTramo = ArchivoDescarga(
            nombre: "modelo.gguf", bytesTotal: 4_194_304, bytesHechos: 2_097_152,
            sha256Esperado: "abc", sha256Verificado: false, reanudable: true
        )

        #expect(PresentacionDescargas.reanudacionVerificada(rangos))
        #expect(!PresentacionDescargas.reanudacionVerificada(sinMetadatosDeTramo))
    }
}
