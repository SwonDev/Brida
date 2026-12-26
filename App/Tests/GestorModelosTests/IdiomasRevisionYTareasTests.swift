import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Idiomas de Revisión y Tareas", .estadoDePruebaPropio)
nonisolated struct IdiomasRevisionYTareasTests {
    private var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Todas las claves de Revisión y Tareas están traducidas y conservan los marcadores")
    func catalogosCompletosYMismosMarcadores() throws {
        for (nombre, cadenas) in try catalogos() {
            #expect(cadenas.count >= 1, "\(nombre) no tiene claves")
            for (clave, muestra) in cadenas {
                let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]],
                                                   "\(nombre): \(clave) sin localizaciones")
                let es = try #require(localizaciones["es"]?["stringUnit"] as? [String: Any],
                                      "\(nombre): \(clave) sin es")
                let esValor = try #require(es["value"] as? String)
                #expect(es["state"] as? String == "translated", "\(nombre): \(clave) en es sin traducir")
                #expect(!esValor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "\(nombre): \(clave) en es vacía")
                let marcadoresES = marcadores(esValor)
                for codigo in ["en", "zh-Hans"] {
                    let unidad = try #require(localizaciones[codigo]?["stringUnit"] as? [String: Any],
                                              "\(nombre): \(clave) sin \(codigo)")
                    #expect(unidad["state"] as? String == "translated",
                            "\(nombre): \(clave) en \(codigo) sin traducir")
                    let valor = try #require(unidad["value"] as? String)
                    #expect(!valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            "\(nombre): \(clave) en \(codigo) vacía")
                    #expect(marcadores(valor) == marcadoresES,
                            "\(nombre): \(clave), los marcadores de \(codigo) no coinciden con es")
                }
            }
        }
    }

    @Test("Cada clave que usan Revisión y Tareas existe en su catálogo")
    func clavesUsadasExisten() throws {
        let cadenas = try catalogos()
        let fuentes = try fuentesSwift()
        let porNombre = Dictionary(uniqueKeysWithValues: cadenas.map { ($0.0, $0.1) })
        let usadas: [(String, String, Set<String>)] = [
            ("Revision", "TextosRevision", clavesLlamadas(fuentes, helper: "TextosRevision")),
            ("TareasTrabajar", "TextosTareas", clavesLlamadas(fuentes, helper: "TextosTareas")),
        ]
        for (catalogo, helper, claves) in usadas {
            #expect(!claves.isEmpty, "\(helper) sin llamadas con clave literal")
            let faltan = claves.filter { porNombre[catalogo]?[$0] == nil }.sorted()
            #expect(faltan.isEmpty, "\(helper) usa claves sin catálogo: \(faltan.joined(separator: ", "))")
        }
    }

    @Test("Toda clave de Revisión y Tareas se usa en el código")
    func clavesDelCatalogoTienenUso() throws {
        let cadenas = try catalogos()
        let fuentes = try fuentesSwift()
        for (nombre, catalogo) in cadenas {
            let helper = nombre == "Revision" ? "TextosRevision" : "TextosTareas"
            let suyas = fuentes.filter { $0.contains(helper) }.joined(separator: "\n")
            #expect(suyas.contains(helper), "no hay fuentes con \(helper)")
            let sinUso = catalogo.keys.filter { clave in
                if suyas.contains("\"\(clave)\"") { return false }
                // Los grupos se nombran con el rawValue de GruposTareas.Grupo.
                let esDinamica = helper == "TextosTareas" && Self.gruposDinamicos.contains(clave)
                    && suyas.contains("TextosTareas.t(\"grupo.\\(cual.rawValue)\")")
                return !esDinamica
            }.sorted()
            #expect(sinUso.isEmpty, "\(nombre): claves del catálogo sin uso: \(sinUso.joined(separator: ", "))")
        }
    }

    @Test("Las claves corregidas dicen lo que toca en es, en y zh-Hans")
    func clavesCorregidasEnLosIdiomas() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }

        idioma.seleccion = .espanol
        #expect(TextosRevision.t("corregir") == "Editar")
        #expect(TextosRevision.t("desde") == "Desde")
        #expect(TextosRevision.t("buscar.ayuda") == "Buscar en el código (⌘F)")

        idioma.seleccion = .ingles
        #expect(TextosRevision.t("corregir") == "Edit")
        #expect(TextosRevision.t("desde") == "From")
        #expect(TextosRevision.t("buscar.ayuda") == "Find in code (⌘F)")

        idioma.seleccion = .chinoSimplificado
        #expect(TextosRevision.t("corregir") == "编辑")
        #expect(TextosRevision.t("desde") == "起点")
        #expect(TextosRevision.t("buscar.ayuda") == "在代码中查找（⌘F）")
        #expect(TextosRevision.t("volver", "Revisión") == "返回 Revisión")
        #expect(TextosTareas.t("remate.choca.detalle", "a.swift")
                == "你的文件夹也在相同位置有改动：a.swift。任务可以合并两个版本后再给你查看。")
    }

    @Test("Los plurales corregidos conciertan en singular y plural")
    func pluralesConciertan() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }

        idioma.seleccion = .espanol
        #expect(TextosRevision.t("enorme.titulo", "1") == "1 línea cambiada")
        #expect(TextosRevision.t("enorme.titulo", "2") == "2 líneas cambiadas")
        #expect(TextosRevision.t("diff.resto-archivo", "1") == "Se ve la primera línea.")
        #expect(TextosRevision.t("diff.resto-archivo", "7") == "Se ven las primeras 7 líneas.")
        #expect(TextosRevision.t("diff.resto-linea", "1") == "Ver el carácter que falta")
        #expect(TextosRevision.t("diff.resto-linea", "4") == "Ver los 4 caracteres que faltan")
        #expect(TextosTareas.t("resumen.solo-marcha", "1") == "1 tarea sigue sola. No te necesita")
        #expect(TextosTareas.t("resumen.solo-marcha", "2") == "2 tareas siguen solas. No te necesitan")
        #expect(TextosTareas.t("llevar.avisos", "1")
                == "Hay 1 archivo que conviene mirar antes: puede ejecutarse solo o esconder algo.")
        #expect(TextosTareas.t("llevar.avisos", "3")
                == "Hay 3 archivos que conviene mirar antes: pueden ejecutarse solos o esconder algo.")

        idioma.seleccion = .ingles
        #expect(TextosRevision.t("enorme.titulo", "1") == "1 changed line")
        #expect(TextosRevision.t("enorme.titulo", "2") == "2 changed lines")
        #expect(TextosRevision.t("diff.resto-archivo", "1") == "Showing the first line.")
        #expect(TextosRevision.t("diff.resto-archivo", "7") == "Showing the first 7 lines.")
        #expect(TextosRevision.t("diff.resto-linea", "1") == "Show the remaining character")
        #expect(TextosRevision.t("diff.resto-linea", "4") == "Show the remaining 4 characters")
        #expect(TextosTareas.t("resumen.solo-marcha", "1") == "1 task is moving along. Nothing needs you")
        #expect(TextosTareas.t("resumen.solo-marcha", "2") == "2 tasks are moving along. Nothing needs you")
        #expect(TextosTareas.t("llevar.avisos", "1")
                == "1 file is worth checking first: it may run on its own or hide something.")
        #expect(TextosTareas.t("llevar.avisos", "3")
                == "3 files are worth checking first: they may run on their own or hide something.")

        idioma.seleccion = .chinoSimplificado
        #expect(TextosRevision.t("enorme.titulo", "2") == "2 行更改")
        #expect(TextosRevision.t("diff.resto-archivo", "7") == "仅显示前 7 行。")
        #expect(TextosRevision.t("diff.resto-linea", "4") == "显示其余 4 个字符")
        #expect(TextosTareas.t("resumen.solo-marcha", "2") == "2 个任务正在自动进行，无需你处理")
        #expect(TextosTareas.t("llevar.avisos", "3")
                == "有 3 个文件建议先查看：它们可能会自动运行或隐藏内容。")
    }

    @Test("El inglés y el chino de Revisión y Tareas siguen el glosario")
    func estiloEnInglesYChino() throws {
        let britanico = try NSRegularExpression(
            pattern: #"\b(?:organis|authoris|colour|behaviour|centre|recognis|licence|programme|favour|initialis)\w*"#,
            options: [.caseInsensitive])
        for (nombre, cadenas) in try catalogos() {
            for (clave, muestra) in cadenas {
                let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]],
                                                   "\(nombre): \(clave) sin localizaciones")
                let unidadEN = try #require(localizaciones["en"]?["stringUnit"] as? [String: Any],
                                            "\(nombre): \(clave) sin en")
                let unidadZH = try #require(localizaciones["zh-Hans"]?["stringUnit"] as? [String: Any],
                                            "\(nombre): \(clave) sin zh-Hans")
                let en = try #require(unidadEN["value"] as? String)
                let zh = try #require(unidadZH["value"] as? String)
                #expect(!en.contains("'"), "\(nombre): \(clave) en inglés con apóstrofo recto: \(en)")
                let rango = NSRange(en.startIndex..., in: en)
                #expect(britanico.firstMatch(in: en, range: rango) == nil,
                        "\(nombre): \(clave) con grafía británica: \(en)")
                #expect(!zh.contains("(") && !zh.contains(")"),
                        "\(nombre): \(clave) en chino con paréntesis ASCII: \(zh)")
            }
        }
    }

    private static let gruposDinamicos: Set<String> = ["grupo.esperan", "grupo.marcha", "grupo.despues"]

    private func catalogos() throws -> [(String, [String: [String: Any]])] {
        let archivos = [
            ("Revision", "Sources/GestorModelos/Resources/Revision.xcstrings"),
            ("TareasTrabajar", "Sources/GestorModelos/Resources/TareasTrabajar.xcstrings"),
        ]
        return try archivos.map { nombre, ruta in
            let datos = try Data(contentsOf: raizApp.appending(path: ruta))
            let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
            #expect(raiz["sourceLanguage"] as? String == "es")
            let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
            return (nombre, cadenas)
        }
    }

    private func fuentesSwift() throws -> [String] {
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil))
        var fuentes: [String] = []
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            fuentes.append(try String(contentsOf: url, encoding: .utf8))
        }
        return fuentes
    }

    private func clavesLlamadas(_ fuentes: [String], helper: String) -> Set<String> {
        let patron = helper + #"\.(?:t|texto)\("([^"]+)""#
        let regex = try! NSRegularExpression(pattern: patron)
        var claves: Set<String> = []
        for fuente in fuentes where fuente.contains(helper) {
            let rango = NSRange(fuente.startIndex..., in: fuente)
            for coincidencia in regex.matches(in: fuente, range: rango) {
                if let r = Range(coincidencia.range(at: 1), in: fuente) {
                    let clave = String(fuente[r])
                    // Las interpolaciones («grupo.\\(cual.rawValue)») se prueban en clavesDelCatalogoTienenUso.
                    if !clave.contains("\\(") { claves.insert(clave) }
                }
            }
        }
        return claves
    }

    /// Marcadores de formato (%@, %lld, %1$@, %.1f…) normalizados por posición de argumento,
    /// para aceptar el reordenamiento natural de otros idiomas sin omitir ni cambiar tipos.
    private func marcadores(_ texto: String) -> [String] {
        var resultado: [(Int, String)] = []
        var siguiente = 1
        var i = texto.startIndex
        while i < texto.endIndex {
            guard texto[i] == "%" else { i = texto.index(after: i); continue }
            let siguienteIndice = texto.index(after: i)
            guard siguienteIndice < texto.endIndex else { break }
            if texto[siguienteIndice] == "%" {
                i = texto.index(after: siguienteIndice)
                continue
            }
            var j = siguienteIndice
            while j < texto.endIndex, texto[j].isASCII, texto[j].isNumber {
                j = texto.index(after: j)
            }
            let posicion: Int
            var inicioTipo = siguienteIndice
            if j > siguienteIndice, j < texto.endIndex, texto[j] == "$", let numero = Int(texto[siguienteIndice..<j]) {
                posicion = numero
                inicioTipo = texto.index(after: j)
                j = inicioTipo
            } else {
                posicion = siguiente
                siguiente += 1
                j = inicioTipo
            }
            while j < texto.endIndex, "0123456789.-+ #'".contains(texto[j]) {
                j = texto.index(after: j)
            }
            if j < texto.endIndex, "@dfFuxXseEgG".contains(texto[j]) {
                let fin = texto.index(after: j)
                resultado.append((posicion, String(texto[inicioTipo..<fin])))
                i = fin
            } else {
                i = siguienteIndice
            }
        }
        return resultado.sorted { $0.0 < $1.0 }.map { "%\($0.0)$\($0.1)" }
    }
}
