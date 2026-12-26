//
//  AccesibilidadTests.swift — pruebas de etiquetas, comportamiento y guarda de controles solo icono
//

import Accessibility
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad completa", .estadoDePruebaPropio)
struct AccesibilidadTests {

    // MARK: - Funciones puras de composición de texto accesible

    @Test("Progreso acota la fracción y compone porcentaje legible en español")
    func progresoAcotado() {
        let normal = TextosAccesibilidadBrida.progreso(etiqueta: "Descarga", fraccion: 0.426)
        #expect(normal.etiqueta == "Descarga")
        #expect(normal.valor == "43 %")

        #expect(TextosAccesibilidadBrida.progreso(etiqueta: "Progreso", fraccion: -0.5).valor == "0 %")
        #expect(TextosAccesibilidadBrida.progreso(etiqueta: "Progreso", fraccion: 1.8).valor == "100 %")
        #expect(TextosAccesibilidadBrida.progreso(etiqueta: "Progreso", fraccion: .nan).valor == "0 %")
    }

    @Test("Estado compone título, estado y detalle omitiendo partes vacías")
    func estadoComposicion() {
        #expect(TextosAccesibilidadBrida.estado(titulo: "Qwen", estado: "Cargado") == "Qwen, Cargado")
        #expect(TextosAccesibilidadBrida.estado(titulo: "Qwen", estado: "Error", detalle: "Sin memoria") == "Qwen, Error, Sin memoria")
        #expect(TextosAccesibilidadBrida.estado(titulo: "Qwen", estado: "Parado", detalle: "   ") == "Qwen, Parado")
    }

    @Test("Cabecera de TablaBrida anuncia las columnas en orden")
    func cabeceraTabla() {
        let texto = TextosAccesibilidadBrida.etiquetaCabeceraTabla(
            columnas: ["Modelo", "Motor", "Memoria", "Estado"]
        )
        #expect(texto == "Columnas: Modelo, Motor, Memoria, Estado")
        #expect(TextosAccesibilidadBrida.etiquetaCabeceraTabla(columnas: []) == "Cabecera de la tabla")
    }

    @Test("La opción de BarraFiltrosBrida no duplica el estado seleccionado")
    func filtroOpcionSinRedundancia() {
        let conRecuento = TextosAccesibilidadBrida.etiquetaFiltroOpcion(titulo: "Vídeo", recuento: 12)
        #expect(conRecuento == "Vídeo, 12")
        #expect(!conRecuento.lowercased().contains("seleccionad"))

        let sinRecuento = TextosAccesibilidadBrida.etiquetaFiltroOpcion(titulo: "Texto", recuento: nil)
        #expect(sinRecuento == "Texto")
    }

    @Test("MenuBrida compone etiqueta, valor y pista de teclado")
    func controlesComunes() {
        let menu = TextosAccesibilidadBrida.etiquetaMenuBrida(titulo: "Orden", actual: "Nombre")
        #expect(menu.etiqueta == "Orden")
        #expect(menu.valor == "Nombre")
        #expect(menu.pista.contains("flechas"))
        #expect(menu.pista.contains("Retorno"))
    }

    @Test("Resúmenes textuales de gráficas cubren memoria, rendimiento, prefill, comparación y limpieza")
    func resumenesGraficas() {
        let memVacia = TextosAccesibilidadBrida.resumenGraficoMemoria([], sinModelos: true)
        #expect(memVacia.contains("no se sabe la memoria"))

        let memConModelos = TextosAccesibilidadBrida.resumenGraficoMemoria(
            [("Modelos", 18.5), ("Libre", 40.0)], sinModelos: false
        )
        #expect(memConModelos.contains("Modelos"))
        #expect(memConModelos.contains("Libre"))
        #expect(!memConModelos.contains("Ningún modelo"))

        let memSinModelos = TextosAccesibilidadBrida.resumenGraficoMemoria(
            [("Sistema", 12.0), ("Libre", 52.0)], sinModelos: true
        )
        #expect(memSinModelos.contains("Ningún modelo ocupa memoria"))

        let rendVacio = TextosAccesibilidadBrida.resumenGraficoRendimiento(total: 0, maximo: nil, ultimo: nil)
        #expect(rendVacio.contains("Sin pruebas"))

        let rend = TextosAccesibilidadBrida.resumenGraficoRendimiento(
            total: 3,
            maximo: (84.2, "MLX", "10:15"),
            ultimo: (61.0, "llama.cpp", "11:02")
        )
        #expect(rend.contains("3 mediciones"))
        #expect(rend.contains("máximo"))
        #expect(rend.contains("último"))

        let prefill = TextosAccesibilidadBrida.resumenGraficoPrefill([("512", 420), ("2048", 380)])
        #expect(prefill.contains("512"))
        #expect(prefill.contains("2048"))

        let comp = TextosAccesibilidadBrida.resumenGraficoComparacion(
            titulo: "Generación",
            puntos: [("A", 52.5), ("B", 48.0)],
            unidad: "tok/s"
        )
        #expect(comp.contains("Generación"))
        #expect(comp.contains("A:"))
        #expect(comp.contains("tok/s"))
    }

