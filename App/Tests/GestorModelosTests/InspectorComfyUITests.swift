//
//  InspectorComfyUITests.swift — pruebas del inspector estático de workflows ComfyUI
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Inspector estático de workflows ComfyUI", .estadoDePruebaPropio)
struct InspectorComfyUITests {
    private static func fixture(_ nombre: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: nombre, withExtension: "json")
                ?? Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "Fixtures"),
            "Falta el fixture \(nombre).json"
        )
        return try Data(contentsOf: url)
    }

    private static let inventarioMuestra: [EntradaInventarioComfyUI] = [
        EntradaInventarioComfyUI(
            id: "stabilityai/sd_xl_base_1.0",
            nombre: "SDXL Base 1.0",
            nombreArchivo: "sd_xl_base_1.0.safetensors"
        ),
    ]

    @Test("Workflow SDXL simple en formato UI: reconoce versión, grafo, modelos y parámetros")
    func workflowSDXLSimpleUI() throws {
        let datos = try Self.fixture("comfyui_sdxl_simple")
        let resultado = InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "comfyui_sdxl_simple.json",
            inventario: Self.inventarioMuestra
        )

        let informe = try resultado.get()
        #expect(informe.formato == .ui)
        #expect(informe.versionDeclarada == "0.4")
        #expect(informe.estadoEsquema == .reconocido)
        #expect(informe.estadoEsquema.etiqueta != "Compatible")
        #expect(informe.nodos.count == 8)
        #expect(informe.conexiones.count == 11)
        #expect(informe.nodosDesconocidos.isEmpty)

        // Modelos: SDXL base presente, LoRA detailer ausente.
        #expect(informe.modelos.count == 2)
        let sdxl = try #require(informe.modelos.first { $0.nombre == "sd_xl_base_1.0.safetensors" })
        #expect(sdxl.estado == .presente(coincidencia: "SDXL Base 1.0"))
        let lora = try #require(informe.modelos.first { $0.nombre == "sdxl_detailer_v2.safetensors" })
        #expect(lora.estado == .ausente)

        // Recursos ausentes incluye la LoRA faltante.
        #expect(informe.recursosAusentes.contains {
            $0.tipo == .modeloAusente && $0.nombre == "sdxl_detailer_v2.safetensors"
        })

        // Parámetros reconocidos clave del KSampler y EmptyLatentImage.
        #expect(informe.parametrosReconocidos.contains { $0.nombre == "steps" && $0.valor == "28" })
        #expect(informe.parametrosReconocidos.contains { $0.nombre == "sampler_name" && $0.valor == "dpmpp_2m" })
        #expect(informe.parametrosReconocidos.contains { $0.nombre == "width" && $0.valor == "1024" })
    }

    @Test("Nodos personalizados desconocidos: se marcan parciales y redactan rutas y secretos")
    func nodosPersonalizadosYRedaccion() throws {
        let datos = try Self.fixture("comfyui_nodos_desconocidos")
        let informe = try InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "comfyui_nodos_desconocidos.json",
            inventario: Self.inventarioMuestra
        ).get()

        #expect(informe.estadoEsquema == .parcial)
        #expect(informe.nodosDesconocidos == ["ComfyUI_MagicDetailer", "MyCustomSuperSampler"])
        #expect(informe.cadenasRedactadas >= 4)

        // Ningún parámetro ni modelo ni recurso debe filtrar secretos o rutas locales.
        let jsonExportado = try InspectorComfyUI.exportarJSON(informe)
        let textoExportado = String(decoding: jsonExportado, as: UTF8.self)
        #expect(!textoExportado.contains("/Users/usuario-prueba"))
        #expect(!textoExportado.contains("hf_abcdefghijklmnopqrstuvwxyz123456"))
        #expect(!textoExportado.contains("sk-proj-SecretoSuperSensible1234567890"))
        #expect(!textoExportado.contains("C:\\Users\\usuario-prueba"))

        // El checkpoint con ruta solo expone su nombre de archivo saneado.
        #expect(informe.modelos.contains { $0.nombre == "flux1-dev.safetensors" && $0.estado == .ausente })
        // LoadImage aparece como recurso de entrada ausente con ruta redactada.
        #expect(informe.recursosAusentes.contains { $0.tipo == .archivoEntrada })
        #expect(informe.recursosAusentes.contains { $0.tipo == .nodoDesconocido && $0.nombre == "MyCustomSuperSampler" })
    }

    @Test("Workflow en formato API: extrae nodos, conexiones por referencia, modelos y parámetros")
    func workflowFormatoAPI() throws {
        let datos = try Self.fixture("comfyui_formato_api")
        let informe = try InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "comfyui_formato_api.json",
            inventario: Self.inventarioMuestra
        ).get()

        #expect(informe.formato == .api)
        #expect(informe.nodos.count == 7)
        #expect(informe.conexiones.count == 9)
        #expect(informe.nodosDesconocidos.isEmpty)
        #expect(informe.modelos.count == 1)
        #expect(informe.modelos.first?.estado == .presente(coincidencia: "SDXL Base 1.0"))

        // Parámetros reconocidos y no reconocidos separados, con api_key redactada.
        #expect(informe.parametrosReconocidos.contains { $0.nombre == "steps" && $0.valor == "24" })
        #expect(informe.parametrosNoReconocidos.contains { $0.nombre == "custom_flag" && $0.valor == "modo_experimental" })
        let claveApi = try #require(informe.parametrosNoReconocidos.first { $0.nombre == "api_key" })
        #expect(claveApi.valor == "[secreto redactado]")
        #expect(informe.cadenasRedactadas >= 1)
    }

    @Test("Workflow hostil por profundidad JSON: se rechaza antes de decodificar")
    func workflowHostilProfundidad() throws {
        let datos = try Self.fixture("comfyui_hostil_profundo")
        let resultado = InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "comfyui_hostil_profundo.json"
        )
        #expect(resultado == .failure(.jsonDemasiadoProfundo(maximo: LimitesInspectorComfyUI.estandar.maxProfundidad)))
    }

    @Test("Workflow hostil por tamaño y por exceso de nodos: respetan los topes")
    func workflowHostilTamanoYNodos() throws {
        let grande = Data(repeating: UInt8(ascii: " "), count: 1024)
        let limitesPequenos = LimitesInspectorComfyUI(maxBytes: 512, maxProfundidad: 32, maxNodos: 5, maxConexiones: 50, maxLongitudCadena: 200)
        let falloTamano = InspectorComfyUI.inspeccionar(
            datos: grande,
            nombreArchivo: "gigante.json",
            limites: limitesPequenos
        )
        #expect(falloTamano == .failure(.archivoDemasiadoGrande(bytes: 1024, maximo: 512)))

        // Más nodos de los permitidos (6 > 5).
        let nodosJSON = (1...6).map { #"{"id":\#($0),"type":"Note","widgets_values":["n\#($0)"]}"# }.joined(separator: ",")
        let datosMuchosNodos = Data(#"{"version":0.4,"nodes":[\#(nodosJSON)],"links":[]}"#.utf8)
        let falloNodos = InspectorComfyUI.inspeccionar(
            datos: datosMuchosNodos,
            nombreArchivo: "muchos_nodos.json",
            limites: limitesPequenos
        )
        #expect(falloNodos == .failure(.demasiadosNodos(cantidad: 6, maximo: 5)))
    }

    @Test("Buscar secretos en un texto enorme no para el inspector, y los encuentra donde los había", arguments: ["a", "-eyJabcdef", "x.eyJ-"])
    func textoEnorme(trozo: String) {
        let enorme = String(repeating: trozo, count: 256 * 1024 / trozo.count)
        let tardado = ContinuousClock().measure { #expect(!InspectorComfyUI.redactarCadena(enorme).redactada) }
        #expect(tardado < .seconds(5), "\(tardado)")
        for secreto in ["ver ftp://persona:clave@servidor/a", "(https://persona:clave@servidor)", "token eyJabcdef.abcdef.abcd",
                        "jwt-eyJabcdef.abcdef.abcd", "-https://a:b@h", ".https://a:b@h", "1https://a:b@h",
                        "eyJabcdefgh.\(String(repeating: "b", count: 60_000)).abcd", String(repeating: "x", count: 60) + "https://a:b@h"] {
            #expect(InspectorComfyUI.redactarCadena(secreto).redactada, "\(secreto)")
        }
        for secreto in ["eyJabcdef.abcdef.abcd", "https://a:b@h"] {
            #expect(InspectorComfyUI.redactarCadena("\(enorme) \(secreto)").redactada, "tras un texto enorme: \(secreto)")
        }
    }

    @Test("Versión o esquema desconocido: se marca siempre como parcial, nunca como compatible")
    func versionDesconocidaEsParcial() throws {
        let datos = try Self.fixture("comfyui_version_desconocida")
        let informe = try InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "comfyui_version_desconocida.json",
            inventario: Self.inventarioMuestra
        ).get()

        #expect(informe.formato == .ui)
        #expect(informe.versionDeclarada == "99.4")
        #expect(informe.estadoEsquema == .parcial)
        #expect(informe.estadoEsquema.etiqueta == "Parcial")
        #expect(!informe.estadoEsquema.etiqueta.localizedCaseInsensitiveContains("compatible"))
        #expect(informe.recursosAusentes.contains { $0.tipo == .esquemaNoReconocido })
    }

    @Test("Lectura de archivo en disco no reescribe el original ni crea ficheros laterales")
    func lecturaSoloLecturaNoModificaArchivo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brida-comfy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let archivo = dir.appendingPathComponent("workflow.json")
        let original = try Self.fixture("comfyui_sdxl_simple")
        try original.write(to: archivo)

        let resultado = InspectorComfyUI.inspeccionarArchivo(en: archivo, inventario: Self.inventarioMuestra)
        _ = try resultado.get()

        let despues = try Data(contentsOf: archivo)
        #expect(despues == original)
        let contenidoDir = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contenidoDir == ["workflow.json"])
    }


    private static func workflowConModelo(_ nombre: String) -> Data {
        let json = """
        {"version":0.4,"nodes":[{"id":1,"type":"CheckpointLoaderSimple","inputs":[],"outputs":[],"widgets_values":["\(nombre)"]}],"links":[]}
        """
        return Data(json.utf8)
    }

    private static func modeloUnico(_ datos: Data, inventario: [EntradaInventarioComfyUI]) throws -> ModeloNombradoComfyUI {
        let informe = try InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "workflow.json",
            inventario: inventario
        ).get()
        return try #require(informe.modelos.first)
    }

    @Test("Secretos en campos raros y anidados se redactan en cualquier nivel antes de exportar")
    func secretosEnCamposRarosSeRedactan() throws {
        let datos = try Self.fixture("comfyui_secretos_campos_raros")
        let informe = try InspectorComfyUI.inspeccionar(
            datos: datos,
            nombreArchivo: "/Users/usuario-prueba/Secretos/hf_abc1234567890xyz.json",
            inventario: Self.inventarioMuestra
        ).get()

        let secretos = [
            "hf_abc1234567890xyz", "sk-proj-ABCDEFGH1234567890XYZ",
            "token-sintetico-1", "sk-aaaaaaaaaaaaaaaa",
            "hf_zxcvbnmasdfghjkl123456", "sk-qwertyuiopasdfgh123456",
            "Bearer TokenSuperSecreto123456",
            "https://usuario:claveSecreta456@hooks.example.com/notify",
            "/mnt/modelos/secretos", "/root/oculto", "/data/enlaces",
            "C:/Users/usuario-prueba", "../secretos", "~/Privado",
        ]
        let texto = String(decoding: try InspectorComfyUI.exportarJSON(informe), as: UTF8.self)
        for secreto in secretos {
            #expect(!texto.contains(secreto), "Se filtró «\(secreto)» en el informe exportado")
        }

        #expect(informe.cadenasRedactadas >= 10)
        #expect(informe.nombreArchivo == "[secreto redactado]")
        #expect(informe.versionDeclarada == "[secreto redactado]")
        #expect(informe.nodos.allSatisfy { !$0.tipo.contains("sk-") })
        #expect(informe.conexiones.allSatisfy { !$0.tipoDato.contains("/data/") })
        #expect(informe.parametrosNoReconocidos.contains {
            $0.nombre.contains("extra") && $0.valor == "[secreto redactado]"
        })
        #expect(informe.parametrosNoReconocidos.contains {
            $0.nombre.contains("anidado") && $0.valor == "[secreto redactado]"
        })
        #expect(informe.motivosParcial.contains { $0.contains("[ruta redactada]") || $0.contains("[secreto redactado]") })
    }

    @Test("Redacción de patrones comunes: rutas, credenciales en URL, tokens y claves sensibles")
    func redaccionPatronesComunes() {
        let casos: [(String, String)] = [
            ("/mnt/modelos/flux.safetensors", "[ruta redactada]"),
            ("/data/llaves/clave.bin", "[ruta redactada]"),
            ("/root/oculto/workflow.json", "[ruta redactada]"),
            ("/Volumes/USB/privado.json", "[ruta redactada]"),
            ("~/Privado/workflow.json", "[ruta redactada]"),
            ("../secretos/clave.pem", "[ruta redactada]"),
            ("C:/Users/usuario-prueba/clave.txt", "[ruta redactada]"),
            ("C:\\Users\\usuario-prueba\\clave.txt", "[ruta redactada]"),
            ("\\\\servidor\\compartido\\clave.txt", "[ruta redactada]"),
            ("hf_abcdefghijkl123456", "[secreto redactado]"),
            ("sk-proj-abcdefgh1234567890", "[secreto redactado]"),
            ("Bearer abcdefgh123456", "[secreto redactado]"),
            ("https://usuario:clave@ejemplo.com/ruta", "[secreto redactado]"),
            ("-----BEGIN RSA PRIVATE KEY-----", "[secreto redactado]"),
        ]
        for (texto, esperado) in casos {
            let (salida, redactada) = InspectorComfyUI.redactarCadena(texto)
            #expect(redactada, "No se redactó «\(texto)»")
            #expect(salida == esperado, "Redacción inesperada de «\(texto)»: «\(salida)»")
        }
        let (valorClave, sensible) = InspectorComfyUI.redactarCadena("valor inocuo", clave: "api_key")
        #expect(sensible)
        #expect(valorClave == "[secreto redactado]")
    }

    @Test("Contraste de modelos: exacto, posible coincidencia y sin falsos positivos por sufijo o prefijo")
    func contrasteModelosSinFalsosPositivos() throws {
        let inventario = [EntradaInventarioComfyUI(
            id: "proveedor/foo", nombre: "Foo", nombreArchivo: "foo.safetensors"
        )]
        func estado(_ nombre: String) throws -> (descripcion: String, presente: Bool) {
            let modelo = try Self.modeloUnico(Self.workflowConModelo(nombre), inventario: inventario)
            return (String(describing: modelo.estado), modelo.estado.estaPresente)
        }

        let exacto = try estado("foo.safetensors")
        #expect(exacto.presente)
        #expect(exacto.descripcion.contains("presente"))

        let posible = try estado("foo.gguf")
        #expect(!posible.presente, "Una coincidencia por raíz no es «Presente»")
        #expect(posible.descripcion.contains("posible"))

        let sufijo = try estado("barfoo.safetensors")
        #expect(!sufijo.presente, "Falso positivo por sufijo")
        #expect(!sufijo.descripcion.contains("posible"))

        let prefijo = try estado("foobar.safetensors")
        #expect(!prefijo.presente, "Falso positivo por prefijo")
        #expect(!prefijo.descripcion.contains("posible"))

        let informePosible = try InspectorComfyUI.inspeccionar(
            datos: Self.workflowConModelo("foo.gguf"),
            nombreArchivo: "workflow.json",
            inventario: inventario
        ).get()
        #expect(informePosible.modelos.filter(\.estado.estaPresente).isEmpty)
    }

    // MARK: - Pulido

    @Test("JSON incompleto y vacío: el error explica el fallo en español, sin volcar Foundation")
    func jsonInvalidoHablaEnEspañol() throws {
        if case .failure(let fallo) = InspectorComfyUI.inspeccionar(
            datos: Data(#"{"nodes": ["#.utf8),
            nombreArchivo: "workflow_incompleto.json"
        ) {
            #expect(fallo.localizedDescription
                    == "Brida no puede leer este archivo como flujo de ComfyUI: los datos están incompletos o mal formados.")
        } else {
            Issue.record("Un JSON truncado debe rechazarse")
        }
        if case .failure(let fallo) = InspectorComfyUI.inspeccionar(
            datos: Data(),
            nombreArchivo: "workflow_vacio.json"
        ) {
            #expect(fallo.localizedDescription == "Brida no puede leer este archivo como flujo de ComfyUI: está vacío.")
        } else {
            Issue.record("Un archivo vacío debe rechazarse")
        }
    }

    @Test("Los motivos de lectura parcial usan plurales naturales, sin «(s)»")
    func motivosParcialConPluralesNaturales() throws {
        let informe = try InspectorComfyUI.inspeccionar(
            datos: Self.fixture("comfyui_nodos_desconocidos"),
            nombreArchivo: "comfyui_nodos_desconocidos.json",
            inventario: Self.inventarioMuestra
        ).get()
        #expect(informe.motivosParcial.contains("Contiene 2 tipos de nodo desconocidos."))
        #expect(informe.motivosParcial.allSatisfy { !$0.contains("(s)") })
    }
}

// portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
