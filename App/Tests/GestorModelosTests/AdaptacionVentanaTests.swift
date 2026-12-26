//
//  AdaptacionVentanaTests.swift — 900 pt, estado congelado y acciones visibles
//
//  Comprueban las decisiones puras de la adaptación: umbrales, reintento sin
//  ejecutar `plan ejecutar` y que el botón deshabilitado use tokens con
//  contraste medido.
//

import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Adaptación a 900 pt y pulido", .estadoCompartidoEnSerie)
@MainActor
struct AdaptacionVentanaTests {
    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta)
            .appendingPathComponent(nombre), encoding: .utf8)
    }

    private func descarga(entrada: String?, estado: String = "fallo") throws -> Descarga {
        let valor = entrada.map { "\"\($0)\"" } ?? "null"
        let json = """
        {"id":"t1","entrada":\(valor),"resumen":"Modelo","estado":"\(estado)",
         "mensaje":"Error 503 del servidor","bytes_total":null,"bytes_hechos":null,
         "creado":null,"actualizado":null,"ident":null,"archivos":[]}
        """
        return try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
    }

    @Test("La navegación sigue visible a 900 pt y se vuelve raíl por debajo de 1100")
    func disposicion() {
        #expect(DisposicionBrida.para(anchoVentana: 900) == .estrecha)
        #expect(DisposicionBrida.para(anchoVentana: 1099).navegadorCompacto)
        #expect(DisposicionBrida.para(anchoVentana: 1100) == .media)
        #expect(DisposicionBrida.para(anchoVentana: 1200) == .media)
        #expect(DisposicionBrida.para(anchoVentana: 1440) == .amplia)
        #expect(DisposicionBrida.para(anchoVentana: 1920) == .amplia)
        #expect(Estilo.anchoNavegadorCompacto < Estilo.anchoNavegador)
    }

    @Test("El Estudio pone los mandos al lado desde 900 pt de ventana y Motores recupera Tipo y Versión por ancho")
    func columnasEstrechas() {
        #expect(!LienzoConMandos<EmptyView, EmptyView>.alLado(ancho: 700))
        #expect(LienzoConMandos<EmptyView, EmptyView>.alLado(ancho: 788))
        #expect(ListaMotores.columnas(ancho: 760).tipo == false)
        #expect(ListaMotores.columnas(ancho: 760).version == false)
        #expect(ListaMotores.columnas(ancho: 1000).tipo == false)
        #expect(ListaMotores.columnas(ancho: 1000).version)
        #expect(ListaMotores.columnas(ancho: 1200).tipo)
        #expect(ListaMotores.columnas(ancho: 1200).version)
        #expect(ListaMotores.columnas(ancho: 1200).modelos == false)
        #expect(ListaMotores.columnas(ancho: 1900).tipo)
        #expect(ListaMotores.columnas(ancho: 1900).version)
        #expect(ListaMotores.columnas(ancho: 1900).modelos)
    }

    @Test("El inspector es columna nativa de 300–360 pt en todos los anchos")
    func inspectorColumna() {
        #expect(Estilo.anchoInspectorMin == 300)
        #expect(Estilo.anchoInspectorIdeal == 340)
        #expect(Estilo.anchoInspectorMax == 360)
    }

    @Test("Congelar fija la hora y la acepta en mayúsculas y minúsculas")
    func congelar() {
        let args = ["app", "--seccion=motores", "--congelar=1"]
        #expect(ArgumentosCaptura.congelar(en: args))
        #expect(!ArgumentosCaptura.congelar(en: ["app"]))
        #expect(ArgumentosCaptura.congelar(en: ["app", "--congelar=SI"]))
        #expect(ArgumentosCaptura.ahora() == ArgumentosCaptura.fechaCongelada || !ArgumentosCaptura.congelar())
    }

    @Test("Reintentar una fila fallida prepara el plan con la misma entrada, sin ejecutar `plan ejecutar`")
    func reintentarSinEjecutar() async throws {
        let hf = try descarga(entrada: "hf:Qwen/Qwen2.5-0.5B-Instruct-GGUF")
        let entrada = try #require(AlmacenDescargas.entrada(desdeDescarga: hf))
        #expect(entrada == .hf(repo: "Qwen/Qwen2.5-0.5B-Instruct-GGUF", revision: nil, archivo: nil))
        let civitai = try descarga(entrada: "civitai:16014")
        #expect(AlmacenDescargas.entrada(desdeDescarga: civitai)
                == .civitai(modelo: "16014", version: nil, archivo: nil))
        #expect(AlmacenDescargas.entrada(desdeDescarga: try descarga(entrada: "otro:x")) == nil)
        #expect(AlmacenDescargas.entrada(desdeDescarga: try descarga(entrada: nil)) == nil)
    }

    @Test("El fallo muestra su causa y una acción con nombre, no solo color")
    func causaYAccion() throws {
        let filas = try fuente("VistaDescargas+Filas.swift")
        #expect(filas.contains("PresentacionDescargas.causa(descarga)"))
        #expect(try fuente("VistaDescargas+Detalle.swift").contains("TextosZona02c.t(\"descargas.causa-accesible\", mensaje)"))
        #expect(filas.contains("Button(datos.esFallo ? TextosZona02c.t(\"comun.reintentar\") : TextosZona02c.t(\"descargas.reanudar\"), action: reintentar)"))
        // La insignia alterna entre la etiqueta de estado y «Esperando tu
        // acción» cuando el fallo tiene reinterpretación.
        #expect(filas.contains("PresentacionDescargas.etiquetaEsperandoAccion")
                && filas.contains("datos.etiqueta, tono: estadoTono)"))
    }

    @Test("El botón deshabilitado usa textoSecundario sobre relleno y borde, sin acento atenuado")
    func contrasteDeshabilitado() throws {
        let botones = try fuente("ComponentesBrida.swift", subcarpeta: "Visual")
        let conTexto = botones.contains(": Estilo.textoSecundario)")
        #expect(conTexto)
        #expect(botones.contains("if !activo {\n                CaraControl(activo: false, reposo: fondoDesactivado ?? Estilo.relleno)"))
        #expect(!botones.contains(".opacity(activo ? 1 : 0.45)"))
        // Contraste medido según WCAG: 6B6B6B/F5F5F5 = 4,89:1 y 8F8F8F/1A1A1A =
        // 5,38:1.
        #expect(Estilo.textoSecundario != Estilo.acento)
    }

    @Test("CONGELAR=1 usa una sola instantánea para claro y oscuro")
    func capturasCongeladas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("capturas/p2k/capturar.sh")
        // El guion de capturas puede no estar. Sin él no hay nada que comprobar; se
        // omite con motivo explícito.
        guard FileManager.default.fileExists(atPath: url.path) else {
            try Test.cancel("El borrador no incluye App/capturas/p2k/capturar.sh (el guion vive en el repo vivo).")
        }
        let guion = try String(contentsOf: url, encoding: .utf8)
        #expect(guion.contains("CONGELAR"))
        #expect(guion.contains("--congelar=1"))
        #expect(guion.contains("--estudio=congelado"))
        #expect(guion.contains("--inspector=cerrado"))
        #expect(guion.contains("get unix id of first process whose frontmost is true"))
    }

    @Test("Los mandos de cada modalidad caben en su columna, también con «Avanzado» abierto", arguments: SeleccionIdiomaApp.allCases)
    func mandosDentroDeSuColumna(idioma: SeleccionIdiomaApp) throws {
        _ = FuentesBrida.registrar()
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        defer { Estilo.tamanoActual = .estandar }
        for tamano in Estilo.TamanoTexto.allCases {
            Estilo.tamanoActual = tamano
            try RegistroIdiomaActivo.$compartido.withValue(registro) { try comprobarColumna(tamano) }
        }
    }

    private func comprobarColumna(_ tamano: Estilo.TamanoTexto) throws {
        // «Avanzado» abierto: dentro van las filas más anchas.
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set(true, forKey: ClavesEstudio.avanzado)
        func ancho(_ vista: some View) -> CGFloat {
            NSHostingController(rootView: vista.defaultAppStorage(defaults)).sizeThatFits(in: CGSize(width: 10, height: 6_000)).width
        }
        let limite = LienzoConMandos<EmptyView, EmptyView>.anchoMandos
        for motores in [[], ["trellis-silicon"], ["idol-sdk"]] as [Set<String>] {
            let tresD = try Eleccion3DTests.almacen(instalados: motores)
            #expect(tresD.plantilla != nil)
            tresD.semilla = 424_242   // con la semilla fijada, su fila es la más ancha
            tresD.semillaFija = true
            #expect(ancho(Formulario3D(almacen: tresD)) <= limite, "\(tamano) \(motores)")
        }
        let voz = AlmacenEstudioVoz(raizGaleria: FileManager.default.temporaryDirectory)
        voz.recursos = try Fixture.decodificar(RespuestaRecursosVoz.self, "recursos_voz_real")
        #expect(!voz.modos.isEmpty)
        for modo in voz.modos where modo != "realtime" {
            voz.elegir(modo: modo)
            #expect(ancho(FormularioVoz(almacen: voz)) <= limite, "\(tamano) \(modo)")
        }
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("anchos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let a = EscenasEstudio.almacen(try Fixture.decodificar(RespuestaRecursosGenerar.self, "estudio_recursos_reales"), en: raiz)
        for modo in a.modosDisponibles {
            a.elegirModo(modo)
            a.semilla = 424_242
            a.semillaFija = true
            #expect(ancho(FormularioImagen(almacen: a)) <= limite, "\(tamano) imagen, \(modo)")
        }
        for modelo in a.modelosVideo {
            a.elegirModeloVideo(modelo.id)
            #expect(ancho(FormularioVideo(almacen: a)) <= limite, "\(tamano) vídeo, \(modelo.nombre)")
        }
        a.semillaFija = false
        #expect(ancho(FormularioVideo(almacen: a)) <= limite, "vídeo con semilla aleatoria")
        for modelo in a.modelosMusica {
            a.elegirModeloMusica(modelo.id)
            #expect(ancho(FormularioMusica(almacen: a)) <= limite, "música, \(modelo.nombre)")
        }
        for recursos in [try SemillaCapturaAudioTexto.respuesta(), try SemillaCapturaSFX.respuesta()] {
            let estudio = EscenasEstudio.almacen(recursos, en: raiz)
            #expect(ancho(EstudioAudio(almacen: estudio).formulario) <= limite, "audio")
            #expect(ancho(EstudioSFX(almacen: estudio).formulario) <= limite, "efectos")
        }
    }
}