    @Test("DescriptorGraficaBrida usa eje X categórico cuando hay categorías y numérico en curvas")
    func descriptorGraficaCategoricoYNumerico() {
        let categorico = DescriptorGraficaBrida(
            titulo: "Memoria del sistema",
            resumen: "Modelos: 18 GB, Libre: 40 GB",
            ejeX: "Categoría",
            ejeY: "Memoria",
            unidadY: "GB",
            series: [
                SerieGraficaAccesible(
                    nombre: "Memoria",
                    continua: false,
                    puntos: [
                        PuntoGraficaAccesible(x: 1, y: 18, etiqueta: "Modelos: 18 GB", categoriaX: "Modelos"),
                        PuntoGraficaAccesible(x: 2, y: 40, etiqueta: "Libre: 40 GB", categoriaX: "Libre"),
                    ]
                )
            ],
            categoriasX: ["Modelos", "Libre"]
        ).makeChartDescriptor()

        let ejeCat = categorico.xAxis as? AXCategoricalDataAxisDescriptor
        #expect(ejeCat != nil)
        #expect(ejeCat?.categoryOrder == ["Modelos", "Libre"])
        #expect(categorico.series.first?.dataPoints.first?.xValue.__category == "Modelos")
        #expect(categorico.series.first?.dataPoints.last?.xValue.__category == "Libre")

        let numerico = DescriptorGraficaBrida(
            titulo: "Curva por longitud",
            resumen: "2 mediciones",
            ejeX: "Tamaño del texto",
            ejeY: "tok/s",
            unidadY: "tok/s",
            series: [
                SerieGraficaAccesible(
                    nombre: "MLX",
                    continua: true,
                    puntos: [
                        PuntoGraficaAccesible(x: 512, y: 420, etiqueta: "512 tokens"),
                        PuntoGraficaAccesible(x: 2048, y: 380, etiqueta: "2048 tokens"),
                    ]
                )
            ]
        ).makeChartDescriptor()

        #expect(numerico.xAxis is AXNumericDataAxisDescriptor)
    }

    @Test("Argumentos de captura para contraste y tamaño solo se aceptan con --seccion (esCaptura)")
    func argumentosContrasteYTamanoSoloEnCaptura() {
        // Sin --seccion (producción): deben ignorarse siempre.
        #expect(!ArgumentosCaptura.contrasteElevado(en: ["Brida"]))
        #expect(!ArgumentosCaptura.contrasteElevado(en: ["Brida", "--contraste=alto"]))
        #expect(ArgumentosCaptura.tamanoTexto(en: ["Brida"]) == nil)
        #expect(ArgumentosCaptura.tamanoTexto(en: ["Brida", "--tamano-texto=grande"]) == nil)

        // Con --seccion (captura): se aceptan.
        #expect(ArgumentosCaptura.contrasteElevado(en: ["Brida", "--seccion=inicio", "--contraste=alto"]))
        #expect(ArgumentosCaptura.tamanoTexto(en: ["Brida", "--seccion=inicio", "--tamano-texto=grande"]) == .grande)
        #expect(ArgumentosCaptura.tamanoTexto(en: ["Brida", "--seccion=inicio", "--tamano-texto=amplio"]) == .amplio)
    }

    @Test("ElementoMenuAccesible expone la acción AXPress que requiere VoiceOver")
    @MainActor
    func menuAccesibleExponeAccionPress() {
        let contenedor = ContenedorMenuBrida()
        let elemento = ElementoMenuAccesible(indice: 0, contenedor: contenedor)
        #expect(elemento.accessibilityActionNames().contains(.press))
    }

