// portabilidad: fixture sintético — carpetas personales de mentira, que no existen en ningún Mac.
//
//  CapturasTareasTests.swift — las pantallas de las tareas en sus estados, tamaños, estilos e idiomas
//
//  Las capturas solo corren con BRIDA_CAPTURAS_TAREAS=<carpeta de salida>. Los datos son de mentira y las frases, las de la app.
//

import AppKit
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Capturas de las tareas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasTareasTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_TAREAS"]

    @Test("Cada pantalla en sus tamaños, estilos e idiomas", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-tareas-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            TemaActivo.compartido.tema = .brida
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        for icono in IconoBrida.allCases {
            for lado in [12, 24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        /// Lo que propone el modelo, con una que la persona ha pasado a Claude Code.
        func hoja(_ con: SemillaTareas, _ entorno: CapturasInterfazTests.Entorno, _ codigo: String, _ tema: TemaBrida, oscuro: Bool) async throws {
            await con.tareas.cuentas.mirar()
            let reparto = RepartoEncargo(encargo: "x", modelo: "qwen4-35b", comun: TareaNueva(carpeta: "/casa/Proyectos/tienda-web", encargo: "x", modelo: "qwen4-35b"))
            await reparto.pensar { try await con.tareas.cliente.repartir(carpeta: $0, encargo: $1, modelo: $2) }
            #expect(reparto.partes.count == 3)
            reparto.partes[2].programa = .claude
            try await CapturasInterfazTests.fotografiar(entorno.raiz {
                PlanRepartoVista(reparto: reparto, modelos: SemillaTareas.modelos, cuentas: con.tareas.cuentas, repartir: { _, _, _ in PlanReparto(tareas: []) }) { _, _ in }
            }.environment(\.locale, entorno.idioma.locale), ancho: 760, alto: 700, oscuro: oscuro,
                en: salida.appending(path: "reparto-hoja-\(codigo)-\(tema.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
        }
        func foto(_ escena: SemillaTareas.Escena, _ idioma: SeleccionIdiomaApp = .espanol, _ codigo: String = "es", ancho: CGFloat = 1_440, alto: CGFloat = 840, tamano: Estilo.TamanoTexto = .estandar,
                  tema: TemaBrida = .brida, contrasteAlto: Bool = false, oscuro: Bool) async throws {
            TemaActivo.compartido.tema = tema
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
            entorno.defaults.set(tema.rawValue, forKey: "tema")
            PreferenciasApp(defaults: entorno.defaults).tamanoTexto = tamano
            let con = try await SemillaTareas.montar(escena, defaults: DefaultsDePrueba.nuevo())
            defer { con.limpiar() }
            if escena == .reparto { return try await hoja(con, entorno, codigo, tema, oscuro: oscuro) }
            let hueco = ancho - (ancho < 1_100 ? 65 : 249)
            try await CapturasInterfazTests.fotografiar(entorno.raiz {
                MarcoSeccion(titulo: TextosZona02c.t("trabajar.titulo")) { EmptyView() } contenido: { con.panel() }
            }.environment(\.locale, entorno.idioma.locale), ancho: hueco, alto: alto - 40, oscuro: oscuro, contrasteAlto: contrasteAlto,
                en: salida.appending(path: "\(escena.rawValue)-\(Int(ancho))-\(codigo)\(contrasteAlto ? "-contraste" : "")-\(tema.rawValue)-\(oscuro ? "oscuro" : "claro").png"))
        }
        /// Lo que se pregunta al quitar varias y lo que se dice después.
        func quitar(_ nombre: String, _ idioma: SeleccionIdiomaApp, _ codigo: String, oscuro: Bool, preparar: (SemillaTareas, GestosTareas) async throws -> Void) async throws {
            TemaActivo.compartido.tema = .brida
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
            let con = try await SemillaTareas.montar(.terminadas, defaults: DefaultsDePrueba.nuevo())
            defer { con.limpiar() }
            let gestos = GestosTareas(tareas: con.tareas, ventana: con.ventana, pila: PilaDeshacer())
            try await preparar(con, gestos)
            try await CapturasInterfazTests.fotografiar(entorno.raiz {
                VistaConjunto(trabajar: con.trabajar, tareas: con.tareas, ventana: con.ventana, gestos: gestos, modelos: SemillaTareas.modelos, memoria: nil).preguntasDeTareas(gestos)
            }.environment(\.locale, entorno.idioma.locale), ancho: 1_040, alto: 760, oscuro: oscuro,
                en: salida.appending(path: "\(nombre)-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
        }
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            for oscuro in [false, true] {
                try await quitar("quitar-pregunta", idioma, codigo, oscuro: oscuro) { con, gestos in
                    let suyas = con.tareas.grupos.acabadas
                    let datos = #"[{"tarea":"\#(suyas[0].id.uuidString)","archivos":["src/textos/en.json","src/carrito.tsx","src/pie.tsx","src/pago.ts"]},{"tarea":"\#(suyas[1].id.uuidString)","archivos":null}]"#
                    gestos.pregunta = .quitar(suyas, pendientes: try JSONDecoder().decode([HechoTarea.Pendiente].self, from: Data(datos.utf8)))
                }
                try await quitar("quitar-hecho", idioma, codigo, oscuro: oscuro) { con, gestos in
                    let una = try #require(con.tareas.grupos.acabadas.first)
                    gestos.quitar([una])
                    try await con.esperar("se quita") { gestos.avisarDeQuitadas }
                }
            }
        }
        for escena in SemillaTareas.Escena.allCases {
            for oscuro in [false, true] { try await foto(escena, oscuro: oscuro) }
            try await foto(escena, .ingles, "en", ancho: 1_280, tema: .vidrio, oscuro: false)
            try await foto(escena, .chinoSimplificado, "zh", ancho: 1_280, tema: .vidrio, oscuro: true)
        }
        for escena in [SemillaTareas.Escena.conjunto, .internet, .lista, .cambios, .nueva, .pregunta] {
            try await foto(escena, ancho: 900, alto: 600, oscuro: false)
            try await foto(escena, .ingles, "en-grande", ancho: 900, alto: 600, tamano: .grande, oscuro: true)
        }
        for escena in [SemillaTareas.Escena.conjunto, .internet, .lista, .cambios] {
            for oscuro in [false, true] { try await foto(escena, contrasteAlto: true, oscuro: oscuro) }
        }
        for tema in TemaBrida.allCases {
            for escena in [SemillaTareas.Escena.conjunto, .lista] {
                for oscuro in [false, true] { try await foto(escena, tema: tema, oscuro: oscuro) }
            }
        }
    }

    @Test("Quien no tiene tareas ve Trabajar igual que en una Brida sin ellas")
    func sinTareasEsIgual() async throws {
        _ = NSApplication.shared
        func foto(_ con: SemillaTareas) async throws -> FotoVentana {
            let ventana = VentanaFoco(con.panel().background(Estilo.fondo), ancho: 1_032, alto: 700)
            defer { ventana.cerrar() }
            try await ventana.asentar()
            // Sin foco: el cursor parpadea y saldría en una foto sí y en otra no.
            ventana.window.makeFirstResponder(nil)
            try await ventana.asentar()
            return try ventana.foto()
        }
        let sin = SemillaTareas(defaults: DefaultsDePrueba.nuevo()), con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        sin.trabajar.tareas = nil
        await con.tareas.conciliar()
        for uno in [sin, con] { uno.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/web", directoryHint: .isDirectory)) }
        #expect(try await foto(sin).distintos(de: foto(con)) == 0)
        for uno in [sin, con] { await uno.trabajar.empezar(modelo: "qwen4-35b") }
        #expect(try await foto(sin).distintos(de: foto(con)) == 0)
    }
}
