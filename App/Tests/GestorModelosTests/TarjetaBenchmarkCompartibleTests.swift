import AppKit
import CoreText
import Foundation
import GestorModelosCore
import ImageIO
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tarjeta compartible", .estadoCompartidoEnSerie)
@MainActor
struct TarjetaBenchmarkCompartibleTests {
    private func ejecucion() throws -> EjecucionBenchmark {
        let historial = try JSONDecoder().decode(
            RespuestaHistorialBenchmark.self,
            from: Data(SemillaCapturaBarra.comparacionBenchmark.utf8))
        return try #require(historial.ejecuciones.first)
    }

    private func receta(loras: String = "[]") throws -> RecetaGenerar {
        try JSONDecoder().decode(RecetaGenerar.self, from: Data("""
        {
          "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
          "modelo": {"id": "org/DreamShaper8_pruned.safetensors"},
          "loras": \(loras),
          "prompt": "gato secreto",
          "parametros": {"ancho": 512, "alto": 512}
        }
        """.utf8))
    }

    private func loras(_ json: String) throws -> [LoRaGeneracion] {
        try JSONDecoder().decode([LoRaGeneracion].self, from: Data(json.utf8))
    }

    private var lorasLargas: String {
        """
        [{"id": "loras/estilo/Detalle-Extremo-Piel-Realista-Version-Final.safetensors"},
         {"id": "loras/iluminacion/Estudio-Suave-Calido-Con-Contraste-Alto.safetensors"},
         {"id": "loras/textura/Grano-Fino-Pelicula-Antigua-2026.safetensors"}]
        """
    }

    @Test("La proyección de benchmark usa solo metadatos y no contiene secretos ni rutas")
    func proyeccionPublica() throws {
        let tarjeta = DatosTarjetaCompartible(ejecucion: try ejecucion())
        #expect(tarjeta.campos.contains { $0.id == "modelo" })
        #expect(tarjeta.campos.contains { $0.id == "motor" })
        #expect(tarjeta.campos.contains { $0.id == "hardware" })
        #expect(tarjeta.campos.contains { $0.id == "tok_s" })
        #expect(tarjeta.prompt == nil)
        let valores = tarjeta.campos.map(\.valor).joined(separator: " ")
        #expect(!valores.contains("/Users/"))
        #expect(!valores.contains("/Volumes/"))
        #expect(!valores.localizedCaseInsensitiveContains("bearer"))
        #expect(!valores.localizedCaseInsensitiveContains("token="))
    }

    @Test("La protección omite rutas, cuentas y credenciales sin ocultar identificadores públicos")
    func filtraMetadatosPrivados() {
        for dato in [
            "/Users/persona/modelo.gguf",
            "~/Library/Keychains/login.keychain-db",
            "C:\\Users\\persona\\modelo.gguf",
            "https://example.test/modelo",
            "persona@example.test",
            "Bearer credencial-falsa",
            "access_token=credencial-falsa",
            "sk_0123456789abcdef01234567",
            "sk-proj-0123456789abcdef01234567",
            "hf_0123456789abcdef01234567",
            "xoxb-0123456789abcdef01234567",
        ] {
            #expect(DatosTarjetaCompartible.valorSeguro(dato) == nil, "Se filtró: \(dato)")
        }
        #expect(DatosTarjetaCompartible.valorSeguro("Qwen/Qwen3-8B") == "Qwen/Qwen3-8B")
    }

    @Test("Estudio conserva el nombre de la LoRA sin exponer su ruta")
    func loraDeEstudio() throws {
        let entrada = EntradaGaleria(
            id: "ultima", carpeta: URL(fileURLWithPath: "/tmp/bench02"), receta: try receta(
                loras: #"[{"id": "loras/estilo/Detalle.safetensors"}]"#),
            imagen: URL(fileURLWithPath: "/tmp/bench02.png"))
        let tarjeta = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(entrada: entrada))
        let campo = try #require(tarjeta.campos.first { $0.id == "loras" })
        #expect(campo.valor == "Detalle.safetensors")
    }

