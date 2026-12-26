//
//  RejillasTests.swift — ninguna tarjeta es más ancha que su columna, de 900 a 2.560 puntos y con la barra abierta o plegada
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Rejillas de tarjetas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RejillasTests {
    /// Sin las fuentes de Brida se mediría con la del sistema, que es más estrecha.
    init() { _ = FuentesBrida.registrar() }

    private static let ventanas = Array(stride(from: CGFloat(900), through: 2_560, by: 10))
    /// Lo que ocupa la barra lateral con su regla: abierta, estrecha y plegada.
    private static let barras = [Estilo.anchoNavegador + 1, Estilo.anchoNavegadorCompacto + 1, 0]

    private static func en<T>(_ idioma: SeleccionIdiomaApp, _ cuerpo: () throws -> T) rethrows -> T {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        return try RegistroIdiomaActivo.$compartido.withValue(registro, operation: cuerpo)
    }

    @Test("Las columnas caben en su sitio y ninguna baja de su mínimo")
    func columnasQueCaben() {
        // Los mínimos de cada rejilla de tarjetas y cuántas columnas admite.
        let rejillas: [(CGFloat, Int)] = [
            (248, 4), (300, 4), (GaleriaCivitai.anchoMinimoTarjeta, GaleriaCivitai.maximoColumnas), (150, 6), (230, 6), (260, 6),
            (380, 2), (420, 2), (460, 2), (Estilo.anchoPanelIdeal, 2),
        ]
        let espacio = Estilo.espacioTarjeta
        for (minimo, maximo) in rejillas { for barra in Self.barras {
            for ventana in Self.ventanas {
                let util = ventana - barra - 2 * Estilo.margenContenido
                let columnas = RejillaFilasIguales.columnas(ancho: util, minimo: minimo, espacio: espacio, maximo: maximo)
                let columna = RejillaFilasIguales.anchoColumna(ancho: util, columnas: columnas, espacio: espacio)
                #expect(columna >= min(minimo, util) && columna * CGFloat(columnas) + espacio * CGFloat(columnas - 1) <= util + 0.5,
                        "ventana \(ventana), barra \(barra), mínimo \(minimo): \(columnas) columnas de \(columna)")
            }
        } }
    }

    // MARK: Inventario

    /// Un modelo con todo lo que puede ensanchar su tarjeta: nombre largo, modalidad larga y cifra larga.
    private static func fila(cargaManual: Bool, activo: Bool, medida: Bool) -> FilaModelo {
        let modelo = ModeloSnapshot(
            idBackend: "embeddinggemma-2", nombre: "EmbeddingGemma 2 Multimodal Preview", motor: "egemma", servidorPropio: false,
            activo: activo, trabajando: false, ramGib: activo ? 71.7 : nil, usuarios: [], contexto: 1_048_576, vision: false,
            opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [], motores: ["egemma"],
            motorElegido: "egemma", tokS: nil)
        return FilaModelo(
            resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []), modalidades: ["embeddings"],
            memoriaPrevistaGib: 71.7,
            rendimientoPublicado: medida ? RendimientoInventario(
                texto: "98,2 elementos/s", detalle: "Benchmark multimedia · Búsqueda por significado · 02/12/26 11:08", tokS: nil) : nil,
            cargaManual: cargaManual)
    }

    @Test("Ninguna tarjeta del Inventario ensancha su columna, diga lo que diga y en cualquier idioma",
          arguments: [DensidadVistaBrida.compacta, .comoda], [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func tarjetaDelInventario(densidad: DensidadVistaBrida, idioma: SeleccionIdiomaApp) throws {
        let columna: CGFloat = densidad == .comoda ? 300 : 248
        for (manual, activo, medida) in [(false, true, true), (true, false, false), (true, true, true)] {
            for escueta in [true, false] {
                let ancho = try Self.en(idioma) {
                    let tarjeta = TarjetaModelo(
                        fila: Self.fila(cargaManual: manual, activo: activo, medida: medida), claveModalidad: "embeddings",
                        modalidades: PresentacionModalidad.titulo(claves: ["embeddings", "imagen"], vision: true), memoriaTotalGib: 128,
                        densidad: densidad, escueta: escueta,
                        estadoCarga: EstadoCargaModelo(activo: activo, carga: nil),
                        encendido: EncendidoModelo(puedeCargar: true, apaga: ["Explora 2 30B sin censura"], motivo: "Pide 71,7 GB."),
                        abrir: {}, medirVelocidad: {}, arreglo: ("Instalar stable-diffusion.cpp", {}))
                    return try MedidorBrida.medir(tarjeta, ancho: columna, interior: true).width
                }
                #expect(ancho <= columna + 0.5, "\(ancho) pt en \(columna); manual \(manual), activo \(activo), escueta \(escueta)")
            }
        }
    }

    // MARK: Explorador

    @Test("Ninguna tarjeta del Explorador ensancha su columna, tampoco si es otra versión de un modelo que ya se tiene",
          arguments: [DensidadVistaBrida.compacta, .comoda], [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func tarjetaDelExplorador(densidad: DensidadVistaBrida, idioma: SeleccionIdiomaApp) async throws {
        let columna: CGFloat = densidad == .comoda ? 300 : 248
        let respuesta = try #require(try RespuestasDeMuestra(locale: Locale(identifier: idioma.rawValue)).leer("explorar_--json-stdin_hf_buscar"))
        let primero = try #require((try JSONSerialization.jsonObject(with: respuesta) as? [String: Any])?["items"] as? [[String: Any]]).first
        let largo = try #require(primero).merging(["id": "comunidad/NemoTal-Nano-95B-A7B-Thinking-Preview-oQ4e-mtp"]) { $1 }
        var item = try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: largo))
        for mio in [nil, "Explora 2 30B sin censura"] {
            item.otraVersionDe = mio
            let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("tarjeta-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: carpeta); RegistroIdiomaActivo.compartido.restablecer() }
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: carpeta)
            let tarjeta = entorno.raiz { TarjetaHF(item: item, elegida: false, densidad: densidad) {} }
            let ancho = try MedidorBrida.medir(tarjeta, ancho: columna, interior: true).width
            #expect(ancho <= columna + 0.5, "\(ancho) pt en \(columna); versión de \(mio ?? "ninguno")")
        }
    }

    // MARK: La app entera

    private struct Paso { let seccion: String; let ventana: CGFloat; let plegada: Bool; let densidad: DensidadVistaBrida }

    /// Los elementos de la sección que se salen de la ventana por la derecha.
    private static func desbordan(_ paso: Paso, grabadas: RespuestasDeMuestra, carpeta: URL) async throws -> [String] {
        let datos = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta, ejecutor: grabadas)
        for vista in ["inventario", "recomendados", "hf", "civitai", "harnesses"] {
            PreferenciaVista.guardar(modo: .rejilla, densidad: paso.densidad, en: vista, defaults: datos.defaults)
        }
        let seccion = try #require(Seccion.todasPorId[paso.seccion])
        datos.estado.seccion = seccion
        datos.estado.columnas = paso.plegada ? .detailOnly : .all
        if let lista = grabadas.leer("recomendaciones_--json"), let cache = try? JSONDecoder().decode(CacheRecomendaciones.self, from: lista) {
            datos.almacen.origenRecomendados = OrigenRecomendados(
                lector: LectorRecomendadosDoble(valor: cache, fallo: nil), senales: nil, directorio: carpeta)
            await datos.almacen.recomendados.cargarCache()
        }
        await datos.almacen.cargarInventario()
        await datos.almacen.cargarSiHaceFalta(seccion)
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: grabadas))
        if let proveedor = ProveedorCatalogo(rawValue: paso.seccion) {
            await explorador.buscar(proveedor: proveedor, consulta: "", filtros: FiltrosExplorador())
        }
        let escena = EscenaArbol(datos.raiz { ShellView(estado: datos.estado).environment(explorador) }, ancho: paso.ventana, alto: 1_000)
        defer { escena.cerrar() }
        try await escena.asentar(12)
        return try fuera(escena)
    }

    private static func fuera(_ escena: EscenaArbol) throws -> [String] {
        let borde = escena.ventana.frame.maxX + 1
        let marcos = escena.descendientes().compactMap { nodo -> (etiqueta: String, marco: NSRect)? in
            // Un texto suelto se lee en su valor; lo demás, en su etiqueta.
            guard nodo.responds(to: NSSelectorFromString("accessibilityFrame")),
                  let marco = nodo.value(forKey: "accessibilityFrame") as? NSRect, marco.width > 0,
                  let etiqueta = EscenaArbol.texto(nodo, "accessibilityLabel") ?? EscenaArbol.texto(nodo, "accessibilityValue"),
                  !etiqueta.isEmpty else { return nil }
            return (etiqueta, marco)
        }
        try #require(!marcos.isEmpty, "sin marcos no se comprueba nada")
        return marcos.filter { $0.marco.maxX > borde }.map { "\($0.etiqueta.prefix(60)) (\(Int($0.marco.maxX - borde)) pt fuera)" }
    }

    @Test("La comprobación ve una tarjeta que ensancha la última columna, y no se queja de una que cabe")
    func control() async throws {
        func rejilla(fija: Bool) async throws -> [String] {
            let columnas = Array(repeating: GridItem(.flexible(), spacing: 16), count: 4)
            let escena = EscenaArbol(ScrollView { LazyVGrid(columns: columnas) {
                ForEach(0..<4, id: \.self) { indice in
                    Text("Tarjeta \(indice) con una frase que no cabe en su columna").lineLimit(1)
                        .fixedSize(horizontal: fija, vertical: false).frame(maxWidth: .infinity, alignment: .leading)
                }
            } }, ancho: 900, alto: 300)
            defer { escena.cerrar() }
            try await escena.asentar(6)
            return try Self.fuera(escena)
        }
        #expect(try await rejilla(fija: true).count == 1)
        #expect(try await rejilla(fija: false).isEmpty)
    }

    /// Todas las secciones con rejilla con BRIDA_REJILLAS_TODAS=1; siempre, las dos de modelos en sus anchos más apretados.
    @Test("Nada de una rejilla se sale por la derecha de la ventana")
    func appEntera() async throws {
        let todas = ProcessInfo.processInfo.environment["BRIDA_REJILLAS_TODAS"] != nil
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("rejillas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        let grabadas = try RespuestasDeMuestra(locale: Locale(identifier: "es"))
        let secciones = todas ? Seccion.todas.map(\.id) : ["inventario", "recomendados"]
        let ventanas: [CGFloat] = todas ? [900, 1_100, 1_280, 1_440, 1_728, 2_048, 2_560] : [900, 1_440]
        for seccion in secciones {
            for ventana in ventanas {
                for plegada in todas ? [false, true] : [false] {
                    for densidad in todas && ["inventario", "recomendados", "hf"].contains(seccion)
                        ? [DensidadVistaBrida.compacta, .comoda] : [.compacta] {
                        let fuera = try await Self.desbordan(
                            Paso(seccion: seccion, ventana: ventana, plegada: plegada, densidad: densidad), grabadas: grabadas, carpeta: carpeta)
                        #expect(fuera.isEmpty, "\(seccion) a \(Int(ventana)), barra \(plegada ? "plegada" : "abierta"), \(densidad): \(fuera.prefix(4))")
                    }
                }
            }
        }
    }
}