    // MARK: - Comprobación de que las vistas reales usan los textos y descriptores accesibles

    @Test("Las vistas reales (BarraCapacidad, FiltroOpcionBrida, GraficoMemoria y GraficoRendimiento) conectan textos y descriptores")
    @MainActor
    func vistasConectanTextosYDescriptoresAccesibles() throws {
        let barraConEtiqueta = BarraCapacidad(fraccion: 0.65, tinte: Estilo.acento, etiquetaAccesible: "Progreso de limpieza")
        let textoBarra = try #require(barraConEtiqueta.accesibilidadResuelta)
        #expect(textoBarra.etiqueta == "Progreso de limpieza")
        #expect(textoBarra.valor == "65 %")

        let barraDecorativa = BarraCapacidad(fraccion: 0.65, tinte: Estilo.acento)
        #expect(barraDecorativa.accesibilidadResuelta == nil)

        let filtro = FiltroOpcionBrida(titulo: "Vídeo", recuento: 7, elegida: true) {}
        #expect(filtro.etiquetaAccesibleResuelta == "Vídeo, 7")
        #expect(!filtro.etiquetaAccesibleResuelta.lowercased().contains("seleccionad"))

        let graficoMem = GraficoMemoria(
            puntos: [
                PuntoMemoria(id: "modelos", etiqueta: "Modelos", gib: 24.5, tipo: .modelos),
                PuntoMemoria(id: "libre", etiqueta: "Libre", gib: 103.5, tipo: .margen),
            ]
        )
        let descMem = graficoMem.descriptorMemoria.makeChartDescriptor()
        let ejeMem = try #require(descMem.xAxis as? AXCategoricalDataAxisDescriptor)
        #expect(ejeMem.categoryOrder == ["Modelos", "Libre"])
        #expect((descMem.summary ?? "").contains("Modelos"))

        let graficoRend = GraficoRendimiento(puntos: [
            PuntoRendimiento(id: "p1", hora: "10:15", motor: "mlx", modelo: "Qwen3", tokS: 84.2),
            PuntoRendimiento(id: "p2", hora: "10:30", motor: "llamacpp", modelo: "Gemma", tokS: 61.0),
        ])
        let descRend = graficoRend.descriptorRendimiento.makeChartDescriptor()
        let ejeRend = try #require(descRend.xAxis as? AXCategoricalDataAxisDescriptor)
        #expect(ejeRend.categoryOrder.count == 2)
        #expect((descRend.summary ?? "").contains("2 mediciones"))
    }

    // MARK: - Guarda endurecida: Button, Button(role), Menu y Toggle solo con icono

    @Test("Guarda endurecida: detecta Button, Button(role), Menu y Toggle solo icono sin etiqueta propia")
    func guardaDetectaInfraccionesSinteticas() {
        let fuenteMala = """
        struct VistaMala: View {
            @State private var activo = false
            var body: some View {
                VStack {
                    Button { borrar() } label: { IconoPixel(.quitarElemento) }
                        .buttonStyle(.plain)
                    Text("Siguiente elemento")
                        .accessibilityLabel("Etiqueta de otro control")
                    Button(role: .destructive) { borrar() } label: { IconoPixel(.quitarElemento) }
                        .buttonStyle(.plain)
                    Menu { Button("Opción") {} } label: { IconoPixel(.desplegarMenu) }
                        .menuStyle(.borderlessButton)
                    Toggle(isOn: $activo) { Image(systemName: "star") }
                }
            }
        }
        """
        let hallazgosMalo = Self.controlesSoloIconoSinEtiqueta(en: fuenteMala, archivo: "Sintetico.swift")
        #expect(hallazgosMalo.count == 4, "Esperadas 4 infracciones, encontradas: \(hallazgosMalo)")

        let fuenteBuena = """
        struct VistaBuena: View {
            @State private var activo = false
            var body: some View {
                VStack {
                    Button { borrar() } label: { IconoPixel(.quitarElemento) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quitar elemento")
                    Button(role: .destructive) { borrar() } label: { IconoPixel(.quitarElemento) }
                        .accessibilityLabel("Eliminar elemento")
                    Menu { Button("Opción") {} } label: { IconoPixel(.desplegarMenu) }
                        .accessibilityLabel("Más opciones")
                    Toggle(isOn: $activo) { Image(systemName: "star") }
                        .accessibilityLabel("Marcar favorito")
                }
            }
        }
        """
        let hallazgosBueno = Self.controlesSoloIconoSinEtiqueta(en: fuenteBuena, archivo: "Sintetico.swift")
        #expect(hallazgosBueno.isEmpty, "No se esperaban infracciones: \(hallazgosBueno)")
    }

