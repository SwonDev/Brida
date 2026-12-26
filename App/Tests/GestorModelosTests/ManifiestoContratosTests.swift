//
//  ManifiestoContratosTests.swift — contratos para manifiesto, notas y señales
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Capturas reales del backend", .estadoDePruebaPropio)
struct ManifiestoContratosTests {
    private func datos(_ nombre: String) throws -> Data {
        let url = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "ContratosReales")
            ?? Bundle.module.url(forResource: nombre, withExtension: "json")
        guard let url else { throw FixtureError.faltaFixture(nombre) }
        return try Data(contentsOf: url)
    }

    @Test("El manifiesto conserva archivo, hash, revisiones y motivos sin origen")
    func manifiestoReal() async throws {
        let bytes = try datos("muestra-inventario-manifiesto")
        let real = try JSONDecoder().decode(RespuestaInventarioManifiesto.self, from: bytes)
        #expect(real.versionContrato.valor == 1)
        #expect(real.error == .ninguno)
        #expect(real.red.usa == false)
        #expect(real.manifiesto.count == 28)
        #expect(real.sinOrigen?.count == 2)
        #expect(real.sinOrigen?.allSatisfy { !$0.motivo.isEmpty } == true)

        let civitai = try #require(real.manifiesto.first { $0.origen == "civitai" })
        #expect(civitai.revision == "2634279")
        #expect(civitai.hash == "727b0c83e618a9d1b905e7ec32367d7c3e7554bb6506d84ecd85f8d82b5c14dc")
        #expect(civitai.archivo == "RealESRGAN_x4plus_anime_6B.safetensors")

        let cliente = BackendCliente(ejecutor: EjecutorDoble(respuestas: { orden in
            guard orden == .inventarioManifiesto else { return nil }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: bytes))
        }))
        let leido = try await cliente.inventarioManifiesto()
        #expect(leido.manifiesto == real.manifiesto)
        #expect(leido.sinOrigen?.count == 2)
        #expect(OrdenBackend(argv: ["inventario-manifiesto", "--json"]) == .inventarioManifiesto)
        #expect(OrdenBackend(argv: ["inventario-manifiesto", "--json", "--refrescar"]) == nil)
    }

    @Test("El manifiesto permite varios archivos sin confundir identidad y conserva filas sin origen")
    func manifiestoImportado() throws {
        let bytes = try datos("muestra-inventario-manifiesto")
        let objeto = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let filas = try #require(objeto["manifiesto"] as? [[String: Any]])
        let civitai = try #require(filas.first { $0["origen"] as? String == "civitai" })
        let modelo = try #require(ExportadorBrida.modeloManifiesto(desde: civitai))
        let sinOrigenCrudo = try #require(objeto["sin_origen"] as? [[String: Any]])
        let sinOrigen = sinOrigenCrudo.compactMap(ExportadorBrida.modeloSinOrigen(desde:))
        #expect(sinOrigen.count == sinOrigenCrudo.count)

        let documento = DocumentoBrida(manifiesto: [modelo], sinOrigen: sinOrigen)
        let codificado = try #require(documento.codificada())
        guard case .success(let recuperado) = ExportadorBrida.importar(codificado) else {
            Issue.record("No se pudo reimportar el manifiesto de prueba")
            return
        }
        #expect(recuperado.manifiesto.first?.archivo == "RealESRGAN_x4plus_anime_6B.safetensors")
        #expect(recuperado.sinOrigen?.count == 2)
        #expect(recuperado.sinOrigen?.first?.motivo == "sin repo ni commit de Hugging Face conocidos")

        let conArchivoHF = ExportadorBrida.planesB2(desde: [
            ModeloManifiesto(origen: "hf", id: "org/modelo", revision: "sha", archivo: "pesos.gguf")
        ])
        #expect(conArchivoHF.count == 1)
        #expect(conArchivoHF[0].json.contains("pesos.gguf"))
    }

    @Test("La actualización real decodifica notas de Civitai y la ficha HF expone commits")
    func notasReales() throws {
        let actualizaciones = try JSONDecoder().decode(
            RespuestaActualizaciones.self, from: datos("muestra-actualizaciones"))
        let modelo = try #require(actualizaciones.modelos.first { $0.id == "civitai:112902:354657" })
        let disponible = try #require(modelo.disponible)
        #expect(disponible.notas?.fuente == "civitai")
        #expect(disponible.entradasDeVersion.count == 1)
        #expect(disponible.entradasDeVersion[0].cuerpo?.contains("Lightning") == true)

        let civitai = try JSONDecoder().decode(
            RespuestaExplorar.self, from: datos("civitai-ficha-4384"))
        #expect(civitai.items.first?.descripcion?.contains("photorealism") == true)
        let lineasCivitai = MarkdownSaneado.lineas(civitai.items.first?.descripcion)
        #expect(lineasCivitai.isEmpty == false)

        let hf = try JSONDecoder().decode(
            RespuestaExplorar.self, from: datos("hf-ficha-qwen3-8b-gguf"))
        let commit = try #require(hf.items.first?.arbolPublicado.first?.ultimoCommit)
        #expect(commit.id == "d29e8dba5486670dbd34b2ebb30e5c2dab605ef1")
        #expect(commit.titulo == "Upload folder using huggingface_hub")
    }

    @Test("El contrato de Civitai descarta el alias antiguo de descripción")
    func descartaAliasDescripcionAntiguo() throws {
        var respuesta = try #require(JSONSerialization.jsonObject(with: datos("civitai-ficha-4384"))
                                     as? [String: Any])
        var items = try #require(respuesta["items"] as? [[String: Any]])
        var item = try #require(items.first)
        let descripcion = try #require(item["descripcion"])
        item["descripcion"] = nil
        item["descripcionCivitai"] = descripcion
        items[0] = item
        respuesta["items"] = items
        let datosAntiguos = try JSONSerialization.data(withJSONObject: respuesta)
        let decodificada = try JSONDecoder().decode(RespuestaExplorar.self, from: datosAntiguos)
        #expect(decodificada.items.first?.descripcion == nil)
    }

    @Test("Las recomendaciones conservan 32K, evaluación propia y el motivo compuesto")
    func recomendacionesReales() throws {
        let cache = try JSONDecoder().decode(
            CacheRecomendaciones.self, from: datos("muestra-recomendaciones-senales"))
        let candidato = try #require(cache.candidatos.first)
        #expect(candidato.porQue?.contains("cabe a 32K") == true)
        #expect(candidato.a32K?.cabe == true)
        #expect(candidato.a32K?.memoriaGib == 6.7)
        #expect(candidato.a32K?.margenGib == 93.0)
        let evaluado = try #require(cache.candidatos.first { $0.evaluaciones != nil })
        #expect((evaluado.evaluaciones?.cantidadResultados ?? 0) > 0)
        #expect(evaluado.evaluaciones?.cantidadVerificada == 0)
        #expect(TextoBackendSaneado.linea(
            "<b>Notas</b> [detalle](https://example.invalid)", maximoCaracteres: 80
        ) == "Notas detalle")
    }

    @Test("Los commits HF desde la revisión instalada son aditivos")
    func commitsHuggingFace() throws {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "revision": "def456",
            "commits": [["id": "def456", "titulo": "Añade pesos", "fecha": "2026-11-25T10:00:00Z"]],
        ])
        let disponible = try JSONDecoder().decode(DisponibleActualizacion.self, from: bytes)
        #expect(disponible.entradasDeVersion.count == 1)
        #expect(disponible.entradasDeVersion[0].id == "def456")
    }

    @Test("Los motores muestran solo las notas de release que publica el backend")
    func notasReleaseMotor() throws {
        var catalogo = try Fixture.objeto("motores_catalogo")
        var motores = try #require(catalogo["motores"] as? [[String: Any]])
        var motor = try #require(motores.first)
        motor["notas_release"] = "Mejora la carga de modelos."
        motores[0] = motor
        catalogo["motores"] = motores
        let respuestaMotores = try JSONDecoder().decode(
            RespuestaMotores.self, from: Fixture.datos(catalogo))
        #expect(respuestaMotores.motores.first?.textoNotasRelease == "Mejora la carga de modelos.")

        var instalacion = try Fixture.objeto("motor_propuesta")
        instalacion["notas_release"] = "Corrige la detección del acelerador."
        instalacion["error"] = NSNull()
        let detalle = try JSONDecoder().decode(
            RespuestaInstalacionDetalle.self, from: Fixture.datos(instalacion))
        #expect(detalle.textoNotasRelease == "Corrige la detección del acelerador.")
    }
}
