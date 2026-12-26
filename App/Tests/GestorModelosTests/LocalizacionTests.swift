//
//  LocalizacionTests.swift — catálogo de tres idiomas, plurales y pseudolocalización
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Localización Core", .estadoDePruebaPropio)
struct LocalizacionTests {
    @Test("El catálogo cubre exactamente las claves consumidas en los tres idiomas")
    func coberturaCatalogo() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(raiz["sourceLanguage"] as? String == "es")
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        #expect(Set(cadenas.keys) == Set(FormatoNumeros.clavesCatalogo))

        for cadena in cadenas.values {
            let localizaciones = try #require(cadena["localizations"] as? [String: Any])
            for codigo in ["es", "en", "zh-Hans"] {
                let localizacion = try #require(localizaciones[codigo])
                let unidades = recogerUnidades(localizacion)
                #expect(!unidades.isEmpty)
                #expect(unidades.allSatisfy { $0["state"] as? String == "translated" })
                #expect(unidades.allSatisfy {
                    guard let texto = $0["value"] as? String else { return false }
                    return !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                })
            }
        }

        let mensajeExterno = TextosBrida.texto(
            "licencia.apertura.mensajeExterno",
            respaldo: "Destino: %@\nEste sitio no está en la lista segura de %@.",
            argumentos: ["evil.example/condiciones", "Hugging Face"]
        )
        #expect(mensajeExterno.contains("evil.example/condiciones\n"))
        #expect(mensajeExterno.contains("Hugging Face"))
    }

    @Test("El estado sin disco principal ofrece acción y aviso en ES, EN y ZH")
    func almacenamientoSinTroncalEnTresIdiomas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        let casos: [String: [String: String]] = [
            "almacenamiento.troncal.cambiar": [
                "es": "Cambiar el disco principal",
                "en": "Change the main disk",
                "zh-Hans": "更改主磁盘",
            ],
            "almacenamiento.troncal.sinConfigurar": [
                "es": "Todavía no hay un disco principal configurado. Elige uno con «%@».",
                "en": "No primary storage is configured yet. Choose one using “%@”.",
                "zh-Hans": "尚未配置主存储。请使用“%@”进行选择。",
            ],
            "almacenamiento.troncal.variosCandidatos": [
                "es": "Hay varios discos posibles. Elige cuál será el principal con «%@» y selecciónalo en la lista.",
                "en": "Several drives are available. Choose which one will be primary by selecting it from the list after “%@”.",
                "zh-Hans": "有多个可用磁盘。点击“%@”后，请从列表中选择主磁盘。",
            ],
        ]

        for (clave, valores) in casos {
            let cadena = try #require(cadenas[clave])
            let localizaciones = try #require(cadena["localizations"] as? [String: Any])
            for (idioma, esperado) in valores {
                let localizacion = try #require(localizaciones[idioma] as? [String: Any])
                let unidades = recogerUnidades(localizacion)
                #expect(unidades.count == 1)
                #expect(unidades.first?["state"] as? String == "translated")
                #expect(unidades.first?["value"] as? String == esperado)
            }
        }

        let titulo = TextosBrida.texto(
            "almacenamiento.troncal.cambiar", respaldo: "Cambiar el disco principal")
        let aviso = TextosBrida.texto(
            "almacenamiento.troncal.sinConfigurar",
            respaldo: "Todavía no hay un disco principal configurado. Elige uno con «%@».",
            causa: titulo
        )
        let avisoPorTitulo = [
            "Cambiar el disco principal": "Todavía no hay un disco principal configurado. Elige uno con «Cambiar el disco principal».",
            "Change the main disk": "No primary storage is configured yet. Choose one using “Change the main disk”.",
            "更改主磁盘": "尚未配置主存储。请使用“更改主磁盘”进行选择。",
        ]
        #expect(avisoPorTitulo[titulo] == aviso)

        let avisoAmbiguo = TextosBrida.texto(
            "almacenamiento.troncal.variosCandidatos",
            respaldo: "Hay varios discos posibles. Elige cuál será el principal con «%@» y selecciónalo en la lista.",
            causa: titulo
        )
        let avisoAmbiguoPorTitulo = [
            "Cambiar el disco principal": "Hay varios discos posibles. Elige cuál será el principal con «Cambiar el disco principal» y selecciónalo en la lista.",
            "Change the main disk": "Several drives are available. Choose which one will be primary by selecting it from the list after “Change the main disk”.",
            "更改主磁盘": "有多个可用磁盘。点击“更改主磁盘”后，请从列表中选择主磁盘。",
        ]
        #expect(avisoAmbiguoPorTitulo[titulo] == avisoAmbiguo)
    }

    @Test("Los avisos de copia tienen valor propio y marcador en ES, EN y ZH")
    func copiaFallosTrilingues() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        for clave in ["copia.preparar.fallo", "copia.programada.preparar.fallo"] {
            let cadena = try #require(cadenas[clave])
            let localizaciones = try #require(cadena["localizations"] as? [String: Any])
            for idioma in ["es", "en", "zh-Hans"] {
                let localizacion = try #require(localizaciones[idioma] as? [String: Any])
                let unidades = recogerUnidades(localizacion)
                #expect(unidades.count == 1)
                #expect(unidades.first?["state"] as? String == "translated")
                let valor = try #require(unidades.first?["value"] as? String)
                #expect(valor != clave)
                #expect(valor.contains("%@"))
            }
        }
    }

    @Test("La pseudolocalización expande cada variante al menos un 30 % y conserva marcadores")
    func pseudolocalizacion() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelosCore/Resources/Localizable.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
        let valores = cadenas.values.flatMap { cadena -> [String] in
            guard let localizaciones = cadena["localizations"] as? [String: Any],
                  let es = localizaciones["es"] else { return [] }
            return recogerUnidades(es).compactMap { $0["value"] as? String }
        }

        #expect(!valores.isEmpty)
        for valor in valores {
            let pseudo = pseudolocalizar(valor)
            #expect(pseudo.count >= Int(ceil(Double(valor.count) * 1.3)))
            for marcador in ["%@", "%1$@", "%2$@", "%lld"] where valor.contains(marcador) {
                #expect(pseudo.contains(marcador))
            }
        }
    }

    @Test("Los conteos en español pluralizan y no muestran cantidades negativas")
    func conteos() {
        let espanol = Locale(identifier: "es")
        #expect(FormatoNumeros.archivos(0, locale: espanol) == "0 archivos")
        #expect(FormatoNumeros.archivos(1, locale: espanol) == "1 archivo")
        #expect(FormatoNumeros.archivos(2, locale: espanol) == "2 archivos")
        #expect(FormatoNumeros.archivos(-4, locale: espanol) == "0 archivos")
        #expect(FormatoNumeros.plural(1, "modelo", "modelos", locale: espanol) == "1 modelo")
        #expect(FormatoNumeros.plural(12_000, "modelo", "modelos", locale: espanol) == "12.000 modelos")
        #expect(FormatoNumeros.plural(-2, "modelo", "modelos", locale: espanol) == "0 modelos")
        #expect(FormatoNumeros.decimal(65.8, locale: espanol) == "65,8")
    }

    private func recogerUnidades(_ valor: Any) -> [[String: Any]] {
        if let diccionario = valor as? [String: Any] {
            if let unidad = diccionario["stringUnit"] as? [String: Any] {
                return [unidad]
            }
            return diccionario.values.flatMap(recogerUnidades)
        }
        if let arreglo = valor as? [Any] { return arreglo.flatMap(recogerUnidades) }
        return []
    }

    private func pseudolocalizar(_ original: String) -> String {
        let marcadores = ["%1$@": "\u{E000}", "%2$@": "\u{E001}", "%lld": "\u{E002}"]
        var seguro = original
        for (marcador, sustituto) in marcadores {
            seguro = seguro.replacingOccurrences(of: marcador, with: sustituto)
        }
        let acentuado = seguro.map { caracter in
            switch caracter {
            case "a": "á"
            case "e": "ë"
            case "i": "ï"
            case "o": "ö"
            case "u": "ü"
            case "A": "Á"
            case "E": "Ë"
            case "I": "Ï"
            case "O": "Ö"
            case "U": "Ü"
            default: String(caracter)
            }
        }.joined()
        let envuelta = "[\(acentuado)]"
        let minimo = Int(ceil(Double(original.count) * 1.3))
        let relleno = String(repeating: "~", count: max(0, minimo - envuelta.count))
        var resultado = envuelta + relleno
        for (marcador, sustituto) in marcadores {
            resultado = resultado.replacingOccurrences(of: sustituto, with: marcador)
        }
        return resultado
    }
}
