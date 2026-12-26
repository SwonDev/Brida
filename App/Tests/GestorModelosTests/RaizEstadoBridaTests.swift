//
//  RaizEstadoBridaTests.swift
//
//  La app lee el estado del backend de la MISMA carpeta que resuelve `rutas.py`: la declarada en `raices.json`
//  o, sin ella, el estado que ya existe (un estado del HOME con contenido gana al volumen; retirar el anclaje no
//  lo parte). Todo con un HOME, una configuración y un «volumen» sintéticos: nunca se toca el HOME real.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Raíz del estado del backend", .estadoDePruebaPropio)
struct RaizEstadoBridaTests {
    /// Falso detector: siempre reporta los mismos montajes (las pruebas lo inyectan).
    struct DetectorFalso: DetectorVolumenes {
        let volumenes: [VolumenMontado]
        func montados() -> [VolumenMontado] { volumenes }
    }
    /// Entorno sintético: HOME de la cuenta, `raices.json` y un único volumen con `AI/` y `DATOS_ANTIGUOS/Brida/`.
    private struct Escenario {
        let raiz: URL
        var home: URL { raiz.appendingPathComponent("home", isDirectory: true) }
        var config: URL { raiz.appendingPathComponent("config", isDirectory: true) }
        var volumenes: URL { raiz.appendingPathComponent("Volumes", isDirectory: true) }
        var estadoHome: URL { home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true) }
        var estadoVolumen: URL {
            volumenes.appendingPathComponent("Datos/AI/estado/modelos-motores", isDirectory: true)
        }

        init() throws {
            raiz = FileManager.default.temporaryDirectory
                .appendingPathComponent("raiz-estado-\(UUID().uuidString)", isDirectory: true)
            for ruta in [home, config, volumenes.appendingPathComponent("Datos/AI"),
                         volumenes.appendingPathComponent("Datos/DATOS_ANTIGUOS/Brida")] {
                try FileManager.default.createDirectory(at: ruta, withIntermediateDirectories: true)
            }
        }

        /// Montaje sintético que reporta el único volumen del escenario.
        var detector: any DetectorVolumenes {
            DetectorFalso(volumenes: [VolumenMontado(uuid: "uuid", nombre: "Datos",
                                                     ruta: volumenes.appendingPathComponent("Datos").path,
                                                     libreBytes: 0, totalBytes: 0, tipo: "apfs", externo: true)])
        }

