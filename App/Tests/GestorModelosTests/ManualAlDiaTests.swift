//
//  ManualAlDiaTests.swift — la ayuda y las novedades cuentan la Brida de ahora
//
//  Lee MANUAL.md, sus traducciones y App/novedades desde la raíz del proyecto
//  y los coteja con los catálogos de la app y de la barra. Comprueba que cada
//  nombre de interfaz en negrita existe en el catálogo de su idioma, que la
//  tabla de secciones coincide con las secciones reales, que los temas
//  importantes tienen sus pasos, que no se anuncian funciones futuras y que el
//  índice del menú Ayuda encuentra las palabras corrientes. No lanza Brida.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ayuda y novedades al día", .serialized, .estadoDePruebaPropio)
struct ManualAlDiaTests {
    private static let idiomas = ["es", "en", "zh-Hans"]

    private static var raiz: URL? {
        var carpeta = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: carpeta.appendingPathComponent("MANUAL.md").path),
               FileManager.default.fileExists(atPath: carpeta.appendingPathComponent("App").path) {
                return carpeta
            }
            carpeta.deleteLastPathComponent()
        }
        return nil
    }

    private static func nombreManual(_ idioma: String) -> String {
        idioma == "es" ? "MANUAL.md" : "MANUAL.\(idioma).md"
    }

    private static func manual(_ idioma: String, en raiz: URL) -> String? {
        try? String(contentsOf: raiz.appendingPathComponent(nombreManual(idioma)), encoding: .utf8)
    }

    private static func novedades(_ idioma: String, en raiz: URL) -> String? {
        try? String(contentsOf: raiz.appendingPathComponent("App/novedades/\(idioma).md"), encoding: .utf8)
    }

    /// Todos los textos localizados de los catálogos de la app y de la barra.
    private static func leerCatalogos(en raiz: URL) throws -> (valores: [String: Set<String>], porClave: [String: [String: String]]) {
        var valores: [String: Set<String>] = [:]
        var porClave: [String: [String: String]] = [:]
        let app = raiz.appendingPathComponent("App", isDirectory: true)
        for subcarpeta in ["Sources", "BarraBrida/Sources"] {
            let enumerador = FileManager.default.enumerator(at: app.appendingPathComponent(subcarpeta), includingPropertiesForKeys: nil)
            while let archivo = enumerador?.nextObject() as? URL {
                guard archivo.pathExtension == "xcstrings",
                      let datos = try? JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any],
                      let cadenas = datos["strings"] as? [String: [String: Any]] else { continue }
                for (clave, entrada) in cadenas {
                    let localizaciones = entrada["localizations"] as? [String: Any] ?? [:]
                    for idioma in idiomas {
                        guard let contenido = localizaciones[idioma] else { continue }
                        let textos = valoresDeTexto(contenido)
                        for texto in textos {
                            valores[idioma, default: []].insert(texto)
                        }
                        if let primero = textos.first {
                            porClave[clave, default: [:]][idioma] = primero
                        }
                    }
                }
            }
        }
        return (valores, porClave)
    }

    /// Recorre una localización de xcstrings y devuelve todos sus valores, también los de plural.
    private static func valoresDeTexto(_ nodo: Any) -> [String] {
        guard let mapa = nodo as? [String: Any] else { return [] }
        return mapa.flatMap { clave, valor in
            clave == "value" ? [valor as? String].compactMap(\.self) : valoresDeTexto(valor)
        }
    }

    /// Nombres de interfaz escritos en negrita. Se comen el punto final de las
    /// viñetas («**Portapapeles.**») y se conservan las mayúsculas y los puntos suspensivos.
    private static func nombresEnNegrita(_ texto: String) -> [String] {
        let patron = #"\*\*(.+?)\*\*"#
        guard let expresion = try? NSRegularExpression(pattern: patron) else { return [] }
        var vistos = Set<String>()
        var resultado: [String] = []
        let textoNS = texto as NSString
        for coincidencia in expresion.matches(in: texto, range: NSRange(location: 0, length: textoNS.length)) {
            let crudo = textoNS.substring(with: coincidencia.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !crudo.isEmpty, vistos.insert(crudo).inserted else { continue }
            resultado.append(crudo)
        }
        return resultado
    }

    /// Nombres que no son textos de interfaz: la marca de la barra, una app
    /// externa, la receta de entrenamiento, un atajo y las referencias a capítulos.
    private static let exentos: Set<String> = [
        "BridaBarra", "LM Studio", "Krea 2 Raw · LoRA q8", "⌘V",
    ]

    private static func esReferenciaDeCapitulo(_ nombre: String) -> Bool {
        nombre.range(of: #"^\d+[.\s]"#, options: .regularExpression) != nil
    }

    @Test("Cada nombre de interfaz en negrita de la ayuda y las novedades existe en su catálogo")
    func nombresDeInterfazEnCatalogo() throws {
        guard let raiz = Self.raiz else { return }
        let catalogos = try Self.leerCatalogos(en: raiz)
        var comprobados = 0
        for idioma in Self.idiomas {
            let textos = [Self.manual(idioma, en: raiz), Self.novedades(idioma, en: raiz)].compactMap(\.self)
            #expect(textos.count == 2, "faltan la ayuda o las novedades en \(idioma)")
            for texto in textos {
                for nombre in Self.nombresEnNegrita(texto)
                    where !Self.exentos.contains(nombre) && !Self.esReferenciaDeCapitulo(nombre) {
                    comprobados += 1
                    #expect(catalogos.valores[idioma]?.contains(nombre) == true,
                            "Ayuda o novedades (\(idioma)) nombran «\(nombre)», que no está en los catálogos")
                }
            }
        }
        #expect(comprobados > 300)
    }

    private struct FilaSeccion: Equatable {
        let numero: Int
        let titulo: String
        let atajo: String
    }

    private static func celdas(_ linea: String) -> [String] {
        var campos = linea.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if campos.first == "" { campos.removeFirst() }
        if campos.last == "" { campos.removeLast() }
        return campos
    }

    private static func textoDeCelda(_ celda: String) -> String {
        celda.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func filasDeSecciones(_ manual: String) -> [FilaSeccion] {
        var resultado: [FilaSeccion] = []
        for linea in manual.split(separator: "\n", omittingEmptySubsequences: false) where linea.hasPrefix("|") {
            let campos = celdas(String(linea))
            guard campos.count >= 4, let numero = Int(textoDeCelda(campos[1])) else { continue }
            resultado.append(FilaSeccion(numero: numero,
                                         titulo: textoDeCelda(campos[2]),
                                         atajo: textoDeCelda(campos[3])))
        }
        return resultado
    }

    @Test("La tabla de secciones coincide con las secciones reales en los tres idiomas")
    func tablaDeSeccionesEnTresIdiomas() throws {
        guard let raiz = Self.raiz else { return }
        let catalogos = try Self.leerCatalogos(en: raiz)
        // El manual es el mismo en todas las copias y cuenta la Brida que lleva su terminal, aunque la prueba corra sin él.
        let secciones = Seccion.conjunto(conTerminal: true)
        for idioma in Self.idiomas {
            let manual = try #require(Self.manual(idioma, en: raiz), "falta \(Self.nombreManual(idioma))")
            let filas = Self.filasDeSecciones(manual)
            #expect(filas.count == secciones.count, "\(idioma): la tabla tiene \(filas.count) filas")
            #expect(Set(filas.map(\.numero)) == Set(1...secciones.count), "\(idioma): faltan números de sección")
            for seccion in secciones {
                let titulo = try #require(catalogos.porClave["core.seccion.\(seccion.id).titulo"]?[idioma],
                                          "\(idioma): falta el título de \(seccion.id)")
                let fila = try #require(filas.first(where: { $0.numero == seccion.numero }),
                                        "\(idioma): falta la sección \(seccion.numero)")
                #expect(fila.titulo == titulo, "\(idioma): la sección \(seccion.numero) dice «\(fila.titulo)» y es «\(titulo)»")
                if let numeroAtajo = seccion.numeroAtajo {
                    #expect(fila.atajo == "⌘\(numeroAtajo)", "\(idioma): \(titulo) debe llevar ⌘\(numeroAtajo)")
                } else {
                    #expect(!fila.atajo.contains("⌘"), "\(idioma): \(titulo) no tiene atajo")
                }
            }
        }
    }

    /// Tema que tiene que estar en el manual, con un encabezado propio y sus pasos numerados.
    private static let temasConPasos: [String: [String]] = [
        "es": ["Las secciones de la barra lateral", "Construir un objeto 3D por piezas", "Estilos e iconos",
               "Guardar y recuperar una copia", "Utilidades de la barra", "Actualizaciones",
               "Trabajar con tus archivos", "Tareas: varias a la vez", "Trabajar con Claude Code o Codex",
               "Hablar con el Asistente"],
        "en": ["The sidebar sections", "Building a 3D object from pieces", "Styles and icons",
               "Saving and restoring a backup", "Menu bar utilities", "Updates",
               "Work with your files", "Tasks: several at once", "Working with Claude Code or Codex",
               "Talking to the Assistant"],
        "zh-Hans": ["边栏分区", "用部件构建 3D 对象", "样式与图标", "保存和恢复备份", "菜单栏工具", "更新",
                    "处理你的文件", "任务：同时进行多项", "使用 Claude Code 或 Codex 工作", "与助手语音对话"],
    ]

    private static func encabezado(_ linea: String) -> String? {
        guard linea.hasPrefix("## ") || linea.hasPrefix("### ") else { return nil }
        var titulo = linea.drop { $0 == "#" || $0 == " " }
        if let punto = titulo.firstIndex(of: "."),
           !titulo[..<punto].isEmpty,
           titulo[..<punto].allSatisfy({ $0.isNumber }) {
            titulo = titulo[titulo.index(after: punto)...]
        }
        return textoDeCelda(String(titulo))
    }

    private static func bloqueDelTema(_ titulo: String, en manual: String) -> [String]? {
        let lineas = manual.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let inicio = lineas.firstIndex(where: { encabezado($0) == titulo }) else { return nil }
        var bloque: [String] = []
        for linea in lineas[(inicio + 1)...] {
            if encabezado(linea) != nil { break }
            bloque.append(linea)
        }
        return bloque
    }

    @Test("Cada tema importante tiene su apartado y sus pasos en los tres idiomas")
    func temasConPasos() throws {
        guard let raiz = Self.raiz else { return }
        for idioma in Self.idiomas {
            let manual = try #require(Self.manual(idioma, en: raiz))
            for titulo in Self.temasConPasos[idioma] ?? [] {
                let bloque = try #require(Self.bloqueDelTema(titulo, en: manual),
                                          "\(idioma): falta el tema «\(titulo)»")
                let pasos = bloque.filter { $0.range(of: #"^\s*\d+\.\s"#, options: .regularExpression) != nil }
                #expect(pasos.count >= 2, "\(idioma): «\(titulo)» no trae pasos numerados")
            }
        }
    }

    /// Anuncios de funciones que aún no están, que no deben aparecer en la ayuda.
    private static let funcionesFuturas: [String: String] = [
        "es": #"\b(?:próxima versión|próximamente|en futuras versiones|todavía no disponible|aún no disponible)\b"#,
        "en": #"\b(?:next version|coming soon|in future versions|not available yet|still unavailable)\b"#,
        "zh-Hans": "下一版本|即将推出|未来版本|暂不可用|尚未推出",
    ]

    @Test("La ayuda y las novedades no anuncian funciones futuras")
    func sinFuncionesFuturas() throws {
        guard let raiz = Self.raiz else { return }
        for idioma in Self.idiomas {
            let patron = try #require(Self.funcionesFuturas[idioma])
            for texto in [Self.manual(idioma, en: raiz), Self.novedades(idioma, en: raiz)].compactMap(\.self) {
                #expect(texto.range(of: patron, options: .regularExpression) == nil,
                        "\(idioma): la ayuda o las novedades nombran una función futura")
            }
        }
    }

    /// Palabras corrientes que la persona escribe en el buscador del menú Ayuda.
    private static let palabrasCorrientes: [String: [String]] = [
        "es": ["modelos", "descargar", "motores", "estilos", "utilidades", "copias", "actualizar", "ventana", "teclado",
               "trabajar", "tareas", "voz", "hablar"],
        "en": ["models", "download", "engines", "styles", "utilities", "backups", "update", "window", "keyboard",
               "work", "tasks", "voice", "talk"],
        "zh-Hans": ["模型", "下载", "引擎", "样式", "工具", "备份", "更新", "窗口", "键盘",
                    "工作", "任务", "语音", "对话"],
    ]

    @Test("El índice del menú Ayuda encuentra las palabras corrientes en los tres idiomas")
    func busquedaDelMenuAyuda() throws {
        guard let raiz = Self.raiz else { return }
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-ayuda-busqueda-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        for idioma in Self.idiomas {
            let manual = try #require(Self.manual(idioma, en: raiz))
            let destino = carpeta.appendingPathComponent("Brida.help-\(idioma)", isDirectory: true)
            let seleccion = try #require(SeleccionIdiomaApp(rawValue: idioma))
            let registro = RegistroIdiomaActivo()
            registro.poner(seleccion)
            let locale = Locale(identifier: idioma)
            let publicadas = try RegistroIdiomaActivo.$compartido.withValue(registro) {
                try GeneradorAyudaBrida.generar(manual: manual, en: destino, locale: locale)
            }
            #expect(publicadas >= 28, "\(idioma): el libro solo publicó \(publicadas) secciones")

            let lproj = destino.appendingPathComponent("Contents/Resources/\(IdiomaApp.codigoCatalogo(for: locale)).lproj", isDirectory: true)
            let indice = lproj.appendingPathComponent("search.helpindex")
            let proceso = Process()
            proceso.executableURL = URL(fileURLWithPath: "/usr/bin/hiutil")
            proceso.arguments = ["-Caf", indice.path, lproj.path]
            proceso.standardOutput = Pipe()
            proceso.standardError = Pipe()
            try proceso.run()
            proceso.waitUntilExit()
            #expect(proceso.terminationStatus == 0, "\(idioma): hiutil no pudo indexar el libro de Ayuda")

            let datos = try Data(contentsOf: indice)
            for palabra in Self.palabrasCorrientes[idioma] ?? [] {
                #expect(datos.range(of: Data(palabra.utf8)) != nil,
                        "\(idioma): el índice de Ayuda no encuentra «\(palabra)»")
            }
        }
    }
}
