import AppKit
import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Estado y recarga del widget", .serialized, .fueraDelGrupoCooperativo, .estadoCompartidoEnSerie)
struct WidgetBridaTests {
    private nonisolated func raizTemporal() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("widget-brida-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("El archivo vive bajo el contenedor del bundle de la extensión")
    func ruta() {
        let hogar = URL(fileURLWithPath: "/tmp/hogar-prueba", isDirectory: true)
        let bundleIdWidget = "ai.ejemplo.s86.prueba.BridaWidget"
        let url = AlmacenEstadoWidgetBrida.urlEstado(
            bundleIdWidget: bundleIdWidget, hogar: hogar)
        #expect(url.path.contains("Library/Containers/ai.ejemplo.s86.prueba.BridaWidget/Data"))
        #expect(url.lastPathComponent == AlmacenEstadoWidgetBrida.nombreArchivo)

        let hogarSandbox = hogar.appendingPathComponent(
            "Library/Containers/\(bundleIdWidget)/Data", isDirectory: true)
        #expect(AlmacenEstadoWidgetBrida.urlEstadoEnContenedorActual(hogar: hogarSandbox) == url)
    }

    @Test("Sin instantánea el widget no inventa datos")
    func sinDato() {
        #expect(EstadoWidgetBrida.sinDato.modelo == "Sin dato")
        #expect(EstadoWidgetBrida.sinDato.memoria == "Sin dato")
        #expect(EstadoWidgetBrida.sinDato.descarga == "Sin dato")
        #expect(!EstadoWidgetBrida.sinDato.descargaActiva)
    }

    @Test("El widget y la extensión de compartir compilan solos, con los archivos de su proyecto",
          arguments: [("A1", "BridaWidget"), ("B2", "BridaCompartir")])
    nonisolated func extensionesCompilan(prefijo: String, carpeta: String) async throws {
        // Ninguna otra prueba los compila: Swift Package Manager solo conoce la app.
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let proyecto = try String(contentsOf: app.appendingPathComponent("BridaWidget.xcodeproj/project.pbxproj"), encoding: .utf8)
        let archivos = proyecto.split(separator: "\n").compactMap { linea -> String? in
            guard linea.contains("sourcecode.swift"), linea.trimmingCharacters(in: .whitespaces).hasPrefix(prefijo),
                  let inicio = linea.range(of: "path = "), let fin = linea[inicio.upperBound...].firstIndex(of: ";") else { return nil }
            return app.appendingPathComponent(String(linea[inicio.upperBound..<fin])).path
        }
        #expect(archivos.contains { $0.contains("/\(carpeta)/") } && archivos.count > 1)
        let errores = Pipe()
        let compilador = Process()
        compilador.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compilador.arguments = ["--sdk", "macosx", "swiftc", "-typecheck", "-parse-as-library", "-swift-version", "6",
                                "-target", "arm64-apple-macos27.0", "-module-name", carpeta] + archivos
        compilador.standardError = errores
        try compilador.run()
        let salida = String(decoding: try errores.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        compilador.waitUntilExit()
        #expect(compilador.terminationStatus == 0, "\(salida.split(separator: "\n").filter { $0.contains("error:") }.joined(separator: "\n"))")
    }

    @Test("La memoria se lee con el separador de cada idioma")
    func cifrasMemoria() throws {
        let en = try #require(MemoriaWidgetBrida.cifras("103,8 de 1.024 GB", locale: Locale(identifier: "en")))
        #expect(en.usada == "103.8" && en.total == "1,024")
        // Lo que dejó publicado una versión anterior también se lee.
        let es = try #require(MemoriaWidgetBrida.cifras("42,1 de 104 GiB", locale: Locale(identifier: "es")))   // unidad-literal
        #expect(es.usada == "42,1" && es.total == "104")
        #expect(MemoriaWidgetBrida.cifras("Sin dato") == nil)
        #expect(MemoriaWidgetBrida.gib(28.74, locale: Locale(identifier: "es")) == "28,7 GB")
    }

    @Test("La barra de memoria sale de la misma lectura que su cifra")
    func fraccionDeMemoria() {
        #expect(MemoriaWidgetBrida.fraccion("64 de 128 GB") == 0.5)
        #expect(MemoriaWidgetBrida.fraccion("1.024,5 de 2.049 GB") == 0.5)
        #expect(MemoriaWidgetBrida.fraccion("Sin dato") == nil)
    }

    @Test("Con Brida cerrada, el widget dice de cuándo es lo que enseña")
    func datoAntiguo() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let visto = try #require(ISO8601DateFormatter().date(from: "2026-12-25T11:42:00Z"))
        let estado = EstadoWidgetBrida(actualizado: visto, modelo: "Qwen4", memoria: "60 de 128 GB", descarga: "", descargaActiva: false)
        let vence = visto.addingTimeInterval(EstadoWidgetBrida.vigencia)
        #expect(!estado.esAntiguo(en: vence.addingTimeInterval(-1)) && estado.esAntiguo(en: vence))
        #expect(estado.momentos(desde: visto) == [visto, vence], "se vuelve a pintar cuando deja de valer")
        #expect(estado.momentos(desde: vence) == [vence])
        #expect(!EstadoWidgetBrida.sinDato.esAntiguo(en: .distantFuture), "sin dato no es un dato antiguo")
        let es = Locale(identifier: "es")
        #expect(estado.cuando(en: vence, locale: es, calendario: calendario) == "19:42")
        #expect(estado.cuando(en: vence.addingTimeInterval(86_400), locale: es, calendario: calendario) == "25/12")
    }

    @Test("La escritura atómica conserva los datos publicados")
    func idaVuelta() throws {
        let raiz = try raizTemporal()
        let url = AlmacenEstadoWidgetBrida.urlEstado(bundleIdWidget: "prueba.BridaWidget", hogar: raiz)
        let estado = EstadoWidgetBrida(
            actualizado: Date(timeIntervalSince1970: 1_700_000_000),
            modelo: "Qwen3-8B", motor: "llamacpp", memoria: "12,4 de 36 GB",
            memoriaFraccion: 0.34, descarga: "Paso 4 de 12", descargaActiva: true
        )
        try AlmacenEstadoWidgetBrida.escribir(estado, en: url)
        #expect(AlmacenEstadoWidgetBrida.leer(url) == estado)
    }

    @Test("Una versión desconocida se descarta")
    func version() throws {
        let raiz = try raizTemporal()
        let url = AlmacenEstadoWidgetBrida.urlEstado(bundleIdWidget: "prueba.BridaWidget", hogar: raiz)
        let estado = EstadoWidgetBrida(version: 99, modelo: "Obsoleto", memoria: "Obsoleto",
                                       descarga: "Obsoleto", descargaActiva: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(estado).write(to: url)
        #expect(AlmacenEstadoWidgetBrida.leer(url) == nil)
    }

    @Test("Solo cambian la línea de tiempo los valores visibles")
    func cambioVisible() {
        let anterior = EstadoWidgetBrida(
            actualizado: Date(timeIntervalSince1970: 1), modelo: "Qwen3-8B", motor: "mlx",
            memoria: "12,4 de 36 GB", descarga: "Sin descarga activa", descargaActiva: false
        )
        let soloFecha = EstadoWidgetBrida(
            actualizado: Date(timeIntervalSince1970: 2), modelo: "Qwen3-8B", motor: "mlx",
            memoria: "12,4 de 36 GB", descarga: "Sin descarga activa", descargaActiva: false
        )
        let cambiaMemoria = EstadoWidgetBrida(
            actualizado: Date(timeIntervalSince1970: 2), modelo: "Qwen3-8B", motor: "mlx",
            memoria: "12,5 de 36 GB", descarga: "Sin descarga activa", descargaActiva: false
        )
        #expect(!PublicadorWidgetBrida.debePublicar(estado: soloFecha, anterior: anterior))
        #expect(PublicadorWidgetBrida.debePublicar(estado: cambiaMemoria, anterior: anterior))
        #expect(PublicadorWidgetBrida.debePublicar(estado: .sinDato, anterior: nil))
    }

    private func derivar(_ descargas: String, fase: FaseCola = .listo) throws -> EstadoDescargaWidgetBrida {
        EstadoDescargaWidgetBrida.derivar(
            faseCola: fase, cola: try JSONDecoder().decode([Descarga].self, from: Data(descargas.utf8)), estadoEjecucion: nil, pasoEjecucion: nil)
    }

    @Test("Lo que baja se dice por su nombre y con cuánto lleva; sin lectura no se afirma nada")
    func estadoDescarga() throws {
        let activa = try derivar(#"[{"id":"1","estado":"descargando","resumen":"SulphurAI/Sulphur-3","bytes_total":200,"bytes_hechos":90}]"#)
        #expect(activa.activa)
        #expect(activa.descargando == DescargaWidgetBrida(nombre: "Sulphur 3", fraccion: 0.45))
        #expect(activa.descargando?.porcentaje == 45)
        let sinLectura = try derivar("[]", fase: .inicial)
        #expect(!sinLectura.activa && sinLectura.descargando == nil && sinLectura.detalle == "Sin dato")
        #expect(sinLectura.sinDato && !sinLectura.enCurso)
        #expect(!activa.sinDato && !activa.enCurso)
        let enCurso = EstadoDescargaWidgetBrida.derivar(faseCola: .listo, cola: [], estadoEjecucion: .descargando, pasoEjecucion: nil)
        #expect(enCurso.activa && enCurso.enCurso && !enCurso.sinDato)
        let conPaso = EstadoDescargaWidgetBrida.derivar(faseCola: .listo, cola: [], estadoEjecucion: .descargando, pasoEjecucion: "Descargando 3 de 5")
        #expect(conPaso.activa && !conPaso.enCurso && conPaso.detalle == "Descargando 3 de 5")
    }

    @Test("Una descarga que ya acabó no sale como activa, y una en pausa dice que lo está", arguments: ["hecho", "fallo", "cancelado", "completado"])
    func descargaAcabada(estado: String) throws {
        let acabada = try derivar(#"[{"id":"1","estado":"\#(estado)","resumen":"SulphurAI/Sulphur-3"}]"#)
        #expect(!acabada.activa && acabada.descargando == nil)
        let pausada = try derivar(#"[{"id":"1","estado":"\#(estado)","resumen":"a/b"},{"id":"2","estado":"pausada","resumen":"SulphurAI/Sulphur-3"}]"#)
        #expect(!pausada.activa && pausada.descargando?.enPausa == true && pausada.descargando?.nombre == "Sulphur 3")
    }

    @Test("Se publican los nombres de la app: ni el del catálogo ni el del motor en crudo, y todos los cargados")
    @MainActor
    func nombresPublicados() throws {
        func modelo(_ id: String, _ nombre: String, _ motor: String, _ gib: Double, activo: Bool = true) -> ResumenModelo {
            .construir(modelo: ModeloSnapshot(
                idBackend: id, nombre: nombre, motor: motor, servidorPropio: true, activo: activo, trabajando: false, ramGib: gib, usuarios: [],
                contexto: nil, vision: true, opcionesContexto: [], razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
                motores: [motor], motorElegido: nil, tokS: nil), medidas: nil, pruebas: [])
        }
        let resumenes = [modelo("muse-glimmer-1.5-30b", "Muse Glimmer 1.5 30B sin censura (local, visión, ISTA GSQ-RCO, 512K)", "splash", 28.74),
                         modelo("qwen4-35b-a3b", "ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S", "splash", 24.1),
                         modelo("otro", "Otro", "omlx", 0, activo: false)]
        var salud = SaludInicio(
            tarjetas: [], activo: resumenes[0].modelo, ociosos: 1, alertas: [], motores: [], posiblePrefill: false,
            marcaBackend: MarcaFrescura(capturado: Date(), fuente: "prueba", tipo: .lecturaViva), ramTotalGib: 128, wiredGib: 40, disco: nil,
            vigilante: nil, resumenes: resumenes)
        salud.memoriaUsadaGib = 96.4
        let estado = PublicadorWidgetBrida.estado(salud: salud, descarga: try derivar("[]"), aspecto: AspectoBrida(tema: .deFabrica))
        #expect(estado.modelo == "Muse Glimmer 1.5 30B sin censura")
        #expect(estado.motor == "Splash")
        #expect(estado.modelos?.map(\.nombre) == ["Muse Glimmer 1.5 30B sin censura", "Qwen4 35B-A3B"])
        #expect(estado.modelos?.first?.memoriaGib == 28.7)
        #expect(estado.modeloSinDato == false && estado.modeloSinCargar == false)
        #expect(estado.descargaSinDato == false && estado.descargaEnCurso == false)
        #expect(estado.aspecto?.claro.acento != nil && estado.aspecto?.letras?.rotulo.isEmpty == false)

        let conLogos = PublicadorWidgetBrida.conLogos(estado)
        let logo = try #require(conLogos.modelos?.first?.logo)
        #expect(NSImage(data: logo.claro)?.isValid == true && NSImage(data: logo.oscuro)?.isValid == true)
        // Sin logotipo lleva sus iniciales, que en oscuro no pueden ir en la tinta del claro.
        var sinMarca = estado
        sinMarca.modelos = [ModeloWidgetBrida(id: "zorzal/pinzon-1b", nombre: "Pinzón 1B")]
        let iniciales = try #require(PublicadorWidgetBrida.conLogos(sinMarca).modelos?.first?.logo)
        #expect(iniciales.claro != iniciales.oscuro)
        #expect(!PublicadorWidgetBrida.debePublicar(estado: estado, anterior: conLogos), "el logotipo no provoca otra recarga")
        #expect(try JSONEncoder().encode(conLogos).count < 200_000)
        // Sin ninguno cargado se dice, y sin lectura no se afirma.
        let sinLectura = PublicadorWidgetBrida.estado(salud: nil, descarga: try derivar("[]"))
        #expect(sinLectura.modelos == nil && sinLectura.modeloSinDato == true && sinLectura.modeloSinCargar == false)
        var saludVacia = SaludInicio(tarjetas: [], activo: nil, ociosos: 0, alertas: [], motores: [], posiblePrefill: false,
                                     marcaBackend: MarcaFrescura(capturado: Date(), fuente: "prueba", tipo: .lecturaViva),
                                     ramTotalGib: 128, wiredGib: 40, disco: nil, vigilante: nil, resumenes: [])
        saludVacia.memoriaUsadaGib = 96.4
        let sinCargados = PublicadorWidgetBrida.estado(salud: saludVacia, descarga: try derivar("[]"))
        #expect(sinCargados.modeloSinCargar == true && sinCargados.modeloSinDato == false)
    }

    @Test("Las instantáneas antiguas conservan los estados traducidos")
    func estadosAntiguosTraducidos() {
        for (modelo, descarga, sinCargar) in [("No data", "Download in progress", false), ("无数据", "正在下载", false),
                                             ("No model loaded", "Sin descarga activa", true), ("未加载任何模型", "没有正在进行的下载", true)] {
            let estado = EstadoWidgetBrida(modelo: modelo, memoria: modelo, descarga: descarga, descargaActiva: false)
            #expect(estado.esModeloSinDato == (modelo == "No data" || modelo == "无数据"))
            #expect(estado.esModeloSinCargar == sinCargar)
            #expect(estado.esDescargaSinDato == false)
            #expect(estado.esDescargaEnCurso == (descarga == "Download in progress" || descarga == "正在下载"))
        }
        let vieja = EstadoWidgetBrida(modelo: "Qwen4", memoria: "60 de 128 GB", descarga: "No data", descargaActiva: false)
        #expect(vieja.esDescargaSinDato && !vieja.esModeloSinDato && !vieja.esModeloSinCargar)
    }

    @Test("Lo que dejó guardado una Brida anterior se sigue leyendo")
    func estadoAnterior() throws {
        let json = #"{"version":1,"actualizado":0,"modelo":"Qwen4","motor":"splash","memoria":"60 de 128 GB","descarga":"Sin descarga activa","descargaActiva":false,"aspecto":{"claro":{"fondo":1,"superficie":2,"linea":3,"texto":4,"secundario":5,"trabajando":6},"oscuro":{"fondo":1,"superficie":2,"linea":3,"texto":4,"secundario":5,"trabajando":6},"letra":"brida"}}"#
        let estado = try JSONDecoder().decode(EstadoWidgetBrida.self, from: Data(json.utf8))
        #expect(estado.modelos == nil && estado.descargando == nil && estado.aspecto?.letras == nil && estado.modelo == "Qwen4")
    }

    @Test("El widget lleva la letra de cada estilo", arguments: TemaBrida.allCases)
    func letraDelEstilo(tema: TemaBrida) throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let letras = try #require(AspectoWidgetBrida(AspectoBrida(tema: tema)).letras)
        let paquete = try String(contentsOf: raiz.appendingPathComponent("empaquetar.sh"), encoding: .utf8)
        #expect(paquete.contains("*-Display*.ttf|*-Black.ttf|*-Light.ttf|BridaGloock-*|BridaVT323-*|DepartureMono-*) ;;"))
        for nombre in [letras.rotulo, letras.lectura] where nombre != "OpenMonoNerd-Regular" {
            #expect(FileManager.default.fileExists(atPath: raiz.appendingPathComponent("Sources/GestorModelos/Resources/Fuentes/\(nombre).ttf").path), "\(nombre)")
            #expect(!nombre.contains("Display") && !nombre.contains("Black") && !nombre.contains("Light"), "\(nombre) no viaja con el widget")
        }
    }

    @Test("La línea de tiempo no programa actividad periódica")
    func sinPeriodicidad() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let widget = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/BridaWidget/BridaWidget.swift"), encoding: .utf8)
        let publicador = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Widget/PublicadorWidgetBrida.swift"), encoding: .utf8)
        let entrada = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/AppEntry.swift"), encoding: .utf8)
        let paquete = try String(contentsOf: raiz.appendingPathComponent(
            "Package.swift"), encoding: .utf8)
        let proyecto = try String(contentsOf: raiz.appendingPathComponent(
            "BridaWidget.xcodeproj/project.pbxproj"), encoding: .utf8)
        let info = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/BridaWidget/Info.plist"), encoding: .utf8)
        let permisos = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/BridaWidget/BridaWidget.entitlements"), encoding: .utf8)

        #expect(widget.contains("policy: .never"))
        #expect(!widget.contains("Timer"))
        #expect(!widget.contains("WidgetCenter"))
        #expect(widget.contains("urlEstadoEnContenedorActual"))
        #expect(widget.contains(".supportedFamilies([.systemSmall, .systemMedium, .systemLarge])"))
        #expect(publicador.contains("WidgetCenter.shared.reloadTimelines"))
        #expect(publicador.contains("debePublicar(estado: estado, anterior: anterior)"))
        #expect(entrada.contains(".onChange(of: PublicadorWidgetBrida.clave(para: estado), initial: true)"))
        #expect(!paquete.contains(".executable(name: \"BridaWidget\""))
        #expect(proyecto.contains("com.apple.product-type.app-extension"))
        #expect(proyecto.contains("APPLICATION_EXTENSION_API_ONLY = YES"))
        #expect(info.contains("com.apple.widgetkit-extension"))
        #expect(permisos.contains("com.apple.security.app-sandbox"))
    }

    @Test("El widget reconoce los estados guardados por bandera y no por el texto traducido")
    func valoresGuardados() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let widget = try String(contentsOf: raiz.appendingPathComponent("Sources/BridaWidget/BridaWidget.swift"), encoding: .utf8)
        for bandera in ["esModeloSinDato", "esModeloSinCargar", "esDescargaSinDato", "esDescargaEnCurso"] {
            #expect(widget.contains(bandera), "\(bandera)")
        }
        // Comparar contra el texto traducido rompía el widget en inglés y chino.
        for literal in ["Sin dato", "Ningún modelo cargado", "Descarga en curso"] {
            #expect(!widget.contains("\"\(literal)\""), "\(literal)")
        }
        #expect(EstadoWidgetBrida.sinDato.modelo == TextosZona02d.t("comun.sin-dato", locale: AlmacenEstadoWidgetBrida.idioma))
        #expect(EstadoWidgetBrida.sinDato.esModeloSinDato && EstadoWidgetBrida.sinDato.esDescargaSinDato)
    }
}