    @Test("Guarda de accesibilidad: ningún Button, Button(role), Menu o Toggle solo con icono en GestorModelos carece de accessibilityLabel")
    func guardaControlesSoloIconoTienenEtiqueta() throws {
        let raizApp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // GestorModelosTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // App
        let carpetaFuentes = raizApp.appendingPathComponent("Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(
            at: carpetaFuentes,
            includingPropertiesForKeys: nil
        ))

        var infracciones: [String] = []
        var revisados = 0
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            revisados += 1
            let texto = try String(contentsOf: url, encoding: .utf8)
            let relativa = url.path.replacingOccurrences(of: carpetaFuentes.path + "/", with: "")
            infracciones.append(contentsOf: Self.controlesSoloIconoSinEtiqueta(en: texto, archivo: relativa))
        }

        #expect(revisados > 100, "Se esperaban los archivos fuente de GestorModelos")
        #expect(
            infracciones.isEmpty,
            "Controles solo con icono sin .accessibilityLabel:\n\(infracciones.joined(separator: "\n"))"
        )
    }

    // MARK: - Analizador endurecido de controles solo icono

    private static func controlesSoloIconoSinEtiqueta(en fuente: String, archivo: String) -> [String] {
        var resultado: [String] = []
        let caracteres = Array(fuente)
        let n = caracteres.count

        func encontrarCierre(desde inicio: Int, abre: Character, cierra: Character) -> Int? {
            var profundidad = 0
            var i = inicio
            var enCadena = false
            while i < n {
                let c = caracteres[i]
                if c == "\"", (i == 0 || caracteres[i - 1] != "\\") {
                    enCadena.toggle()
                } else if !enCadena {
                    if c == abre {
                        profundidad += 1
                    } else if c == cierra {
                        profundidad -= 1
                        if profundidad == 0 { return i }
                    }
                }
                i += 1
            }
            return nil
        }

        func saltarEspacios(_ i: Int) -> Int {
            var k = i
            while k < n, caracteres[k].isWhitespace { k += 1 }
            return k
        }

        func extraerBloqueModificadores(desde inicio: Int) -> String {
            var i = inicio
            var salida: [Character] = []
            while i < n {
                let sig = saltarEspacios(i)
                guard sig < n, caracteres[sig] == "." else { break }
                // Avanzar identificador del modificador
                var j = sig + 1
                while j < n, (caracteres[j].isLetter || caracteres[j].isNumber || caracteres[j] == "_") {
                    j += 1
                }
                let trasId = saltarEspacios(j)
                if trasId < n, caracteres[trasId] == "(" {
                    guard let finParen = encontrarCierre(desde: trasId, abre: "(", cierra: ")") else { break }
                    j = finParen + 1
                    // Posible trailing closure tras el modificador (p. ej. `.overlay { ... }`)
                    let trasParen = saltarEspacios(j)
                    if trasParen < n, caracteres[trasParen] == "{" {
                        if let finLlave = encontrarCierre(desde: trasParen, abre: "{", cierra: "}") {
                            j = finLlave + 1
                        }
                    }
                } else if trasId < n, caracteres[trasId] == "{" {
                    guard let finLlave = encontrarCierre(desde: trasId, abre: "{", cierra: "}") else { break }
                    j = finLlave + 1
                }
                salida.append(contentsOf: caracteres[sig..<j])
                salida.append("\n")
                i = j
            }
            return String(salida)
        }

        func linea(en indice: Int) -> Int {
            var cuenta = 1
            for k in 0..<min(indice, n) where caracteres[k] == "\n" { cuenta += 1 }
            return cuenta
        }

        let patron = try! NSRegularExpression(pattern: #"\b(Button|Menu|Toggle)\b"#)
        let nsFuente = fuente as NSString
        let coincidencias = patron.matches(in: fuente, range: NSRange(location: 0, length: nsFuente.length))

        for coincidencia in coincidencias {
            let rangoSwift = Range(coincidencia.range, in: fuente)!
            let tipo = String(fuente[rangoSwift])
            let pos = fuente.distance(from: fuente.startIndex, to: rangoSwift.lowerBound)
            let finNombre = pos + tipo.count
            let sig = saltarEspacios(finNombre)
            guard sig < n else { continue }

            var inicioLabel: Int?

            if tipo == "Button" {
                if caracteres[sig] == "{" {
                    // Button { accion } label: { ... }
                    guard let finAccion = encontrarCierre(desde: sig, abre: "{", cierra: "}") else { continue }
                    let tras = String(caracteres[(finAccion + 1)..<min(n, finAccion + 45)])
                    if let m = tras.range(of: #"^\s*label:\s*\{"#, options: .regularExpression) {
                        inicioLabel = finAccion + 1 + tras.distance(from: tras.startIndex, to: m.upperBound) - 1
                    }
                } else if caracteres[sig] == "(" {
                    guard let finParen = encontrarCierre(desde: sig, abre: "(", cierra: ")") else { continue }
                    let args = String(caracteres[(sig + 1)..<finParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                    // Omitir Button("Título"...) o Button(variable, ...) salvo role:/action:
                    let esSinTexto = args.hasPrefix("action:") || args.hasPrefix("role:")
                    guard esSinTexto else { continue }
                    let tras = saltarEspacios(finParen + 1)
                    guard tras < n, caracteres[tras] == "{" else { continue }
                    if args.contains("action:") {
                        // Button(role: .destructive, action: ...) { label } o Button(action: ...) { label }
                        inicioLabel = tras
                    } else {
                        // Button(role: .destructive) { accion } label: { label }
                        guard let finAccion = encontrarCierre(desde: tras, abre: "{", cierra: "}") else { continue }
                        let trasAccion = String(caracteres[(finAccion + 1)..<min(n, finAccion + 45)])
                        if let m = trasAccion.range(of: #"^\s*label:\s*\{"#, options: .regularExpression) {
                            inicioLabel = finAccion + 1 + trasAccion.distance(from: trasAccion.startIndex, to: m.upperBound) - 1
                        }
                    }
                }
            } else if tipo == "Menu" {
                // Menu { contenido } label: { ... }
                if caracteres[sig] == "{" {
                    guard let finContenido = encontrarCierre(desde: sig, abre: "{", cierra: "}") else { continue }
                    let tras = String(caracteres[(finContenido + 1)..<min(n, finContenido + 45)])
                    if let m = tras.range(of: #"^\s*label:\s*\{"#, options: .regularExpression) {
                        inicioLabel = finContenido + 1 + tras.distance(from: tras.startIndex, to: m.upperBound) - 1
                    }
                }
            } else if tipo == "Toggle" {
                // Toggle(isOn: ...) { label }
                if caracteres[sig] == "(" {
                    guard let finParen = encontrarCierre(desde: sig, abre: "(", cierra: ")") else { continue }
                    let args = String(caracteres[(sig + 1)..<finParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard args.hasPrefix("isOn:") else { continue }
                    let tras = saltarEspacios(finParen + 1)
                    if tras < n, caracteres[tras] == "{" {
                        inicioLabel = tras
                    }
                }
            }

            guard let bStart = inicioLabel,
                  let bEnd = encontrarCierre(desde: bStart, abre: "{", cierra: "}") else { continue }
            let cuerpo = String(caracteres[bStart...bEnd])

            let tieneIcono = cuerpo.range(
                of: #"\b(IconoPixel|Image|IconoPlegarNavegacion|IconoModelo|IconoMotor)\s*\("#,
                options: .regularExpression
            ) != nil
            let tieneTexto = cuerpo.range(
                of: #"\b(Text|Label|EtiquetaBrida|AtajoBotonBrida)\s*\("#,
                options: .regularExpression
            ) != nil
            guard tieneIcono && !tieneTexto else { continue }

            let cadenaMods = extraerBloqueModificadores(desde: bEnd + 1)
            if !cadenaMods.contains(".accessibilityLabel(") {
                resultado.append("\(archivo):\(linea(en: pos)) (\(tipo))")
            }
        }
        return resultado
    }
}
