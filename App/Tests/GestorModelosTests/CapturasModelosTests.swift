//
//  CapturasModelosTests.swift — elegir un modelo y saber qué está encendido, a tres anchos y en los tres idiomas
//
//  Solo corre con BRIDA_CAPTURAS_MODELOS=<carpeta>. Los datos son de muestra y nada llama al gestor.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de elegir modelo y de lo encendido", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasModelosTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_MODELOS"]

    private typealias Muestra = (id: String, tarea: String, modalidad: String, tipo: String, descargas: Int,
                                 cabe: Bool?, gib: Double?, razon: String?)

    private static let hf: [Muestra] = [
        ("Qwen/Qwen3.5-9B", "image-text-to-text", "multimodal", "", 6_100_000, true, 17.6, "cabe"),
        ("unsloth/Qwen4-35B-A3B-GGUF", "text-generation", "codigo", "", 474_700, true, 36.8, "cabe"),
        ("deepseek-ai/DeepSeek-V4.1-Flash", "text-generation", "texto", "", 3_500, false, 475.3, "no_cabe"),
        ("black-forest-labs/FLUX.3-image-klein", "text-to-image", "imagen", "", 88_700, nil, nil, "piezas_sueltas"),
        ("openai/whisper-large-v3-turbo", "automatic-speech-recognition", "audio", "", 8_200_000, true, 1.5, "cabe"),
        ("google/embeddinggemma-2", "sentence-similarity", "embeddings", "", 912_000, true, 1.2, "cabe"),
        ("org/recien-llegado-7B", "text-generation", "texto", "", 120, nil, nil, nil),
    ]

    private static let civitai: [Muestra] = [
        ("101", "", "imagen", "Checkpoint", 912_000, true, 6.6, "cabe"),
        ("102", "", "imagen", "LORA", 84_000, nil, 0.21, "complemento"),
        ("103", "", "video", "Checkpoint", 23_000, false, 126.4, "no_cabe"),
        ("104", "", "imagen", "Checkpoint", 5_400, nil, 27.9, "justo"),
    ]

    private static func item(_ m: Muestra, nombre: String) throws -> ItemCatalogo {
        let permisos: [String: Any] = ["allow_no_credit": true, "allow_commercial_use": [], "allow_derivatives": true,
                                       "allow_different_license": true]
        let encaje: Any = m.razon.map { razon -> [String: Any] in
            ["cabe": m.cabe ?? NSNull(), "bytes": m.gib.map { Int($0 * 1_073_741_824) as Any } ?? NSNull(),
             "memoria_gib": (m.gib ?? 0) * 1.1 + 3, "tope_gib": 99.7, "razon": razon]
        } ?? NSNull()
        let objeto: [String: Any] = [
            "id": m.id, "nombre": nombre, "revision": "r1", "tipo": m.tipo, "tarea": m.tarea, "modalidad": m.modalidad,
            "descargas": m.descargas, "likes": m.descargas / 90, "formatos": ["safetensors"], "cuantizaciones": [],
            "parametros_por_tipo": [], "metadatos_completos": true, "tags": [], "base_models": ["SDXL 1.0"], "gated": false,
            "archivos": [], "availability": "Public", "nsfw": false, "actualizado": "2026-11-07T07:00:00Z",
            "licencia_hf": "apache-2.0", "library_name": "transformers", "permisos_civitai": permisos,
            "gguf_architecture": NSNull(), "gguf_context_length": NSNull(), "gguf_total_file_size": NSNull(),
            "bytes_total": m.gib.map { Int($0 * 1_073_741_824) as Any } ?? NSNull(), "cabe_ahora": m.cabe ?? NSNull(),
            "compatibilidad_motivo": NSNull(), "compatibilidad_fuente": NSNull(), "model_card_markdown": NSNull(),
            "instalado": m.id == "openai/whisper-large-v3-turbo", "encaje": encaje,
            "otra_version_de": m.id == "unsloth/Qwen4-35B-A3B-GGUF" ? "Qwen4 35B-A3B" as Any : NSNull(),
        ]
        return try JSONDecoder().decode(ItemCatalogo.self, from: Fixture.datos(objeto))
    }

    static func explorador() throws -> AlmacenExplorador {
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorDoble { _ in nil }))
        almacen.hf.items = try hf.map { try item($0, nombre: $0.id) }
        almacen.civitai.items = try zip(civitai, ["Juggernaut XL", "Luz de estudio", "Wan 2.2 A14B", "Krea 2 dev"])
            .map { try item($0, nombre: $1) }
        for ruta in [\AlmacenExplorador.hf, \.civitai] {
            almacen[keyPath: ruta].fase = .listo
            almacen[keyPath: ruta].capturado = "2026-12-23T20:00:00Z"
        }
        return almacen
    }

    /// La confirmación de un modelo de imagen que cabe sin holgura.
    private static func planJusto() throws -> PlanEnCola {
        var cuerpo = try Fixture.objeto("plan_voz_encaje")
        var motor = cuerpo["motor"] as? [String: Any] ?? [:]
        motor["id"] = "comfyui"; motor["modalidad"] = "imagen"; motor["instalado"] = true
        var clasificacion = cuerpo["clasificacion"] as? [String: Any] ?? [:]
        clasificacion["encaje"] = NSNull()
        cuerpo["motor"] = motor
        cuerpo["clasificacion"] = clasificacion
        cuerpo["encaje"] = ["cabe": NSNull(), "bytes": 37_580_963_840, "memoria_gib": 41.3, "tope_gib": 44.0,
                            "razon": "justo"] as [String: Any]
        let plan = try JSONDecoder().decode(RespuestaPlan.self, from: Fixture.datos(cuerpo))
        return PlanEnCola(id: "plan-justo", plan: plan, entrada: nil, titulo: "imagen-Q8_0.gguf", huella: "abc123")
    }

    /// Los resultados sueltos, para verlos a un ancho o con una forma que la sección solo toma con la ficha abierta.
    private struct Resultados: View {
        let estado: EstadoListado
        var proveedor: ProveedorCatalogo = .hf
        var modo: ModoVistaBrida = .lista
        var recomendado: CandidatoRecomendacion?
        @FocusState private var foco: String?

        var body: some View {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let recomendado {
                    RecomendadoParaEsteMac(candidato: recomendado, contexto: ContextoRecomendados(), evaluados: 25,
                                           verFicha: {}, verMas: {}, descargar: {})
                }
                if proveedor == .hf {
                    ResultadosHF(estado: estado, cargandoMas: false, modo: modo, focoResultado: $foco, abrir: { _ in }, cargarMas: {})
                } else {
                    ListaCatalogo(proveedor: proveedor, estado: estado, cargandoMas: false, focoResultado: $foco,
                                  abrir: { _ in }, cargarMas: {})
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @Test("Explorador, Recomendados e Inventario", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("capturas-modelos-\(UUID().uuidString)", isDirectory: true)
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
        let capacidad = try JSONDecoder().decode(RespuestaCapacidad.self, from: Data(contentsOf: ConformidadContratos.url(
            try ConformidadContratos.entrada("magnitude-capacidad"))))
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
                let app = entorno.almacen
                app.capacidad.valor = capacidad
                app.capacidad.fase = .listo
                let activas = (app.inventario.valor ?? []).filter { $0.modelo.activo }
                app.enMarcha = ModelosEnMarcha(capturado: Date(), modelos: activas.map {
                    ModeloEnMarcha(id: $0.id, nombre: $0.modelo.nombre, motor: $0.modelo.motor, memoriaGib: $0.modelo.ramGib,
                                   contexto: nil, desde: nil, trabajando: false, instancias: [], puerto: nil)
                } + [ModeloEnMarcha(id: "embeddinggemma-2", nombre: "EmbeddingGemma 2", motor: nil, memoriaGib: nil, contexto: nil,
                                    desde: nil, trabajando: false, instancias: [], puerto: nil, tipo: "embeddings")])
                app.origenRecomendados = OrigenRecomendados(
                    lector: LectorRecomendadosDoble(valor: try RecomendadosDoble.cache(), fallo: nil), senales: nil,
                    directorio: temporal)
                await app.recomendados.cargarCache()
                let explorador = try Self.explorador()
                let salud = EnsambladorSalud.construir(
                    estado: try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito"),
                    motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
                    harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
                    actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"), disco: nil, vigilante: nil)
                app.inicio.valor = salud
                app.inicio.fase = .listo
                app.ponerPanelInicio(DatosPanel.construir(salud: salud, modelos: .leidos(app.inventario.valor ?? []), pruebas: [],
                                                          enMarcha: app.enMarcha))
                for (seccion, alto) in [("hf", CGFloat(1_000)), ("civitai", 900), ("recomendados", 1_000), ("inventario", 900)] {
                    entorno.estado.seccion = try #require(Seccion.todasPorId[seccion])
                    for ancho: CGFloat in [900, 1_100, 1_600] {
                        try await CapturasInterfazTests.fotografiar(
                            entorno.raiz { ShellView(estado: entorno.estado).environment(explorador) }
                                .environment(\.locale, entorno.idioma.locale),
                            ancho: ancho, alto: alto, oscuro: oscuro,
                            en: salida.appendingPathComponent("\(seccion)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                    }
                }
                PreferenciaVista.guardar(modo: .lista, densidad: .comoda, en: "recomendados", defaults: entorno.defaults)
                let candidato = try #require(app.recomendados.recomendado)
                for (nombre, ancho, vista) in [
                    ("hf-con-ficha", CGFloat(360), AnyView(Resultados(estado: explorador.hf, recomendado: candidato))),
                    ("hf-rejilla", 860, AnyView(Resultados(estado: explorador.hf, modo: .rejilla))),
                    ("civitai-lista", 860, AnyView(Resultados(estado: explorador.civitai, proveedor: .civitai))),
                    ("recomendados-lista", 1_100, AnyView(VistaRecomendados(defaults: entorno.defaults, almacen: app.recomendados))),
                    ("inicio", 1_100, AnyView(ShellView(estado: entorno.estado))),
                ] {
                    entorno.estado.seccion = try #require(Seccion.todasPorId["inicio"])
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { vista.environment(explorador) }.environment(\.locale, entorno.idioma.locale),
                        ancho: ancho, alto: nombre == "inicio" ? 1_300 : 900, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                explorador.ficha = EstadoFicha(fase: .listo, item: explorador.hf.items[2])
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz { FichaHF(cerrar: {}, posicionExterna: .constant(ScrollPosition())).environment(explorador) }
                        .environment(\.locale, entorno.idioma.locale),
                    ancho: VistaExplorador.anchoFichaHF, alto: 700, oscuro: oscuro,
                    en: salida.appendingPathComponent("ficha-hf-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                let planJusto = try Self.planJusto()
                try await CapturasInterfazTests.fotografiar(
                    entorno.raiz { ConfirmacionPlanVista(plan: planJusto).background(Estilo.fondo) }
                        .environment(\.locale, entorno.idioma.locale),
                    ancho: 560, alto: 560, oscuro: oscuro,
                    en: salida.appendingPathComponent("plan-justo-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    /// La mejor versión para este Mac de un modelo que ya se tiene, que aquí no cabe.
    private static func conMejora(_ entorno: CapturasInterfazTests.Entorno, carpeta: URL) async throws -> FilaModelo {
        var cache = try RecomendadosDoble.cache()
        let muestra = try JSONSerialization.jsonObject(with: JSONEncoder().encode(#require(cache.candidatos.first))) as? [String: Any]
        let version = try #require(muestra).merging([
            "repo": "comunidad/NemoTal-Nano-95B-A7B-Preview-oQ4e-mtp", "cuantizacion": "4 bits", "bytes": 47_800_000_000,
            "memoria_gib": 51.2, "instalado": "tal-5-nano-95b",
        ]) { $1 }
        cache.versionesDeLoInstalado = [try JSONDecoder().decode(CandidatoRecomendacion.self, from: Fixture.datos(version))]
        entorno.almacen.origenRecomendados = OrigenRecomendados(
            lector: LectorRecomendadosDoble(valor: cache, fallo: nil), senales: nil, directorio: carpeta)
        await entorno.almacen.recomendados.cargarCache()
        let modelo = ModeloSnapshot(
            idBackend: "tal-5-nano-95b", nombre: "Tal 5 Nano 95B", motor: "mlx-serve", servidorPropio: false, activo: false, trabajando: false,
            ramGib: nil, usuarios: [], contexto: 262_144, vision: false, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["mlx-serve"], motorElegido: "mlx-serve", tokS: 31)
        return FilaModelo(resumen: ResumenModelo.construir(modelo: modelo, medidas: nil, pruebas: []), modalidades: ["texto"],
                          memoriaPrevistaGib: 400, repo: "conversor/Tal-5-Nano-95B-MLX")
    }

    @Test("Otra versión de lo que ya se tiene en el Explorador y en la ficha, y el mapa por tipo", .enabled(if: Self.ruta != nil))
    func otraVersionYMapa() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("capturas-version-\(UUID().uuidString)", isDirectory: true)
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
        let limpieza = try Fixture.datos("limpieza_preparar")
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
                let fila = try await Self.conMejora(entorno, carpeta: temporal)
                let explorador = try Self.explorador()
                let mapa = AlmacenLimpieza(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                    .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: limpieza))
                }), firmador: FirmadorFalsoBrida())
                await mapa.cargar()
                for (nombre, ancho, alto, vista) in [
                    ("explorador-lista", CGFloat(860), CGFloat(620), AnyView(Resultados(estado: explorador.hf))),
                    ("explorador-rejilla", 860, 1_000, AnyView(Resultados(estado: explorador.hf, modo: .rejilla))),
                    ("explorador-con-ficha", 360, 900, AnyView(Resultados(estado: explorador.hf))),
                    ("inspector-mejora", 360, 900, AnyView(InspectorInventario(fila: fila, marca: nil))),
                    ("ficha-mejora", 560, 900, AnyView(FichaModelo(fila: fila, marca: nil))),
                    ("mapa-por-tipo", 900, 1_600, AnyView(ScrollView { VistaLimpieza(midiendo: false, pedido: .constant(nil)) {}.padding() })),
                ] {
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { vista.environment(explorador).environment(mapa) }.environment(\.locale, entorno.idioma.locale),
                        ancho: ancho, alto: alto, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
            }
        }
    }
}
