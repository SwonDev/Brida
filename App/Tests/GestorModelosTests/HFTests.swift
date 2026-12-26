//
//  HFTests.swift — decodificación, peticiones y presentación de `explorar`
//  (sin red)
//

import Foundation
import GestorModelosCore
import Testing

@Suite("HF nativo en la capa de datos", .estadoDePruebaPropio)
struct HFTests {
    @Test("La búsqueda real trae autor, librería, creado, rol y modalidad; parámetros ausentes")
    func buscar() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_qwen")
        #expect(respuesta.estado == .ok)
        #expect(respuesta.items.count == 8)
        let item = try #require(respuesta.items.first)
        #expect(item.autorHF == "harness-hub")
        #expect(item.libreriaHF == "peft")
        #expect(item.creadoHF == "2026-11-16T06:52:31.000Z")
        #expect(item.parametrosHF == nil)
        #expect(item.rolHF == "modelo")
        #expect(item.modalidad == "multimodal")
        #expect(item.modalidadFuente == "pipeline_tag:image-text-to-text")
        #expect(item.descargas == 3529)
        #expect(item.likes == 1066)
        #expect(item.arbolPublicado.isEmpty)
        #expect(item.derivadosPublicados.isEmpty)
        #expect(item.instalacionLocal == nil)
    }

    @Test("La ficha real trae parámetros, árbol, derivados y bloque local")
    func ficha() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_qwen")
        let item = try #require(respuesta.items.first)
        #expect(item.parametrosHF == 630_167_424)
        #expect(item.arbolCompletoHF == true)
        #expect(item.arbolPublicado.count == 8)
        #expect(item.arbolPublicado.allSatisfy { $0.tipo == "file" })
        #expect(item.derivadosPublicados.count == 2)
        #expect(item.derivadosPublicados.allSatisfy { $0.relacion == "quantized" })
        let local = try #require(item.instalacionLocal)
        #expect(local.rol == "principal")
        #expect(local.utilizable == true)
        #expect(local.archivos.count == 1)
        #expect(local.archivos.first?.rol == "principal")
    }

    @Test("La ficha con draft distingue el archivo utilizable del borrador")
    func fichaConDraft() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_inkling")
        let item = try #require(respuesta.items.first)
        let local = try #require(item.instalacionLocal)
        #expect(local.archivos.count == 2)
        #expect(local.archivos.contains { $0.rol == "draft" && $0.modalidad == "texto" })
        #expect(item.arbolPublicado.contains { $0.tipo == "directory" })
    }

    @Test("`explorar` anterior y Civitai no traen las claves de `explorar`: todo nil o vacío")
    func aditivo() throws {
        let anterior = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        let item = try #require(anterior.items.first)
        #expect(item.autorHF == nil && item.libreriaHF == nil && item.parametrosHF == nil)
        #expect(item.arbolPublicado.isEmpty && item.derivadosPublicados.isEmpty)

        let cv = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        let modelo = try #require(cv.items.first)
        #expect(modelo.autorHF == nil && modelo.rolHF == nil && modelo.instalacionLocal == nil)
    }

    @Test("Valores hostiles en `explorar` no invalidan la página")
    func hostil() throws {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("La fixture no trae items")
            return
        }
        items[0]["parametros"] = "no es un número"
        items[0]["arbol"] = [["ruta": 7, "tipo": ["x"]], "no es objeto"]
        items[0]["derivados"] = ["no es objeto"]
        items[0]["local"] = "no es objeto"
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        let item = try #require(respuesta.items.first)
        #expect(item.parametrosHF == nil)
        #expect(item.instalacionLocal == nil)
        #expect(item.derivadosPublicados.isEmpty)
    }
}

@Suite("Petición de búsqueda generada", .estadoDePruebaPropio)
struct SolicitudesTests {
    private func filtros(_ solicitud: SolicitudExplorar) throws -> [String: Any] {
        let datos = try JSONEncoder().encode(solicitud)
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        return try #require(objeto["filtros_hf"] as? [String: Any])
    }

