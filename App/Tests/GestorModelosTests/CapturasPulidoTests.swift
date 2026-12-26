//
//  CapturasPulidoTests.swift — Estudio, chat y medidas con datos de muestra, en claro y oscuro
//
//  Solo corre con BRIDA_CAPTURAS_PULIDO=<carpeta>. Nada llama al backend ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas del Estudio, el chat y las medidas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasPulidoTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_PULIDO"]

    /// La sección con su cabecera, como la enseña el armazón, sin la barra lateral.
    private struct Seccion<V: View>: View {
        let titulo: String
        @ViewBuilder let vista: () -> V
        var body: some View {
            MarcoSeccion(titulo: titulo) { EmptyView() } contenido: { vista() }
        }
    }

    @Test("Estudio con modelo, por descargar y encendiendo", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("pulido-\(UUID().uuidString)")
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
                func guardar<V: View>(_ nombre: String, _ ancho: CGFloat, @ViewBuilder _ vista: () -> V) async throws {
                    let raiz = entorno.raiz(vista).environment(\.locale, entorno.idioma.locale)
                    try await CapturasInterfazTests.fotografiar(
                        raiz, ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                // El contenido de una ventana de 1.100 y de 1.600: sin la barra lateral.
                for ancho: CGFloat in [852, 1352] {
                    for (nombre, instalado) in [("estudio-imagen", true), ("estudio-por-descargar", false)] {
                        let e = try ModeloOficialEstudioTests.entorno(
                            ModeloOficialEstudioTests.recursos(instalado: instalado, otro: instalado))
                        defer { e.cerrar() }
                        if !instalado {
                            let plan = try Fixture.datos("componentes_preparado_real")
                            e.almacen.loteDePlantilla = {
                                AlmacenLoteDescarga(lote: $0, cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                                    .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: plan))
                                }))
                            }
                        }
                        e.almacen.elegirModelo(instalado ? ModeloOficialEstudioTests.idModelo
                            : try #require(e.almacen.plantillasPorInstalar.first.map(LoteBrida.plantilla)))
                        e.almacen.prompt = instalado ? "Un faro sobre un acantilado al atardecer, óleo con pinceladas gruesas" : ""
                        try await guardar(nombre, ancho) { Seccion(titulo: "Estudio") { VistaEstudio(almacen: e.almacen) } }
                        if instalado {
                            for (forma, lados) in [("vertical", (768, 1024)), ("apaisada", (1280, 720))] {
                                try Self.mostrar(forma, lados: lados, en: e)
                                try await guardar("estudio-resultado-\(forma)", ancho) {
                                    Seccion(titulo: "Estudio") { VistaEstudio(almacen: e.almacen) }
                                }
                            }
                        }
                    }
                    let e = try ModeloOficialEstudioTests.entorno(ModeloOficialEstudioTests.recursos(instalado: false, otro: false))
                    defer { e.cerrar() }
                    e.almacen.modalidad = .texto
                    let texto = AlmacenTextoEstudio(cliente: BackendCliente(ejecutor: EjecutorTextoEstudioFalso(
                        datos: RespuestasTextoFixture.estado)))
                    await texto.cargar()
                    texto.elegirModelo("llama-3.1-8b-q4")
                    texto.prompt = "Escribe tres ideas para ahorrar batería."
                    try await guardar("estudio-texto-apagado", ancho) {
                        Seccion(titulo: "Estudio") { VistaEstudio(almacen: e.almacen, texto: texto) }
                    }
                }
            }
        }
    }

    @Test("Asistente, motores, cuentas y registro con datos", .enabled(if: Self.ruta != nil))
    func capturarSistema() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("pulido-\(UUID().uuidString)")
        for carpeta in [salida, temporal] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let harnesses = try Self.harnesses()
        let actividad = try Self.actividad()
        let motores = try Self.motores()
        let clonacion = AlmacenEstudioVoz(raizGaleria: temporal)
        clonacion.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        clonacion.carga = .listo
        clonacion.elegir(modo: "clonacion")
        #expect(clonacion.modo == "clonacion")
        let coleccion = temporal.appendingPathComponent("Manuales")
        try FileManager.default.createDirectory(at: coleccion, withIntermediateDirectories: true)
        let rendimiento = AlmacenPerfilesRendimiento(cliente: BackendCliente(ejecutor: InformeRendimientoDePrueba.Ejecutor()))
        await rendimiento.cargar()
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                for ancho: CGFloat in [852, 1352] {
                    let entorno = CapturasInterfazTests.Entorno(idioma: seleccion, carpeta: temporal, ejecutor: EjecutorDoble { orden in
                        let datos: Data? = switch orden {
                        case .motores: motores
                        case .cuentas: Self.cuentas
                        default: nil
                        }
                        return datos.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
                    })
                    entorno.almacen.harnesses.valor = harnesses.instancias
                    entorno.almacen.harnesses.fase = .listo
                    func guardar<V: View>(_ nombre: String, _ titulo: String, alto: CGFloat = 760,
                                          @ViewBuilder _ vista: @escaping () -> V) async throws {
                        let raiz = entorno.raiz { Seccion(titulo: titulo, vista: vista) }
                            .environment(\.locale, entorno.idioma.locale)
                        try await CapturasInterfazTests.fotografiar(
                            raiz, ancho: ancho, alto: alto, oscuro: oscuro,
                            en: salida.appendingPathComponent("\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                    }
                    try await guardar("harnesses", "Harnesses") {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(harnesses.instancias.prefix(4)) { instancia in
                                FilaInstanciaHarness(instancia: instancia, ultimoNombre: "Gemma 4 12B Coder Instruct",
                                                     compacta: FilaInstanciaHarness.compacta(ancho: ancho),
                                                     accion: .sinServicio(motivo: ""))
                            }
                        }
                        .padding(Estilo.espacioMargen)
                    }
                    let chat = AlmacenChatVLM(
                        transporte: AsistenteSinModeloPorDefectoTests.ServicioFalso(
                            modeloServido: nil, instalados: ["google/gemma-4-12b", "Qwen/Qwen3.5-9B"]),
                        repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(), harnessesAptos: [])
                    try await guardar("asistente", "Asistente") { VistaAsistente(almacenChat: chat) }
                    try await guardar("buscador", "Inicio") {
                        PanelBusquedaVista().frame(maxWidth: 640, maxHeight: 560).padding(Estilo.espacioMargen)
                    }
                    // A 852 el catálogo se abre a petición: sale abierto si el proceso lleva
                    // `--seccion=motores --catalogo-motores=abierto`.
                    try await guardar("motores", "Motores", alto: 1100) { VistaMotores() }
                    try await guardar("voz-clonacion", "Estudio") {
                        VStack(spacing: 0) {
                            ScrollView { EstudioVoz(almacen: clonacion).padding(Estilo.espacioMargen) }
                            BarraAccionVoz(almacen: clonacion)
                        }
                    }
                    try await guardar("rendimiento", "Ajustes") {
                        RendimientoAjustesVista(almacen: rendimiento).padding(Estilo.espacioMargen)
                    }
                    let documentos = AlmacenDocumentos(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                        orden == .documentosListar ? .success(RespuestaRunner(
                            orden: orden, codigoSalida: 0, datos: Self.colecciones(viva: coleccion.path))) : nil
                    }))
                    await documentos.cargar()
                    try await guardar("documentos", "Asistente") {
                        VistaAsistente(almacenChat: chat, modoInicial: .documentos, documentos: documentos)
                    }
                    try await guardar("cuentas", "Cuentas") { VistaCuentas() }
                    let pesadas = AlmacenPruebasPesadas(directorio: temporal)
                    pesadas.casos = Self.casos
                    pesadas.fase = .listo
                    try await guardar("pesadas", "Motores") { VistaPruebasPesadas(almacen: pesadas).padding(Estilo.espacioMargen) }
                    try await guardar("registro", "Actividad") {
                        PanelRegistroBrida(eventos: actividad.eventos, auditoriaAsistente: []).padding(Estilo.espacioMargen)
                    }
                }
            }
        }
    }

    /// Deja a la vista una generación de color liso: por la caché de miniaturas, porque la app solo lee su propia Galería.
    private static func mostrar(_ nombre: String, lados: (Int, Int), en e: ModeloOficialEstudioTests.Entorno) throws {
        let entrada = try ModeloOficialEstudioTests.generacion(nombre, en: e.raiz, modo: "txt2img", hora: 1, lados: lados)
        let imagen = NSImage(size: NSSize(width: lados.0, height: lados.1), flipped: false) { marco in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            marco.fill()
            return true
        }
        CacheMiniaturasGeneracion.guardar(imagen, coste: lados.0 * lados.1 * 4, "\(entrada.imagen.path)#1280")
        e.almacen.leerGaleria()
        e.almacen.seleccionGaleria = entrada.id
    }

    @Test("La imagen generada se ve entera por encima de la franja de Generar", arguments: [CGFloat(788), 852, 1352])
    func imagenEntera(ancho: CGFloat) async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("imagen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let e = try ModeloOficialEstudioTests.entorno(ModeloOficialEstudioTests.recursos(instalado: true, otro: true))
        defer { e.cerrar() }
        e.almacen.elegirModelo(ModeloOficialEstudioTests.idModelo)
        e.almacen.prompt = "Un faro"
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        for (nombre, lados) in [("vertical", (768, 1024)), ("apaisada", (1280, 720))] {
            try Self.mostrar(nombre, lados: lados, en: e)
            let archivo = temporal.appendingPathComponent("\(nombre).png")
            try await CapturasInterfazTests.fotografiar(
                entorno.raiz { Seccion(titulo: "Estudio") { VistaEstudio(almacen: e.almacen) } },
                ancho: ancho, alto: 760, oscuro: false, en: archivo)
            let visible = try #require(Self.zonaMagenta(archivo), "\(nombre): la imagen no aparece")
            let proporcion = visible.width / visible.height, esperada = CGFloat(lados.0) / CGFloat(lados.1)
            #expect(abs(proporcion / esperada - 1) < 0.03, "\(nombre) a \(ancho): se ven \(visible.size); falta un trozo")
        }
    }

    @Test("El resultado manda: con versiones y a 1.600 pt, una imagen apaisada ocupa más de la mitad del alto")
    func imagenGrande() async throws {
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("grande-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        let e = try ModeloOficialEstudioTests.entorno(ModeloOficialEstudioTests.recursos(instalado: true, otro: true))
        defer {
            e.cerrar()
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        e.almacen.elegirModelo(ModeloOficialEstudioTests.idModelo)
        e.almacen.prompt = "Un faro"
        for nombre in ["una", "otra"] { try Self.mostrar(nombre, lados: (1216, 832), en: e) }
        let archivo = temporal.appendingPathComponent("grande.png")
        try await CapturasInterfazTests.fotografiar(
            CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal).raiz {
                EscenasEstudio.seccion(VistaEstudio(almacen: e.almacen))
            }, ancho: 1352, alto: 780, oscuro: false, en: archivo)
        let mapa = try #require(NSBitmapImageRep(data: Data(contentsOf: archivo)))
        let visible = try #require(Self.zonaMagenta(archivo))
        let parte = visible.height / CGFloat(mapa.pixelsHigh)
        #expect(parte > 0.55, "la imagen ocupa el \(Int(parte * 100)) % del alto")
    }

    private static func zonaMagenta(_ archivo: URL) -> CGRect? {
        guard let mapa = NSBitmapImageRep(data: (try? Data(contentsOf: archivo)) ?? Data()) else { return nil }
        var zona: CGRect?
        for y in stride(from: 0, to: mapa.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: mapa.pixelsWide, by: 4) {
                guard let c = mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.redComponent > 0.8, c.blueComponent > 0.8, c.greenComponent < 0.35 else { continue }
                let punto = CGRect(x: x, y: y, width: 4, height: 4)
                zona = zona?.union(punto) ?? punto
            }
        }
        return zona
    }

    private static func json(_ nombre: String, _ clave: String,
                             _ cambia: (inout [[String: Any]]) -> Void) throws -> Data {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos(nombre)) as? [String: Any])
        var filas = try #require(raiz[clave] as? [[String: Any]])
        cambia(&filas)
        raiz[clave] = filas
        return try JSONSerialization.data(withJSONObject: raiz)
    }

    private static func harnesses() throws -> RespuestaHarnesses {
        try JSONDecoder().decode(RespuestaHarnesses.self, from: json("harnesses_exito", "instancias") { filas in
            for indice in filas.indices {
                filas[indice]["modelo"] = NSNull()
                filas[indice]["estado"] = "activo"
                filas[indice]["ultimo_modelo"] = "org/gemma-4-12b"
            }
        })
    }

    private static func motores() throws -> Data {
        try json("modelos_servicios_motores", "motores") { filas in
            let versiones = [("b13638", "b13056"), ("26.12.6", "v26.12.2"), ("1.8.0", "1.9.0")]
            for (fila, version) in zip(filas.indices.filter { filas[$0]["version_instalada"] is String }, versiones) {
                filas[fila]["version_instalada"] = version.0
                filas[fila]["version_disponible"] = version.1
                filas[fila]["actualizacion_pendiente"] = true
                filas[fila]["estado"] = "instalado"
            }
        }
    }

    private static func actividad() throws -> RespuestaActividad {
        try JSONDecoder().decode(RespuestaActividad.self, from: json("actividad_exito", "eventos") { eventos in
            for (indice, resultado) in ["completado", "cancelado", "en_curso", "aplazado", "fallido"].enumerated() {
                eventos.append(["id": "op-\(indice)", "operacion_id": String(format: "%016d", indice), "resultado": resultado,
                                "fecha": "2026-12-2\(indice)T10:00:00+00:00", "fuente": "Un faro al atardecer",
                                "severidad": resultado == "fallido" ? "error" : "info", "tipo": "generacion",
                                "resumen": "Generación", "detalle_redactado": NSNull()])
            }
        })
    }

    private nonisolated static func colecciones(viva: String) -> Data {
        let filas = [("viva", "Manuales", viva), ("vieja", "Facturas", "/no/esta/facturas"), ("rota", "Apuntes", "/no/esta/apuntes")]
            .map { #"{"id":"\#($0.0)","nombre":"\#($0.1)","estado":"listo","rutas":["\#($0.2)"],"urls":[],"archivos":{"total":3,"indexados":3,"fragmentos":40,"con_error":0}}"# }
        return Data(#"{"version_contrato":1,"estado":"ok","colecciones":[\#(filas.joined(separator: ","))],"error":null}"#.utf8)
    }

    private nonisolated static let cuentas = Data(
        #"{"hf":{"vinculada":true,"usuario":"persona-de-prueba","fecha":"2026-12-21 16:05:08"},"civitai":null}"#.utf8)

    private static let casos: [CasoPruebaPesada] = [
        ("wan14b", "Vídeo largo con Wan 14B", EstadoPruebaPesada.fallido, "sin componentes", "faltan: vae"),
        ("flux", "Imagen con Flux 3", .medido, "completado", nil),
        ("trellis", "3D con TRELLIS", .aplazado, "aplazado", "hay un modelo en uso"),
    ].map { id, nombre, estado, bruto, motivo in
        CasoPruebaPesada(id: id, nombre: nombre, origen: .planFijo, clase: nil, estado: estado, estadoBruto: bruto,
                         hora: nil, horaDesdeHistorial: false, intentos: 2, duracionS: motivo == nil ? 640 : nil,
                         picoWiredGiB: motivo == nil ? 41.2 : nil, jobId: "9f2c1a", resumen: nil, motivo: motivo)
    }
}
