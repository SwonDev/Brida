//
//  TextosSinJergaInternaTests.swift — lo que lee la persona no habla de fases, empaquetar ni versiones futuras
//

import Foundation
import Testing

@Suite("Ningún texto cuenta cómo se hace Brida", .estadoDePruebaPropio)
struct TextosSinJergaInternaTests {
    private static let vetado = [
        "es": #"empaquet|(siguientes?|próximas?) (fases?|versi)|versi(ón|ones) futuras?|próximamente|preflight|todavía no se ejecuta"#,
        "en": #"repackag|was packaged|unpackaged|(next|upcoming) (phase|version)|future version|coming soon|preflight|not runnable yet"#,
        "zh-Hans": #"打包|预检|即将推出|未来版本|下一(阶段|版本)"#,
    ]

    @Test("Catálogos de la app y de la barra, y el manual")
    func textos() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var catalogos = 0
        for raiz in ["Sources", "BarraBrida/Sources"] {
            let archivos = FileManager.default.enumerator(at: app.appendingPathComponent(raiz), includingPropertiesForKeys: nil)
            while let archivo = archivos?.nextObject() as? URL {
                guard archivo.pathExtension == "xcstrings" else { continue }
                catalogos += 1
                let datos = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])
                for (clave, entrada) in try #require(datos["strings"] as? [String: [String: Any]]) {
                    for (idioma, contenido) in entrada["localizations"] as? [String: Any] ?? [:] {
                        guard let patron = Self.vetado[idioma] else { continue }
                        let texto = "\(contenido)"
                        #expect(Self.valores(contenido).allSatisfy { !Self.contiene(patron, en: $0) },
                                "\(archivo.lastPathComponent) · \(clave) · \(texto)")
                    }
                }
            }
        }
        #expect(catalogos >= 5)
        let manual = try String(contentsOf: app.deletingLastPathComponent().appendingPathComponent("docs/MANUAL.es.md"), encoding: .utf8)
        #expect(!Self.contiene(Self.vetado["es"] ?? "", en: manual))
    }

    /// Palabras de dentro que la persona no tiene que traducir. Quedan fuera las
    /// pantallas que se cambian en otra tarea y la frecuencia de muestreo de audio.
    private static let jerga: [String: String] = [
        "es": #"(?i)\bgateway\b|\bbackend\b|\bendpoint\b|\bpayload\b|\bstdin\b|\bTTFT\b|SHA-?256|\bVLM\b|\bembeddings?\b|\bmuestreo\b|\bagregados?\b|\bregresiones?\b|\bpreset\b|\bhash\b|\bno pude\b|\bno puedo\b|\bprobé\b|\bvolví\b|\bcambié\b|\bprimer token\b|\bsampler\b|\bprefill\b|\bmanifiesto\b|\bautopiloto\b|\bevidencia\b|\bblobs?\b|\bclones? APFS\b|\btopes?\b|\binstantáneas?\b|\bno informad[oa]s?\b|\blectura (tardó|falló|terminó|se canceló)|\b(sin|última) lectura\b"#,
        "en": #"(?i)\bgateway\b|\bbackend\b|\bendpoint\b|\bpayload\b|\bstdin\b|\bTTFT\b|SHA-?256|\bVLM\b|\bembeddings?\b|\bretention\b|\bsampling\b|\baggregate[sd]?\b|\bregression\b|\bhash\b|\bI can’t\b|\bI couldn’t\b|\bI tried\b|\bfirst token\b|\bsampler\b|\bprefill\b|\bmanifest\b|\bautopilot\b|\bevidence\b|\bblobs?\b|\bAPFS clones?\b|\b(no|last|latest) reading\b"#,
        "zh-Hans": #"网关|后端|端点|标准输入|首字|哈希|嵌入向量|嵌入模型|采样|聚合|回归|保留策略|我无法|我未能|我尝试|首个? ?token|预填充|产物|清单文件|自动驾驶|证据"#,
    ]

    private static let jergaAjena = [
        "asistente.", "chat.", "semantica.", "zona02a.asistentepresentacionasistentesw.",
        "almacenamiento.duplicados-detalle",
        // La receta que se copia de Civitai lleva los nombres que leen otros programas («Sampler: …», «Size: …»).
        "zona02a.fichacivitaivisorswift.047", "zona02a.fichacivitaivisorswift.048", "zona02a.fichacivitaivisorswift.052",
        "estudio.musica.muestreo", "core.catalogo-harnesses.eventos-texto-uno-por-linea-por",
    ]

    @Test("El resto de textos visibles no habla de cómo se hace Brida")
    func sinJergaEnCatalogos() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var catalogos = 0
        for raiz in ["Sources", "BarraBrida/Sources"] {
            let archivos = FileManager.default.enumerator(at: app.appendingPathComponent(raiz), includingPropertiesForKeys: nil)
            while let archivo = archivos?.nextObject() as? URL {
                guard archivo.pathExtension == "xcstrings" else { continue }
                catalogos += 1
                let datos = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any])
                for (clave, entrada) in try #require(datos["strings"] as? [String: [String: Any]]) {
                    if Self.jergaAjena.contains(where: { clave.hasPrefix($0) }) { continue }
                    let localizaciones = entrada["localizations"] as? [String: Any] ?? [:]
                    for (idioma, patron) in Self.jerga {
                        guard let contenido = localizaciones[idioma] else { continue }
                        for texto in Self.valores(contenido) {
                            #expect(!Self.contiene(patron, en: texto),
                                    "\(archivo.lastPathComponent) · \(clave) · \(idioma) · \(texto)")
                        }
                    }
                }
            }
        }
        #expect(catalogos >= 8)
    }

    private static func contiene(_ patron: String, en texto: String) -> Bool {
        texto.range(of: patron, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Los textos de una traducción, con sus variantes de plural.
    private static func valores(_ nodo: Any) -> [String] {
        guard let mapa = nodo as? [String: Any] else { return [] }
        return mapa.flatMap { clave, valor in
            clave == "value" ? [valor as? String].compactMap(\.self) : valores(valor)
        }
    }
}
