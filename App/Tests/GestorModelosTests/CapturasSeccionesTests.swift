//
//  CapturasSeccionesTests.swift — cada sección, con su armazón, a tres anchos, en los tres idiomas y con letra grande
//
//  Solo corre con BRIDA_CAPTURAS_SECCIONES=<carpeta>. Contestan las respuestas grabadas de `RespuestasDeMuestra`;
//  BRIDA_CAPTURAS_RESPUESTAS=<carpeta> las cambia por otras y, si está vacía, enseña los estados sin datos. Lo que
//  falte se apunta en `sin-respuesta.txt`. Nada llama al servicio, a la red ni a un modelo.
//
//  Para una parte: BRIDA_CAPTURAS_SOLO=motores,hf · BRIDA_CAPTURAS_ANCHOS=900 · BRIDA_CAPTURAS_IDIOMAS=es
//  · BRIDA_CAPTURAS_LISTA=1 (Inventario)
//  · BRIDA_CAPTURAS_ESTILOS=vidrio,tinta o todos (sin él, el clásico; `ficha` en SOLO añade la de un modelo)
//  · BRIDA_CAPTURAS_COMPACTA=1 (densidad de los modelos) · BRIDA_CAPTURAS_TEMAS=claro · BRIDA_CAPTURAS_TEXTO=grande · BRIDA_CAPTURAS_ALTO=2400.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de cada sección", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasSeccionesTests {
    nonisolated private static let entorno = ProcessInfo.processInfo.environment
    nonisolated private static let ruta = entorno["BRIDA_CAPTURAS_SECCIONES"]

    nonisolated private static let enLista = entorno["BRIDA_CAPTURAS_LISTA"] != nil
    nonisolated private static let compacta = entorno["BRIDA_CAPTURAS_COMPACTA"] != nil

    nonisolated private static func lista(_ clave: String) -> [String]? {
        entorno["BRIDA_CAPTURAS_\(clave)"]?.split(separator: ",").map(String.init)
    }

    /// Una sección con lo que contesta el servicio ya leído, lista para dibujarse.
    static func preparar(_ seccion: Seccion, idioma: SeleccionIdiomaApp, texto: Estilo.TamanoTexto, carpeta: URL,
                         grabadas: RespuestasDeMuestra) async -> (CapturasInterfazTests.Entorno, AlmacenExplorador) {
        let datos = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: carpeta, ejecutor: grabadas)
        datos.defaults.set(texto.rawValue, forKey: "tamanoTexto")
        datos.almacen.inventario.valor = nil
        datos.almacen.inventario.fase = .cargando
        datos.estado.seccion = seccion
        for vista in ["inventario", "recomendados"] {
            PreferenciaVista.guardar(modo: vista == "inventario" && !enLista ? .rejilla : .lista,
                                     densidad: compacta ? .compacta : .comoda, en: vista, defaults: datos.defaults)
        }
        if let lista = grabadas.leer("recomendaciones_--json"),
           let cache = try? JSONDecoder().decode(CacheRecomendaciones.self, from: lista) {
            datos.almacen.origenRecomendados = OrigenRecomendados(
                lector: LectorRecomendadosDoble(valor: cache, fallo: nil), senales: nil, directorio: carpeta)
            await datos.almacen.recomendados.cargarCache()
        }
        await datos.almacen.cargarInventario()
        await datos.almacen.cargarSiHaceFalta(seccion)
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: grabadas))
        if let proveedor = ProveedorCatalogo(rawValue: seccion.id) {
            await explorador.buscar(proveedor: proveedor, consulta: "", filtros: FiltrosExplorador())
            await explorador.comprobacionEncajes?.value
        }
        return (datos, explorador)
    }

    @Test("Las secciones, con sus datos", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("capturas-armazon-\(UUID().uuidString)", isDirectory: true)
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let pedidos = Self.lista("ESTILOS") ?? [TemaBrida.brida.rawValue]
        let estilos = pedidos == ["todos"] ? TemaBrida.allCases.map { BaseEstilo($0) } : pedidos.compactMap(BaseEstilo.init(rawValue:))
        for juego in Set(estilos.map(\.ficha.iconos)) { await AlmacenIconoRaster.compartido.precargar(estilo: juego) }
        var faltan: Set<String> = []
        let idiomas: [(SeleccionIdiomaApp, String)] = [(.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")]
        let anchos = (Self.lista("ANCHOS") ?? ["900", "1200", "1440"]).compactMap(Double.init).map { CGFloat($0) }
        let alto = Self.entorno["BRIDA_CAPTURAS_ALTO"].flatMap(Double.init).map { CGFloat($0) } ?? 1_000
        let temas = Self.lista("TEMAS") ?? ["claro", "oscuro"]
        let texto = Self.entorno["BRIDA_CAPTURAS_TEXTO"].flatMap(Estilo.TamanoTexto.init(rawValue:)) ?? .estandar
        for (idioma, codigo) in idiomas where Self.lista("IDIOMAS")?.contains(codigo) ?? true {
            let grabadas = try RespuestasDeMuestra(carpeta: Self.entorno["BRIDA_CAPTURAS_RESPUESTAS"],
                                                   locale: Locale(identifier: idioma.rawValue))
            for seccion in Seccion.todas where Self.lista("SOLO")?.contains(seccion.id) ?? true {
                let (datos, explorador) = await Self.preparar(seccion, idioma: idioma, texto: texto, carpeta: temporal, grabadas: grabadas)
                for (ancho, tema, estilo) in anchos.flatMap({ a in temas.flatMap { t in estilos.map { (a, t, $0) } } }) {
                    do {
                        datos.defaults.set(estilo.rawValue, forKey: PreferenciasAspecto.claveTema)
                        let vista = datos.raiz { ShellView(estado: datos.estado).environment(explorador) }
                        Estilo.tamanoActual = texto
                        try await CapturasInterfazTests.fotografiar(
                            vista.environment(\.locale, datos.idioma.locale), ancho: ancho, alto: alto, oscuro: tema == "oscuro",
                            en: salida.appendingPathComponent(
                                "\(seccion.id)-\(Int(ancho))-\(codigo)-\(tema)\(pedidos == ["brida"] ? "" : "-\(estilo.rawValue)")\(texto == .estandar ? "" : "-\(texto.rawValue)").png"))
                    }
                }
            }
            if Self.lista("SOLO")?.contains("ficha") ?? false {
                let datos = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: grabadas)
                await datos.almacen.cargarInventario()
                let fila = try #require(datos.almacen.inventario.valor?.first { $0.modelo.activo })
                for tema in temas {
                    for estilo in estilos {
                        datos.defaults.set(estilo.rawValue, forKey: PreferenciasAspecto.claveTema)
                        let vista = datos.raiz { FichaModelo(fila: fila, marca: nil) }
                        try await CapturasInterfazTests.fotografiar(
                            vista.environment(\.locale, datos.idioma.locale), ancho: 900, alto: alto, oscuro: tema == "oscuro",
                            en: salida.appendingPathComponent("ficha-900-\(codigo)-\(tema)-\(estilo.rawValue).png"))
                    }
                }
            }
            faltan.formUnion(grabadas.sinRespuesta)
        }
        try faltan.sorted().joined(separator: "\n")
            .write(to: salida.appendingPathComponent("sin-respuesta.txt"), atomically: true, encoding: .utf8)
    }
}
