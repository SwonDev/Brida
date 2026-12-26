//
//  CapturasRecorridosTests.swift — la puesta en marcha y el Centro de salud cuando hay que decidir o arreglar algo
//
//  Solo corre con BRIDA_CAPTURAS_RECORRIDOS=<carpeta>. Nada llama al backend ni a un modelo.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de los recorridos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasRecorridosTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_RECORRIDOS"]

    private nonisolated static func plan(sinSitio: Bool) throws -> Data {
        var plan = try #require(JSONSerialization.jsonObject(with: Fixture.datos("puesta-en-marcha-plan-catalogo")) as? [String: Any])
        if sinSitio { plan.merge(["cabe": false, "motivo": "espacio", "faltan_bytes": 23_400_000_000]) { $1 } }
        return try JSONSerialization.data(withJSONObject: plan)
    }

    /// El plan de un Mac de 16 GB, donde el vídeo no cabe.
    nonisolated static func planPequeno() throws -> Data {
        var plan = try #require(JSONSerialization.jsonObject(with: Self.plan(sinSitio: false)) as? [String: Any])
        plan["capacidades"] = (plan["capacidades"] as? [[String: Any]] ?? []).prefix(1).map {
            $0.merging(["id": "video", "estado": "no_cabe", "memoria_minima_gib": 48]) { $1 }
        }
        return try JSONSerialization.data(withJSONObject: plan)
    }

    private nonisolated static func estado(_ situacion: String, _ voz: String, _ motivo: String?, hechos: Int = 1_400_000_000) -> Data {
        Data(#"""
        {"version_contrato":1,"error":null,"estado":"\#(situacion)","capacidades":[
         {"id":"chat","modelo":"Gemma 4 12B","motor":"rapid-mlx","estado":"lista","motivo":null,"detalle":null,"memoria":null,"en_pausa":[],
          "total_bytes":11000000000,"hechos_bytes":11000000000,"resultado":{"tipo":"texto","texto":"Hola. Vivo en este Mac y puedo ayudarte a escribir, resumir o pensar.","prompt":"Preséntate"}},
         {"id":"tts","modelo":"Qwen3-TTS 1.7B","motor":"mlx-audio","estado":"\#(voz)","motivo":\#(motivo.map { "\"\($0)\"" } ?? "null"),
          "detalle":null,"memoria":null,"en_pausa":[],"total_bytes":2300000000,"hechos_bytes":\#(hechos),"resultado":null}]}
        """#.utf8)
    }

    private nonisolated static var salud: Data {
        let ahora = Date().formatted(.iso8601)
        return Data(#"""
        {"version_contrato":1,"estado":"critico","error":null,"capturado":"\#(ahora)","proxima_comprobacion":"\#(ahora)","puntuacion":60,"cobertura":1.0,
         "comprobaciones":[
         {"id":"modelos:integridad","categoria":"modelos","estado":"critico","peso":10,"causa":{"codigo":"modelo_corrupto","resumen":"Un modelo tiene un archivo dañado."},
          "evidencias":[{"tipo":"modelo","valor":"Qwen3-TTS 1.7B"},{"tipo":"diagnostico","valor":"modelo_corrupto:voz"}],"reparable":true},
         {"id":"motores:configurados","categoria":"motores","estado":"critico","peso":30,"causa":{"codigo":"motor_ausente","resumen":"Falta un programa que estaba instalado."},
          "evidencias":[{"tipo":"motor","valor":"ComfyUI"},{"tipo":"diagnostico","valor":"dependencia_faltante:comfyui"},{"tipo":"usos","valor":"imagen,video,musica"}],"reparable":true},
         {"id":"almacenamiento:raiz","categoria":"almacenamiento","estado":"correcto","peso":25,"causa":null,"evidencias":[],"reparable":false},
         {"id":"espacio:volumenes","categoria":"espacio","estado":"aviso","peso":20,"causa":{"codigo":"espacio_bajo","resumen":"Queda poco espacio libre."},"evidencias":[],"reparable":false},
         {"id":"backend:vigilante","categoria":"backend","estado":"correcto","peso":15,"causa":null,"evidencias":[],"reparable":false}]}
        """#.utf8)
    }

    @Test("Elegir modelo, falta de sitio, avance, reintento y salud", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("recorridos-\(UUID().uuidString)")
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
                func guardar<V: View>(_ nombre: String, _ datos: @escaping @Sendable (OrdenBackend) throws -> Data?,
                                      ancho: CGFloat = 1000, @ViewBuilder _ vista: (AlmacenApp) async -> V) async throws {
                    let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal, ejecutor: EjecutorDoble { orden in
                        (try? datos(orden)).flatMap { $0 }.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
                    })
                    let contenido = await vista(entorno.almacen)
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { contenido }.environment(\.locale, entorno.idioma.locale), ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appendingPathComponent("\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
                try await guardar("uso", { orden in
                    if case .puestaEnMarchaPlan = orden { return try Self.planPequeno() }
                    return Data(#"{"version_contrato":1,"error":null,"estado":"sin_plan","capacidades":[]}"#.utf8)
                }) { app in
                    app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
                        repositorio: RepositorioProgresoAsistente(directorio: temporal.appendingPathComponent(UUID().uuidString)),
                        servicioPermisos: PermisosFalsos())
                    await app.puestaEnMarcha.mirarMemoria()
                    return VistaPuestaEnMarcha()
                }
                for modo in ["faltan", "instalando", "error"] {
                    try await guardar("descarga-\(modo)", { orden in
                        if case .puestaEnMarchaPlan = orden { return try Self.planPequeno() }
                        return Data(#"{"version_contrato":1,"error":null,"estado":"sin_plan","capacidades":[]}"#.utf8)
                    }) { app in
                        app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
                            repositorio: RepositorioProgresoAsistente(directorio: temporal.appendingPathComponent(UUID().uuidString)),
                            servicioPermisos: PermisosFalsos())
                        app.asistentePuestaEnMarcha.alternarUso(UsoBrida.allCases[0])
                        app.asistentePuestaEnMarcha.irAPaso(.descarga)
                        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: modo)),
                                                       defaults: PreferenciasEnMemoria(), pausa: { try await Task.sleep(for: .milliseconds(20)) })
                        if modo == "error" { await piezas.instalarPrincipal(.tern) }
                        if modo == "instalando" { Task { await piezas.instalarPrincipal(.tern) } }
                        return VistaPuestaEnMarcha(piezas: piezas)
                    }
                }
                for (nombre, sinSitio) in [("plan", false), ("plan-sin-sitio", true)] {
                    try await guardar(nombre, { _ in try Self.plan(sinSitio: sinSitio) }) { app in
                        let propuesta = PropuestaPuestaEnMarcha([.chat, .imagen, .tts], cliente: app.cliente)
                        await propuesta.calcular()
                        return DesplazableBrida { PlanPuestaEnMarchaVista(propuesta: propuesta, ademas: .nada).padding(Estilo.espacioSeccion) }
                    }
                }
                try await guardar("sin-conexion", { _ in try Self.plan(sinSitio: false) }) { app in
                    app.condiciones.redDisponible = false
                    return InstalarLoQueFaltaVista(peticion: PeticionInstalacion(capacidades: [.chat, .imagen, .tts]), cliente: app.cliente)
                }
                try await guardar("avance", { _ in nil }) { _ in
                    // Dos lecturas separadas dos segundos: 8 MB cada una.
                    let lecturas = [1_392_000_000, 1_400_000_000]
                    let vueltas = ContadorLecturas()
                    let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
                        .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Self.estado(
                            "en_marcha", "descargando", nil, hechos: lecturas[min(vueltas.siguiente(), 1)])))
                    })
                    var ahora = Date(timeIntervalSince1970: 0)
                    let instalacion = AlmacenPuestaEnMarcha(cliente: cliente, firmador: FirmadorFalsoBrida(),
                                                            pausa: { try await Task.sleep(for: .seconds(3600)) },
                                                            reloj: { ahora += 2; return ahora })
                    await instalacion.reanudar()
                    await instalacion.reanudar()
                    return AvancePuestaEnMarchaVista(instalacion: instalacion, revisar: { _ in }, alSalir: {}).padding(Estilo.espacioSeccion)
                }
                try await guardar("reintentar", { _ in Self.estado("pendiente", "fallo_reparable", "motor_borrado") }) { app in
                    app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
                        repositorio: RepositorioProgresoAsistente(directorio: temporal), servicioPermisos: PermisosFalsos())
                    await app.puestaEnMarcha.reanudar()
                    return VistaPuestaEnMarcha()
                }
                try await guardar("salud", { $0 == .saludEstado ? Self.salud : nil }, ancho: 852) { _ in
                    VistaCentroSalud().padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    // MARK: - La ventana entera, a los tres anchos y con las dos letras

    /// La ventana con la puesta en marcha encima, como se abre en un Mac nuevo.
    private struct ConHoja: View {
        let estado: EstadoSecciones
        let piezas: AlmacenPiezasBase
        @State private var abierta = false

        var body: some View {
            ShellView(estado: estado)
                .hojaBrida(isPresented: $abierta, titulo: "", animar: false, anchoMaximo: 1120, pieFijo: true) { VistaPuestaEnMarcha(piezas: piezas) }
                .onAppear { abierta = true }
        }
    }

    private struct ParDeTarjetas: View {
        let items: [ItemCatalogo]
        @FocusState private var foco: String?

        var body: some View {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                ForEach(items.indices, id: \.self) { indice in
                    TarjetaCivitai(item: items[indice], elegida: false, retrasoEntrada: nil, focoResultado: $foco, abrir: {}).frame(width: 300)
                }
            }
            .padding(Estilo.espacioMargen)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private nonisolated static func planChat(sinSitio: Bool) throws -> Data {
        var plan = try #require(JSONSerialization.jsonObject(with: Self.plan(sinSitio: sinSitio)) as? [String: Any])
        var chat = (plan["capacidades"] as? [[String: Any]] ?? [])[0]
        chat["modelo"] = "Gemma 4 12B"
        chat["opciones"] = (chat["opciones"] as? [[String: Any]] ?? []).map { $0.merging(["elegida": $0["id"] as? String == "ligera"]) { $1 } }
        let modelo = (plan["modelos"] as? [[String: Any]] ?? [])[0]
            .merging(["nombre": "Gemma 4 12B", "bytes": 11_020_138_609, "falta_bytes": 11_020_138_609]) { $1 }
        plan.merge(["capacidades": [chat], "modelos": [modelo], "licencias": [Any](), "descarga_bytes": 11_420_138_609, "ocupa_bytes": 12_380_138_609,
                    "motores": Array((plan["motores"] as? [[String: Any]] ?? []).prefix(1))]) { $1 }
        return try JSONSerialization.data(withJSONObject: plan)
    }

    private nonisolated static func conversar(_ situacion: String, _ fase: String, motivo: String? = nil, faltan: Int64? = nil,
                                              aMedias: Int64 = 0, mejor: Bool = false) throws -> Data {
        let lista = fase == "lista"
        let resultado: Any = lista ? ["tipo": "texto", "texto": "Hola. Vivo en este Mac y puedo ayudarte a escribir, resumir o pensar.",
                                      "prompt": "Preséntate"] : NSNull()
        let chat: [String: Any] = [
            "id": "chat", "modelo": "Gemma 4 12B", "motor": "rapid-mlx", "estado": fase, "motivo": motivo ?? NSNull(), "detalle": NSNull(),
            "memoria": NSNull(), "en_pausa": [Any](), "total_bytes": 11_000_000_000, "hechos_bytes": lista ? 11_000_000_000 : 5_200_000_000,
            "resultado": resultado, "faltan_bytes": faltan ?? NSNull(), "a_medias_bytes": aMedias,
            "mas_capaz": mejor ? ["modelo": "Qwen4 35B A3B", "repo": "org/qwen4", "revision": "r1", "bytes": 31_285_898_908] as [String: Any] : NSNull(),
        ]
        return try JSONSerialization.data(withJSONObject: ["version_contrato": 1, "error": NSNull(), "estado": situacion, "capacidades": [chat]])
    }

    /// Español a los tres anchos con letra normal y grande; los otros dos idiomas, a 1.440 con la normal.
    private static var pasadas: [(idioma: SeleccionIdiomaApp, codigo: String, ancho: CGFloat, letra: Estilo.TamanoTexto)] {
        [CGFloat(1_100), 1_440, 1_920].flatMap { ancho in
            [Estilo.TamanoTexto.estandar, .grande].map { (.espanol, "es", ancho, $0) }
        } + [(.ingles, "en", 1_440, .estandar), (.chinoSimplificado, "zh", 1_440, .estandar)]
    }

    private typealias Guardar = @MainActor (String, AnyView) async throws -> Void

    private func recorrer(contesta: @escaping @Sendable (OrdenBackend) throws -> Data?,
                          _ hacer: @MainActor (CapturasInterfazTests.Entorno, URL, Guardar) async throws -> Void) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("recorridos-\(UUID().uuidString)")
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            Estilo.tamanoActual = .estandar
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        for pasada in Self.pasadas {
            for oscuro in [false, true] {
                let entorno = CapturasInterfazTests.Entorno(idioma: pasada.idioma, carpeta: temporal, ejecutor: EjecutorDoble { orden in
                    (try? contesta(orden)).flatMap { $0 }.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
                })
                entorno.almacen.condiciones.volumenMontado = true
                entorno.almacen.condiciones.redDisponible = true
                try await hacer(entorno, temporal) { nombre, vista in
                    let raiz = entorno.raiz { vista }.environment(\.locale, entorno.idioma.locale)
                    Estilo.tamanoActual = pasada.letra
                    try await CapturasInterfazTests.fotografiar(raiz, ancho: pasada.ancho, alto: 900, oscuro: oscuro, en: salida.appendingPathComponent(
                        "\(nombre)-\(Int(pasada.ancho))-\(pasada.letra)-\(pasada.codigo)-\(oscuro ? "oscuro" : "claro").png"))
                }
            }
        }
    }

    @Test("Primer arranque en la ventana: qué se descarga, cómo va, sin sitio y ya conversando", .enabled(if: Self.ruta != nil),
          arguments: ["plan", "plan-sin-sitio", "descargando", "sin-sitio", "conversando"])
    func ventanaPrimerArranque(escena: String) async throws {
        try await recorrer(contesta: { orden in
            if case .puestaEnMarchaPlan = orden { return try Self.planChat(sinSitio: escena == "plan-sin-sitio") }
            guard [.puestaEnMarchaEstado, .puestaEnMarchaSeguir].contains(orden) else { return nil }
            return switch escena {
            case "descargando": try Self.conversar("en_marcha", "descargando")
            case "sin-sitio": try Self.conversar("pendiente", "esperando_espacio", motivo: "espacio", faltan: 12_300_000_000, aMedias: 4_100_000_000)
            case "conversando": try Self.conversar("terminado", "lista", mejor: true)
            default: Data(#"{"version_contrato":1,"error":null,"estado":"sin_plan","capacidades":[]}"#.utf8)
            }
        }) { entorno, temporal, guardar in
            entorno.estado.seccion = .inicio
            let app = entorno.almacen
            // Un Mac sin modelos: con uno encendido, Inicio daría la puesta en marcha por hecha.
            app.inventario.valor = nil
            app.inventario.fase = .cargando
            app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
                repositorio: RepositorioProgresoAsistente(directorio: temporal.appendingPathComponent(UUID().uuidString)),
                servicioPermisos: PermisosFalsos())
            app.asistentePuestaEnMarcha.alternarUso(.conversar)
            app.asistentePuestaEnMarcha.continuar(planResuelto: false)
            if !escena.hasPrefix("plan") {
                app.asistentePuestaEnMarcha.continuar(planResuelto: true)
                app.asistentePuestaEnMarcha.continuar(planResuelto: true)
            }
            let modo = escena.hasPrefix("plan") ? "faltan" : "listas"
            let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: modo)), defaults: PreferenciasEnMemoria())
            try await guardar("arranque-\(escena)", AnyView(ConHoja(estado: entorno.estado, piezas: piezas)))
            app.puestaEnMarcha.seguimiento?.cancel()
        }
    }

    @Test("El explorador con lo que no cabe, su ficha y el Centro de salud", .enabled(if: Self.ruta != nil),
          arguments: ["explorador", "ficha", "civitai", "ficha-civitai", "salud"])
    func ventanaExploradorYSalud(escena: String) async throws {
        try await recorrer(contesta: { $0 == .saludEstado ? Self.salud : nil }) { entorno, temporal, guardar in
            if escena == "salud" {
                return try await guardar(escena, AnyView(VistaCentroSalud().padding(Estilo.espacioMargen).frame(maxHeight: .infinity, alignment: .top)))
            }
            if escena.hasSuffix("civitai") {
                let url = try #require(Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json"))
                let real = try #require(try JSONDecoder().decode(RespuestaExplorar.self, from: Data(contentsOf: url)).items.first)
                let noCabe = real.con(encaje: EncajeCatalogo(cabe: false, bytes: 23_800_000_000, memoriaGib: 31, topeGib: 21, razon: "no_cabe"))
                let explorador = try CapturasModelosTests.explorador()
                if escena == "ficha-civitai" {
                    let version = noCabe.versionActual
                    return try await guardar(escena, AnyView(
                        PlanFichaCivitai(item: noCabe, version: version, archivo: version?.archivoPrincipal, cerrar: {}).environment(explorador)
                            .frame(width: 420).padding(Estilo.espacioMargen).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)))
                }
                let cabe = real.con(encaje: EncajeCatalogo(cabe: true, bytes: 2_100_000_000, memoriaGib: 4, topeGib: 21, razon: "cabe"))
                return try await guardar(escena, AnyView(ParDeTarjetas(items: [noCabe, cabe]).environment(explorador)))
            }
            entorno.almacen.origenRecomendados = OrigenRecomendados(
                lector: LectorRecomendadosDoble(valor: try RecomendadosDoble.cache(), fallo: nil), senales: nil, directorio: temporal)
            await entorno.almacen.recomendados.cargarCache()
            let explorador = try CapturasModelosTests.explorador()
            let noCabe = try #require(explorador.hf.items.firstIndex { $0.encaje?.noCabeNinguna == true })
            if escena == "ficha" {
                explorador.ficha = EstadoFicha(fase: .listo, item: explorador.hf.items[noCabe])
                return try await guardar(escena, AnyView(FichaHF(cerrar: {}, posicionExterna: .constant(ScrollPosition())).environment(explorador)))
            }
            // Arriba, uno del que aún se busca una versión que quepa y otro que no cabe del todo.
            explorador.hf.items[0].encaje = EncajeCatalogo(cabe: false, bytes: 152_600_000_000, memoriaGib: 160, topeGib: 99.7,
                                                           razon: "no_cabe", buscaVersion: true)
            explorador.hf.items.swapAt(noCabe, 1)
            entorno.estado.seccion = try #require(Seccion.todasPorId["hf"])
            try await guardar(escena, AnyView(ShellView(estado: entorno.estado).environment(explorador)))
        }
    }
}

/// Cuántas veces se ha preguntado, contado desde el hilo que contesta.
nonisolated private final class ContadorLecturas: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var cuenta = -1

    func siguiente() -> Int {
        cerrojo.withLock { cuenta += 1; return cuenta }
    }
}
