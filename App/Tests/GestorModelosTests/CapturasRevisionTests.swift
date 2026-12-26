//
//  CapturasRevisionTests.swift — revisar cambios en sus tamaños, temas, idiomas y estados
//
//  Solo corre con BRIDA_CAPTURAS_REVISION=<carpeta de salida>. Lo que se enseña es lo que contestó el programa de verdad
//  sobre un repositorio de muestra.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de revisar cambios", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasRevisionTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_REVISION"]

    private struct Caso {
        let nombre: String
        var elegido = "src/textos/idioma.ts"
        var modo = ModoRevision.seguido
        var seguidos = true
        var preparar: @MainActor (AlmacenRevision) -> Void = { _ in }
    }

    private static func imagen(_ color: NSColor, en url: URL) throws {
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mapa)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 320, height: 200).fill()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 90, y: 30, width: 140, height: 140)).fill()
        NSGraphicsContext.restoreGraphicsState()
        try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
    }

    /// La muestra se grabó antes de que cada archivo llevara su huella y la carpeta dijera lo que está sin unir.
    private static func conHuellas(_ datos: Data, sinUnir: [String] = []) throws -> Data {
        var cuerpo = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let archivos = try #require(cuerpo["archivos"] as? [[String: Any]])
        cuerpo["archivos"] = archivos.map { $0.merging(["huella": $0["ruta"] ?? ""]) { $1 } }
        cuerpo["sin_unir"] = sinUnir
        return try JSONSerialization.data(withJSONObject: cuerpo)
    }

    /// Con BRIDA_REVISION_APP=<carpeta con Contents/Helpers/brida> y BRIDA_REVISION_REPO=<repositorio>: sin nada simulado.
    @Test("Trescientos archivos de un repositorio, con el programa de verdad", .enabled(if: Self.ruta != nil && Self.repo != nil))
    func deVerdad() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true), repo = try #require(Self.repo)
        let entorno = ProcessInfo.processInfo.environment
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-revision-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: temporal) }
        _ = FuentesBrida.registrar()
        var variables = entorno
        variables["HOME"] = temporal.path
        let runner = BackendProcessRunner(configuracion: .init(
            entornoBase: variables, bundleBridaURL: URL(fileURLWithPath: try #require(entorno["BRIDA_REVISION_APP"]))))
        let almacen = AlmacenRevision(origen: .carpeta(repo), cliente: AgentesCliente(ejecutor: runner),
                                      registro: RegistroComentarios(clave: repo, directorio: temporal, deshacer: PilaDeshacer()),
                                      defaults: DefaultsDePrueba.nuevo())
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Repositorio") {}.background(Estilo.fondo), ancho: 1_190, alto: 760)
        defer { ventana.cerrar() }
        let reloj = ContinuousClock()
        let leer = await reloj.measure { await almacen.cargar() }
        try await ventana.asentar()
        try #require(almacen.archivos.count >= 300, "\(almacen.fase)")
        var peor = Duration.zero
        let pasar = reloj.measure {
            for _ in 0..<almacen.archivos.count {
                peor = max(peor, reloj.measure {
                    almacen.mover(1)
                    ventana.window.contentView?.layoutSubtreeIfNeeded()
                    ventana.window.displayIfNeeded()
                })
            }
        }
        print("REVISION-REAL leer=\(leer) pasar=\(pasar / almacen.archivos.count) peor=\(peor)")
        almacen.elegir("grande.txt")
        #expect(almacen.detalle == .enorme(lineas: 130_000))
        almacen.abrirEnorme()
        for _ in 0..<800 where almacen.filas.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(almacen.filas.last == .restoDeArchivo(vistas: 4_000))
        // Alguien que mira el reloj desde el hilo principal mientras se abre entero: lo que se pare la app, se ve aquí.
        var parada = Duration.zero, abriendo = true
        let latido = Task {
            var antes = reloj.now
            while abriendo {
                try? await Task.sleep(for: .milliseconds(2))
                parada = max(parada, reloj.now - antes)
                antes = reloj.now
            }
        }
        let entero = reloj.now
        almacen.verEntero()
        for _ in 0..<3_000 where almacen.filas.count < 100_000 { try await Task.sleep(for: .milliseconds(10)) }
        print("REVISION-REAL entero=\(reloj.now - entero) filas=\(almacen.filas.count) parada=\(parada)")
        #expect(almacen.filas.count > 100_000)
        try await ventana.asentar()
        abriendo = false
        await latido.value
        print("REVISION-REAL parada=\(parada)")
        #expect(parada < .seconds(1), "la app se ha parado \(parada)")
        try #require(ventana.foto().imagen.representation(using: .png, properties: [:])).write(to: salida.appending(path: "real-enorme.png"))
        almacen.elegir("una-linea.min.js")
        for _ in 0..<800 where almacen.detalle == .cargando { try await Task.sleep(for: .milliseconds(10)) }
        try await ventana.asentar()
        try #require(ventana.foto().imagen.representation(using: .png, properties: [:])).write(to: salida.appending(path: "real-una-linea.png"))
    }

    nonisolated private static let repo = ProcessInfo.processInfo.environment["BRIDA_REVISION_REPO"]

    @Test("El código con sus colores, una letra que engaña y lo encontrado, en cada estilo", .enabled(if: Self.ruta != nil))
    func codigo() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-codigo-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        let previo = TemaActivo.compartido.aspecto
        defer {
            TemaActivo.compartido.aspecto = previo
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = FuentesBrida.registrar()
        for icono in IconoBrida.allCases { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: 24)) }
        func igual(_ antes: Int, _ despues: Int, _ texto: String) -> LineaCambio { LineaCambio(tipo: .igual, antes: antes, despues: despues, texto: texto) }
        func menos(_ n: Int, _ texto: String) -> LineaCambio { LineaCambio(tipo: .menos, antes: n, despues: nil, texto: texto) }
        func mas(_ n: Int, _ texto: String) -> LineaCambio { LineaCambio(tipo: .mas, antes: nil, despues: n, texto: texto) }
        let lineas = [
            igual(1, 1, "/* Saluda a quien llega."), igual(2, 2, "   let esto = \"sigue siendo un comentario\" */"),
            igual(3, 3, "@MainActor struct Saludo: View {"),
            menos(4, "    let nombre: String = \"mundo\" // el de siempre"), mas(4, "    let nombre: String = \"Brida\" // el de siempre"),
            menos(5, "    let veces = 3"), mas(5, "    let veces = 12, dueño: Usu\u{430}rio? = nil"),
            igual(6, 6, "    var body: some View {"),
            mas(7, "        Text(\"Hola, \\(nombre.uppercased()) y \\(veces * 2) más\")"), mas(8, "            .padding(8)\u{200B}"),
            menos(7, "        Text(nombre)"), igual(8, 9, "    }"), igual(9, 10, "}"),
        ]
        for tema in TemaBrida.allCases {
            for oscuro in [false, true] {
                let almacen = AlmacenRevision(origen: .carpeta("/tmp/tienda"), cliente: AgentesCliente(ejecutor: EjecutorAgentesDoble { _ in Data() }),
                                              registro: RegistroComentarios(clave: UUID().uuidString, directorio: temporal, deshacer: PilaDeshacer()),
                                              defaults: DefaultsDePrueba.nuevo())
                almacen.recibir(CambiosAgentes(archivos: [ArchivoCambiado(ruta: "Fuentes/Saludo.swift", mas: 4, trozos: [TrozoCambio(lineas: lineas)])]))
                if tema == .brida { almacen.ponerModo(.ladoALado) }
                let busqueda = EstadoBusquedaRevision()
                busqueda.consulta.texto = "nombre"
                busqueda.abrir()
                let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Tienda", busqueda: busqueda) {}, ancho: 1_190, alto: 460)
                defer { ventana.cerrar() }
                // Al hacer la ventana se leen las preferencias, y con ellas el estilo de fábrica.
                TemaActivo.compartido.aspecto = AspectoBrida(tema: tema)
                ventana.vestir(oscuro: oscuro)
                for _ in 0..<100 where busqueda.resultado.total == 0 { try await Task.sleep(for: .milliseconds(10)) }
                try await ventana.asentar()
                try #require(ventana.foto().imagen.representation(using: .png, properties: [:]))
                    .write(to: salida.appending(path: "codigo-\(tema.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
            }
        }
    }

    @Test("Revisar cambios y la carpeta del proyecto", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-revision-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [12, 24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let antes = temporal.appending(path: "antes.png"), ahora = temporal.appending(path: "ahora.png")
        try Self.imagen(.darkGray, en: antes)
        try Self.imagen(.systemTeal, en: ahora)
        let cambios = try Self.conHuellas(Fixture.datos("revision_cambios")), copias = try Fixture.datos("revision_copias")
        let logo = Data(#"{"version_contrato":1,"estado":"ok","error":null,"ruta":"publico/logo.png","antes":null,"tipo":"cambiado","clase":"binario","mas":0,"menos":0,"avisos":[],"antes_en":"\#(antes.path)","ahora_en":"\#(ahora.path)","antes_tamano":18204,"ahora_tamano":21377}"#.utf8)
        let fuente = MuestraRevision.sobre(#""ruta":"publico/fuente.woff2","antes":null,"tipo":"cambiado","clase":"binario","mas":0,"menos":0,"antes_tamano":48230,"ahora_tamano":51904"#)
        let doble = EjecutorAgentesDoble { orden in
            switch orden {
            case .listarCopias: copias
            case .verCarpeta(_, .archivo("publico/logo.png", _)): logo
            case .verCarpeta(_, .archivo): fuente
            default: cambios
            }
        }

        func revision(_ caso: Caso, _ ejecutor: EjecutorAgentesDoble = doble) async throws -> AlmacenRevision {
            let almacen = AlmacenRevision(
                origen: .carpeta("/tmp/tienda"), cliente: AgentesCliente(ejecutor: ejecutor),
                registro: RegistroComentarios(clave: UUID().uuidString, directorio: temporal, deshacer: PilaDeshacer()),
                defaults: DefaultsDePrueba.nuevo())
            almacen.ponerTodosSeguidos(caso.seguidos)
            await almacen.cargar()
            almacen.ponerModo(caso.modo)
            almacen.elegir(caso.elegido)
            for _ in 0..<50 where almacen.detalle == .cargando { try await Task.sleep(for: .milliseconds(10)) }
            for vista in ["src/textos/en.json", "publico/fuente.woff2"] where almacen.registro.vistos.isEmpty || vista != caso.elegido {
                almacen.registro.marcar(vista, vistoComo: vista)
            }
            caso.preparar(almacen)
            return almacen
        }
        func comentar(_ almacen: AlmacenRevision, _ numeros: [Int], _ texto: String) {
            almacen.senaladas = numeros.map { SitioLinea(lado: .ahora, numero: $0) }
            almacen.comentar()
            almacen.escribir(texto)
            almacen.guardarBorrador()
        }
        let comentario = [SeleccionIdiomaApp.espanol: "Si falta un idioma, mejor el español: es el de la mayoría.",
                          .ingles: "If a language is missing, Spanish is better: most people use it.",
                          .chinoSimplificado: "如果缺少某种语言，最好使用西班牙语，因为大多数人都使用它。"]

        func guardar<V: View>(_ nombre: String, idioma: SeleccionIdiomaApp, codigo: String, _ ancho: CGFloat, _ alto: CGFloat, oscuro: Bool, letra: Estilo.TamanoTexto = .estandar, tema: TemaBrida = .brida,
                              @ViewBuilder _ vista: @escaping () -> V) async throws {
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
            entorno.defaults.set(letra.rawValue, forKey: "tamanoTexto")
            entorno.defaults.set(tema.rawValue, forKey: "tema")
            // Lo que queda junto a la barra lateral en una ventana de ese ancho.
            let hueco = ancho - (ancho < 1_100 ? 65 : 249)
            let raiz = entorno.raiz { MarcoSeccion(titulo: Seccion.todasPorId["proyectos"]?.titulo ?? "") { EmptyView() } contenido: { vista() } }
                .environment(\.locale, entorno.idioma.locale)
            try await CapturasInterfazTests.fotografiar(
                raiz, ancho: hueco, alto: alto - 40, oscuro: oscuro,
                en: salida.appending(path: "\(nombre)-\(Int(ancho))-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
        }
        func vista(_ almacen: AlmacenRevision) -> some View {
            VistaRevision(almacen: almacen, volverA: "Tienda") {}.cabeceraBrida(subtitulo: "~/Proyectos/tienda")
        }

        let conComentario = { @MainActor (idioma: SeleccionIdiomaApp) in
            Caso(nombre: "revision", preparar: { comentar($0, [16], comentario[idioma] ?? "") })
        }
        for oscuro in [false, true] {
            for (ancho, alto) in [(900.0, 600.0), (1_100, 800), (1_440, 900), (1_920, 1_080)] {
                try await guardar("revision", idioma: .espanol, codigo: "es", ancho, alto, oscuro: oscuro) { [almacen = try await revision(conComentario(.espanol))] in vista(almacen) }
            }
            for (idioma, codigo) in [(SeleccionIdiomaApp.ingles, "en"), (.chinoSimplificado, "zh")] {
                _ = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
                try await guardar("revision", idioma: idioma, codigo: codigo, 1_440, 900, oscuro: oscuro) { [almacen = try await revision(conComentario(idioma))] in vista(almacen) }
            }
            _ = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
            for caso in [
                Caso(nombre: "lado", modo: .ladoALado, preparar: { comentar($0, [16], comentario[.espanol] ?? "") }),
                Caso(nombre: "escribir", preparar: { almacen in
                    almacen.senaladas = [SitioLinea(lado: .ahora, numero: 15), SitioLinea(lado: .ahora, numero: 16)]
                    almacen.comentar()
                    almacen.escribir("Mejor el español.")
                }),
                Caso(nombre: "invisibles", elegido: "preparar.js"),
                Caso(nombre: "imagen", elegido: "publico/logo.png"),
                Caso(nombre: "binario", elegido: "publico/fuente.woff2"),
                Caso(nombre: "renombrado", elegido: "src/paginas/cesta.tsx"),
                Caso(nombre: "uno-a-uno", seguidos: false, preparar: { comentar($0, [16], comentario[.espanol] ?? "") }),
                Caso(nombre: "uno-a-uno-imagen", elegido: "publico/logo.png", seguidos: false),
            ] {
                try await guardar(caso.nombre, idioma: .espanol, codigo: "es", 1_440, 900, oscuro: oscuro) { [almacen = try await revision(caso)] in vista(almacen) }
            }
            let estados: [(String, EjecutorAgentesDoble)] = [
                ("vacio", EjecutorAgentesDoble { _ in MuestraRevision.sobre(#""con_git":true,"archivos":[]"#) }),
                ("sin-git", EjecutorAgentesDoble { _ in MuestraRevision.sobre(#""con_git":false,"archivos":[]"#) }),
                ("fallo", EjecutorAgentesDoble { _ in Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"no_esta","mensaje":"No se encuentra «/tmp/tienda»."}}"#.utf8) }),
                ("enorme", EjecutorAgentesDoble { _ in MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("datos/grande.csv", mas: 130_000))],"sin_mirar":true"#) }),
            ]
            for (nombre, ejecutor) in estados {
                try await guardar(nombre, idioma: .espanol, codigo: "es", 1_100, 800, oscuro: oscuro) { [almacen = try await revision(Caso(nombre: nombre), ejecutor)] in vista(almacen) }
            }
            let aMedias = EjecutorAgentesDoble { [medias = try Self.conHuellas(Fixture.datos("revision_cambios"), sinUnir: ["publico/portada.png"])] _ in medias }
            try await guardar("sin-unir", idioma: .espanol, codigo: "es", 1_440, 900, oscuro: oscuro) { [almacen = try await revision(Caso(nombre: "sin-unir"), aMedias)] in vista(almacen) }
            // Una copia dice además qué pasaría al llevarla.
            let copia = CopiaTrabajo(id: "a1", titulo: "Traducir la web al inglés", carpeta: "/tmp/tienda",
                                     guardados: [GuardadoCopia(n: 0), GuardadoCopia(n: 1, titulo: "Textos en inglés"),
                                                 GuardadoCopia(n: 2, sinGuardar: ["src/.GIT"])])
            for (nombre, prueba) in [
                ("copia-lista", #""resultado":"lista","como":"confirmado","motivo":null,"archivos":["a"]"#),
                ("copia-rechazada", #""resultado":"rechazada","archivos":[{"ruta":"src/textos/idioma.ts","motivo":"bloqueado"},{"ruta":"src/Icon","motivo":"reservado"}]"#),
            ] {
                let ejecutor = EjecutorAgentesDoble { orden in if case .probarLlevar = orden { MuestraRevision.sobre(prueba) } else { cambios } }
                let almacen = AlmacenRevision(origen: .copia(copia), cliente: AgentesCliente(ejecutor: ejecutor),
                                              registro: RegistroComentarios(clave: UUID().uuidString, directorio: temporal, deshacer: PilaDeshacer()),
                                              defaults: DefaultsDePrueba.nuevo())
                await almacen.cargar()
                almacen.elegir("src/textos/idioma.ts")
                try await guardar(nombre, idioma: .espanol, codigo: "es", 1_440, 900, oscuro: oscuro) { vista(almacen) }
            }
            let proyecto = ProyectoLocal(nombre: "Tienda", carpeta: "/tmp/tienda")
            let proyectos = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: temporal.appending(path: "p.json")), deshacer: PilaDeshacer())
            try await guardar("proyecto", idioma: .espanol, codigo: "es", 900, 420, oscuro: oscuro) {
                ContenedorSeccion {
                    VStack(spacing: Estilo.espacioSeccion) {
                        PanelCarpetaProyecto(proyecto: proyecto, proyectos: proyectos, cliente: AgentesCliente(ejecutor: doble)) { _ in }
                        PanelCarpetaProyecto(proyecto: ProyectoLocal(nombre: "Nuevo"), proyectos: proyectos, cliente: AgentesCliente(ejecutor: doble)) { _ in }
                    }
                }
            }
        }
        for tema in TemaBrida.allCases {
            for oscuro in [false, true] {
                let abierta = try await revision(Caso(nombre: "tema", preparar: { recien in
                    recien.senaladas = [SitioLinea(lado: .ahora, numero: 16)]
                    recien.comentar()
                    recien.escribir("Mejor el español.")
                }))
                try await guardar("tema-\(tema.rawValue)", idioma: .espanol, codigo: "es", 1_440, 900, oscuro: oscuro, tema: tema) { vista(abierta) }
            }
        }
        for ancho in [900.0, 1_440] {
            try await guardar("grande", idioma: .espanol, codigo: "es", ancho, 900, oscuro: false, letra: .grande) { [almacen = try await revision(conComentario(.espanol))] in vista(almacen) }
        }
    }
}
