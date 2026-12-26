//
//  IconosColeccionTests.swift — la colección de iconos de Brida: manifiesto, elección, Dock, copia y empaquetado
//
//  Cubre la lectura del manifiesto en sus tres idiomas, los manifiestos rotos y los
//  iconos sin arte, el cambio de estilo con y sin icono fijado, el cambio real del
//  icono del Dock, la copia de seguridad y el script que prepara el paquete.
//  Las capturas de la rejilla solo corren con BRIDA_CAPTURAS_ICONOS=<carpeta nueva>.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Iconos de la colección", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct IconosColeccionTests {
    private nonisolated static let salidaCapturas = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ICONOS"]

    /// Carpeta temporal con una marca de prueba: `marca/iconos` y su manifiesto.
    private final class Casa {
        let raiz: URL
        let marca: URL
        let iconos: URL

        init() {
            let raiz = FileManager.default.temporaryDirectory
                .appendingPathComponent("iconos-coleccion-\(UUID().uuidString)", isDirectory: true)
            self.raiz = raiz
            marca = raiz.appendingPathComponent("marca", isDirectory: true)
            iconos = marca.appendingPathComponent("iconos", isDirectory: true)
            try? FileManager.default.createDirectory(at: iconos, withIntermediateDirectories: true)
        }

        var manifiesto: URL { iconos.appendingPathComponent("coleccion.json") }

        deinit { try? FileManager.default.removeItem(at: raiz) }
    }

    // MARK: - Utilidades

    private static func png(lado: Int, color: NSColor) throws -> Data {
        let mapa = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let contexto = try #require(NSGraphicsContext(bitmapImageRep: mapa))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        color.setFill()
        NSRect(x: 0, y: 0, width: lado, height: lado).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(mapa.representation(using: .png, properties: [:]))
    }

    private static func colorDePrueba(_ indice: Int) -> NSColor {
        switch indice % 4 {
        case 0: return NSColor(calibratedRed: 0.86, green: 0.12, blue: 0.10, alpha: 1)
        case 1: return NSColor(calibratedRed: 0.10, green: 0.35, blue: 0.88, alpha: 1)
        case 2: return NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.22, alpha: 1)
        default: return NSColor(calibratedRed: 0.58, green: 0.18, blue: 0.74, alpha: 1)
        }
    }

    private static func entradas(ids: [String]) -> [[String: Any]] {
        ids.enumerated().map { indice, id in
            let numero = indice + 1
            return [
                "id": id,
                "familia": "prueba",
                "nombre": ["es": "Prueba \(numero)", "en": "Test \(numero)", "zh-Hans": "测试 \(numero)"],
                "descripcion": [
                    "es": "Icono de prueba \(numero)",
                    "en": "Test icon \(numero)",
                    "zh-Hans": "测试图标 \(numero)",
                ],
                "arte": "marca/iconos/\(id)/arte.png",
            ]
        }
    }

    @discardableResult
    private static func escribirManifiesto(_ objeto: Any, en url: URL) throws -> Data {
        let datos = try JSONSerialization.data(withJSONObject: objeto, options: [.prettyPrinted, .sortedKeys])
        try datos.write(to: url, options: .atomic)
        return datos
    }

    /// Dos iconos de prueba con su carpeta y su arte; `conMiniaturas` añade las de 32 y 16 px.
    private static func casaConIconos(ids: [String] = ["prueba-uno", "prueba-dos"],
                                      conMiniaturas: Set<String> = []) throws -> (Casa, [[String: Any]]) {
        let casa = Casa()
        var lista = Self.entradas(ids: ids)
        for (indice, id) in ids.enumerated() {
            let carpeta = casa.iconos.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let color = Self.colorDePrueba(indice)
            try Self.png(lado: 1024, color: color).write(to: carpeta.appendingPathComponent("arte.png"))
            for lado in conMiniaturas.contains(id) ? [32, 16] : [] {
                try Self.png(lado: lado, color: color).write(to: carpeta.appendingPathComponent("miniatura-\(lado).png"))
                lista[indice]["miniatura-\(lado)"] = "marca/iconos/\(id)/miniatura-\(lado).png"
            }
        }
        try Self.escribirManifiesto(lista, en: casa.manifiesto)
        return (casa, lista)
    }

    private static func medidasPNG(_ url: URL) -> (ancho: Int, alto: Int)? {
        guard let datos = try? Data(contentsOf: url), datos.count >= 24,
              Array(datos.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
              String(data: datos.subdata(in: 12..<16), encoding: .ascii) == "IHDR" else { return nil }
        func entero(_ rango: Range<Int>) -> Int {
            datos[rango].reduce(0) { ($0 << 8) | Int($1) }
        }
        return (entero(16..<20), entero(20..<24))
    }

    private static func scriptEmpaquetado() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/iconos-coleccion.py")
    }

    @discardableResult
    private static func ejecutarScript(marca: URL, destino: URL) throws -> (codigo: Int32, salida: String, error: String) {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proceso.arguments = ["-I", "-B", scriptEmpaquetado().path, "preparar",
                             "--marca", marca.path, "--destino", destino.path]
        let salida = Pipe()
        let error = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = error
        try proceso.run()
        proceso.waitUntilExit()
        let textoSalida = String(decoding: salida.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let textoError = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (proceso.terminationStatus, textoSalida, textoError)
    }

    // MARK: - Manifiesto

    @Test("La colección se lee del manifiesto, en orden y con sus textos en tres idiomas")
    func cargaDelManifiesto() throws {
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        #expect(coleccion.fallo == nil)
        #expect(coleccion.iconos.map(\.id) == ["prueba-uno", "prueba-dos"])
        let segundo = try #require(coleccion.icono("prueba-dos"))
        #expect(segundo.familia == "prueba")
        #expect(segundo.urlImagen() != nil)
        #expect(segundo.nombre.texto(locale: Locale(identifier: "es")) == "Prueba 2")
        #expect(segundo.nombre.texto(locale: Locale(identifier: "en")) == "Test 2")
        #expect(segundo.nombre.texto(locale: Locale(identifier: "zh-Hans")) == "测试 2")
        #expect(segundo.descripcion.texto(locale: Locale(identifier: "en")) == "Test icon 2")
        #expect(segundo.nombre.texto(locale: Locale(identifier: "fr")) == "Prueba 2")
        #expect(coleccion.icono("no-existe") == nil)
    }

    @Test("La colección de Brida tiene diecisiete iconos distintos, cada uno con su arte, sus miniaturas y sus textos")
    func coleccionDeBrida() throws {
        let coleccion = ColeccionIconos.compartida
        #expect(coleccion.fallo == nil)
        #expect(coleccion.iconos.count == 17)
        #expect(coleccion.iconos.first?.id == ColeccionIconos.deFabrica)
        for idioma in ["es", "en", "zh-Hans"].map(Locale.init(identifier:)) {
            #expect(Set(coleccion.iconos.map { $0.nombre.texto(locale: idioma) }).count == 17)
            #expect(Set(coleccion.iconos.map { $0.descripcion.texto(locale: idioma) }).count == 17)
        }
        var huellas: [(String, SIMD3<Double>)] = []
        for icono in coleccion.iconos {
            let imagen = try #require(IconoDock.imagen(icono), "\(icono.id)")
            #expect(imagen.representations.map(\.pixelsWide) == [512, 32, 16], "\(icono.id)")
            let huella = TemasBridaTests.huella(imagen)
            for (otro, suya) in huellas { #expect(huella.distancia(suya) > 0.01, "\(icono.id) se confunde con \(otro)") }
            huellas.append((icono.id, huella))
        }
        // El de fábrica es el icono del paquete, no otro parecido.
        let raiz = Self.scriptEmpaquetado().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let paquete = try Data(contentsOf: raiz.appendingPathComponent("marca/icono-final/Brida-icono-final.png"))
        let deFabrica = try #require(coleccion.icono(ColeccionIconos.deFabrica)?.urlImagen())
        #expect(try Data(contentsOf: deFabrica) == paquete)
    }

    @Test("Un manifiesto roto deja la colección vacía y la app sigue con «Como el estilo»")
    func manifiestoRoto() throws {
        let (casa, entradas) = try Self.casaConIconos()

        var sinChino = entradas
        var nombreSinChino = try #require(sinChino[0]["nombre"] as? [String: Any])
        nombreSinChino.removeValue(forKey: "zh-Hans")
        sinChino[0]["nombre"] = nombreSinChino

        var sinArte = entradas
        sinArte[0].removeValue(forKey: "arte")

        var repetido = entradas
        repetido[1]["id"] = "prueba-uno"

        var opcionalMalo = entradas
        opcionalMalo[0]["miniatura-16"] = 42

        var descripcionVacia = entradas
        var descripcion = try #require(descripcionVacia[0]["descripcion"] as? [String: Any])
        descripcion["es"] = "   "
        descripcionVacia[0]["descripcion"] = descripcion

        let casos: [(String, Data, FalloIconosColeccion)] = [
            ("JSON roto", Data("{".utf8), .jsonInvalido),
            ("raíz no lista", try JSONSerialization.data(withJSONObject: ["iconos": entradas]), .raizNoLista),
            ("entrada que no es objeto", try JSONSerialization.data(withJSONObject: ["texto"]), .entradaInvalida(0)),
            ("sin chino", try JSONSerialization.data(withJSONObject: sinChino), .entradaInvalida(0)),
            ("sin descripción en español", try JSONSerialization.data(withJSONObject: descripcionVacia), .entradaInvalida(0)),
            ("sin arte", try JSONSerialization.data(withJSONObject: sinArte), .entradaInvalida(0)),
            ("id repetido", try JSONSerialization.data(withJSONObject: repetido), .idDuplicado("prueba-uno")),
            ("opcional que no es texto", try JSONSerialization.data(withJSONObject: opcionalMalo), .campoInvalido(0, "miniatura-16")),
        ]
        for (nombre, datos, esperado) in casos {
            try datos.write(to: casa.manifiesto, options: .atomic)
            let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
            #expect(coleccion.iconos.isEmpty, "\(nombre)")
            #expect(coleccion.fallo == esperado, "\(nombre)")
        }

        try JSONSerialization.data(withJSONObject: ["iconos": entradas]).write(to: casa.manifiesto, options: .atomic)
        let rota = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set("prueba-uno", forKey: PreferenciasApp.claveIconoColeccion)
        defaults.set(false, forKey: PreferenciasApp.claveIconoConEstilo)
        let preferencias = PreferenciasApp(defaults: defaults, coleccion: rota)
        #expect(preferencias.iconoColeccion == nil)
        #expect(preferencias.iconoConEstilo)
        #expect(preferencias.destinoIcono == .estilo(preferencias.aspecto.base))
        #expect(defaults.string(forKey: PreferenciasApp.claveIconoColeccion) == nil)
        #expect(defaults.bool(forKey: PreferenciasApp.claveIconoConEstilo))
    }

    @Test("Un icono sin arte se omite y, si estaba elegido, vuelve a «Como el estilo» sin avisos")
    func iconoAusente() throws {
        let (casa, _) = try Self.casaConIconos()
        try FileManager.default.removeItem(at: casa.iconos.appendingPathComponent("prueba-dos/arte.png"))
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        #expect(coleccion.iconos.map(\.id) == ["prueba-uno"])
        #expect(coleccion.fallo == .iconoAusente("prueba-dos"))

        let defaults = DefaultsDePrueba.nuevo()
        defaults.set("prueba-dos", forKey: PreferenciasApp.claveIconoColeccion)
        defaults.set(false, forKey: PreferenciasApp.claveIconoConEstilo)
        let preferencias = PreferenciasApp(defaults: defaults, coleccion: coleccion)
        #expect(preferencias.iconoColeccion == nil)
        #expect(preferencias.iconoConEstilo)
        #expect(preferencias.destinoIcono == .estilo(preferencias.aspecto.base))
        #expect(defaults.string(forKey: PreferenciasApp.claveIconoColeccion) == nil)
        #expect(defaults.bool(forKey: PreferenciasApp.claveIconoConEstilo))

        let sinManifiesto = ColeccionIconos.cargar(manifiesto: casa.raiz.appendingPathComponent("no-existe.json"))
        #expect(sinManifiesto.iconos.isEmpty)
        #expect(sinManifiesto.fallo == .lectura)
        preferencias.elegirIconoDeColeccion("no-existe")
        #expect(preferencias.iconoConEstilo && preferencias.iconoColeccion == nil)
    }

    // MARK: - Elegir y conservar

    @Test("De fábrica va «Como el estilo»; cambiar de estilo respeta el icono fijado y, sin fijar, lo sigue")
    func cambioDeEstilo() throws {
        let previo = TemaActivo.compartido.aspecto
        defer {
            IconoDock.tarea?.cancel()
            TemaActivo.compartido.aspecto = previo
        }
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let defaults = DefaultsDePrueba.nuevo()
        let preferencias = PreferenciasApp(defaults: defaults, coleccion: coleccion)
        #expect(preferencias.iconoConEstilo)
        #expect(preferencias.iconoColeccion == nil)
        #expect(preferencias.destinoIcono == .estilo(preferencias.aspecto.base))

        preferencias.elegirIconoDeColeccion("prueba-dos")
        #expect(!preferencias.iconoConEstilo)
        #expect(preferencias.iconoColeccion == "prueba-dos")
        #expect(preferencias.destinoIcono == .coleccion("prueba-dos"))
        #expect(defaults.string(forKey: PreferenciasApp.claveIconoColeccion) == "prueba-dos")

        let reabiertas = PreferenciasApp(defaults: defaults, coleccion: coleccion)
        #expect(reabiertas.destinoIcono == .coleccion("prueba-dos"))
        #expect(!reabiertas.iconoConEstilo)

        preferencias.elegir(BaseEstilo(.laca))
        #expect(preferencias.aspecto.base == BaseEstilo(.laca))
        #expect(preferencias.destinoIcono == .coleccion("prueba-dos"))

        preferencias.usarIconoDelEstilo()
        #expect(preferencias.iconoConEstilo && preferencias.iconoColeccion == nil)
        #expect(preferencias.destinoIcono == .estilo(BaseEstilo(.laca)))
        #expect(defaults.string(forKey: PreferenciasApp.claveIconoColeccion) == nil)

        preferencias.elegir(BaseEstilo(.fosforo))
        #expect(preferencias.destinoIcono == .estilo(BaseEstilo(.fosforo)))
        let despues = PreferenciasApp(defaults: defaults, coleccion: coleccion)
        #expect(despues.aspecto.base == BaseEstilo(.fosforo))
        #expect(despues.iconoConEstilo)
        #expect(despues.destinoIcono == .estilo(BaseEstilo(.fosforo)))
    }

    @Test("El icono elegido se pone en el Dock con el fundido de siempre y vuelve al del estilo")
    func iconoEnDock() async throws {
        let previo = TemaActivo.compartido.aspecto
        let app = NSApplication.shared
        let anterior = app.applicationIconImage
        IconoDock.tarea?.cancel()
        defer {
            IconoDock.tarea?.cancel()
            app.applicationIconImage = anterior
            TemaActivo.compartido.aspecto = previo
        }
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let icono = try #require(coleccion.icono("prueba-uno"))
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo(), coleccion: coleccion)
        preferencias.elegir(BaseEstilo(.laca))
        IconoDock.aplicar(.estilo(BaseEstilo(.tinta)), animar: false)

        preferencias.elegirIconoDeColeccion("prueba-uno")
        await IconoDock.tarea?.value
        let enDock = try #require(app.applicationIconImage)
        let esperado = try #require(IconoDock.imagen(icono))
        #expect(esperado.representations.first?.pixelsWide == 512)
        #expect(TemasBridaTests.huella(enDock).distancia(TemasBridaTests.huella(esperado)) < 0.02)

        preferencias.usarIconoDelEstilo()
        await IconoDock.tarea?.value
        let deEstilo = try #require(app.applicationIconImage)
        let esperadoEstilo = try #require(IconoDock.imagen(preferencias.aspecto.base))
        #expect(TemasBridaTests.huella(deEstilo).distancia(TemasBridaTests.huella(esperadoEstilo)) < 0.02)
        #expect(TemasBridaTests.huella(deEstilo).distancia(TemasBridaTests.huella(esperado)) > 0.05)
    }

    /// Una app mínima firmada, de usar y tirar, para probar el icono del Finder.
    private static func appFirmada(en casa: Casa) throws -> URL {
        let app = casa.raiz.appendingPathComponent("Prueba.app", isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macos.appendingPathComponent("Prueba").path)
        let plist: [String: Any] = ["CFBundleIdentifier": "prueba.icono", "CFBundleExecutable": "Prueba",
                                    "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let firma = try EjecutorProcesoBrida.ejecutar("/usr/bin/codesign", argumentos: ["-f", "-s", "-", app.path],
                                                      tiempoMaximo: 60)
        try #require(firma.codigo == 0)
        return app
    }

    private static func firmaValida(_ app: URL, _ exigencia: String) throws -> Bool {
        try EjecutorProcesoBrida.ejecutar("/usr/bin/codesign", argumentos: ["--verify", "--deep", exigencia, app.path],
                                          tiempoMaximo: 60).codigo == 0
    }

    @Test("El icono elegido llega al Finder sin romper la firma, y el de fábrica lo quita")
    func iconoEnFinder() async throws {
        let (casa, _) = try Self.casaConIconos(ids: ["prueba-uno", "prueba-dos", ColeccionIconos.deFabrica])
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let app = try Self.appFirmada(en: casa)
        let propio = app.appendingPathComponent("Icon\r")
        let hay = { FileManager.default.fileExists(atPath: propio.path) }
        let defaults = DefaultsDePrueba.nuevo()
        let finder = IconoFinder(app: app, compilacion: "1", defaults: defaults)

        finder.aplicar(.coleccion("prueba-uno"), coleccion: coleccion, aPeticion: true)
        await finder.tarea?.value
        #expect(hay() && !finder.rechazado)
        let enFinder = NSWorkspace.shared.icon(forFile: app.path)
        let uno = try #require(coleccion.icono("prueba-uno"))
        let esperado = try #require(IconoDock.imagen(uno))
        #expect(TemasBridaTests.huella(enFinder).distancia(TemasBridaTests.huella(esperado)) < 0.1)
        // Lo que exigen la app en marcha, el servicio y la vuelta atrás de una actualización.
        #expect(try Self.firmaValida(app, "--strict=symlinks"))
        let requisito = try #require(ProcesoFirmadorOperador.requisitoDesignado(de: app))
        #expect(ProcesoFirmadorOperador.validarApp(app, requisito: requisito))

        // Una actualización trae la app sin él: al abrirla se repone.
        #expect(NSWorkspace.shared.setIcon(nil, forFile: app.path, options: []))
        #expect(!hay())
        let actualizada = IconoFinder(app: app, compilacion: "2", defaults: defaults)
        actualizada.aplicar(.coleccion("prueba-uno"), coleccion: coleccion, aPeticion: false)
        await actualizada.tarea?.value
        #expect(hay())

        for deVuelta in [IconoDock.Elegido.coleccion(ColeccionIconos.deFabrica), .estilo(BaseEstilo(.laca))] {
            finder.aplicar(.coleccion("prueba-dos"), coleccion: coleccion, aPeticion: true)
            await finder.tarea?.value
            #expect(hay())
            finder.aplicar(deVuelta, coleccion: coleccion, aPeticion: true)
            await finder.tarea?.value
            #expect(!hay())
            #expect(defaults.string(forKey: PreferenciasApp.claveIconoFinder) == nil)
            #expect(try Self.firmaValida(app, "--strict"), "sin restos")
        }

        // Dos cambios seguidos: manda el último, aunque el primero no hubiera acabado.
        finder.aplicar(.coleccion("prueba-dos"), coleccion: coleccion, aPeticion: true)
        finder.aplicar(.coleccion(ColeccionIconos.deFabrica), coleccion: coleccion, aPeticion: true)
        await finder.tarea?.value
        #expect(!hay() && !finder.puesto)

        // Un icono que la persona puso a mano desde el Finder no se toca al abrir la app.
        #expect(NSWorkspace.shared.setIcon(esperado, forFile: app.path, options: []))
        finder.aplicar(.estilo(BaseEstilo(.vidrio)), coleccion: coleccion, aPeticion: false)
        await finder.tarea?.value
        #expect(hay())
    }

    @Test("Si macOS no deja cambiar el Finder se dice y no se insiste en cada arranque")
    func finderRechazado() async throws {
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let defaults = DefaultsDePrueba.nuevo()
        nonisolated final class Contador: @unchecked Sendable { var intentos = 0, permitido = false }
        let macOS = Contador()
        func finder(_ compilacion: String) -> IconoFinder {
            IconoFinder(app: casa.raiz, compilacion: compilacion, defaults: defaults) { _, _ in
                macOS.intentos += 1
                return macOS.permitido
            }
        }
        let primero = finder("1")
        primero.aplicar(.coleccion("prueba-uno"), coleccion: coleccion, aPeticion: true)
        await primero.tarea?.value
        #expect(primero.rechazado && macOS.intentos == 1)
        let otroDia = finder("1")
        otroDia.aplicar(.coleccion("prueba-uno"), coleccion: coleccion, aPeticion: false)
        await otroDia.tarea?.value
        #expect(otroDia.rechazado && macOS.intentos == 1, "Al abrir no se repite")
        macOS.permitido = true
        otroDia.aplicar(.coleccion("prueba-uno"), coleccion: coleccion, aPeticion: true)
        await otroDia.tarea?.value
        #expect(!otroDia.rechazado && macOS.intentos == 2, "Al volver a elegirlo, sí")
        otroDia.aplicar(.estilo(BaseEstilo(.vidrio)), coleccion: coleccion, aPeticion: true)
        await otroDia.tarea?.value
        #expect(!otroDia.rechazado && defaults.string(forKey: PreferenciasApp.claveIconoFinder) == nil)

        // Sin una Brida instalada (pruebas, capturas, copias sueltas) no se escribe en ningún sitio.
        #expect(IconoFinder.appInstalada == nil)
    }

    // MARK: - Textos y copia de seguridad

    @Test("Los textos de la rejilla y de la clave están en español, inglés y chino")
    func textosEnTresIdiomas() throws {
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let icono = try #require(coleccion.icono("prueba-uno"))
        let es = Locale(identifier: "es")
        let en = Locale(identifier: "en")
        let zh = Locale(identifier: "zh-Hans")
        #expect(icono.nombre.texto(locale: es) == "Prueba 1")
        #expect(icono.nombre.texto(locale: en) == "Test 1")
        #expect(icono.nombre.texto(locale: zh) == "测试 1")
        #expect(icono.descripcion.texto(locale: zh) == "测试图标 1")
        #expect(TextosZona02c.t("tema.accesible-icono", "Prueba 1", locale: en) == "Icon Prueba 1")
        #expect(TextosZona02c.t("tema.accesible-icono", "Prueba 1", locale: zh) == "图标 Prueba 1")

        let claves = ["iconos.titulo", "iconos.detalle", "iconos.como-el-estilo",
                      "iconos.como-el-estilo-detalle", "iconos.control", "clave.icono-coleccion",
                      "iconos.finder-rechazado", "clave.icono-finder"]
        for clave in claves {
            let textos = [es, en, zh].map { TextosEstilos.t(clave, locale: $0) }
            #expect(textos.allSatisfy { !$0.isEmpty && $0 != clave }, "\(clave): \(textos)")
            #expect(Set(textos).count == 3, "\(clave): \(textos)")
        }
    }

    @Test("La copia de seguridad lleva el icono de la colección y lo restaura")
    func copiaDeSeguridad() throws {
        let previo = TemaActivo.compartido.aspecto
        defer {
            IconoDock.tarea?.cancel()
            TemaActivo.compartido.aspecto = previo
        }
        let (casa, _) = try Self.casaConIconos()
        let coleccion = ColeccionIconos.cargar(manifiesto: casa.manifiesto)
        let exportadas = PreferenciasExportadas(
            tema: "laca", icono: "brida", iconoConEstilo: false, iconoColeccion: "prueba-dos")
        let datos = try JSONEncoder().encode(exportadas)
        let vueltas = try JSONDecoder().decode(PreferenciasExportadas.self, from: datos)
        #expect(vueltas == exportadas)
        #expect(vueltas.iconoColeccion == "prueba-dos")
        #expect(vueltas.iconoConEstilo == false)

        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo(), coleccion: coleccion)
        preferencias.restaurarIcono(icono: vueltas.icono, conEstilo: vueltas.iconoConEstilo,
                                    coleccion: vueltas.iconoColeccion)
        #expect(!preferencias.iconoConEstilo)
        #expect(preferencias.iconoColeccion == "prueba-dos")
        #expect(preferencias.destinoIcono == .coleccion("prueba-dos"))

        // Una copia anterior a «Como el estilo» traía un icono fijo y sin conEstilo: se respeta.
        let antigua = PreferenciasApp(defaults: DefaultsDePrueba.nuevo(), coleccion: coleccion)
        antigua.restaurarIcono(icono: "ambar", conEstilo: nil, coleccion: nil)
        #expect(!antigua.iconoConEstilo && antigua.iconoColeccion == nil)
        #expect(antigua.destinoIcono == .estilo(BaseEstilo(.brida, acento: .ambar)))

        let perdida = PreferenciasApp(defaults: DefaultsDePrueba.nuevo(), coleccion: coleccion)
        perdida.restaurarIcono(icono: nil, conEstilo: false, coleccion: "no-existe")
        #expect(perdida.iconoConEstilo && perdida.iconoColeccion == nil)
    }

    // MARK: - Empaquetado

    @Test("El empaquetado copia el manifiesto, un PNG de 512 px por icono y sus miniaturas, y falla si falta o sobra algo")
    func scriptEmpaquetado() throws {
        let (casa, _) = try Self.casaConIconos(conMiniaturas: ["prueba-uno"])
        let destino = casa.raiz.appendingPathComponent("salida", isDirectory: true)
        let correcto = try Self.ejecutarScript(marca: casa.marca, destino: destino)
        #expect(correcto.codigo == 0, "\(correcto.error)")
        let copiado = try Data(contentsOf: destino.appendingPathComponent("coleccion.json"))
        let original = try Data(contentsOf: casa.manifiesto)
        #expect(copiado == original)
        let uno = try #require(Self.medidasPNG(destino.appendingPathComponent("prueba-uno.png")))
        let dos = try #require(Self.medidasPNG(destino.appendingPathComponent("prueba-dos.png")))
        #expect(uno.ancho == 512 && uno.alto == 512)
        #expect(dos.ancho == 512 && dos.alto == 512)
        #expect(Self.medidasPNG(destino.appendingPathComponent("prueba-uno-32.png"))?.ancho == 32)
        #expect(Self.medidasPNG(destino.appendingPathComponent("prueba-uno-16.png"))?.ancho == 16)
        #expect(!FileManager.default.fileExists(atPath: destino.appendingPathComponent("prueba-dos-32.png").path))
        // Lo empaquetado se lee igual que lo del repositorio.
        let empaquetada = ColeccionIconos.cargar(manifiesto: destino.appendingPathComponent("coleccion.json"))
        #expect(empaquetada.fallo == nil)
        #expect(empaquetada.icono("prueba-uno")?.urlsMiniaturas().map(\.lastPathComponent)
            == ["prueba-uno-32.png", "prueba-uno-16.png"])

        // Una miniatura de otra medida no se da por buena.
        let chica = casa.iconos.appendingPathComponent("prueba-uno/miniatura-16.png")
        let buena = try Data(contentsOf: chica)
        try Self.png(lado: 20, color: .red).write(to: chica)
        let malMedida = try Self.ejecutarScript(marca: casa.marca, destino: casa.raiz.appendingPathComponent("medida"))
        #expect(malMedida.codigo != 0)
        #expect(malMedida.error.contains("miniatura-16"))
        try buena.write(to: chica, options: .atomic)

        // Falta el arte de un icono declarado.
        let arteDos = casa.iconos.appendingPathComponent("prueba-dos/arte.png")
        let arte = try Data(contentsOf: arteDos)
        try FileManager.default.removeItem(at: arteDos)
        let falta = try Self.ejecutarScript(marca: casa.marca, destino: casa.raiz.appendingPathComponent("falta"))
        #expect(falta.codigo != 0)
        #expect(falta.error.contains("prueba-dos") && falta.error.contains("arte.png"))
        try arte.write(to: arteDos, options: .atomic)

        // Sobra un archivo en la carpeta de un icono.
        let sobra = casa.iconos.appendingPathComponent("prueba-uno/sobra.txt")
        try Data("sobra".utf8).write(to: sobra)
        let conSobra = try Self.ejecutarScript(marca: casa.marca, destino: casa.raiz.appendingPathComponent("sobra"))
        #expect(conSobra.codigo != 0)
        #expect(conSobra.error.contains("sobra.txt"))
        try FileManager.default.removeItem(at: sobra)

        // Sobra una carpeta de icono que no está en el manifiesto.
        let ajena = casa.iconos.appendingPathComponent("no-listado", isDirectory: true)
        try FileManager.default.createDirectory(at: ajena, withIntermediateDirectories: true)
        let conAjena = try Self.ejecutarScript(marca: casa.marca, destino: casa.raiz.appendingPathComponent("ajena"))
        #expect(conAjena.codigo != 0)
        #expect(conAjena.error.contains("no-listado"))
        try FileManager.default.removeItem(at: ajena)

        // Falta el manifiesto con la carpeta de iconos delante.
        try FileManager.default.removeItem(at: casa.manifiesto)
        let sinManifiesto = try Self.ejecutarScript(marca: casa.marca, destino: casa.raiz.appendingPathComponent("sin"))
        #expect(sinManifiesto.codigo != 0)
        #expect(sinManifiesto.error.contains("coleccion.json"))

        // Un arte vectorial también se prepara a 512 px.
        let casaSvg = Self.Casa()
        let carpetaSvg = casaSvg.iconos.appendingPathComponent("vector", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaSvg, withIntermediateDirectories: true)
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">"
            + "<rect width=\"1024\" height=\"1024\" fill=\"#2288aa\"/></svg>"
        try Data(svg.utf8).write(to: carpetaSvg.appendingPathComponent("arte.svg"))
        try Self.escribirManifiesto([[
            "id": "vector", "familia": "vector",
            "nombre": ["es": "Vector", "en": "Vector", "zh-Hans": "矢量"],
            "descripcion": ["es": "Prueba vectorial", "en": "Vector test", "zh-Hans": "矢量测试"],
            "arte": "marca/iconos/vector/arte.svg",
        ]], en: casaSvg.manifiesto)
        let destinoSvg = casaSvg.raiz.appendingPathComponent("salida-vector", isDirectory: true)
        let vectorial = try Self.ejecutarScript(marca: casaSvg.marca, destino: destinoSvg)
        #expect(vectorial.codigo == 0, "\(vectorial.error)")
        let medidasSvg = try #require(Self.medidasPNG(destinoSvg.appendingPathComponent("vector.png")))
        #expect(medidasSvg.ancho == 512 && medidasSvg.alto == 512)

        // Una marca sin colección todavía empaqueta un manifiesto vacío.
        let marcaVacia = casa.raiz.appendingPathComponent("marca-vacia", isDirectory: true)
        try FileManager.default.createDirectory(at: marcaVacia, withIntermediateDirectories: true)
        let destinoVacio = casa.raiz.appendingPathComponent("vacia", isDirectory: true)
        let vacia = try Self.ejecutarScript(marca: marcaVacia, destino: destinoVacio)
        #expect(vacia.codigo == 0, "\(vacia.error)")
        let datosVacios = try Data(contentsOf: destinoVacio.appendingPathComponent("coleccion.json"))
        let listaVacia = try JSONSerialization.jsonObject(with: datosVacios) as? [Any]
        #expect(listaVacia?.isEmpty == true)
    }

    // MARK: - Capturas

    @Test("Capturas de la rejilla en cuatro estilos, claro y oscuro",
          .enabled(if: salidaCapturas != nil, "Requiere BRIDA_CAPTURAS_ICONOS"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.salidaCapturas), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        let previo = TemaActivo.compartido.aspecto
        let app = NSApplication.shared
        let anterior = app.applicationIconImage
        defer {
            IconoDock.tarea?.cancel()
            app.applicationIconImage = anterior
            TemaActivo.compartido.aspecto = previo
        }
        let coleccion = ColeccionIconos.compartida
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo(), coleccion: coleccion)
        preferencias.elegirIconoDeColeccion("nogal")
        await IconoDock.tarea?.value
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: SeleccionIdiomaApp.espanol.rawValue),
                               activar: true)
        let tamano = CGSize(width: 900, height: 1180)
        for base in [BaseEstilo(.vidrio), BaseEstilo(.rotativa), BaseEstilo(.fosforo), BaseEstilo(.laca)] {
            preferencias.elegir(base)
            for (apariencia, esquema, sufijo) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                  (.darkAqua, .dark, "oscuro")] {
                let vista = AjustesIconosColeccionVista(preferencias: preferencias, coleccion: coleccion)
                    .padding(Estilo.margenContenido)
                    .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                    .background(Estilo.superficie)
                    .environment(idioma)
                    .environment(\.locale, idioma.locale)
                    .environment(\.colorScheme, esquema)
                    .environment(\.reducirMovimientoBrida, true)
                    .environment(SuperposicionesBrida())
                try fotografiar(vista, apariencia, tamano,
                                carpeta.appendingPathComponent("iconos-\(base.rawValue)-\(sufijo).png"))
            }
        }
    }
}
