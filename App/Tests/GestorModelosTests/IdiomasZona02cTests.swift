import AppKit
import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Idiomas de la zona 02c", .serialized, .estadoDePruebaPropio)
struct IdiomasZona02cTests {
    private var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Todas las claves de la zona 02c están traducidas y conservan los marcadores")
    func catalogoCompletoYMismosMarcadores() throws {
        let cadenas = try catálogo()
        #expect(cadenas.count >= 1)
        for (clave, muestra) in cadenas {
            let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]],
                                               "\(clave) sin localizaciones")
            let es = try #require(localizaciones["es"]?["stringUnit"] as? [String: Any], "\(clave) sin es")
            let esValor = try #require(es["value"] as? String)
            #expect(es["state"] as? String == "translated", "\(clave) en es sin traducir")
            #expect(!esValor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(clave) en es vacía")
            let marcadoresES = marcadores(esValor)
            for codigo in ["en", "zh-Hans"] {
                let unidad = try #require(localizaciones[codigo]?["stringUnit"] as? [String: Any],
                                          "\(clave) sin \(codigo)")
                #expect(unidad["state"] as? String == "translated", "\(clave) en \(codigo) sin traducir")
                let valor = try #require(unidad["value"] as? String)
                #expect(!valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "\(clave) en \(codigo) vacía")
                #expect(marcadores(valor) == marcadoresES,
                        "\(clave): los marcadores de \(codigo) no coinciden con es")
            }
        }
    }

    @Test("Cada clave que usa la zona 02c existe en su catálogo")
    func clavesUsadasExisten() throws {
        let cadenas = try catálogo()
        let regex = try NSRegularExpression(pattern: #"TextosZona02c\.(?:t|formaCarga)\("([^"]+)""#)
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil))
        var usadas: Set<String> = []
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let fuente = try String(contentsOf: url, encoding: .utf8)
            let rango = NSRange(fuente.startIndex..., in: fuente)
            for coincidencia in regex.matches(in: fuente, range: rango) {
                if let r = Range(coincidencia.range(at: 1), in: fuente) {
                    usadas.insert(String(fuente[r]))
                }
            }
        }
        #expect(!usadas.isEmpty)
        let faltan = usadas.filter { cadenas[$0] == nil }.sorted()
        #expect(faltan.isEmpty, "claves usadas sin catálogo: \(faltan.joined(separator: ", "))")
    }

    @Test("Las etiquetas de estado, grupo y modo se traducen en es, en y zh-Hans")
    func etiquetasTraducidasEnLosIdiomas() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        let casos: [(SeleccionIdiomaApp, [String])] = [
            (.espanol, ["Cargando", "Cargado", "Parado", "Error", "Activo", "Trabajando", "Ocioso",
                       "Inicio", "Buscar", "Fusionar", "Sustituir"]),
            (.ingles, ["Loading", "Loaded", "Stopped", "Error", "Active", "Working", "Idle",
                      "Home", "Search", "Merge", "Replace"]),
            (.chinoSimplificado, ["加载中", "已加载", "已停止", "错误", "已启用", "工作中", "空闲",
                                "首页", "搜索", "合并", "替换"]),
        ]
        for (seleccion, esperadas) in casos {
            idioma.seleccion = seleccion
            let reales = [
                TextosZona02c.etiquetaCarga(.cargando),
                TextosZona02c.etiquetaCarga(.cargado),
                TextosZona02c.etiquetaCarga(.parado),
                TextosZona02c.etiquetaCarga(.error("fallo")),
                TextosZona02c.etiquetaModelo(.activo),
                TextosZona02c.etiquetaModelo(.trabajando),
                TextosZona02c.etiquetaModelo(.ocioso),
                TextosZona02c.etiquetaGrupo(.inicio),
                TextosZona02c.etiquetaGrupo(.buscar),
                TextosZona02c.etiquetaModoRestauracion(.fusionar),
                TextosZona02c.etiquetaModoRestauracion(.sustituir),
            ]
            #expect(reales == esperadas, "\(seleccion.rawValue): \(reales)")
        }
    }

    @Test("La forma del esqueleto de la zona es la misma en es, en y zh-Hans")
    func formaEsqueletoNoCambiaConElIdioma() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        let casos: [(String, FormaEsqueleto)] = [
            ("semantica.cargando-resultados", .listaFilas),
            ("avisos.cargando", .listaFilas),
            ("retencion.cargando", .formulario),
            ("estudio.cargando-modelos-imagen", .formulario),
            ("actividad.cargando-peticiones", .lineas),
            ("3d.cargando-inventario", .lineas),
            ("ventana-ficha.cargando", .lineas),
            ("asistente.cargando-propuesta", .lineas),
        ]
        var textos: [String: Set<String>] = [:]
        for seleccion in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            idioma.seleccion = seleccion
            for (clave, forma) in casos {
                #expect(TextosZona02c.formaCarga(clave) == forma, "\(seleccion.rawValue): \(clave)")
                textos[clave, default: []].insert(TextosZona02c.t(clave))
            }
        }
        for (clave, _) in casos {
            #expect(textos[clave]?.count == 3, "el texto de \(clave) debe cambiar con el idioma")
        }
    }

    @Test("Toda carga EstadoCargando de la zona fija su forma sin mirar el texto traducido")
    func cargasDeLaZonaLlevanFormaExplicita() throws {
        let zona = try archivosDeLaZona()
        var llamadas = 0
        for url in zona {
            let fuente = try String(contentsOf: url, encoding: .utf8)
            var inicio = fuente.startIndex
            while let rango = fuente.range(of: "EstadoCargando(", range: inicio..<fuente.endIndex) {
                var nivel = 1
                var i = rango.upperBound
                var fin = fuente.endIndex
                while i < fuente.endIndex {
                    let c = fuente[i]
                    if c == "(" { nivel += 1 }
                    else if c == ")" {
                        nivel -= 1
                        if nivel == 0 { fin = i; break }
                    }
                    i = fuente.index(after: i)
                }
                let args = String(fuente[rango.upperBound..<fin])
                llamadas += 1
                #expect(args.contains("forma:"), "\(url.lastPathComponent): EstadoCargando sin forma explícita: \(args.prefix(80))")
                inicio = fin
            }
        }
        #expect(llamadas >= 17, "llamadas encontradas: \(llamadas)")
    }

    @Test("Dos chats abiertos tras cambiar el idioma se colocan uno junto al otro")
    @MainActor
    func segundoChatSeColocaJuntoAlAnteriorTrasCambiarIdioma() throws {
        _ = NSApplication.shared
        let pantalla = try #require(NSScreen.screens.first, "la prueba necesita una pantalla")
        _ = pantalla
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        idioma.seleccion = .espanol

        let chatA = IdVentanaTrabajo.nueva(.chat)
        let chatB = IdVentanaTrabajo.nueva(.chat)
        let marco = NSRect(x: 120, y: 120, width: 420, height: 560)

        func abrir(_ id: IdVentanaTrabajo, foco: FocoInicialVentana) -> NSWindow {
            let ventana = NSWindow(contentRect: marco, styleMask: [.titled, .closable, .resizable],
                                   backing: .buffered, defer: false)
            ventana.isReleasedWhenClosed = false
            let contenedor = NSView(frame: NSRect(origin: .zero, size: marco.size))
            ventana.contentView = contenedor
            ventana.orderFrontRegardless()
            contenedor.addSubview(VistaClaveVentana(foco: foco, id: id))
            return ventana
        }

        let ventanaA = abrir(chatA, foco: .ninguno)
        defer { ventanaA.close() }
        ventanaA.title = TextosZona02c.t("ventana-trabajo.chat-titulo", "1")
        #expect(ventanaA.title == "Chat 1")

        // El idioma cambia con el primer chat ya abierto: su título se queda en español.
        idioma.seleccion = .chinoSimplificado
        #expect(TextosZona02c.t("ventana-trabajo.chat-titulo", "2") == "聊天 2")

        let ventanaB = abrir(chatB, foco: .compositor)
        defer { ventanaB.close() }
        ventanaB.title = TextosZona02c.t("ventana-trabajo.chat-titulo", "2")

        #expect(VistaClaveVentana.esVentanaDeChat(ventanaA))
        #expect(ventanaB.frame.minX == ventanaA.frame.minX + 29,
                "El segundo chat debe abrirse a la derecha del primero: A=\(ventanaA.frame) B=\(ventanaB.frame)")
    }

    @Test("Los precios de ejemplo que guardaban las versiones anteriores no cuentan como una elección, en ningún idioma")
    func preciosDeEjemploAnteriores() throws {
        let defaults = PreferenciasEnMemoria()
        for fuente in ["Valores de ejemplo — sin proveedor ni URL", "Example values — no provider or URL", "示例值 — 无提供商或 URL"] {
            TarifasUso(entradaPorMillon: 3, salidaPorMillon: 15, vigencia: "2026-12-01", editadaEn: "2026-12-01",
                       fuente: fuente, consultadaEn: "2026-12-01").guardar(defaults: defaults)
            #expect(TarifasUso.cargar(defaults: defaults) == nil)
        }
    }

    @Test("El cabe de un resultado se decide con el dato crudo y se lee traducido en en y zh-Hans")
    func cabeSeDecideConDatoCrudoYSeTraduce() throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }

        func resultado(fuente: String) -> ResultadoSemantico {
            ResultadoSemantico(id: "m", ambito: "modelos", titulo: "Qwen", puntuacion: 0.9,
                               procedencia: nil, fragmento: nil,
                               facetas: FacetasDocumento(cabe: true, cabeFuente: fuente),
                               ambitos: ["modelos"])
        }
        let estimado = resultado(fuente: "estimado")
        let medido = resultado(fuente: "medido")

        for seleccion in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            idioma.seleccion = seleccion
            #expect(esCabeEstimado(estimado.facetas))
            #expect(!esCabeEstimado(medido.facetas))
            #expect(!esCabeEstimado(nil))
        }

        idioma.seleccion = .ingles
        #expect(textoCabe(estimado.facetas) == "fits (estimated)")
        #expect(textoCabe(medido.facetas) == "fits (measured)")
        let etiquetaEn = etiquetaAccesibleResultado(estimado)
        #expect(etiquetaEn.contains("fits (estimated)"))
        #expect(!etiquetaEn.contains("cabe (estimado)"),
                "la etiqueta accesible no debe usar el literal fijo de otra zona")

        idioma.seleccion = .chinoSimplificado
        #expect(textoCabe(estimado.facetas) == "放得下（估计）")
        #expect(textoCabe(medido.facetas) == "放得下（已测量）")
        let etiquetaZh = etiquetaAccesibleResultado(estimado)
        #expect(etiquetaZh.contains("放得下（估计）"))
        #expect(!etiquetaZh.contains("cabe (estimado)"))

        idioma.seleccion = .espanol
        #expect(textoCabe(estimado.facetas) == "cabe (estimado)")
        #expect(textoCabe(medido.facetas) == "cabe (medido)")

        let fuenteVista = try String(contentsOf: raizApp.appending(path: "Sources/GestorModelos/ResultadosSemanticosVista.swift"), encoding: .utf8)
        #expect(!fuenteVista.contains("PresentacionFaceta.cabe"))
        #expect(!fuenteVista.contains(".contains(\"estimado\")"))
    }

    private func archivosDeLaZona() throws -> [URL] {
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil))
        var zona: [URL] = []
        let prefijo = carpeta.path + "/"
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let relativa = url.path.replacingOccurrences(of: prefijo, with: "")
            if relativa >= "Reparacion/VistaDiagnosticoSistema.swift" && relativa <= "VistaEstudio+LoRA.swift" {
                zona.append(url)
            }
        }
        return zona.sorted { $0.path < $1.path }
    }

    private func catálogo() throws -> [String: [String: Any]] {
        let datos = try Data(contentsOf: raizApp.appending(path: "Sources/GestorModelos/Resources/IdiomasZona02c.xcstrings"))
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(raiz["sourceLanguage"] as? String == "es")
        return try #require(raiz["strings"] as? [String: [String: Any]])
    }

    /// Marcadores de formato (%@, %lld, %1$@, %.1f…) en el orden en que aparecen.
    private func marcadores(_ texto: String) -> [String] {
        var resultado: [String] = []
        var i = texto.startIndex
        while i < texto.endIndex {
            guard texto[i] == "%" else { i = texto.index(after: i); continue }
            let siguiente = texto.index(after: i)
            guard siguiente < texto.endIndex else { break }
            if texto[siguiente] == "%" {
                i = texto.index(after: siguiente)
                continue
            }
            var j = siguiente
            while j < texto.endIndex, "0123456789.$-+ #'".contains(texto[j]) {
                j = texto.index(after: j)
            }
            if j < texto.endIndex, "@dfFuxXseEgG".contains(texto[j]) {
                let fin = texto.index(after: j)
                resultado.append(String(texto[i..<fin]))
                i = fin
            } else {
                i = siguiente
            }
        }
        return resultado
    }
}
