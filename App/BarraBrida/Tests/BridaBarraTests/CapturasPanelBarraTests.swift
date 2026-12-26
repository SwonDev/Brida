import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

/// El panel de la barra en claro y oscuro, con la memoria de Ollama entera, a medias o sin leer.
/// Solo corre con BRIDA_CAPTURAS_INTERFAZ=<carpeta>.
@Suite("Capturas del panel de la barra", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasPanelBarraTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    enum Lectura: String, CaseIterable {
        case medida
        case pesosIlegibles = "pesos-ilegibles"
        case sinDato = "sin-dato"
    }

    @Test("El panel según lo que se pueda leer de Ollama", .enabled(if: Self.ruta != nil), arguments: Lectura.allCases)
    func panel(lectura: Lectura) async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let procesos = ProcesosFake(
            inicios: [4242: 100, 4243: 200], huellas: lectura == .sinDato ? [4242: 35.6] : [4242: 35.6, 60: 0.6, 70: 1.4],
            pids: [8811: 4242, 8813: 4243, 8737: 70], vivos: [4242, 4243], swapUsada: 1.8, swapTotal: 8,
            mapeados: lectura == .medida ? [60: ["blob": 6_335_076_761]] : [:],
            aplicaciones: [ProcesoExternoBarra(pid: 60, aplicacion: .ollama, llevaModelo: true)])
        try FileManager.default.createDirectory(at: prueba.rutas.registroMotores.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(#"""
        {"buscador": {"gestion": "servicio", "modelo": {"id": "embeddinggemma-2", "nombre": "EmbeddingGemma 2"},
                      "servicio": {"url": "http://127.0.0.1:8737"}}}
        """#.utf8).write(to: prueba.rutas.registroMotores)
        let red = RedFake(escuchando: [8811],
                          saludPorPuerto: [8811: SaludBarra(modelo: "inkling-2-mini", enVuelo: false)])
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                         sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(),
                         wiredDirecto: { nil })
        for codigo in ["es", "en", "zh-Hans"] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
            defer { idioma.seleccion = .sistema }
            await vm.refrescar()
            for oscuro in [false, true] {
                let nombre = "barra-\(lectura.rawValue)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"
                try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale),
                                      oscuro: oscuro, en: salida.appendingPathComponent(nombre))
            }
        }
    }

    @Test("El panel con cada estilo de Brida", .enabled(if: Self.ruta != nil), arguments: TemaBrida.allCases)
    func estilos(tema: TemaBrida) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer {
            idioma.seleccion = .sistema
            AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica))
        }
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: tema))
        let (vm, prueba) = try await Self.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        for oscuro in [false, true] {
            try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                                  en: salida.appendingPathComponent("barra-\(tema.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
        }
    }

    @Test("La pregunta antes de desvincular una cuenta", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func desvincular(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await Self.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        vm.solicitar(.desvincularCuenta("hf"))
        for oscuro in [false, true] {
            try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                                  en: salida.appendingPathComponent("desvincular-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
        }
    }

    /// Lo que se ve al abrir con un modelo y cinco avisos, que es lo que tiene que caber sin desplazarse.
    static func vistaDeUnVistazo() async throws -> (BarraVM, RutasDePrueba) {
        let prueba = try RutasDePrueba()
        let avisos: [String: [String: String]] = [
            "acceso:por-renovar": ["texto": "«Acceso almacenamiento» es de una versión anterior y conviene renovarlo para que los discos externos sigan a mano.", "severidad": "aviso", "accion": "arreglar:acceso_por_renovar:acceso"],
            "caida:inkling-2-mini": ["texto": "Inkling 2 Mini se cerró con error y Brida lo ha vuelto a encender.", "severidad": "error"],
            "volumen:Datos": ["texto": "Datos no está montado: los modelos guardados allí no están disponibles.", "severidad": "aviso"],
            "motor-seguro:mlx-vlm:0.9": ["texto": "Hay una versión de MLX-VLM sin el fallo de seguridad de la que usas.", "severidad": "aviso"],
            "pruebas_pesadas:agotado:h3": ["texto": "«Vídeo largo» no se completó tras 3 intentos.", "severidad": "error", "accion": "reintentar:h3"],
        ]
        let raiz = try JSONSerialization.data(withJSONObject: ["avisos": avisos])
        try raiz.write(to: prueba.rutas.estado("vigilante.json"))
        try Data("[]".utf8).write(to: prueba.rutas.estado("descargas.json"))
        let red = RedFake(escuchando: [8811], saludPorPuerto: [8811: SaludBarra(modelo: "inkling-2-mini", enVuelo: false)])
        let procesos = ProcesosFake(huellas: [4242: 58.2], pids: [8811: 4242], vivos: [4242], usada: 71, swapUsada: 1.8, swapTotal: 8)
        let ahora = Date()
        let muestras = (0..<59).map { minuto in
            MuestraMemoriaBarra(fecha: ahora.addingTimeInterval(Double(minuto - 60) * 60), gib: minuto < 12 ? 0 : minuto < 30 ? 24 : 58)
        }
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                         sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(),
                         historial: HistorialFijo(muestras: muestras), wiredDirecto: { nil }, leerProgramas: { _ in programasDePrueba })
        vm.alAbrirPanel()
        await vm.refrescar()
        return (vm, prueba)
    }

    /// Un día cualquiera: dos modelos cargados, uno trabajando, y otro bajando.
    static func diaCualquiera(baja: Bool) async throws -> (BarraVM, RutasDePrueba) {
        let prueba = try RutasDePrueba()
        var catalogo = try #require(JSONSerialization.jsonObject(with: Fixture.datos("catalogo")) as? [String: Any])
        let base = try #require(catalogo["inkling-2-mini"] as? [String: Any])
        catalogo = [:]
        for (id, nombre, puerto) in [("qwen4-35b-a3b", "Qwen4 35B-A3B", 8821), ("gemma-4-12b", "Gemma 4 12B", 8811)] {
            catalogo[id] = base.merging(["nombre": nombre, "compartido": ["puerto": puerto, "servicio": "ai.prueba.\(id)"]]) { $1 }
        }
        try JSONSerialization.data(withJSONObject: catalogo).write(to: prueba.rutas.catalogo)
        try Data(#"{"avisos": {}}"#.utf8).write(to: prueba.rutas.estado("vigilante.json"))
        try Data("[]".utf8).write(to: prueba.rutas.estado("detectados.json"))
        if !baja { try Data("[]".utf8).write(to: prueba.rutas.estado("descargas.json")) }
        // OMP está recibiendo una respuesta de Qwen4.
        let red = RedFake(escuchando: [8811, 8812, 8821], saludPorPuerto: [
            8811: SaludBarra(modelo: "gemma-4-12b", enVuelo: false), 8821: SaludBarra(modelo: "qwen4-35b-a3b", enVuelo: false),
            8812: SaludBarra(modelo: "qwen4-35b-a3b", enVuelo: true, respuestas: ["qwen4-35b-a3b": 1])])
        let procesos = ProcesosFake(huellas: [4242: 13.8, 4243: 37.9], pids: [8811: 4242, 8821: 4243], vivos: [4242, 4243],
                                    usada: 68.2, swapUsada: 0.4, swapTotal: 2)
        let ahora = Date()
        let muestras = (0..<59).map { minuto in
            MuestraMemoriaBarra(fecha: ahora.addingTimeInterval(Double(minuto - 60) * 60), gib: minuto < 9 ? 0 : minuto < 26 ? 13.8 : 51.7)
        }
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red),
                         ejecutor: ServicioDePrueba(),
                         sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(),
                         historial: HistorialFijo(muestras: muestras), wiredDirecto: { nil }, leerProgramas: { _ in programasDePrueba })
        vm.alAbrirPanel()
        await vm.refrescar()
        return (vm, prueba)
    }

    /// El Mac casi lleno: cinco modelos, uno contestando, otro que abrió LM Studio, un servicio y nombres largos y en chino.
    static func macCasiLleno() async throws -> (BarraVM, RutasDePrueba) {
        let prueba = try RutasDePrueba()
        var catalogo = try #require(JSONSerialization.jsonObject(with: Fixture.datos("catalogo")) as? [String: Any])
        let base = try #require(catalogo["inkling-2-mini"] as? [String: Any])
        catalogo = [:]
        var red = RedFake(escuchando: [8812, 8737])
        var procesos = ProcesosFake(huellas: [60: 9.4, 61: 0.7, 70: 1.4], pids: [8737: 70], presion: 4, usada: 126.4,
                                    swapUsada: 14.2, swapTotal: 16,
                                    aplicaciones: [ProcesoExternoBarra(pid: 60, aplicacion: .lmStudio, llevaModelo: true),
                                                   ProcesoExternoBarra(pid: 61, aplicacion: .lmStudio, llevaModelo: false)])
        procesos.mapeados = [60: [:], 61: [:]]
        for (i, (id, nombre, gib)) in [("a", "Qwen4 35B-A3B Instruct Abliterated Uncensored 2027 Edición Extendida", 38.2),
                                       ("b", "通义千问视觉语言模型旗舰版长上下文增强指令微调版本", 21.7), ("c", "Gemma 4 12B", 13.8),
                                       ("d", "Glimmer", 19.6), ("e", "Mistral 5 Nano", 11.3)].enumerated() {
            let puerto = 8821 + i
            catalogo[id] = base.merging(["nombre": nombre, "compartido": ["puerto": puerto, "servicio": "ai.prueba.\(id)"]]) { $1 }
            red.escuchando.insert(puerto)
            red.saludPorPuerto[puerto] = SaludBarra(modelo: id, enVuelo: false)
            procesos.pids[puerto] = Int32(4_000 + i)
            procesos.huellas[Int32(4_000 + i)] = gib
        }
        red.saludPorPuerto[8812] = SaludBarra(modelo: "a", enVuelo: true, respuestas: ["a": 2])
        try JSONSerialization.data(withJSONObject: catalogo).write(to: prueba.rutas.catalogo)
        try Data(#"{"avisos": {}}"#.utf8).write(to: prueba.rutas.estado("vigilante.json"))
        for archivo in ["detectados.json", "descargas.json"] { try Data("[]".utf8).write(to: prueba.rutas.estado(archivo)) }
        try FileManager.default.createDirectory(at: prueba.rutas.registroMotores.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"""
        {"buscador": {"gestion": "servicio", "modelo": {"id": "embeddinggemma-2", "nombre": "EmbeddingGemma 2"},
                      "servicio": {"url": "http://127.0.0.1:8737"}}}
        """#.utf8).write(to: prueba.rutas.registroMotores)
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: procesos, red: red),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                         sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil },
                         leerProgramas: { _ in [
                             ProgramaMemoriaBarra(ruta: "/System/Applications/Photos.app", nombre: "Adobe Photoshop 2027 (Beta) para la edición de vídeo", gib: 12.4),
                             ProgramaMemoriaBarra(ruta: "/usr/bin/true", nombre: RepartoProgramasMemoria.enSegundoPlano, gib: 3.1),
                             ProgramaMemoriaBarra(ruta: "/System/Applications/Notes.app", nombre: "网易云音乐", gib: 0.9)] })
        vm.alAbrirPanel()
        await vm.refrescar()
        return (vm, prueba)
    }

    @Test("Con el Mac casi lleno, cada cosa sale una vez y el que contesta lo dice")
    func macCasiLlenoCuadra() async throws {
        let (vm, prueba) = try await Self.macCasiLleno()
        defer { prueba.limpiar() }
        let instantanea = try #require(vm.instantanea)
        #expect(instantanea.modelosCargados.count == 5)
        #expect(instantanea.modelosCargados.filter(\.trabajando).map(\.id) == ["a"])
        #expect(instantanea.externos.map(\.nombre) == ["LM Studio"])
        #expect(instantanea.pidsDeModelos == [4_000, 4_001, 4_002, 4_003, 4_004, 60, 61, 70])
        #expect(vm.vistazo?.presion?.tono == .error)
        #expect(vm.vistazo?.estado?.frase == TextosZona02e.t("barra.formato.mac-justo"), "no «cerca del techo» con el Mac lleno")
        #expect(try #require(vm.vistazo?.reparto).enUso <= 1)
    }

    @Test("El Mac casi lleno", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func fotosDelMacCasiLleno(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await Self.macCasiLleno()
        defer { prueba.limpiar() }
        for oscuro in [false, true] {
            try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                                  en: salida.appendingPathComponent("lleno-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
        }
        // Las mismas frases que da el servicio (`idioma.py`).
        let (recibe, abierto, corta) = switch codigo {
        case "en": ("Codex is getting a reply.", "OMP has it open, but isn’t asking for anything right now.", "Any reply in progress will be cut off.")
        case "zh-Hans": ("Codex正在接收回复。", "OMP已打开它，但目前没有请求。", "正在生成的回复会中断。")
        default: ("Codex está recibiendo una respuesta.", "OMP lo tiene abierto, sin pedir nada ahora.", "Lo que esté a medias se corta.")
        }
        try FileManager.default.createDirectory(at: prueba.rutas.control.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        cat <<'FIN'
        {"version_contrato": 1, "accion": "liberar", "estado": "preparado", "cambios": [], "efectos": [], "propagacion_remota": false,
         "requiere_confirmacion": true, "consecuencia": "\(corta)", "error": null,
         "confirmacion": {"requerida": true, "huella": "h", "confirmado": false,
                          "interrumpir": [{"programa": "codex", "contesta": true, "mensaje": "\(recibe)"},
                                          {"programa": "omp", "contesta": false, "mensaje": "\(abierto)"}]}}
        FIN
        """.write(to: prueba.rutas.control, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: prueba.rutas.control.path)
        vm.solicitar(.descargarModelo("a"))
        for _ in 0..<200 where vm.confirmacion == nil { try await Task.sleep(for: .milliseconds(10)) }
        for oscuro in [false, true] {
            try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                                  en: salida.appendingPathComponent("quitar-contestando-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
        }
    }

    private struct HistorialFijo: AlmacenHistorialMemoria {
        let muestras: [MuestraMemoriaBarra]
        func leer() -> HistorialMemoriaBarra { HistorialMemoriaBarra(muestras) }
        func guardar(_ historial: HistorialMemoriaBarra) {}
    }

    @Test("Con un modelo y cinco avisos cabe sin desplazarse, en los tres idiomas", arguments: ["es", "en", "zh-Hans"])
    func cabeSinDesplazarse(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let (vm, prueba) = try await Self.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        #expect(vm.instantanea?.modelosCargados.count == 1)
        #expect(vm.instantanea?.avisos.count == 5)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let host = NSHostingView(rootView: PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale))
        host.frame = NSRect(x: 0, y: 0, width: DisenoBarra.anchoPanel, height: DisenoBarra.altoMaximo)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let alto = host.fittingSize.height
        #expect(alto > 400 && alto <= DisenoBarra.altoMaximo, "mide \(alto)")
        #expect(vm.programas?.count == ProgramaMemoriaBarra.cuantos, "la medida cuenta con los tres programas")
    }

    @Test("Un día cualquiera, con y sin descarga", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func unDiaCualquiera(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        for baja in [false, true] {
            let (vm, prueba) = try await Self.diaCualquiera(baja: baja)
            defer { prueba.limpiar() }
            for abierto in [false, true] {
                vm.establecerSeccion("memoria", abierta: abierto)
                vm.establecerSeccion("mas", abierta: abierto)
                for oscuro in [false, true] {
                    let nombre = "dia-\(baja ? "bajando" : "quieto")-\(abierto ? "abierto-" : "")\(codigo)-\(oscuro ? "oscuro" : "claro").png"
                    try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale),
                                          oscuro: oscuro, en: salida.appendingPathComponent(nombre))
                }
            }
        }
    }

    @Test("Con dos modelos cargados, uno contestando y otro bajando, cada cosa se dice con sus palabras", arguments: ["es", "en", "zh-Hans"])
    func trabajando(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        let (vm, prueba) = try await Self.diaCualquiera(baja: true)
        defer { prueba.limpiar() }
        let instantanea = try #require(vm.instantanea)
        #expect(instantanea.modelosCargados.count == 2 && instantanea.modelosCargados.filter(\.trabajando).map(\.id) == ["qwen4-35b-a3b"])
        #expect(instantanea.descargasEnCurso.count == 1)
        #expect(instantanea.motoresEnMarcha == ["mtplx"])
        let salida = Self.ruta.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let salida { try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true) }
        let carpeta = CarpetaDePrueba()
        let utilidades = LasDieciseisTests.almacen(en: carpeta.url, encendidas: [.monitor, .portapapeles])
        utilidades.enUtilidades = false
        func foto(_ nombre: String) async throws {
            for oscuro in [false, true] {
                let vista = PanelBarra(vm: vm, utilidades: utilidades).environment(idioma).environment(\.locale, idioma.locale)
                guard let salida else { continue }
                try await fotografiar(vista, oscuro: oscuro, en: salida.appendingPathComponent("trabajando-\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
        try await foto("1-al-abrir")
        for clave in BarraVM.secciones { vm.establecerSeccion(clave, abierta: true) }
        try await foto("2-todo-abierto")
        for clave in BarraVM.secciones { vm.establecerSeccion(clave, abierta: false) }
        vm.irA(.anadir)
        for _ in 0..<200 where vm.recomendaciones == .leyendo { try await Task.sleep(for: .milliseconds(10)) }
        try await foto("3-anadir")
        vm.irA(.mantenimiento)
        try await foto("4-motores")
    }

    @Test("Con cualquier tamaño de letra", .enabled(if: Self.ruta != nil), arguments: TamanoTextoBrida.allCases)
    func tamanos(tamano: TamanoTextoBrida) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let carpeta = CarpetaDePrueba()
        let utilidades = LasDieciseisTests.almacen(en: carpeta.url, encendidas: [.monitor, .portapapeles, .sonido, .brillo])
        for codigo in tamano == .maximo ? ["es", "en", "zh-Hans"] : ["es"] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
            defer { idioma.seleccion = .sistema }
            AspectoBarra.compartido.aplicar(.deFabrica, tamano: tamano)
            func foto(_ vm: BarraVM, _ nombre: String) async throws {
                try await fotografiar(PanelBarra(vm: vm, utilidades: utilidades).environment(idioma).environment(\.locale, idioma.locale),
                                      oscuro: false, visible: 2_400, en: salida.appendingPathComponent("letra-\(tamano.rawValue)-\(nombre)-\(codigo).png"))
            }
            let (dia, prueba) = try await Self.diaCualquiera(baja: true)
            defer { prueba.limpiar() }
            for clave in BarraVM.secciones { dia.establecerSeccion(clave, abierta: true) }
            try await foto(dia, "1-abierto")
            dia.irA(.anadir)
            for _ in 0..<200 where dia.recomendaciones == .leyendo { try await Task.sleep(for: .milliseconds(10)) }
            try await foto(dia, "2-anadir")
            dia.irA(.mantenimiento)
            try await foto(dia, "3-motores")
            dia.irA(.utilidades)
            for pantalla in [PantallaUtilidades.lista, .elegir] + (tamano == .maximo ? IdUtilidadBarra.allCases.map(PantallaUtilidades.utilidad) : []) {
                utilidades.ir(a: pantalla)
                let nombre = if case let .utilidad(id) = pantalla { id.rawValue } else { "\(pantalla)" }
                try await foto(dia, "4-\(nombre)")
            }
            let (avisos, pruebaAvisos) = try await Self.vistaDeUnVistazo()
            defer { pruebaAvisos.limpiar() }
            utilidades.enUtilidades = false
            avisos.mostrar("No se pudo abrir la carpeta de los modelos.", tono: .error)
            try await foto(avisos, "5-avisos")
        }
    }

    @Test("Los dos paneles con cada estilo", .enabled(if: Self.ruta != nil), arguments: TemaBrida.allCases)
    func panelesPorEstilo(tema: TemaBrida) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        defer {
            idioma.seleccion = .sistema
            AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica))
        }
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: tema))
        let (vm, prueba) = try await Self.diaCualquiera(baja: true)
        defer { prueba.limpiar() }
        for destino in [SubpanelBarra.principal, .anadir, .mantenimiento] {
            vm.irA(destino)
            for _ in 0..<200 where destino == .anadir && vm.recomendaciones == .leyendo { try await Task.sleep(for: .milliseconds(10)) }
            for oscuro in [false, true] {
                try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale), oscuro: oscuro,
                                      en: salida.appendingPathComponent("estilo-\(tema.rawValue)-\(destino.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Lo que se lee al abrir", .enabled(if: Self.ruta != nil), arguments: ["es", "en", "zh-Hans"])
    func alAbrir(codigo: String) async throws {
        LetrasDePrueba.registrar()
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let (vm, prueba) = try await Self.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        defer { idioma.seleccion = .sistema }
        for oscuro in [false, true] {
            for todo in [false, true] {
                for clave in BarraVM.secciones { vm.establecerSeccion(clave, abierta: todo) }
                let nombre = "barra-\(todo ? "todo-abierto" : "al-abrir")-\(codigo)-\(oscuro ? "oscuro" : "claro").png"
                try await fotografiar(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale),
                                      oscuro: oscuro, en: salida.appendingPathComponent(nombre))
            }
        }
    }

    func fotografiar(_ vista: some View, oscuro: Bool, visible: CGFloat = 1_400, en url: URL) async throws {
        let marco = NSRect(x: -30_000, y: -30_000, width: DisenoBarra.anchoPanel, height: DisenoBarra.altoMaximo)
        let ventana = NSWindow(contentRect: marco, styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: vista.environment(\.colorScheme, oscuro ? .dark : .light))
        ventana.contentView = host
        ventana.orderBack(nil)
        let medidor = AltoPanelBarra()
        defer { ventana.contentView = nil; ventana.close() }
        for _ in 0..<6 {
            // El mismo alto que el panel de verdad.
            medidor.ajustar(host, visible: visible) { ventana.setContentSize(NSSize(width: DisenoBarra.anchoPanel, height: $0)) }
            try await Task.sleep(for: .milliseconds(50))
        }
        let mapa = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: mapa)
        try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
    }
}