        func limpiar() {
            // Los fixtures con modo 000 se restauran antes de borrar.
            if let enumerador = FileManager.default.enumerator(atPath: raiz.path) {
                for caso in enumerador {
                    if let relativa = caso as? String {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                               ofItemAtPath: raiz.appendingPathComponent(relativa).path)
                    }
                }
            }
            try? FileManager.default.removeItem(at: raiz)
        }

        func escribir(_ carpeta: URL, _ nombre: String, _ texto: String = "x", modo: Int = 0o644) throws {
            let destino = carpeta.appendingPathComponent(nombre)
            try FileManager.default.createDirectory(at: destino.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try texto.write(to: destino, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: modo], ofItemAtPath: destino.path)
        }

        func raices(_ datos: [String: String]) throws {
            let json = try JSONSerialization.data(withJSONObject: datos)
            try json.write(to: config.appendingPathComponent("raices.json"))
        }

        func resolucion(entorno: [String: String] = [:]) -> RaizEstadoBrida.Resolucion {
            RaizEstadoBrida.resolucion(
                home: home,
                entorno: ["BRIDA_CONFIG_DIR": config.path].merging(entorno) { _, nuevo in nuevo },
                carpetaCuenta: home.path,
                raizVolumenes: volumenes.path,
                detector: detector
            )
        }

        func resolver(entorno: [String: String] = [:]) -> URL {
            RaizEstadoBrida.resolver(
                home: home,
                entorno: ["BRIDA_CONFIG_DIR": config.path].merging(entorno) { _, nuevo in nuevo },
                carpetaCuenta: home.path,
                raizVolumenes: volumenes.path,
                detector: detector
            )
        }
    }

    private func comparar(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    @Test("un estado del HOME con contenido gana al volumen autodetectado")
    func estadoDelHomeConContenido() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "medidas.jsonl")
        #expect(comparar(e.resolver(), e.estadoHome))
    }

    @Test("sin contenido en el HOME, el estado es el del volumen")
    func sinContenidoEsElVolumen() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try FileManager.default.createDirectory(at: e.estadoHome, withIntermediateDirectories: true)
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("retirar el anclaje de raices.json no parte el estado")
    func retirarElAnclajeNoParteElEstado() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let nvme = e.volumenes.appendingPathComponent("Datos/AI").path
        try e.escribir(e.estadoHome, "detectados.json", "[]")
        try e.raices(["nvme": nvme, "estado": e.estadoHome.path])
        #expect(comparar(e.resolver(), e.estadoHome))
        try e.raices(["nvme": nvme])  // anclaje retirado
        #expect(comparar(e.resolver(), e.estadoHome))
    }

    @Test("el «estado» explícito de raices.json manda")
    func elAnclajeExplicitoManda() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let otro = e.raiz.appendingPathComponent("otro", isDirectory: true)
        try FileManager.default.createDirectory(at: otro, withIntermediateDirectories: true)
        try e.escribir(e.estadoHome, "medidas.jsonl")
        try e.raices(["estado": otro.path])
        #expect(comparar(e.resolver(), otro))
    }

    @Test("un HOME que solo guarda secretos, firmas y enlaces no cuenta como contenido")
    func soloSecretosNoCuenta() throws {
        let e = try Escenario(); defer { e.limpiar() }
        for nombre in ["cursor.key", "firma-brida.json", "firma-nonces.json.lock", "cuentas.json",
                       "firmas-privadas/sello.key", ".DS_Store"] {
            try e.escribir(e.estadoHome, nombre, "SECRETO", modo: 0o000)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                              ofItemAtPath: e.estadoHome.appendingPathComponent("firmas-privadas").path)
        try FileManager.default.createSymbolicLink(atPath: e.estadoHome.appendingPathComponent("detectados.json").path,
                                                   withDestinationPath: "/nonexistent/destino")
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("decide con lstat: un archivo público ilegible (modo 000) cuenta igual")
    func decideSinAbrirElArchivo() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "{}", modo: 0o000)
        #expect(comparar(e.resolver(), e.estadoHome))
    }

    @Test("con la migración al volumen hecha, el estado sigue en el volumen")
    func migracionHecha() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "detectados.json", "[]")  // un escritor antiguo rompió un enlace
        try e.escribir(e.home.appendingPathComponent(".local/state"), "brida-migracion.json",
                       #"{"version":"1","estado":"migrada"}"#)
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("GESTOR_PRUEBA aísla en <prueba>/estado")
    func gestorPrueba() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let prueba = e.raiz.appendingPathComponent("prueba", isDirectory: true)
        #expect(e.resolver(entorno: ["GESTOR_PRUEBA": prueba.path]).path == prueba.appendingPathComponent("estado").path)
    }

    @Test("un raices.json ilegible o con claves desconocidas cae al HOME antiguo, como el backend")
    func configuracionInvalida() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.raices(["rarisima": "x"])
        #expect(comparar(e.resolver(), e.estadoHome))
    }

    @Test("un HOME ajeno con el volumen solo autodetectado usa su estado aislado")
    func homeAjeno() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let resultado = RaizEstadoBrida.resolver(
            home: e.home, entorno: ["BRIDA_CONFIG_DIR": e.config.path], carpetaCuenta: "/otra/cuenta",
            raizVolumenes: e.volumenes.path, detector: e.detector)
        #expect(resultado.path == e.home.appendingPathComponent(".local/state/modelos-motores-aislado").path)
    }

    @Test("sin exactamente un volumen de datos, el estado cuelga de un volumen no montado: falla cerrado")
    func sinVolumen() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let resultado = RaizEstadoBrida.resolver(
            home: e.home, entorno: ["BRIDA_CONFIG_DIR": e.config.path], carpetaCuenta: e.home.path,
            raizVolumenes: e.raiz.appendingPathComponent("vacio").path, detector: e.detector)
        #expect(resultado.path.contains(RaizEstadoBrida.volumenNoMontado))
    }

    @Test("los lectores leen del estado que les da el resolutor, no de ~/.local/state/modelos-motores")
    func losLectoresUsanLaRaizInyectada() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let real = e.raiz.appendingPathComponent("estado-real", isDirectory: true)
        try e.escribir(real, "disco.json", #"{"libre_gib":12.5,"total_gib":100,"fecha":1}"#)
        let lector = LectorArchivosLocalesSistema(raizEstado: { real })
        #expect(try lector.disco().libreGib == 12.5)
        // Y la caché de recomendaciones ausente en esa carpeta es «ausente», no un error de ruta.
        #expect(throws: ErrorLocal.ausente("recomendaciones.json")) {
            try LectorRecomendacionesSistema(raizEstado: { real }).caché()
        }
    }

    // MARK: - La raíz no cambia durante el proceso

    @Test("la raíz fijada no cambia aunque el HOME gane contenido después")
    func laRaizFijadaNoCambia() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let entorno = ["BRIDA_CONFIG_DIR": e.config.path]
        func fijar() -> URL {
            RaizEstadoBrida.fijada(home: e.home, entorno: entorno, carpetaCuenta: e.home.path,
                                   raizVolumenes: e.volumenes.path, detector: e.detector)
        }
        let primera = fijar()
        #expect(comparar(primera, e.estadoVolumen))
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        #expect(comparar(e.resolver(), e.estadoHome), "la regla pura sí ve el archivo nuevo")
        #expect(comparar(fijar(), primera), "la raíz fijada cambió de árbol a mitad de proceso")
    }

    @Test("los lectores de la app conservan la raíz de su primera lectura")
    func losLectoresConservanLaRaiz() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.raices(["nvme": e.volumenes.appendingPathComponent("Datos/AI").path])
        try e.escribir(e.estadoVolumen, "disco.json", #"{"libre_gib":7,"total_gib":100,"fecha":1}"#)
        let entorno = ["BRIDA_CONFIG_DIR": e.config.path]
        let lector = LectorArchivosLocalesSistema(home: e.home, entorno: entorno)
        #expect(try lector.disco().libreGib == 7)
        // Aparece estado en el HOME (con otro disco.json): una app ya abierta sigue leyendo el volumen.
        try e.escribir(e.estadoHome, "disco.json", #"{"libre_gib":99,"total_gib":100,"fecha":2}"#)
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        #expect(try lector.disco().libreGib == 7)
        #expect(try LectorArchivosLocalesSistema(home: e.home, entorno: entorno).disco().libreGib == 7)
        try e.escribir(e.estadoVolumen, "recomendaciones.json", #"{"generado":1}"#)
        try e.escribir(e.estadoHome, "recomendaciones.json", "{")
        #expect(throws: ErrorLocal.formatoInvalido("recomendaciones.json")) {
            _ = try LectorRecomendacionesSistema(home: e.home, entorno: entorno).caché()
        }
    }

    // MARK: - Qué cuenta como estado con contenido

    @Test("una carpeta oculta no hace que el HOME parezca tener estado")
    func carpetaOcultaNoCuenta() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        try e.escribir(e.estadoHome, ".metadata/marker.json", "{}")
        try e.escribir(e.estadoHome, ".Spotlight-V100/store.db")
        try e.escribir(e.estadoHome, ".estado-oculto.json", "{}")  // un archivo oculto de la raíz tampoco cuenta
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("el contenido solo cuenta en la raíz: una subcarpeta sola no basta")
    func subcarpetaSolaNoCuenta() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        try e.escribir(e.estadoHome, "trabajos/24fc096f.json", "{}")
        try e.escribir(e.estadoHome, "cabeceras-comfyui/x.json", "{}")
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("un archivo vacío o un directorio con nombre de archivo no cuentan")
    func vacioODirectorioNoCuentan() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "")
        try FileManager.default.createDirectory(at: e.estadoHome.appendingPathComponent("disco.json"),
                                                withIntermediateDirectories: true)
        #expect(comparar(e.resolver(), e.estadoVolumen))
    }

    @Test("un archivo público en la raíz cuenta aunque haya ocultos y opacos")
    func archivoPublicoEnLaRaizCuenta() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, ".metadata/marker.json", "{}")
        try e.escribir(e.estadoHome, "cursor.key", "SECRETO", modo: 0o000)
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        #expect(comparar(e.resolver(), e.estadoHome))
    }

    @Test("HOME y volumen con estado público distinto y sin declarar: falla explícito, sin elegir raíz")
    func estadoPartidoNoElige() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        let r = e.resolucion()
        let mensaje = try #require(r.errorEstadoPartido)
        #expect(mensaje.contains("«estado»"))
        #expect(mensaje.contains(e.estadoHome.path))
        #expect(mensaje.contains(e.estadoVolumen.path))
        #expect(!comparar(r.url, e.estadoHome))
        #expect(!comparar(r.url, e.estadoVolumen))
        #expect(r.url.path.contains("__nvme_no_montado__"))
    }

    @Test("un «estado» declarado en raices.json manda aunque HOME y volumen tengan contenido")
    func estadoDeclaradoNoConflictua() throws {
        let e = try Escenario(); defer { e.limpiar() }
        let otro = e.raiz.appendingPathComponent("otro", isDirectory: true)
        try FileManager.default.createDirectory(at: otro, withIntermediateDirectories: true)
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        try e.raices(["estado": otro.path])
        let r = e.resolucion()
        #expect(r.errorEstadoPartido == nil)
        #expect(comparar(r.url, otro))
    }

    @Test("con la migración al volumen hecha, HOME y volumen con contenido dan el volumen sin error")
    func migradaConAmbosSinError() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        try e.escribir(e.home.appendingPathComponent(".local/state"), "brida-migracion.json",
                       #"{"version":"1","estado":"migrada"}"#)
        let r = e.resolucion()
        #expect(r.errorEstadoPartido == nil)
        #expect(comparar(r.url, e.estadoVolumen))
    }

    @Test("solo el HOME con contenido gana sin error aunque el volumen exista vacío")
    func soloHomeSinError() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        let r = e.resolucion()
        #expect(r.errorEstadoPartido == nil)
        #expect(comparar(r.url, e.estadoHome))
    }

    @Test("un HOME ajeno con el volumen solo autodetectado no conflictúa con el volumen real")
    func homeAjenoSinConflicto() throws {
        let e = try Escenario(); defer { e.limpiar() }
        try e.escribir(e.estadoHome, "vigilante.json", "{}")
        try e.escribir(e.estadoVolumen, "detectados.json", "[]")
        let r = RaizEstadoBrida.resolucion(
            home: e.home, entorno: ["BRIDA_CONFIG_DIR": e.config.path], carpetaCuenta: "/otra/cuenta",
            raizVolumenes: e.volumenes.path, detector: e.detector)
        #expect(r.errorEstadoPartido == nil)
        #expect(comparar(r.url, e.estadoHome))
    }
}
