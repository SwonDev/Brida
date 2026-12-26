//
//  RemateDetalleTests.swift — lo que el ojo nota: márgenes, alineaciones, letra entera y cargas con la forma real
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Remate fino de la interfaz", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RemateDetalleTests {
    init() { _ = FuentesBrida.registrar() }

    @MainActor private final class Marcos { var de: [String: CGRect] = [:] }

    private struct Fila: Identifiable { let id: Int }

    private static func anotar<V: View>(_ vista: V, _ nombre: String, en marcos: Marcos) -> some View {
        vista.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("medida")) } action: { marcos.de[nombre] = $0 }
    }

    private static func con(_ tema: TemaBrida, _ cuerpo: () throws -> Void) rethrows {
        let anterior = TemaActivo.compartido.aspecto
        TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
        defer { TemaActivo.compartido.aspecto = anterior }
        try cuerpo()
    }

    private static func conLetra(_ tamano: Estilo.TamanoTexto, _ cuerpo: () throws -> Void) rethrows {
        let anterior = Estilo.tamanoActual
        Estilo.tamanoActual = tamano
        defer { Estilo.tamanoActual = anterior }
        try cuerpo()
    }

    // MARK: Tablas y cajas

    @Test("Una lista suelta mide lo que las cajas de al lado y su texto entra por dentro", arguments: TemaBrida.allCases)
    func planoConElMargenDeLasCajas(tema: TemaBrida) throws {
        try Self.con(tema) {
            let marcos = Marcos()
            _ = try MedidorBrida.medir(VStack(alignment: .leading, spacing: 0) {
                Self.anotar(ListaBrida([Fila(id: 1), Fila(id: 2)]) { fila in
                    Self.anotar(Color.clear.frame(height: 20), "fila\(fila.id)", en: marcos)
                }, "lista", en: marcos)
                PanelBrida { Self.anotar(Color.clear.frame(height: 20), "panel", en: marcos) }
            }.coordinateSpace(name: "medida"), ancho: 600)
            let lista = try #require(marcos.de["lista"]), fila = try #require(marcos.de["fila1"])
            let panel = try #require(marcos.de["panel"])
            #expect(lista.minX == 0 && lista.width == 600, "\(tema.rawValue): la lista ocupa \(lista)")
            #expect(fila.minX == panel.minX && fila.maxX == panel.maxX,
                    "\(tema.rawValue): el texto de la lista, en \(fila.minX), y el de la caja, en \(panel.minX)")
        }
    }

    @Test("Dentro de una caja, una lista no añade otro plano")
    func sinPlanoAnidado() throws {
        let marcos = Marcos()
        _ = try MedidorBrida.medir(PanelBrida {
            Self.anotar(ListaBrida([Fila(id: 1)]) { _ in
                Self.anotar(Color.clear.frame(height: 20), "fila", en: marcos)
            }, "lista", en: marcos)
        }.coordinateSpace(name: "medida"), ancho: 600)
        #expect(marcos.de["fila"]?.minX == marcos.de["lista"]?.minX)
        #expect(marcos.de["fila"]?.width == marcos.de["lista"]?.width)
    }

    // MARK: Iconos

    @Test("Un icono junto a un texto va centrado con sus mayúsculas, con cualquier letra",
          arguments: Estilo.TamanoTexto.allCases)
    func iconoCentrado(tamano: Estilo.TamanoTexto) throws {
        try Self.conLetra(tamano) {
            let marcos = Marcos()
            _ = try MedidorBrida.medir(HStack(alignment: .firstTextBaseline, spacing: 8) {
                Self.anotar(IconoPixel(.casillaMarcada), "icono", en: marcos)
                Text("Ajustes").font(Estilo.cuerpo)
                Self.anotar(Color.clear.frame(width: 4, height: 0), "base", en: marcos)
            }.coordinateSpace(name: "medida"), ancho: 300)
            let icono = try #require(marcos.de["icono"]), base = try #require(marcos.de["base"])
            let mayuscula = Estilo.nsFuente(.cuerpo, tamano: tamano).capHeight
            #expect(abs(icono.midY - (base.minY - mayuscula / 2)) <= 1,
                    "el centro del icono está en \(icono.midY) y el de las mayúsculas en \(base.minY - mayuscula / 2)")
        }
    }

    // MARK: Letra grande

    @Test("El cuadro de escribir nunca corta su texto, aunque le falte sitio",
          arguments: Estilo.TamanoTexto.allCases)
    func cuadroEntero(tamano: Estilo.TamanoTexto) throws {
        try Self.conLetra(tamano) {
            let marcos = Marcos()
            // La disposición del Asistente: el cuadro entre dos zonas que quieren todo el alto.
            _ = try MedidorBrida.medir(VStack(spacing: 0) {
                Color.clear.frame(maxHeight: .infinity)
                Self.anotar(CampoMultilineaBrida("Pregunta o pide lo que quieras", texto: .constant("")) {}, "cuadro", en: marcos)
                Color.clear.frame(maxHeight: .infinity)
            }.frame(height: 120).coordinateSpace(name: "medida"), ancho: 500)
            let letra = Estilo.nsMono(13), renglon = ceil(letra.ascender - letra.descender)
            let cuadro = try #require(marcos.de["cuadro"])
            #expect(cuadro.height >= renglon + 2 * Estilo.espacioControl, "\(cuadro.height) para un renglón de \(renglon)")
        }
    }

    @Test("El globo de ayuda crece con su texto: ninguna línea se sale de la caja", arguments: TemaBrida.allCases)
    func globoEntero(tema: TemaBrida) throws {
        try Self.con(tema) {
            func globo(_ texto: String) -> CGSize { NSHostingView(rootView: VistaTooltipBrida(texto: texto)).fittingSize }
            let linea = globo("Más"), largo = globo(Array(repeating: "palabra", count: 24).joined(separator: " "))
            let margen: CGFloat = 10
            #expect(largo.width <= GestorTooltipBrida.anchoMaximo + 16 && largo.width > linea.width)
            #expect(largo.height - margen >= 3 * (linea.height - margen) * 0.9, "\(largo) frente a \(linea) de una línea")
        }
    }

    // MARK: Barras de desplazamiento

    @Test("La barra de una lista de borde a borde corre por el margen y no estrecha el contenido")
    func barraEnElMargen() throws {
        let marcos = Marcos()
        _ = try MedidorBrida.medir(ScrollView {
            Self.anotar(Color.clear.frame(height: 900).frame(maxWidth: .infinity), "contenido", en: marcos)
        }
        .barrasEnMargenBrida()
        .frame(height: 200)
        .padding(Estilo.espacioSeccion)
        .coordinateSpace(name: "medida"), ancho: 500)
        let contenido = try #require(marcos.de["contenido"])
        #expect(contenido.minX == Estilo.espacioSeccion && contenido.maxX == 500 - Estilo.espacioSeccion, "\(contenido)")
        #expect(ScrollerBrida.barraEnMargen <= Estilo.espacioGrupo, "cabe en el margen más estrecho que se usa")
    }

    // MARK: Cargas

    @Test("La caja de los cargados mide lo mismo antes y después de saber cuánto cabe")
    func cargadosNoCrecen() throws {
        let marcha = ModelosEnMarcha(capturado: nil, modelos: [
            ModeloEnMarcha(id: "a", nombre: "Qwen4", motor: "Splash", memoriaGib: 36.2, contexto: nil, desde: nil, trabajando: false,
                           instancias: [], puerto: nil, tipo: nil)])
        func alto(_ gib: Double?, leyendo: Bool) throws -> CGFloat {
            try MedidorBrida.medir(ResumenEnMarchaVista(enMarcha: marcha, paraModelosGib: gib, leyendoCapacidad: leyendo,
                                                        nombre: \.nombre, abrir: { _ in }), ancho: 900).height
        }
        #expect(try alto(nil, leyendo: true) == alto(93, leyendo: false))
    }

    @Test("La carga del Inventario y de Recomendados pregunta por el mismo modo que su vista")
    func formaDeLaCarga() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        for (archivo, parametro) in [("VistaInventario.swift", "modoInventario: modo)"), ("VistaRecomendados.swift", "modoRecomendados: modo)")] {
            let codigo = try String(contentsOf: raiz.appendingPathComponent(archivo), encoding: .utf8)
            #expect(codigo.contains(parametro), "\(archivo)")
        }
        #expect(FormaEsqueleto.deSeccion("inventario") == .inventario)
        #expect(FormaEsqueleto.deSeccion("civitai") == .civitai)
        #expect(FormaEsqueleto.deSeccion("galeria") == .galeriaRejilla)
    }

    /// Los huecos salían de una tarjeta y cruzaban a otra durante más de un segundo: el pulso animaba también la
    /// colocación, que llega un reparto después. Se dibuja mientras late y se compara cada momento con el primero ya
    /// colocado: puede cambiar lo fuerte que se ve un hueco, no dónde está.
    @Test("Mientras late, ningún hueco de la carga cambia de sitio",
          arguments: [FormaEsqueleto.civitai, .inventario, .almacenamiento])
    func huecosQuietos(forma: FormaEsqueleto) async throws {
        let host = NSHostingView(rootView: EsqueletoBrida(forma: forma, seccion: "la galería")
            .environment(\.reducirMovimientoBrida, false)
            .padding(20).frame(width: 1_000, height: 700).background(Color.white).environment(\.colorScheme, .light))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 700)
        let ventana = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1_000, height: 700), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderBack(nil)
        defer { ventana.contentView = nil; ventana.close() }

        /// Los puntos con tinta, a un cuarto de tamaño.
        func huecos() throws -> [Bool] {
            let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: mapa)
            let paso = mapa.pixelsWide / 250
            return stride(from: 0, to: mapa.pixelsHigh, by: paso).flatMap { y in
                stride(from: 0, to: mapa.pixelsWide, by: paso).map { x in (mapa.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.975 }
            }
        }
        var tomas: [[Bool]] = []
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(150))
            tomas.append(try huecos())
        }
        let final = try #require(tomas.last)
        #expect(final.contains(true))
        for (indice, toma) in tomas.enumerated() {
            let distintos = zip(toma, final).count { $0 != $1 }
            #expect(distintos < final.count / 200, "a los \((indice + 1) * 150) ms hay \(distintos) puntos en otro sitio")
        }
    }

    @Test("Las primeras miniaturas están listas antes de enseñar la rejilla, y un disco lento no la retiene")
    func precargaDeLaGaleria() async throws {
        let imagen = try #require(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        let elementos = (0..<PrecargaGaleria.primeras + 4).map { indice in
            ElementoGaleria(jobId: "precarga-\(indice)", tipo: "imagen",
                            miniatura: MiniaturaGeneracion(ruta: "/no/existe/precarga-\(indice).png"))
        }
        let clave = { (indice: Int) in MiniaturaRutaGaleria.clave(URL(fileURLWithPath: "/no/existe/precarga-\(indice).png")) }
        await PrecargaGaleria.preparar(elementos, espera: .seconds(5)) { _, _ in imagen }
        #expect((0..<PrecargaGaleria.primeras).allSatisfy { CacheMiniaturasGeneracion.imagen(clave($0)) != nil })
        #expect(CacheMiniaturasGeneracion.imagen(clave(PrecargaGaleria.primeras)) == nil, "las que no se ven no se adelantan")

        let lento = ElementoGaleria(jobId: "lento", tipo: "imagen", miniatura: MiniaturaGeneracion(ruta: "/no/existe/lento.png"))
        let reloj = ContinuousClock(), inicio = reloj.now
        await PrecargaGaleria.preparar([lento], espera: .milliseconds(50)) { _, _ in Thread.sleep(forTimeInterval: 2); return nil }
        #expect(reloj.now - inicio < .seconds(1.5))
    }
}
