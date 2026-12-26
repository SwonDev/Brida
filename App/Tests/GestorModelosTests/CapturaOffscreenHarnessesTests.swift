import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos

/// «Tus programas» con dos instalados de veintiuno, y sin ningún modelo. Las capturas, solo con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas de Programas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturaOffscreenHarnessesTests {
    nonisolated private static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    private static func almacen(conModelo: Bool) -> AlmacenApp {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                 lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil), ahora: Date.init,
                                 firmador: FirmadorFalsoBrida())
        let modelo = ModeloSnapshot(
            idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini", motor: "mtplx", servidorPropio: true, activo: true,
            trabajando: false, ramGib: 69.4, usuarios: ["OMP"], contexto: 262_144, vision: true,
            opcionesContexto: [131_072, 262_144], razonamiento: "auto", razonamientoForzar: false,
            nivelesRazonamiento: [], motores: ["mlx-serve", "mtplx", "omlx"], motorElegido: "mtplx", tokS: nil)
        almacen.inventario.valor = conModelo ? [FilaModelo(modelo: modelo, medicion: nil)] : []
        almacen.inventario.fase = conModelo ? .listo : .vacio
        almacen.harnesses.valor = []
        return almacen
    }

    /// Claude Code por conectar y Codex conectado; los demás, sin instalar.
    private static func conexiones(instalados: Set<String> = ["claude-code", "codex"]) -> [EstadoConexionPersona] {
        CatalogoHarnesses.todos.map { harness in
            let conectado = harness.id == "codex" && instalados.contains("codex")
            return EstadoConexionPersona(
                harness: harness.id, nombre: harness.nombre, instalado: instalados.contains(harness.id), conectado: conectado,
                modelo: conectado ? ModeloPerfilHarness(idBackend: "inkling-2-mini", nombre: "Inkling 2 Mini", contexto: 262_144, vision: true) : nil,
                elegidoPorBrida: conectado, impedimento: nil,
                inicio: conectado ? ConstructorPerfilHarness.inicios[harness.id] : nil)
        }
    }

    /// Tres programas con perfil aparte, uno que ya usa un modelo de Brida por su cuenta, uno con el modelo en su lista y los
    /// que reciben todos los modelos.
    private static var conexionesDeUnMac: [EstadoConexionPersona] {
        let glimmer = ModeloPerfilHarness(idBackend: "muse-glimmer-1.5-30b",
                                          nombre: "Explora 2 30B sin censura (local, visión, ISTA GSQ-RCO, 512K)", contexto: 524_288, vision: true)
        let qwen = ModeloPerfilHarness(idBackend: "qwen4-35b-a3b", nombre: "ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S", contexto: 524_288, vision: true)
        return ["codex", "claude-code", "hermes", "gentle-ai", "omp", "opencode"].compactMap(CatalogoHarnesses.buscar(id:)).map { harness in
            let suyo = ["omp", "opencode"].contains(harness.id)
            return EstadoConexionPersona(
                harness: harness.id, nombre: harness.nombre, instalado: true, conectado: !suyo, modelo: suyo ? nil : glimmer,
                elegidoPorBrida: !suyo,
                impedimento: suyo ? TextosBrida.texto("harness.persona.sincronizado", respaldo: "", causa: harness.nombre) : nil,
                inicio: suyo ? nil : ConstructorPerfilHarness.inicios[harness.id], modeloPropio: harness.id == "hermes" ? qwen : nil)
        }
    }

    private static func vista(conModelo: Bool = true, abierto: String? = nil,
                              instalados: Set<String> = ["claude-code", "codex"]) -> some View {
        VistaConectarHarnesses(modeloInicialID: conModelo ? "inkling-2-mini" : "", harnessInicialID: abierto,
                               conexionesIniciales: conexiones(instalados: instalados), detectarAlAparecer: false, defaults: DefaultsDePrueba.nuevo())
            .environment(almacen(conModelo: conModelo))
            .environment(SuperposicionesBrida())
    }

    @Test("Con dos de veintiuno instalados, los dos se ven sin desplazarse a 1.100 × 800", arguments: ["es", "en", "zh-Hans"])
    func losDosALaVista(codigo: String) async throws {
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        // La sección tiene 1.100 menos la barra lateral y los márgenes; encima van la cabecera y las pestañas.
        let alto = try await RegistroIdiomaActivo.$compartido.withValue(registro) { try await Self.alto(Self.vista()) }
        #expect(alto > 150 && alto <= 640, "todo el contenido, con lo demás plegado, mide \(alto)")
    }

    @Test("Al abrir Programas se detecta lo instalado, y «Actualizar detección» vuelve a mirar")
    func detectaAlAbrir() async throws {
        let vueltas = Mutex(0)
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: "listas")),
                                       defaults: DefaultsDePrueba.nuevo(), pausa: {})
        let vista = VistaConectarHarnesses(
            modeloInicialID: "inkling-2-mini", grupoInicial: CatalogoHarnesses.todos.first?.grupo.rawValue,
            conexionesIniciales: Self.conexiones(),
            detector: { vueltas.withLock { $0 += 1 }; return [] },
            piezas: piezas, defaults: DefaultsDePrueba.nuevo())
            .environment(Self.almacen(conModelo: true))
        let pulsable = VistaPulsable(conCapasDePrueba(vista), ancho: 1_000, alto: 2_400)
        defer { pulsable.cerrar() }
        try await pulsable.esperar("la primera detección") { vueltas.withLock { $0 } == 1 }
        try await pulsable.pulsar(TextosZona02c.t("harness.actualizar-deteccion"))
        try await pulsable.esperar("la segunda detección") { vueltas.withLock { $0 } == 2 }
    }

    private static func alto(_ vista: some View) async throws -> CGFloat {
        let host = NSHostingView(rootView: vista.frame(width: 820))
        host.frame = NSRect(x: 0, y: 0, width: 820, height: 800)
        var anterior: CGFloat = -1
        let estable = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
            host.layoutSubtreeIfNeeded()
            let alto = host.fittingSize.height
            let igual = alto == anterior
            anterior = alto
            return igual && alto > 0
        }
        #expect(estable, "la sección debe asentar su alto")
        return host.fittingSize.height
    }

    @Test("Sin ningún modelo, los instalados siguen a la vista: uno conectado se tiene que poder desconectar")
    func sinModeloSiguenLosInstalados() async throws {
        // La lista llega con la detección: en un Mac cargado, la primera medida puede ser aún la de antes.
        var uno: CGFloat = 0, dos: CGFloat = 0
        for _ in 0..<50 where dos - uno <= 40 {
            uno = try await Self.alto(Self.vista(conModelo: false, instalados: ["codex"]))
            dos = try await Self.alto(Self.vista(conModelo: false))
        }
        #expect(dos - uno > 40, "el segundo programa no añade su fila: \(uno) → \(dos)")
    }

    @Test("Con frases largas y cortas, todas las filas miden igual y llevan sus botones en el mismo sitio",
          arguments: ["es", "en", "zh-Hans"], [820, 988, 1_096] as [CGFloat])
    func filasIguales(codigo: String, ancho: CGFloat) async throws {
        // Las filas llegan en varios fotogramas, y los siguientes al primero no los dibuja esta tarea.
        RegistroIdiomaActivo.compartido.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let conexiones = Self.conexionesDeUnMac
        let escena = EscenaArbol(
            VistaConectarHarnesses(modeloInicialID: "inkling-2-mini", conexionesIniciales: conexiones,
                                   detectarAlAparecer: false, defaults: DefaultsDePrueba.nuevo())
                .environment(Self.almacen(conModelo: true)).environment(SuperposicionesBrida()), ancho: ancho, alto: 1_400)
        defer { escena.cerrar() }
        @MainActor func marco(_ etiqueta: String) -> NSRect? {
            escena.nodo(etiqueta: etiqueta).flatMap { $0.value(forKey: "accessibilityFrame") as? NSRect }
        }
        let conectados = conexiones.filter(\.conectado)
        let desconectar = conectados.map { "\(TextosZona02c.t("harness.desconectar")): \($0.nombre)" }
        #expect(await escena.esperar { desconectar.allSatisfy { marco($0) != nil } }, "\(desconectar)")
        try await escena.asentar(10)
        // De un botón al de la fila siguiente hay siempre lo mismo, y todos acaban a la misma altura del ancho.
        let marcos = desconectar.compactMap(marco)
        let pasos = zip(marcos, marcos.dropFirst()).map { abs($0.midY - $1.midY) }
        #expect((pasos.max() ?? 0) - (pasos.min() ?? 0) < 1.5, "\(pasos)")
        if !FilasPrograma.apiladas(ancho: ancho) {
            #expect((marcos.map(\.maxX).max() ?? 0) - (marcos.map(\.maxX).min() ?? 0) < 1.5, "\(marcos)")
        }
    }

    @Test("Capturas de OMP y su terminal", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturarPrincipal(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            for oscuro in [false, true] {
                for modo in ["faltan", "instalando", "error", "retirado", "listas"] {
                    let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: modo)),
                                                   defaults: DefaultsDePrueba.nuevo(), pausa: { try await Task.sleep(for: .milliseconds(20)) })
                    await piezas.comprobar()
                    let instalacion = Task { if ["instalando", "error"].contains(modo) { await piezas.instalarPrincipal(.tern) } }
                    defer { instalacion.cancel() }
                    if modo == "instalando" {
                        let instalando = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
                            piezas.fases[PiezaBase.tern] == .instalando
                        }
                        #expect(instalando, "la pieza debe quedar instalándose antes de la captura")
                    } else if modo == "error" {
                        let conError = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
                            if case .error = piezas.fases[PiezaBase.tern] { return true }
                            return false
                        }
                        #expect(conError, "la pieza debe quedar con error antes de la captura")
                    }
                    let nombre = "\(modo)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"
                    try await CapturasInterfazTests.fotografiar(
                        VistaConectarHarnesses(modeloInicialID: "inkling-2-mini", conexionesIniciales: Self.conexiones(),
                                               detectarAlAparecer: false, piezas: piezas, defaults: DefaultsDePrueba.nuevo())
                            .environment(Self.almacen(conModelo: true)).environment(SuperposicionesBrida())
                            .padding(24).background(Estilo.fondo), ancho: 900, alto: 480, oscuro: oscuro,
                        en: salida.appending(path: "omp-\(nombre)"))
                    try await CapturasInterfazTests.fotografiar(
                        VStack(alignment: .leading, spacing: 24) {
                            TerminalAjustesVista(preferencias: PreferenciasApp(defaults: DefaultsDePrueba.nuevo()), piezas: piezas)
                            FilaPrincipalPuestaEnMarcha(terminal: .tern, vaConElPlan: false, piezas: piezas)
                            FilaPrincipalPuestaEnMarcha(terminal: .tern, vaConElPlan: true, piezas: piezas)
                        }
                        .environment(Self.almacen(conModelo: true)).environment(SuperposicionesBrida())
                        .padding(24).background(Estilo.fondo), ancho: 620, alto: 420, oscuro: oscuro,
                        en: salida.appending(path: "terminal-\(nombre)"))
                }
            }
        }
    }

    @Test("Capturas", .enabled(if: Self.carpeta != nil), arguments: ["es", "en", "zh-Hans"])
    func capturar(codigo: String) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            for oscuro in [false, true] {
                let tono = oscuro ? "oscuro" : "claro"
                for ancho in [620, 820, 1_320] as [CGFloat] {
                    try await CapturasInterfazTests.fotografiar(
                        Self.vista().padding(24).background(Estilo.fondo), ancho: ancho, alto: 560, oscuro: oscuro,
                        en: salida.appending(path: "programas-\(codigo)-\(Int(ancho))-\(tono).png"))
                }
                // Lo que queda de una ventana de 1.100, 1.440 y 1.920 puntos sin la barra lateral.
                for (ventana, ancho) in [1_100: 852, 1_440: 1_192, 1_920: 1_672] as [Int: CGFloat] {
                    for texto in [Estilo.TamanoTexto.estandar, .grande] {
                        Estilo.tamanoActual = texto
                        defer { Estilo.tamanoActual = .estandar }
                        for abierto in [nil, "hermes"] {
                            try await CapturasInterfazTests.fotografiar(
                                VistaConectarHarnesses(modeloInicialID: "inkling-2-mini", harnessInicialID: abierto,
                                                       conexionesIniciales: Self.conexionesDeUnMac,
                                                       detectarAlAparecer: false, defaults: DefaultsDePrueba.nuevo())
                                    .environment(Self.almacen(conModelo: true)).environment(SuperposicionesBrida())
                                    .padding(24).background(Estilo.fondo), ancho: ancho, alto: 1_000, oscuro: oscuro,
                                en: salida.appending(path: "programas-mac-\(ventana)-\(texto.rawValue)-\(abierto == nil ? "" : "detalle-")\(codigo)-\(tono).png"))
                        }
                    }
                }
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(abierto: "claude-code").padding(24).background(Estilo.fondo), ancho: 820, alto: 900, oscuro: oscuro,
                    en: salida.appending(path: "programas-detalle-\(codigo)-\(tono).png"))
                try await CapturasInterfazTests.fotografiar(
                    Self.vista(conModelo: false).padding(24).background(Estilo.fondo), ancho: 820, alto: 560, oscuro: oscuro,
                    en: salida.appending(path: "programas-sin-modelo-\(codigo)-\(tono).png"))
            }
        }
    }
}
