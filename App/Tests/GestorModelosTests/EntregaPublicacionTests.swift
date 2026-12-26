//
//  EntregaPublicacionTests.swift — de los archivos que genera entrega.sh a la app actualizada
//
//  El guion de publicación prepara el zip, el dmg, las sumas y la firma de una app de prueba;
//  un servidor local los sirve como lo haría el repositorio, y una copia anterior se actualiza
//  con ellos. Sin red, sin llavero y con una clave que solo existe durante la prueba.
//

import AppKit
import CryptoKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Publicación — de entrega.sh a la app actualizada", .serialized, .estadoCompartidoEnSerie)
struct EntregaPublicacionTests {
    private static let guiones = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts", isDirectory: true)

    /// Los guiones de verdad junto a un inventario mínimo: la puerta de licencias también se ejecuta.
    private func prepararProyecto(en raiz: URL) throws -> URL {
        let gestor = FileManager.default
        let guiones = raiz.appendingPathComponent("App/scripts", isDirectory: true)
        try gestor.createDirectory(at: guiones, withIntermediateDirectories: true)
        for nombre in ["entrega.sh", "firma-publicacion.swift", "licencias.py"] {
            try gestor.copyItem(at: Self.guiones.appendingPathComponent(nombre), to: guiones.appendingPathComponent(nombre))
        }
        let datos: [String: [String: Any]] = [
            "App/licencias/declarados.json": [
                "ruedas": [String: Any](), "componentes": [Any](), "propios": [Any](),
                "paquete": ["ejecutables": [String](), "site_packages": [String](),
                            "propios": ["Contents/Info.plist", "Contents/MacOS/Brida", "Contents/_CodeSignature/*",
                                        "Contents/Resources/*.*", "Contents/Resources/Novedades/*"]]],
            "App/Sources/GestorModelos/Resources/terceros.json": [
                "textos": [String: String](),
                "componentes": [["nombre": "anyio", "tipo": "python", "version": "1.0", "licencia": "MIT",
                                 "declara": "MIT", "origen": "https://pypi.org/project/anyio/", "textos": [String]()]]],
        ]
        for (ruta, contenido) in datos {
            let archivo = raiz.appendingPathComponent(ruta)
            try gestor.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: contenido).write(to: archivo)
        }
        return guiones.appendingPathComponent("entrega.sh")
    }

    private func correr(_ guion: URL, _ argumentos: String...) throws {
        let fin = try EjecutorProcesoBrida.ejecutar(guion.path, argumentos: argumentos, tiempoMaximo: 120)
        try #require(fin.codigo == 0, "entrega.sh \(argumentos.first ?? "") terminó con \(fin.codigo): \(fin.salida)")
    }

    @Test("Una copia publicada se actualiza sola con los archivos que genera el guion")
    func deLaEntregaALaApp() async throws {
        let gestor = FileManager.default
        let raiz = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-entrega-\(UUID().uuidString)", isDirectory: true)
        defer { try? gestor.removeItem(at: raiz) }
        for carpeta in ["instalada", "origen"] {
            try gestor.createDirectory(at: raiz.appendingPathComponent(carpeta), withIntermediateDirectories: true)
        }
        let clave = Curve25519.Signing.PrivateKey()
        let privada = raiz.appendingPathComponent("clave")
        #expect(gestor.createFile(atPath: privada.path, contents: Data(clave.rawRepresentation.base64EncodedString().utf8),
                                  attributes: [.posixPermissions: 0o600]))
        let plist = [OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
                     OrigenPublicacionBrida.claveInfoClavePublica: clave.publicKey.rawRepresentation.base64EncodedString()]
        let ficha = "python/lib/python3.15/site-packages/anyio-1.0.dist-info"
        let recursos = ["LICENSE": "{}\n", "NOTICE": "{}\n", "LICENCIAS-DE-TERCEROS.txt": "{}\n", "sbom.cdx.json": "{}\n",
                        "\(ficha)/METADATA": "Name: anyio\nVersion: 1.0\nLicense-Expression: MIT\n\n",
                        "\(ficha)/RECORD": "anyio-1.0.dist-info/METADATA,,\nanyio-1.0.dist-info/RECORD,,\n"]
        let novedades = Dictionary(uniqueKeysWithValues: ["es", "en", "zh-Hans"].map { ("Novedades/\($0).md", "# 1.4.0\n\n- Algo.\n") })
        let instalada = try AppDePrueba.crear(en: raiz.appendingPathComponent("instalada"), version: "1.3.0",
                                              datosPlist: plist, recursos: recursos)
        let nueva = try AppDePrueba.crear(en: raiz.appendingPathComponent("origen"), version: "1.4.0",
                                          datosPlist: plist, recursos: recursos.merging(novedades) { $1 })

        let salida = raiz.appendingPathComponent("salida", isDirectory: true)
        let entrega = try prepararProyecto(en: raiz.appendingPathComponent("proyecto"))
        try correr(entrega, "crear", "--app", nueva.path, "--salida", salida.path)
        try correr(entrega, "sellar", "--salida", salida.path, "--clave-privada", privada.path,
                   "--anterior", instalada.path)

        try await actualizar(instalada, con: salida, a: "1.4.0", identificador: AppDePrueba.identificador, raiz: raiz)
    }

    /// La Brida de verdad, no una app de prueba: comprueba que un paquete entero firmado en local supera la
    /// extracción, la firma, la autocomprobación y el cambio. Necesita dos paquetes ya hechos:
    /// `BRIDA_ACTUALIZACION_REAL_APP`, la instalada, y `BRIDA_ACTUALIZACION_REAL_ENTREGA`, la carpeta sellada
    /// de una versión mayor con la misma clave. Corre con una carpeta de usuario de usar y tirar.
    @Test("Una Brida real sin certificado se actualiza con la entrega siguiente",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_ACTUALIZACION_REAL_APP"] != nil))
    func paqueteReal() async throws {
        let entorno = ProcessInfo.processInfo.environment
        let origen = URL(fileURLWithPath: try #require(entorno["BRIDA_ACTUALIZACION_REAL_APP"]))
        let salida = URL(fileURLWithPath: try #require(entorno["BRIDA_ACTUALIZACION_REAL_ENTREGA"]))
        let gestor = FileManager.default
        let raiz = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-real-\(UUID().uuidString)", isDirectory: true)
        defer { try? gestor.removeItem(at: raiz) }
        let casa = raiz.appendingPathComponent("casa", isDirectory: true)
        try gestor.createDirectory(at: casa, withIntermediateDirectories: true)
        let casaAnterior = entorno["HOME"] ?? NSHomeDirectory()
        setenv("HOME", casa.path, 1)
        setenv("CFFIXED_USER_HOME", casa.path, 1)
        defer {
            setenv("HOME", casaAnterior, 1)
            unsetenv("CFFIXED_USER_HOME")
        }
        let instalada = raiz.appendingPathComponent("instalada/Brida.app", isDirectory: true)
        try gestor.createDirectory(at: instalada.deletingLastPathComponent(), withIntermediateDirectories: true)
        try gestor.copyItem(at: origen, to: instalada)
        let zip = try #require(try gestor.contentsOfDirectory(atPath: salida.path).first { $0.hasSuffix(".zip") })
        let version = String(zip.dropFirst("Brida-".count).dropLast(".zip".count))
        let identificador = try #require(Bundle(url: origen)?.bundleIdentifier)
        try await actualizar(instalada, con: salida, a: version, identificador: identificador, raiz: raiz)
    }

    /// Sirve la carpeta de una entrega como lo haría el repositorio y actualiza con ella la copia instalada.
    private func actualizar(_ instalada: URL, con salida: URL, a version: String, identificador: String,
                            raiz: URL) async throws {
        let gestor = FileManager.default
        let anterior = try #require(AppDePrueba.version(instalada))
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: instalada.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]
        let publicacion = try #require(OrigenPublicacionBrida(info: info))
        let servidor = try ServidorFixtureReleases()
        defer { servidor.detener() }
        let base = try await servidor.iniciar()
        let archivos = try gestor.contentsOfDirectory(atPath: salida.path).sorted()
        for nombre in archivos {
            servidor.registrar(ruta: "/descargas/\(nombre)",
                               respuesta: .binario(try Data(contentsOf: salida.appendingPathComponent(nombre))))
        }
        servidor.registrar(ruta: "/repos/\(publicacion.repositorio)/releases/latest", respuesta: .json(
            try JSONSerialization.data(withJSONObject: [
                "tag_name": "v\(version)", "name": "Brida \(version)", "body": "Novedades",
                "assets": archivos.map { ["name": $0, "browser_download_url": "\(base)/descargas/\($0)"] },
            ])))

        let almacen = AlmacenActualizacionBrida(
            cliente: ClienteFixture(base: base), preferencias: DefaultsDePrueba.nuevo(),
            raiz: raiz.appendingPathComponent("actualizaciones"), destino: instalada,
            identificador: identificador, argumentos: ["Brida"], versionInstalada: anterior,
            origen: publicacion, colaboradores: .dePrueba())
        await almacen.arrancar()
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La publicación del guion tenía que quedar preparada: \(almacen.fase)")
            return
        }
        #expect(preparacion.verificaciones == [.huellaPublicada, .firmaPropia])
        await almacen.promover()
        #expect(AppDePrueba.version(instalada) == version)
        guard case .instalada = almacen.fase else {
            Issue.record("La versión nueva tenía que quedar instalada: \(almacen.fase)")
            return
        }
        #expect(almacen.promotor.pendiente(destino: instalada)?.versionAnterior == anterior)
    }
}