    @Test("Estudio y Galería muestran la misma resolución, LoRAs y modelo para la misma generación")
    func mismaProyeccionEnEstudioYGaleria() throws {
        let receta = try receta(loras: #"[{"id": "loras/estilo/Detalle.safetensors"}]"#)
        let entrada = EntradaGaleria(id: "ultima", carpeta: URL(fileURLWithPath: "/tmp/bench02"),
                                     receta: receta, imagen: URL(fileURLWithPath: "/tmp/bench02.png"))
        let elemento = ElementoGaleria(jobId: "ultima", tipo: "imagen", motorId: "comfyui",
                                       carpeta: "/tmp/bench02", salidas: [],
                                       loras: try loras(#"[{"id": "loras/estilo/Detalle.safetensors"}]"#),
                                       receta: receta, benchmark: false)
        let desdeEstudio = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(entrada: entrada))
        let desdeGaleria = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(elemento: elemento))
        for id in ["resolucion", "loras", "modelo", "motor"] {
            let a = desdeEstudio.campos.first { $0.id == id }?.valor
            let b = desdeGaleria.campos.first { $0.id == id }?.valor
            #expect(a == b, "Campo \(id) difiere: \(a ?? "–") frente a \(b ?? "–")")
        }
        #expect(desdeGaleria.campos.first { $0.id == "resolucion" }?.valor == "512×512")
        #expect(desdeGaleria.titulo == NombreModelo.presentable("DreamShaper8_pruned.safetensors"))
    }