    @Test("HF envía librería, apps seguras, orden, parámetros y adultos por defecto")
    func buscarHF() throws {
        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "qwen", cursor: nil,
            filtros: FiltrosExplorador(tamano: .hasta8, libreria: "gguf",
                                       apps: ["llama.cpp", "ollama", "lm-studio", "app mala"], ordenHF: .downloads)
        )
        let hf = try filtros(solicitud)
        #expect(hf["libreria"] as? String == "gguf")
        #expect(hf["apps"] as? [String] == ["llama.cpp", "lm-studio", "ollama"])
        #expect(hf["sort"] as? String == "downloads")
        #expect(hf["direction"] as? Int == -1)
        #expect(hf["num_parameters"] as? String == "min:0,max:4294967296")
        #expect(hf["contenido_adultos"] as? Bool == true)
        #expect(hf["bytes_minimos"] == nil && hf["bytes_maximos"] == nil)
        let objeto = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(solicitud)) as? [String: Any])
        let cv = try #require(objeto["filtros_civitai"] as? [String: Any])
        // Solo los valores no opcionales del DTO: array vacío. `nsfw` ya no se envía.
        #expect(Set(cv.keys).isSubset(of: ["allow_commercial_use"]))
    }

    @Test("Civitai no recibe filtros HF y las etiquetas inválidas se descartan")
    func buscarCivitai() throws {
        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: .civitai, consulta: "anime", cursor: nil,
            filtros: FiltrosExplorador(libreria: "gguf", apps: ["ollama"], ordenHF: .trendingScore)
        )
        let hf = try filtros(solicitud)
        #expect(hf.isEmpty)
        let inválida = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "qwen", cursor: nil,
            filtros: FiltrosExplorador(libreria: "../secreto", apps: ["../secreto"], ordenHF: nil)
        )
        let filtrosHF = try filtros(inválida)
        #expect(filtrosHF["libreria"] == nil)
        #expect(filtrosHF["apps"] == nil)
        #expect(filtrosHF["sort"] as? String == "trendingScore")
    }

    @Test("Más de 32 GB traduce a min de parámetros y respeta la preferencia de adultos")
    func parametrosGrandes() throws {
        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: .hf, consulta: "x", cursor: nil,
            filtros: FiltrosExplorador(tamano: .mas32, contenidoAdultosHF: false)
        )
        let hf = try filtros(solicitud)
        #expect(hf["num_parameters"] as? String == "min:17179869184,max:")
        #expect(hf["contenido_adultos"] as? Bool == false)
    }
}

@Suite("Modelo de presentación puro", .estadoDePruebaPropio)
struct PresentacionTests {
    @Test("La tarjeta sigue el orden acordado y formatea parámetros como 630M")
    func tarjeta() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_qwen")
        let item = try #require(respuesta.items.first)
        let p = PresentacionHF(item: item)
        #expect(p.autorRepo == "Qwen · Qwen/Qwen2.5-0.5B-Instruct-GGUF")
        #expect(p.parametros == "630M")
        #expect(p.modalidad == "texto")
        #expect(p.campos.map(\.titulo) == [
            "Autor y nombre", "Tarea", "Parámetros", "Actualizado", "Descargas", "Me gusta", "Modalidad"
        ])
        #expect(PresentacionHF.parametrosTexto(7_000_000_000) == "7B")
        #expect(PresentacionHF.parametrosTexto(1_500_000_000) == "1,5B")
        #expect(PresentacionHF.parametrosTexto(nil) == nil)
        #expect(PresentacionHF.parametrosTexto(-1) == nil)
    }

    @Test("El árbol se agrupa por carpeta y los derivados por relación")
    func agrupaciones() throws {
        let qwen = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_qwen")
        let item = try #require(qwen.items.first)
        #expect(item.arbolAgrupadoHF.count == 1)
        #expect(item.arbolAgrupadoHF.first?.titulo == "Raíz")
        #expect(item.arbolAgrupadoHF.first?.entradas.count == 8)
        #expect(item.derivadosAgrupadosHF.count == 1)
        #expect(item.derivadosAgrupadosHF.first?.titulo == "quantized")
        #expect(item.derivadosAgrupadosHF.first?.repos.count == 2)

        // El árbol real trae entradas en la raíz; se añade una ruta anidada
        // para comprobar la agrupación por carpeta.
        var objeto = try Fixture.objeto("hf_ficha_inkling")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty,
              var arbol = items[0]["arbol"] as? [[String: Any]], !arbol.isEmpty else {
            Issue.record("La fixture no trae árbol")
            return
        }
        arbol[0]["ruta"] = "tiktoken/tokenizer.json"
        items[0]["arbol"] = arbol
        objeto["items"] = items
        let inkling = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        let otro = try #require(inkling.items.first)
        #expect(otro.arbolAgrupadoHF.map(\.titulo).sorted() == ["Raíz", "tiktoken"])
        #expect(otro.arbolAgrupadoHF.first(where: { $0.titulo == "tiktoken" })?.entradas.first?.nombre == "tokenizer.json")
    }
}