/// Aparte de la suite anterior porque cambia el idioma activo del proceso.
@Suite("Capturas de la actualización de Brida", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasActualizacionBridaTests {
    private nonisolated static let carpeta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_ACTUALIZACION"]

    @Test(.enabled(if: carpeta != nil, "Requiere BRIDA_CAPTURAS_ACTUALIZACION"))
    func capturas() async throws {
        let carpeta = URL(fileURLWithPath: try #require(Self.carpeta), isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for (seleccion, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en"), (.chinoSimplificado, "zh")] {
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: seleccion.rawValue), activar: true)
            for (apariencia, esquema, tema) in [(NSAppearance.Name.aqua, ColorScheme.light, "claro"),
                                                (.darkAqua, .dark, "oscuro")] {
                // Una copia publicada no deja escribir otra clave: el panel lo explica en su lugar.
                let origen = OrigenPublicacionBrida(info: [
                    OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
                    OrigenPublicacionBrida.claveInfoClavePublica: Data(repeating: 1, count: 32).base64EncodedString()])
                func almacen(_ escenario: String, origen: OrigenPublicacionBrida?) -> AlmacenActualizacionBrida {
                    AlmacenActualizacionBrida(
                        preferencias: DefaultsDePrueba.nuevo(), raiz: carpeta, destino: carpeta,
                        identificador: AppDePrueba.identificador,
                        argumentos: ["Brida", "--seccion=ajustes", "--actualizacion=\(escenario)"],
                        versionInstalada: "1.3.0", origen: origen, colaboradores: .dePrueba())
                }
                func fotografiar(_ vista: some View, _ tamano: CGSize, _ nombre: String) async throws {
                    let vista = vista
                        .frame(width: tamano.width, height: tamano.height, alignment: .topLeading)
                        .background(Estilo.superficie)
                        .environment(idioma).environment(\.locale, idioma.locale)
                        .environment(\.colorScheme, esquema).environment(\.reducirMovimientoBrida, true)
                        .environment(SuperposicionesBrida()).buttonStyle(.bridaSecundario)
                    try await fotografiarEnVentana(vista, apariencia, tamano,
                                                   carpeta.appendingPathComponent("\(nombre)-\(codigo)-\(tema).png"))
                }
                for ancho in [1_180, 652] {
                    let bandas = VStack(alignment: .leading, spacing: 0) {
                        ForEach(["actualizada", "sin-permisos", "volvio", "perdera"], id: \.self) {
                            BandaActualizacion(almacen: almacen($0, origen: origen))
                        }
                    }
                    try await fotografiar(bandas, CGSize(width: ancho, height: 260), "banda-\(ancho)")
                }
                for escenario in ["sin-configurar", "al-dia", "disponible", "espera", "fallo", "otro-repositorio"] {
                    let panel = PanelActualizacionBrida(
                        almacen: almacen(escenario, origen: ["espera", "otro-repositorio"].contains(escenario) ? origen : nil),
                        editando: escenario == "otro-repositorio").padding(Estilo.margenContenido)
                    try await fotografiar(panel, CGSize(width: 640, height: 480), escenario)
                }
            }
        }
    }
}
