import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Fidelidad Civitai y Hugging Face", .estadoDePruebaPropio)
struct FidelidadTests {
    private func fixture(_ nombre: String) throws -> Data {
        let url = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "ContratosReales")
            ?? Bundle.module.url(forResource: nombre, withExtension: "json")
        guard let url else { throw FixtureError.faltaFixture(nombre) }
        return try Data(contentsOf: url)
    }

    @Test("La receta Civitai conserva scheduler, tamaño, clip skip y recursos con peso")
    func recetaCivitai() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaExplorar.self,
            from: fixture("civitai-ficha-4384")
        )
        let item = try #require(respuesta.items.first)
        let muestra = try #require(item.galeria?.first)
        let receta = try #require(muestra.meta)

        #expect(muestra.tieneMeta == true)
        #expect(PoliticaImagenes.url(muestra.grande) != nil)
        #expect(receta.sampler == "DPM++ SDE Karras")
        #expect(receta.scheduler == nil)
        #expect(receta.tamano?.descripcion == "512 × 768")
        #expect(receta.clipSkip?.texto == "2")
        #expect(receta.recursos.count == 2)
        #expect(receta.recursos.first?.nombre == "more_details")
        #expect(receta.recursos.first?.peso?.texto == "0.5")
    }

    @Test("Civitai conserva galerías/versiones, banderas y matriz de permisos completa")
    func versionPermisosYEnlaces() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaExplorar.self,
            from: fixture("civitai-ficha-4384")
        )
        let item = try #require(respuesta.items.first)
        let version = try #require(item.versionesCivitai.first)
        let matriz = try #require(item.permisosCivitai?.matriz)

        #expect(version.id == "128713")
        #expect(version.galeria.count == 12)
        #expect(item.muestras(versionId: version.id, adultos: true).first?.grande
                == version.galeria.first?.grande)
        #expect(version.availability == "Public")
        #expect(version.accesoAnticipado == false)
        #expect(item.actualizacionDisponible == false)
        #expect(matriz.venderImagenes == true)
        #expect(matriz.serviciosDePago == true)
        #expect(matriz.enCivitai == true)
        #expect(matriz.venderModelo == false)
        #expect(matriz.alguno == true)
        #expect(matriz.sinCredito == true)
        #expect(matriz.derivados == true)
        #expect(matriz.licenciaDistinta == true)

        let enlace = try #require(item.descripcionEnlaces?.first)
        #expect(EnlacesBrida.seguro(enlace.url, hosts: ["civitai.com"]) != nil)
        #expect(EnlacesBrida.seguro("http://civitai.com/model", hosts: ["civitai.com"]) == nil)
        #expect(EnlacesBrida.seguro("https://civitai.com.evil.io/model", hosts: ["civitai.com"]) == nil)
    }

    @Test("HF conserva commit por archivo, licencia y encaje por cuantización")
    func hfCompleto() throws {
        let respuesta = try JSONDecoder().decode(
            RespuestaExplorar.self,
            from: fixture("hf-ficha-qwen3-8b-gguf")
        )
        let item = try #require(respuesta.items.first)
        let commit = try #require(item.arbolPublicado.first?.ultimoCommit)
        let encaje = try #require(item.cabePorCuantizacion?.first)

        #expect(item.licenciaHf == "apache-2.0")
        #expect(commit.id == "d29e8dba5486670dbd34b2ebb30e5c2dab605ef1")
        #expect(commit.titulo == "Upload folder using huggingface_hub")
        #expect(encaje.cuantizacion == "UD-IQ1_S")
        #expect(encaje.bytes == 2_275_379_008)
        #expect(encaje.cabe == true)
        #expect(encaje.motivo?.contains("wired base") == true)
        #expect(PoliticaImagenes.url(item.autorAvatarHF)?.host == "cdn-avatars.huggingface.co")
    }

    @Test("`explorar` envía orden/periodo Civitai e idiomas HF validados y acotados")
    func filtrosR1() throws {
        let civitai = try JSONDecoder().decode(
            RespuestaExplorar.self,
            from: fixture("civitai-ficha-4384")
        ).items[0]
        let filtrosCivitai = FiltrosExplorador(ordenCivitai: .newest, periodoCivitai: .week)
        let solicitudCivitai = SolicitudesCatalogo.buscar(
            proveedor: .civitai, consulta: "DreamShaper", cursor: nil, filtros: filtrosCivitai
        )
        #expect(solicitudCivitai.filtrosCivitai.sort == "Newest")
        #expect(solicitudCivitai.filtrosCivitai.period == "Week")
        #expect(SolicitudesCatalogo.ficha(
            proveedor: .civitai, item: civitai, filtros: filtrosCivitai, versionId: "98765"
        ).referencia.versionId == "98765")

        let filtrosHF = FiltrosExplorador(idiomasHF: ["en", "es", "en", "bad_", "fr", "de", "it", "pt"])
        let solicitudHF = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "Qwen3", cursor: nil, filtros: filtrosHF
        )
        #expect(solicitudHF.filtrosHf.idiomas == ["en", "es", "fr", "de", "it"])
        #expect(SolicitudesCatalogo.idiomasValidos(["multilingual", "en"]) == ["multilingual"])
    }

    @Test("La ficha del plan decodifica el sidecar, incluidas palabras y SHA-256")
    func sidecarPlan() throws {
        let json = Data("""
        {"fuente":"civitai","modelo_id":"4384","version_id":"128713",
         "palabras_entrenadas":["dreamshaper"],"sha256":"\(String(repeating: "a", count: 64))"}
        """.utf8)
        let sidecar = try JSONDecoder().decode(SidecarPlan.self, from: json)
        #expect(sidecar.modeloId == "4384")
        #expect(sidecar.versionId == "128713")
        #expect(sidecar.palabrasEntrenadas == ["dreamshaper"])
        #expect(sidecar.sha256?.count == 64)
    }
}
