import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

private actor EjecutorGrafoCapturas: EjecutorBackend {
    private let respuestas: [Data]

    init(_ respuestas: [Data]) { self.respuestas = respuestas }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard let datos = respuestas.first else {
            throw NSError(domain: "R360", code: 5, userInfo: [NSLocalizedDescriptionKey: "Sin respuesta de captura"])
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

@Suite("Capturas fuera de pantalla", .serialized, .estadoCompartidoEnSerie)
struct FichaOffscreenCapturasTests {
    private enum Escena: String {
        case instalada = "ficha-instalada"
        case hf = "hf-sin-instalar-compatibilidad"
        case grafoVacio = "relaciones-vacias"
        case grafoError = "relaciones-error"
    }

    @MainActor
    private struct ContextoCaptura {
        let fila: FilaModelo
        let itemHF: ItemCatalogo
        let idGrafo: String
        let origen: IdFichaUniversal
        let estadoVacio: EstadoGrafoFicha
        let estadoError: EstadoGrafoFicha
        let defaults: UserDefaults
        let preferencias: PreferenciasApp
        let estadoSecciones: EstadoSecciones
        let descargas: AlmacenDescargas
        let panel: PanelGlobal
        let favoritos: AlmacenFavoritos
        let superposiciones: SuperposicionesBrida
        let idioma: IdiomaApp
        let almacen: AlmacenApp
        let actualizaciones: AlmacenActualizaciones
        let comparador: ComparadorModelosAlmacen
        let ventanas: GestorVentanasFicha
        let servicios: AlmacenServicios
        let explorador: AlmacenExplorador
    }

    private struct Tamano {
        let nombre: String
        let ancho: Int
        let alto: Int
    }

    private struct Apariencia {
        let nombre: String
        let esquema: ColorScheme
    }

    @Test("Captura ficha instalada, HF compatible y estados del grafo")
    @MainActor
    func capturasFichaR360() async throws {
        guard ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_R360"] == "1",
              let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_R360_DIR"] else { return }

        TemaActivo.compartido.tema = .brida
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults)
        let estadoSecciones = EstadoSecciones(defaults: defaults)
        let descargas = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                         firmador: FirmadorFalsoBrida())
        let panel = PanelGlobal()
        let directorioTemporal = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"]))
            .appending(path: "favoritos-r360", directoryHint: .isDirectory)
        let favoritos = AlmacenFavoritos(directorio: directorioTemporal)
        let superposiciones = SuperposicionesBrida()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"))
        let respuestaRetencion = Data(#"{"version_contrato":1,"error":null,"por_defecto":{"gracia_s":30,"gracia_sin_envoltorio_s":300,"reposo_servicio_min":30},"modelos":{}}"#.utf8)
        let respuestaActualizaciones = Data(#"{"version_contrato":1,"estado":"ok","error":null,"desde_cache":true,"capturado":null,"modelos":[],"resumen":{"al_dia":0,"actualizacion":0,"sin_origen":0,"otros":0},"red":{"usa":false,"proveedores":[]},"lee_llavero":false,"aviso":null,"proximo_permitido":null}"#.utf8)
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            if case .retencion = orden {
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: respuestaRetencion))
            }
            if case .actualizaciones = orden {
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: respuestaActualizaciones))
            }
            return nil
        })
        let almacen = AlmacenApp(
            cliente: cliente,
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: Date.init,
            firmador: FirmadorFalsoBrida()
        )
        let modelo = ModeloSnapshot(
            idBackend: "Qwen/Qwen3.5-9B", nombre: "Qwen3.5 9B",
            motor: "mlx", servidorPropio: true, activo: true, trabajando: false,
            ramGib: 8.2, usuarios: ["Codex"], contexto: 32_768, vision: false,
            opcionesContexto: [8_192, 32_768], razonamiento: "high", razonamientoForzar: false,
            nivelesRazonamiento: [["low", "high"]], motores: ["mlx", "llama.cpp"],
            motorElegido: "mlx", tokS: 78
        )
        let fila = FilaModelo(modelo: modelo, medicion: nil)
        almacen.inventario.valor = [fila]

        let actualizaciones = AlmacenActualizaciones(cliente: cliente, firmador: FirmadorFalsoBrida())
        await actualizaciones.cargar()
        #expect(actualizaciones.fase == .vacio)
        let comparador = ComparadorModelosAlmacen(defaults: defaults)
        let ventanas = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        let servicios = AlmacenServicios()
        let explorador = AlmacenExplorador()
        let itemHF = try fichaHFConCompatibilidad()

        let idGrafo = "modelo:org/modelo"
        let origen = IdFichaUniversal(tipo: .grafo, referencia: idGrafo, titulo: "Modelo")
        let estadoVacio = try await estadoGrafo(id: idGrafo, relaciones: [])
        let estadoError = try await estadoGrafoError(id: idGrafo)
        let contexto = ContextoCaptura(
            fila: fila, itemHF: itemHF, idGrafo: idGrafo, origen: origen,
            estadoVacio: estadoVacio, estadoError: estadoError,
            defaults: defaults, preferencias: preferencias, estadoSecciones: estadoSecciones,
            descargas: descargas, panel: panel, favoritos: favoritos,
            superposiciones: superposiciones, idioma: idioma, almacen: almacen,
            actualizaciones: actualizaciones, comparador: comparador, ventanas: ventanas,
            servicios: servicios, explorador: explorador
        )
        let textoHF = textosAccesibles(vista(.hf, contexto: contexto)).joined(separator: "\n")
        let textoHFLower = textoHF.lowercased()
        #expect(textoHFLower.components(separatedBy: "licencia").count - 1 == 1,
                "La licencia debe aparecer una sola vez en la ficha HF: \(textoHF)")
        #expect(textoHF.contains("apache-2.0"))
        let escenas: [Escena] = [.instalada, .hf, .grafoVacio, .grafoError]

        let tamanos = [
            Tamano(nombre: "1440x900", ancho: 1_440, alto: 900),
            Tamano(nombre: "900x700", ancho: 900, alto: 700)
        ]
        let apariencias = [
            Apariencia(nombre: "claro", esquema: .light),
            Apariencia(nombre: "oscuro", esquema: .dark)
        ]

        let directorio = URL(fileURLWithPath: ruta, isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        var registro: [[String: Any]] = []
        var contenidos = Set<Data>()

        for escena in escenas {
            for tamano in tamanos {
                for apariencia in apariencias {
                    let nombre = "\(escena.rawValue)-\(tamano.nombre)-\(apariencia.nombre).png"
                    let salida = directorio.appending(path: nombre)
                    guard !FileManager.default.fileExists(atPath: salida.path) else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: salida.path])
                    }
                    let contenido = vista(escena, contexto: contexto)
                        .environment(\.colorScheme, apariencia.esquema)
                        .frame(width: CGFloat(tamano.ancho), height: CGFloat(tamano.alto), alignment: .topLeading)
                        .background(Estilo.fondo)
                    let nombreApariencia: NSAppearance.Name = apariencia.esquema == .dark ? .darkAqua : .aqua
                    guard let aparienciaNS = NSAppearance(named: nombreApariencia) else {
                        throw NSError(domain: "R360", code: 6, userInfo: [NSLocalizedDescriptionKey: "No se pudo crear la apariencia \(apariencia.nombre)"])
                    }
                    var bitmapCapturado: NSBitmapImageRep?
                    aparienciaNS.performAsCurrentDrawingAppearance {
                        let host = NSHostingView(rootView: contenido)
                        host.frame = NSRect(x: 0, y: 0, width: tamano.ancho, height: tamano.alto)
                        host.appearance = aparienciaNS
                        host.layoutSubtreeIfNeeded()
                        host.displayIfNeeded()
                        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: bitmap)
                            bitmapCapturado = bitmap
                        }
                    }
                    guard let bitmapOriginal = bitmapCapturado,
                          let fuente = bitmapOriginal.cgImage,
                          let espacioColor = CGColorSpace(name: CGColorSpace.sRGB),
                          let contexto = CGContext(
                            data: nil,
                            width: tamano.ancho,
                            height: tamano.alto,
                            bitsPerComponent: 8,
                            bytesPerRow: 0,
                            space: espacioColor,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                          ) else {
                        throw NSError(domain: "R360", code: 1, userInfo: [NSLocalizedDescriptionKey: "NSHostingView no produjo píxeles para \(nombre)"])
                    }
                    contexto.interpolationQuality = .high
                    contexto.draw(fuente, in: CGRect(x: 0, y: 0, width: tamano.ancho, height: tamano.alto))
                    guard let imagenEscalada = contexto.makeImage() else {
                        throw NSError(domain: "R360", code: 7, userInfo: [NSLocalizedDescriptionKey: "No se pudo ajustar la resolución de \(nombre)"])
                    }
                    let bitmap = NSBitmapImageRep(cgImage: imagenEscalada)
                    guard let datos = bitmap.representation(using: .png, properties: [:]) else {
                        throw NSError(domain: "R360", code: 2, userInfo: [NSLocalizedDescriptionKey: "AppKit no pudo codificar \(nombre)"])
                    }
                    try datos.write(to: salida, options: .atomic)
                    #expect(bitmap.pixelsWide == tamano.ancho)
                    #expect(bitmap.pixelsHigh == tamano.alto)
                    #expect(contenidos.insert(datos).inserted, "La captura \(nombre) debe ser única")
                    registro.append([
                        "archivo": nombre,
                        "escena": escena.rawValue,
                        "ancho": bitmap.pixelsWide,
                        "alto": bitmap.pixelsHigh,
                        "apariencia": apariencia.nombre
                    ])
                }
            }
        }

        #expect(registro.count == 16)
        let manifiesto = try JSONSerialization.data(withJSONObject: ["capturas": registro], options: [.prettyPrinted, .sortedKeys])
        try manifiesto.write(to: directorio.appending(path: "manifest.json"), options: .atomic)
    }

    @Test("La vista de error del grafo oculta el diagnóstico interno")
    @MainActor
    func vistaDeErrorOcultaDiagnostico() async throws {
        let id = "modelo:org/modelo"
        let estado = try await estadoGrafoError(id: id)
        let origen = IdFichaUniversal(tipo: .grafo, referencia: id, titulo: "Modelo")
        let textos = textosAccesibles(RelacionesGrafoFicha(id: id, origen: origen, estado: estado))
        let visible = textos.joined(separator: "\n")
        #expect(!visible.localizedCaseInsensitiveContains("no existe el nodo"))
        #expect(visible.contains("No se pudieron leer las relaciones. Inténtalo de nuevo."))
        #expect(visible.contains("Reintentar"))
    }

    @MainActor
    @ViewBuilder
    private func vista(_ escena: Escena, contexto c: ContextoCaptura) -> some View {
        switch escena {
        case .instalada:
            fichaModelo(c)
        case .hf:
            VistaFichaCatalogo(proveedor: .hf, cerrar: {}, itemFijado: c.itemHF)
                .defaultAppStorage(c.defaults)
                .environment(c.preferencias)
                .environment(c.explorador)
                .environment(c.almacen)
                .environment(c.estadoSecciones)
                .environment(c.descargas)
                .environment(c.panel)
                .environment(c.favoritos)
                .environment(c.superposiciones)
                .environment(c.idioma)
                .environment(c.ventanas)
                .environment(c.comparador)
        case .grafoVacio:
            fichaModelo(c, estadoGrafo: c.estadoVacio, mostrarRelaciones: true)
        case .grafoError:
            fichaModelo(c, estadoGrafo: c.estadoError, mostrarRelaciones: true)
        }
    }

    @MainActor
    private func fichaModelo(
        _ c: ContextoCaptura,
        estadoGrafo: EstadoGrafoFicha? = nil,
        mostrarRelaciones: Bool = false
    ) -> some View {
        FichaModelo(fila: c.fila, marca: nil, estadoGrafo: estadoGrafo)
            .defaultAppStorage(c.defaults)
            .environment(c.preferencias)
            .environment(c.almacen)
            .environment(c.estadoSecciones)
            .environment(c.descargas)
            .environment(c.panel)
            .environment(c.favoritos)
            .environment(c.superposiciones)
            .environment(c.idioma)
            .environment(c.actualizaciones)
            .environment(c.comparador)
            .environment(c.ventanas)
            .environment(c.servicios)
            .environment(\.fichaUniversalActiva, mostrarRelaciones)
            .environment(\.relacionesFichaUniversal, [])
            .environment(\.origenFichaUniversal, c.origen)
    }

    private func fichaHFConCompatibilidad() throws -> ItemCatalogo {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            throw NSError(domain: "R360", code: 3, userInfo: [NSLocalizedDescriptionKey: "La fixture HF no contiene un modelo"])
        }
        items[0]["instalado"] = false
        items[0]["cabe_ahora"] = false
        items[0]["compatibilidad_motivo"] = "No cabe en la memoria disponible"
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto))
        guard let item = respuesta.items.first else {
            throw NSError(domain: "R360", code: 4, userInfo: [NSLocalizedDescriptionKey: "No se pudo decodificar la ficha HF"])
        }
        return item
    }

    @MainActor
    func textosAccesibles(_ vista: some View, ancho: CGFloat = 900) -> [String] {
        Self.declararClienteAccesibilidad(true)
        defer { Self.declararClienteAccesibilidad(false) }
        let raiz = NSHostingView(rootView: vista.frame(width: ancho, height: 2_000, alignment: .topLeading))
        let ventana = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: 2_000),
            styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = raiz
        ventana.orderBack(nil)
        raiz.layoutSubtreeIfNeeded()
        defer { ventana.close() }
        return Self.descendientes(raiz).flatMap {
            [Self.textoAccesible($0, "accessibilityLabel"), Self.textoAccesible($0, "accessibilityValue")]
        }.compactMap { $0 }
    }

    static func textoAccesible(_ nodo: NSObject, _ clave: String) -> String? {
        nodo.responds(to: NSSelectorFromString(clave)) ? nodo.value(forKey: clave) as? String : nil
    }

    static func descendientes(_ nodo: NSObject) -> [NSObject] {
        // El orden en que VoiceOver los recorre: `accessibilityChildren` no refleja `accessibilitySortPriority`.
        let hijos = ["accessibilityChildrenInNavigationOrder", "accessibilityChildren"].lazy
            .filter { nodo.responds(to: NSSelectorFromString($0)) }
            .compactMap { nodo.value(forKey: $0) as? [NSObject] }.first
        return [nodo] + (hijos ?? []).flatMap(descendientes)
    }

    /// Es de toda la aplicación y las suites van a la vez: se apaga cuando lo suelta la última que lo usa.
    @MainActor
    static func declararClienteAccesibilidad(_ activo: Bool) {
        ClienteAccesibilidadPrueba.declarar(activo)
    }

    @MainActor
    private func estadoGrafo(id: String, relaciones: [Any]) async throws -> EstadoGrafoFicha {
        let salida: [String: Any] = [
            "version_contrato": 1,
            "estado": "ok",
            "error": NSNull(),
            "id": id,
            "nodo": ["id": id, "tipo": "modelo", "etiqueta": "Modelo"],
            "relaciones": relaciones,
            "siguiente_cursor": NSNull()
        ]
        let datos = try JSONSerialization.data(withJSONObject: salida)
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: EjecutorGrafoCapturas([datos])))
        await estado.cargar(id)
        return estado
    }

    @MainActor
    private func estadoGrafoError(id: String) async throws -> EstadoGrafoFicha {
        let datos = Data(#"{"estado":"error","error":{"codigo":"fuente","mensaje":"No existe el nodo"}}"#.utf8)
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: EjecutorGrafoCapturas([datos])))
        await estado.cargar(id)
        return estado
    }
}
