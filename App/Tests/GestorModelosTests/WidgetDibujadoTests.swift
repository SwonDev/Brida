import AppKit
import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// El widget dibujado con su propio código, fuera de macOS: ni se instala ni se registra. Con BRIDA_CAPTURAS_INTERFAZ=<carpeta>
/// deja además una foto de cada caso.
@Suite("El widget, dibujado", .serialized, .estadoCompartidoEnSerie)
struct WidgetDibujadoTests {
    private final class Vecino {}

    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Lo que dibuja: cada estado que lee, en cada tamaño. El hueco es el del Mac, sin el margen que pone el sistema.
    private static let programa = #"""

    struct FotoWidget: View {
        let vista: VistaWidgetBrida
        let hueco: CGSize
        let tenido: Bool

        static func letras(_ estado: EstadoWidgetBrida) -> Bool {
            [estado.aspecto?.letras?.rotulo, estado.aspecto?.letras?.lectura].allSatisfy { $0.map(FuentesWidgetBrida.existe) == true }
        }

        var body: some View {
            let estilo = EstiloWidget(vista.entry.estado, tenido: tenido)
            vista.frame(width: hueco.width, height: hueco.height).padding(16).grayscale(tenido ? 1 : 0)
                .background { if tenido { LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom) } else { estilo.fondo } }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }
    """#

    private static let principal = #"""
    import AppKit
    import SwiftUI
    import WidgetKit
    _ = NSApplication.shared
    let entrada = URL(fileURLWithPath: CommandLine.arguments[1]), fotos = CommandLine.arguments[2]
    let tamanos: [(String, WidgetFamily, CGSize)] = [("pequeno", .systemSmall, CGSize(width: 126, height: 126)),
        ("mediano", .systemMedium, CGSize(width: 306, height: 126)), ("grande", .systemLarge, CGSize(width: 306, height: 322))]
    for archivo in try FileManager.default.contentsOfDirectory(at: entrada, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
        let estado = try JSONDecoder().decode(EstadoWidgetBrida.self, from: Data(contentsOf: archivo))
        let nombre = archivo.deletingPathExtension().lastPathComponent
        let ahora = nombre.contains("cerrada") ? estado.actualizado.addingTimeInterval(200_000) : estado.actualizado
        for (tamano, familia, hueco) in tamanos {
            var vista = VistaWidgetBrida(entry: EntradaWidgetBrida(date: ahora, estado: estado))
            vista.familia = familia
            let medida = NSHostingView(rootView: vista.frame(width: hueco.width).fixedSize(horizontal: false, vertical: true)).fittingSize
            print(nombre, tamano, medida.height, hueco.height, FotoWidget.letras(estado) ? "con-su-letra" : "con-otra-letra")
            // Las fotos con otra letra, solo del estilo de fábrica: son muchas.
            guard fotos != "-", !nombre.contains("amplio"), !nombre.contains("rande"), !nombre.contains("maximo") || nombre.hasPrefix("brida") else { continue }
            for modo in ["claro", "oscuro", "tenido"] {
                vista.modo = modo == "tenido" ? .accented : .fullColor
                NSAppearance(named: modo == "claro" ? .aqua : .darkAqua)!.performAsCurrentDrawingAppearance {
                    let dibujo = ImageRenderer(content: FotoWidget(vista: vista, hueco: hueco, tenido: modo == "tenido")
                        .environment(\.colorScheme, modo == "claro" ? .light : .dark))
                    dibujo.scale = 2
                    let datos = dibujo.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                    try! datos!.write(to: URL(fileURLWithPath: fotos).appendingPathComponent("\(nombre)-\(tamano)-\(modo).png"))
                }
            }
        }
    }
    """#

    private static func ejecutar(_ orden: String, _ argumentos: [String]) throws -> String {
        let salida = Pipe(), errores = Pipe(), proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: orden)
        proceso.arguments = argumentos
        proceso.standardOutput = salida
        proceso.standardError = errores
        try proceso.run()
        let texto = String(decoding: try salida.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        proceso.waitUntilExit()
        let fallo = String(decoding: try errores.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(proceso.terminationStatus == 0, "\(argumentos.first ?? orden): \(fallo.suffix(1_500))")
        return texto
    }

    /// Un paquete con la vista de verdad. El tamaño y el modo de color, que solo da macOS, se fijan aquí.
    private static func montar(en raiz: URL) throws -> String {
        let paquete = raiz.appendingPathComponent("W.app/Contents"), recursos = paquete.appendingPathComponent("Resources")
        for carpeta in [paquete.appendingPathComponent("MacOS"), recursos] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        try Data(#"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>prueba.widget</string><key>CFBundleExecutable</key><string>w</string><key>CFBundleDevelopmentRegion</key><string>es</string></dict></plist>"#.utf8)
            .write(to: paquete.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: app.appendingPathComponent("Sources/GestorModelos/Resources/Fuentes"), to: recursos.appendingPathComponent("Fuentes"))
        var vista = try String(contentsOf: app.appendingPathComponent("Sources/BridaWidget/BridaWidget.swift"), encoding: .utf8)
        for (suyo, fijo) in [(#"@Environment(\.widgetFamily) private var familia"#, "var familia: WidgetFamily = .systemSmall"),
                             (#"@Environment(\.widgetRenderingMode) private var modo"#, "var modo: WidgetRenderingMode = .fullColor")] {
            #expect(vista.contains(suyo))
            vista = vista.replacingOccurrences(of: suyo, with: fijo)
        }
        #expect(vista.contains("@main"))
        try Data((vista.components(separatedBy: "@main")[0] + programa).utf8).write(to: raiz.appendingPathComponent("Vista.swift"))
        try Data(principal.utf8).write(to: raiz.appendingPathComponent("main.swift"))
        let binario = paquete.appendingPathComponent("MacOS/w").path
        _ = try ejecutar("/usr/bin/xcrun", ["xcstringstool", "compile", app.appendingPathComponent("Sources/BridaWidget/Localizable.xcstrings").path, "-o", recursos.path])
        _ = try ejecutar("/usr/bin/xcrun", ["--sdk", "macosx", "swiftc", "-target", "arm64-apple-macos27.0", "-swift-version", "6", "-o", binario,
                                          raiz.appendingPathComponent("Vista.swift").path, raiz.appendingPathComponent("main.swift").path,
                                          app.appendingPathComponent("Sources/BridaWidget/AccionesWidgetBrida.swift").path,
                                          app.appendingPathComponent("Sources/GestorModelosCore/Widget/EstadoWidgetBrida.swift").path])
        return binario
    }

    /// Lo que se puede encontrar en un widget, con nombres y cifras de los que aprietan.
    private static func estados(_ aspecto: AspectoBrida, tamano: TamanoTextoBrida = .estandar) -> [(String, EstadoWidgetBrida)] {
        let muse = ModeloWidgetBrida(id: "muse-glimmer-1.5-30b", nombre: "Muse Glimmer 1.5 30B sin censura", motor: "Splash", memoriaGib: 28.7)
        let qwen = ModeloWidgetBrida(id: "qwen4-35b-a3b", nombre: "Qwen4 35B-A3B", motor: "Splash", memoriaGib: 24.1)
        let mistral = ModeloWidgetBrida(id: "mistral-5-nano-95b", nombre: "Mistral 5 Nano 95B", motor: "llama.cpp", memoriaGib: 40.4)
        let largo = ModeloWidgetBrida(id: "x", nombre: "通义千问视觉语言模型旗舰版长上下文增强指令微调版本", motor: "MLX-Serve", memoriaGib: 121.3)
        let gemma = ModeloWidgetBrida(id: "gemma-4-12b", nombre: "Gemma 4 12B", motor: "oMLX", memoriaGib: 13.8)
        // En reposo se dicen dos cifras, que es la línea más larga.
        let enReposo = ModeloWidgetBrida(id: muse.id, nombre: muse.nombre, motor: muse.motor, memoriaGib: 0.9, alUsarGib: 36.4)
        let mistralEnReposo = ModeloWidgetBrida(id: mistral.id, nombre: mistral.nombre, motor: mistral.motor, memoriaGib: 10.4, alUsarGib: 121.3)
        // Las 22:58: con la región de Estados Unidos la hora va en 12 h, que es más larga.
        let noche = Calendar.current.date(bySettingHour: 22, minute: 58, second: 0, of: Date(timeIntervalSince1970: 1_798_300_000))!
        func estado(_ modelos: [ModeloWidgetBrida]?, _ memoria: String, _ descarga: DescargaWidgetBrida? = nil, ultima: Bool = true) -> EstadoWidgetBrida {
            EstadoWidgetBrida(actualizado: noche, modelo: modelos.map { $0.first?.nombre ?? "Ningún modelo cargado" } ?? "Sin dato", memoria: memoria,
                              descarga: descarga?.nombre ?? (modelos == nil ? "Sin dato" : "Sin descarga activa"), descargaActiva: descarga?.enPausa == false,
                              ultimaGeneracion: ultima ? "job" : nil, ultimaFecha: ultima ? noche.addingTimeInterval(-600) : nil,
                              aspecto: AspectoWidgetBrida(aspecto, tamano: tamano), modelos: modelos, descargando: descarga)
        }
        return [
            ("1-un-modelo", estado([enReposo], "68,6 de 128 GB")),
            ("2-dos-y-bajando", estado([muse, qwen], "108,9 de 128 GB", DescargaWidgetBrida(nombre: "Inkling 2 Mini", fraccion: 0.45))),
            ("3-ninguno", estado([], "41,2 de 128 GB", ultima: false)),
            ("4-cerrada", estado([qwen], "38,2 de 128 GB")),
            ("5-lleno", estado([largo, mistralEnReposo, muse, qwen, gemma], "487,6 de 512 GB",
                                DescargaWidgetBrida(nombre: "Nemotron Labs Cascade 3 30B-A3B Instruct", fraccion: 1, enPausa: true))),
            ("6-sin-dato", estado(nil, "Sin dato", ultima: false)),
        ]
    }

    @Test("Cabe en los tres tamaños, en los tres idiomas, con la letra de cada estilo y a cualquier tamaño de letra")
    @MainActor
    func cabeEnTodo() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("widget-dibujado-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let entrada = raiz.appendingPathComponent("estados", isDirectory: true)
        try FileManager.default.createDirectory(at: entrada, withIntermediateDirectories: true)
        let binario = try Self.montar(en: raiz)
        // Los logotipos salen del paquete de la app, con las cajas y la letra del estilo que se dibuja.
        let antes = (LogoProveedor.recursos, TemaActivo.compartido.aspecto)
        defer { (LogoProveedor.recursos, TemaActivo.compartido.aspecto) = antes }
        LogoProveedor.recursos = try #require(Bundle(url: Bundle(for: Vecino.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("GestorModelos_GestorModelos.bundle")))
        #expect(LogoProveedor.imagen(para: "muse-glimmer-1.5-30b") != nil)
        for tema in TemaBrida.allCases {
            TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
            for tamano in TamanoTextoBrida.allCases {
                for (nombre, estado) in Self.estados(AspectoBrida(tema: tema), tamano: tamano) {
                    // Con logotipo en el de fábrica, que es donde se mira; en los demás basta para medir.
                    let completo = tema == .deFabrica || nombre == "2-dos-y-bajando" ? PublicadorWidgetBrida.conLogos(estado) : estado
                    let letra = tamano == .estandar ? "" : "-\(tamano.rawValue)"
                    try JSONEncoder().encode(completo).write(to: entrada.appendingPathComponent("\(tema.rawValue)-\(nombre)\(letra).json"))
                }
            }
        }
        let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]
        for (idioma, region) in [("es", "es_ES"), ("en", "en_US"), ("zh-Hans", "zh_CN")] {
            let fotos = carpeta.map { "\($0)/widget-\(idioma)" }
            if let fotos { try FileManager.default.createDirectory(atPath: fotos, withIntermediateDirectories: true) }
            let lineas = try Self.ejecutar(binario, [entrada.path, fotos ?? "-", "-AppleLanguages", "(\(idioma))", "-AppleLocale", region])
                .split(separator: "\n")
            #expect(lineas.count == TemaBrida.allCases.count * TamanoTextoBrida.allCases.count * 6 * 3, "\(idioma)")
            for linea in lineas {
                let partes = linea.split(separator: " ")
                let (alto, hueco) = (try #require(Double(partes[2])), try #require(Double(partes[3])))
                #expect(alto > 40 && alto <= hueco, "\(idioma): \(linea)")
                #expect(partes[4] == "con-su-letra", "\(idioma): \(linea)")
            }
        }
    }

    @Test("En el pequeño, ninguna línea se queda sin sitio con la letra de ningún estilo", arguments: ["es", "en", "zh-Hans"])
    @MainActor
    func lineasDelPequeno(idioma: String) throws {
        let catalogo = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: Self.app
            .appendingPathComponent("Sources/BridaWidget/Localizable.xcstrings"))) as? [String: Any])
        let textos = try #require(catalogo["strings"] as? [String: [String: Any]])
        func texto(_ clave: String) throws -> String {
            let idiomas = try #require(textos[clave]?["localizations"] as? [String: [String: Any]])
            return try #require((idiomas[idioma]?["stringUnit"] as? [String: Any])?["value"] as? String)
        }
        let hora = idioma == "en" ? "10:58 PM" : "22:58"
        for tema in TemaBrida.allCases {
            let letras = try #require(AspectoWidgetBrida(AspectoBrida(tema: tema)).letras)
            for nombre in [letras.rotulo, letras.lectura] {
                let archivo = nombre == "OpenMonoNerd-Regular" ? "OpenTUIMono-Regular" : nombre
                CTFontManagerRegisterFontsForURL(Self.app.appendingPathComponent("Sources/GestorModelos/Resources/Fuentes/\(archivo).ttf") as CFURL, .process, nil)
            }
            func ancho(_ texto: String, _ letra: String) throws -> CGFloat {
                (texto as NSString).size(withAttributes: [.font: try #require(NSFont(name: letra, size: 11), "\(letra)")]).width
            }
            let lineas = [
                "memoria": try ancho(texto("widget.memoria"), letras.lectura) + 4 + ancho("487,6 GB", letras.rotulo),
                "lo último": try ancho(texto("widget.ultima"), letras.lectura) + 4 + ancho(hora, letras.lectura),
                "bajando": try 16 + ancho(texto("widget.descargas"), letras.lectura) + 4 + ancho("100 %", letras.lectura),
                "de cuándo": try ancho(texto("widget.dato-de").replacingOccurrences(of: "%@", with: hora), letras.lectura),
                "sin descargas": try ancho(texto("widget.descarga.sin-activa"), letras.lectura),
            ]
            for (linea, ancho) in lineas { #expect(ancho <= 126, "\(tema.rawValue) · \(linea): \(ancho) pt") }
        }
    }
}