    @Test("Las LoRAs largas no se cortan en los metadatos y la tarjeta las ajusta con elipsis")
    func lorasCompletasEnMetadatos() throws {
        let elemento = ElementoGaleria(jobId: "larga", tipo: "imagen", motorId: "comfyui",
                                       carpeta: "/tmp/bench02", salidas: [],
                                       loras: try loras(lorasLargas), receta: try receta(), benchmark: false)
        let datos = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(elemento: elemento))
        let valor = try #require(datos.campos.first { $0.id == "loras" }?.valor)
        #expect(valor == "Detalle-Extremo-Piel-Realista-Version-Final.safetensors, Estudio-Suave-Calido-Con-Contraste-Alto.safetensors, Grano-Fino-Pelicula-Antigua-2026.safetensors")
        #expect(datos.metadatos.contains("Grano-Fino-Pelicula-Antigua-2026.safetensors"))
        let primitivas = DisposicionTarjetaBenchmark.primitivas(datos: datos, campos: datos.campos,
                                                                incluirImagen: false, prompt: nil)
        for case let .texto(linea, origen, _) in primitivas {
            #expect(origen.x + DisposicionTarjetaBenchmark.anchoTexto(linea) <= 1144.5)
        }
    }

    @Test("El diseño no desborda en el peor caso: con y sin miniatura, prompt largo y todos los campos")
    func layoutSinDesbordes() throws {
        let largo = String(repeating: "Prompt muy largo con muchas palabras para forzar el ajuste en dos líneas ", count: 8)
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("bench02-miniatura-\(UUID().uuidString).png")
        try pngDeMuestra().write(to: png)
        defer { try? FileManager.default.removeItem(at: png) }
        let sinImagen = ProyeccionGeneracionBenchmark(elemento: ElementoGaleria(
            jobId: "peor", tipo: "imagen", motorId: "comfyui", carpeta: "/tmp/bench02", salidas: [],
            loras: try loras(lorasLargas), receta: try receta(), benchmark: false))
        let conImagen = ProyeccionGeneracionBenchmark(
            id: sinImagen.id, modelo: sinImagen.modelo, motor: sinImagen.motor, loras: sinImagen.loras,
            cuantizacion: sinImagen.cuantizacion, resolucion: sinImagen.resolucion, duracionS: sinImagen.duracionS,
            memoriaPicoGib: sinImagen.memoriaPicoGib, imagen: png, prompt: largo)
        let campos = DatosTarjetaCompartible(generacion: sinImagen).campos.map {
            CampoTarjetaBenchmark(id: $0.id, titulo: $0.titulo, valor: $0.valor + " valor muy largo para la columna")
        }
        let casos: [(DatosTarjetaCompartible, Bool, CGFloat)] = [
            (DatosTarjetaCompartible(generacion: sinImagen), false, 1200),
            (DatosTarjetaCompartible(generacion: conImagen), true, 800),
        ]
        for (datos, incluirImagen, anchoZona) in casos {
            let primitivas = DisposicionTarjetaBenchmark.primitivas(
                datos: datos, campos: campos, incluirImagen: incluirImagen, prompt: largo)
            for case let .texto(linea, origen, _) in primitivas {
                #expect(origen.x >= 56 - 0.5)
                #expect(origen.x + DisposicionTarjetaBenchmark.anchoTexto(linea) <= anchoZona - 56 + 0.5)
                #expect(origen.y > 0 && origen.y < DisposicionTarjetaBenchmark.alto)
            }
        }
    }

    private func pngDeMuestra() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test("SVG usa contornos de glifo, sin texto de fuente, y escapa los metadatos")
    func svgFielSinFuentes() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucion())
        let campos = [CampoTarjetaBenchmark(id: "modelo", titulo: "Modelo", valor: "A < B & C")]
        let svg = ExportadorTarjetaBenchmark.svg(datos: datos, campos: campos, incluirImagen: false, prompt: nil)
        #expect(!svg.contains("<text"))
        #expect(svg.contains("<path"))
        #expect(svg.contains("A &lt; B &amp; C"))
        #expect(svg.contains("viewBox=\"0 0 1200 675\""))
    }

    @Test("El SVG vuelve a sanear campos aunque el llamador entregue metadatos privados")
    func svgSaneaCampos() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucion())
        let campos = [CampoTarjetaBenchmark(id: "modelo", titulo: "Modelo", valor: "/Users/persona/secreto.gguf")]
        let svg = ExportadorTarjetaBenchmark.svg(datos: datos, campos: campos, incluirImagen: false, prompt: nil)
        #expect(!svg.contains("/Users/persona"))
        #expect(svg.contains("Sin dato"))
    }

    @Test("El prompt solo entra en la tarjeta si el usuario lo elige")
    func promptSoloSiSeElige() throws {
        let datos = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(elemento: ElementoGaleria(
            jobId: "p", tipo: "imagen", motorId: "comfyui", carpeta: "/tmp/bench02", salidas: [],
            loras: [], receta: try receta(), benchmark: false)))
        let sin = ExportadorTarjetaBenchmark.svg(datos: datos, campos: datos.campos, incluirImagen: false, prompt: nil)
        let con = ExportadorTarjetaBenchmark.svg(datos: datos, campos: datos.campos, incluirImagen: false, prompt: "gato")
        #expect(con.components(separatedBy: "<path").count > sin.components(separatedBy: "<path").count)
        #expect(!sin.contains("PROMPT"))
    }

    @Test("PNG de alta resolución con la lista completa de campos en sus metadatos")
    func pngAltaResolucionYMetadatos() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucion())
        let png = try ExportadorTarjetaBenchmark.png(datos: datos, campos: datos.campos,
                                                     incluirImagen: false, prompt: nil)
        let bitmap = try #require(NSBitmapImageRep(data: png))
        #expect(bitmap.pixelsWide == 2400)
        #expect(bitmap.pixelsHigh == 1350)
        let fuente = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let propiedades = try #require(CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any])
        let png32 = try #require(propiedades[kCGImagePropertyPNGDictionary] as? [CFString: Any])
        let descripcion = try #require(png32[kCGImagePropertyPNGDescription] as? String)
        #expect(descripcion.contains("Modelo: "))
    }

    @Test("El texto de hardware omite lo ausente: sin chip ni memoria no hay texto, nunca una cadena vacía")
    func hardwareAusente() {
        #expect(DatosTarjetaCompartible.hardwareTexto(chip: nil, ramGib: nil, nucleos: nil) == nil)
        #expect(DatosTarjetaCompartible.hardwareTexto(chip: "", ramGib: nil, nucleos: nil) == nil)
        #expect(DatosTarjetaCompartible.hardwareTexto(chip: "  ", ramGib: nil, nucleos: nil) == nil)
        let completo = DatosTarjetaCompartible.hardwareTexto(chip: "Apple M4 Max", ramGib: 128, nucleos: 16)
        #expect(completo?.hasPrefix("Apple M4 Max · 16 núcleos · ") == true)
        #expect(completo?.hasSuffix("RAM") == true)
    }

    /// Ejecución del fixture sin chip ni RAM declarados (el caso real).
    private func ejecucionSinHardware() throws -> EjecucionBenchmark {
        let json = SemillaCapturaBarra.comparacionBenchmark
            .replacingOccurrences(of: "\"chip\"", with: "\"chip_retirado\"")
            .replacingOccurrences(of: "\"ram_gib\"", with: "\"ram_retirado\"")
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: Data(json.utf8))
        return try #require(historial.ejecuciones.first)
    }

    @Test("Sin dato propio ni sondeo, el campo Hardware nace sin marcar")
    func hardwareSinFuenteNoSeMarca() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucionSinHardware(), hardwareLocal: { nil })
        let hardware = try #require(datos.campos.first { $0.id == "hardware" })
        #expect(hardware.valor == "Sin dato")
        #expect(!CompositorTarjetaBenchmark.seleccionInicial(datos).contains("hardware"))
    }

    @Test("Sin dato propio, el sondeo local rellena Hardware y el campo nace marcado")
    func hardwareDelSondeoSeMarca() throws {
        let local = HardwareLocal(chip: "Apple M4 Max", ramGib: 128, nucleosRendimiento: 12, nucleosEficiencia: 4)
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucionSinHardware(), hardwareLocal: { local })
        let hardware = try #require(datos.campos.first { $0.id == "hardware" })
        #expect(hardware.valor.hasPrefix("Apple M4 Max · 16 núcleos · "))
        #expect(hardware.valor.hasSuffix("RAM"))
        #expect(CompositorTarjetaBenchmark.seleccionInicial(datos).contains("hardware"))
    }

    @Test("Si la ejecución declara su hardware, prevalece sobre el sondeo local")
    func hardwareDeLaEjecucionPrevalece() throws {
        let json = SemillaCapturaBarra.comparacionBenchmark
            .replacingOccurrences(of: "\"job_id\"", with: "\"chip\": \"Apple M2 Pro\", \"ram_gib\": 32, \"job_id\"")
        let historial = try JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: Data(json.utf8))
        let ejecucion = try #require(historial.ejecuciones.first)
        let local = HardwareLocal(chip: "Apple M4 Max", ramGib: 128, nucleosRendimiento: 12, nucleosEficiencia: 4)
        let datos = DatosTarjetaCompartible(ejecucion: ejecucion, hardwareLocal: { local })
        let hardware = try #require(datos.campos.first { $0.id == "hardware" })
        #expect(!hardware.valor.contains("M4 Max"))
    }

    @Test("Las LoRAs visibles: todas hasta tres líneas; a partir de cuatro, dos y «+N»")
    func lorasVisiblesHastaTresLineas() {
        #expect(DisposicionTarjetaBenchmark.lineasLoras(["a.safetensors"]) == ["a.safetensors"])
        #expect(DisposicionTarjetaBenchmark.lineasLoras(["a", "b", "c"]) == ["a", "b", "c"])
        #expect(DisposicionTarjetaBenchmark.lineasLoras(["a", "b", "c", "d"]) == ["a", "b", "+2"])
        #expect(DisposicionTarjetaBenchmark.lineasLoras(["a", "b", "c", "d", "e"]) == ["a", "b", "+3"])
    }

    @Test("La tarjeta visible dibuja cada LoRA con su línea y el «+N» cuando hay más de tres")
    func lorasVisiblesEnLaTarjeta() throws {
        let lista = ["loras/a/Detalle-Extremo-Piel-Realista.safetensors", "loras/b/Estudio-Suave-Calido.safetensors",
                     "loras/c/Grano-Fino-Pelicula-Antigua.safetensors", "loras/d/Textura-Papel-Viejo.safetensors"]
        let loras = try JSONDecoder().decode([LoRaGeneracion].self, from: Data("""
        [{"id":"\(lista[0])"},{"id":"\(lista[1])"},{"id":"\(lista[2])"},{"id":"\(lista[3])"}]
        """.utf8))
        let elemento = ElementoGaleria(jobId: "cuatro", tipo: "imagen", motorId: "comfyui", carpeta: "/tmp/bench02",
                                       salidas: [], loras: loras, receta: try receta(), benchmark: false)
        let datos = DatosTarjetaCompartible(generacion: ProyeccionGeneracionBenchmark(elemento: elemento))
        let campo = try #require(datos.campos.first { $0.id == "loras" })
        #expect(campo.lista == ["Detalle-Extremo-Piel-Realista.safetensors", "Estudio-Suave-Calido.safetensors",
                                "Grano-Fino-Pelicula-Antigua.safetensors", "Textura-Papel-Viejo.safetensors"])
        #expect(datos.metadatos.contains("Textura-Papel-Viejo.safetensors"))
        // Lo que se dibuja en la tarjeta: dos nombres y «+2», con la lista completa en metadatos.
        #expect(DisposicionTarjetaBenchmark.lineasLoras(campo.lista)
            == ["Detalle-Extremo-Piel-Realista.safetensors", "Estudio-Suave-Calido.safetensors", "+2"])
    }

    @Test("El compositor cabe en la hoja de 1100×800: altura intrínseca y acciones dentro")
    func compositorCabeEn1100x800() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucion())
        // La hoja de MarcoCapa en 1100×800: 86 % del alto, menos 24 pt de margen a cada lado.
        let altoUtil = (800 * 0.86) - Estilo.espacioSeccion * 2
        let vista = CompositorTarjetaBenchmark(datos: datos) {}
            .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
            .frame(width: CompositorTarjetaBenchmark.anchoHoja - Estilo.espacioSeccion * 2)
            .fixedSize(horizontal: false, vertical: true)
        let renderizado = ImageRenderer(content: vista)
        renderizado.scale = 1
        let imagen = try #require(renderizado.nsImage)
        #expect(imagen.size.height <= altoUtil, "Altura \(imagen.size.height) > \(altoUtil): las acciones quedarían fuera")
    }

    @Test("La hoja real de Brida muestra la tarjeta completa en 1100×800, 1440×800 y 1920×800")
    func hojaRealCabeEnVentana() throws {
        let datos = DatosTarjetaCompartible(ejecucion: try ejecucion())
        for ancho in [1100, 1440, 1920] as [CGFloat] {
            let superposiciones = SuperposicionesBrida()
            superposiciones.mostrar(.init(id: UUID(), tipo: .hoja, titulo: "Tarjeta para compartir",
                                          contenido: AnyView(CompositorTarjetaBenchmark(datos: datos) {}),
                                          cerrar: {}, animar: false,
                                          anchoMaximo: CompositorTarjetaBenchmark.anchoHoja), en: nil)
            let vista = CapaSuperposiciones()
                .environment(superposiciones)
                .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
                .frame(width: ancho, height: 800)
            let renderizado = ImageRenderer(content: vista)
            renderizado.scale = 1
            let imagen = try #require(renderizado.nsImage)
            #expect(imagen.size == NSSize(width: ancho, height: 800))
        }
    }

    @Test("El intent solo apunta al compositor de X con el texto solicitado")
    func intentX() throws {
        let url = try #require(URLCompartirBenchmarkX.intent(texto: "Modelo A · 28 tok/s"))
        let componentes = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(componentes.scheme == "https")
        #expect(componentes.host == "x.com")
        #expect(componentes.path == "/intent/post")
        #expect(componentes.queryItems?.first(where: { $0.name == "text" })?.value == "Modelo A · 28 tok/s")
    }
}

// portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
