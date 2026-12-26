//
//  AlmacenBrida.swift — raíz de los datos propios de Brida
//
//  Por omisión es `Application Support/Brida`, la misma ruta de siempre. Las
//  ranuras de captura pasan `--almacen=<ruta>` para que cada app de pruebas use
//  su propio contenedor y dos pruebas no compartan favoritos, conversaciones,
//  voz ni evidencia. La raíz de builds se resuelve por entorno (BRIDA_BUILDS,
//  BRIDA_DATA_ROOT); si una versión anterior dejó datos en un disco
//  (`NombresAnteriores.carpetaDatos`), se siguen usando.
//
//  La ruta del argumento se valida: absoluta, sin «..» y dentro de
//  `<raíz>/builds/ranuras`. Un argumento inválido se ignora y se
//  usa el contenedor por omisión; nunca se escribe fuera de la política.
//

import Darwin
import Foundation
import Synchronization

/// La resolución de producción que `AlmacenBrida.base` puede inyectar: carpeta personal, Application
/// Support, detector de volúmenes, memoria de `BaseSegunTroncal` y dispositivo del sistema. Sus
/// campos no tienen valores por omisión: no se puede inyectar a medias (por ejemplo, la casa
/// temporal olvidando Application Support). `base()` por omisión usa el valor de producción.
/// Internal: solo las pruebas la construyen (con `@testable`); no es superficie del producto.
struct ResolucionProduccion: Sendable {
    let carpetaPersonal: URL
    let soporte: URL
    let detector: any DetectorVolumenes
    let memoria: BaseSegunTroncal.Memoria
    let dispositivoSistema: dev_t

    init(carpetaPersonal: URL, soporte: URL, detector: any DetectorVolumenes,
         memoria: BaseSegunTroncal.Memoria, dispositivoSistema: dev_t) {
        self.carpetaPersonal = carpetaPersonal
        self.soporte = soporte
        self.detector = detector
        self.memoria = memoria
        self.dispositivoSistema = dispositivoSistema
    }
}

public enum AlmacenBrida {
    /// Argumento de lanzamiento que elige el contenedor de esta instancia.
    public static let claveArgumento = "almacen"
    /// Raíz admitida para contenedores; usa BRIDA_BUILDS o la base del lanzador.
    public static var prefijoDeRanuras: String {
        prefijoDeRanuras(entorno: ProcessInfo.processInfo.environment)
    }
    /// Nombre de la carpeta de datos dentro de Application Support.
    public static let nombrePorOmision = "Brida"

    /// Ruta de un `--almacen` válido, o `nil` si no cumple la política.
    public static func rutaValida(
        _ texto: String,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard texto.hasPrefix("/"), !texto.contains(".."), !texto.isEmpty else { return nil }
        let url = URL(fileURLWithPath: texto).standardizedFileURL
        guard url.path != "/" else { return nil }
        guard esRutaDeRanuras(url.path, entorno: entorno) else { return nil }
        return url
    }

    /// `true` si la ruta cae dentro de la raíz de contenedores de ranura.
    public static func esRutaDeRanuras(
        _ ruta: String,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let prefijo = prefijoDeRanuras(entorno: entorno)
        return ruta == prefijo || ruta.hasPrefix(prefijo + "/")
    }

    public static func prefijoDeRanuras(
        entorno: [String: String]
    ) -> String {
        prefijoDeRanuras(entorno: entorno, detector: DetectorVolumenesSistema(),
                         configURL: configuracionDelPrefijo)
    }

    /// Configuración que decide el prefijo. Una instancia aislada no lee la del usuario ni puede usar la
    /// de su contenedor: `base()` necesita este prefijo para validar `--almacen`, y pedírsela a
    /// `AlmacenamientoConfig.destinos` volvería a llamar a `base()` sin fin. Va sin configuración.
    private static var configuracionDelPrefijo: URL {
        AlmacenamientoConfig.esInstanciaAislada()
            ? URL(fileURLWithPath: "/dev/null")
            : DestinosConfiguracion.reales(
                carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser).almacenamiento
    }

    /// Igual que `prefijoDeRanuras(entorno:)`, con el detector de volúmenes y el archivo de
    /// configuración inyectados (las pruebas y las ranuras). La versión pública usa el detector del
    /// sistema y `configuracionDelPrefijo`.
    static func prefijoDeRanuras(
        entorno: [String: String],
        detector: any DetectorVolumenes,
        configURL: URL,
        anteriores: NombresAnteriores = .deEstaApp
    ) -> String {
        let gestor = FileManager.default
        let raizBuilds: URL
        if let builds = rutaAbsolutaConfigurada(entorno["BRIDA_BUILDS"]) {
            raizBuilds = builds
        } else if let datos = rutaAbsolutaConfigurada(entorno["BRIDA_DATA_ROOT"]) {
            raizBuilds = datos.appendingPathComponent("builds", isDirectory: true)
        } else if let raizDatos = raizDatosBrida(detector: detector, configURL: configURL, anteriores: anteriores) {
            raizBuilds = raizDatos.appendingPathComponent("builds", isDirectory: true)
        } else {
            let soporte = gestor.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? gestor.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            raizBuilds = soporte.appendingPathComponent("Brida", isDirectory: true)
                .appendingPathComponent("builds", isDirectory: true)
        }
        return raizBuilds.appendingPathComponent("ranuras", isDirectory: true)
            .standardizedFileURL.path
    }

    private static func rutaAbsolutaConfigurada(_ texto: String?) -> URL? {
        guard let texto = texto?.trimmingCharacters(in: .whitespacesAndNewlines),
              texto.hasPrefix("/"),
              !texto.split(separator: "/").contains("..")
        else { return nil }
        return URL(fileURLWithPath: texto, isDirectory: true).standardizedFileURL
    }

    /// Carpeta de datos que una versión anterior dejó en el volumen de Brida; `nil` si no hay ninguna.
    ///
    /// Primero la regla única de la biblioteca (`BibliotecaNvme.detectar`): su volumen, si tiene
    /// datos antiguos. Con un troncal declarado (válido o de formato no válido) solo vale su
    /// biblioteca: si está desconectado, es inválido o no tiene la carpeta de datos, devuelve `nil`
    /// sin buscar en otros volúmenes (falla cerrada, como Python).
    /// Sin troncal, un volumen local con esa carpeta que no pase la regla se sigue
    /// encontrando (compatibilidad con la detección anterior): solo volúmenes locales bajo
    /// `/Volumes`, y nunca se toca el contenido de un volumen de red; si los datos antiguos estaban
    /// en uno de red sin declarar, Ajustes lo lista por su nombre y la persona lo elige.
    /// Exactamente uno → se usa; varios → se avisa y no se usa ninguno; cero → se avisa y se usa
    /// la ruta por omisión. La carpeta debe existir: no se devuelve una ruta que haya que crear.
    static func raizDatosBrida(detector: any DetectorVolumenes, configURL: URL,
                               raizVolumenes: String = "/Volumes",
                               anteriores: NombresAnteriores = .deEstaApp) -> URL? {
        guard let carpeta = anteriores.carpetaDatos else { return nil }
        let troncalDeclarado = BibliotecaNvme.troncalDeclaradoEsInvalido(en: configURL)
            || ConfiguracionAlmacenamiento.cargar(de: configURL).troncal != nil
        if let biblioteca = BibliotecaNvme.detectar(configURL: configURL, detector: detector) {
            let datos = biblioteca.deletingLastPathComponent()
                .appendingPathComponent(carpeta, isDirectory: true)
            if esCarpeta(datos) { return datos }
        }
        if troncalDeclarado { return nil }
        var encontrados: [URL] = []
        for volumen in detector.montados() {
            guard !volumen.esDeRed, esVolumenLocal(volumen.ruta),
                  volumen.ruta.hasPrefix(raizVolumenes + "/") else { continue }
            let datos = URL(fileURLWithPath: volumen.ruta)
                .appendingPathComponent(carpeta, isDirectory: true)
            if esCarpeta(datos) { encontrados.append(datos) }
        }
        if encontrados.count == 1 { return encontrados[0] }
        if encontrados.count > 1 {
            avisar(TextosZona02e.t("core.almacen-brida.volumenes-tienen-datos-brida-anterior-no", encontrados.count))
            return nil
        }
        return nil
    }

    private static func esCarpeta(_ url: URL) -> Bool {
        var esDirectorio = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &esDirectorio) && esDirectorio.boolValue
    }

    /// Aviso por el error estándar: la detección de volumen ocurre antes de que
    /// exista la interfaz, así que no hay centro de avisos al que llevarlo.
    private static func avisar(_ texto: String) {
        let linea = "aviso: \(texto)\n"
        FileHandle.standardError.write(Data(linea.utf8))
    }

    /// Valor de `--almacen=` en los argumentos dados, si existe y no está vacío.
    /// `BRIDA_ALMACEN_RUTA` es el respaldo para órdenes desatendidas cuando
    /// AppKit consume argumentos propios antes de que SwiftUI cree la app.
    public static func valor(
        en argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let prefijo = "--\(claveArgumento)="
        for argumento in argumentos where argumento.hasPrefix(prefijo) {
            let texto = String(argumento.dropFirst(prefijo.count))
            return texto.isEmpty ? nil : texto
        }
        guard let texto = entorno["BRIDA_ALMACEN_RUTA"], !texto.isEmpty else { return nil }
        return texto
    }

    /// `true` si el proceso ejecuta pruebas (XCTest o Swift Testing). Sin esta señal, una
    /// prueba que usa la raíz por omisión escribe en el almacén real del usuario: el
    /// bundle del proceso de pruebas no tiene identificador de ranura.
    public static func esProcesoDePruebas(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        incluirBundles: Bool = true
    ) -> Bool {
        if entorno["XCTestConfigurationFilePath"] != nil { return true }
        if argumentos.contains(where: { $0.hasSuffix(".xctest") || $0.contains("swiftpm-testing-helper") }) {
            return true
        }
        // Con argumentos o entorno explícitos, la decisión depende solo de ellos.
        guard incluirBundles else { return false }
        return Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
    }

    /// Raíz de datos de esta instancia: la ranura pedida o la de siempre.
    public static func base(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        enProcesoDePruebas: Bool = esProcesoDePruebas()
    ) -> URL {
        base(argumentos: argumentos, entorno: entorno, identificadorBundle: identificadorBundle,
             enProcesoDePruebas: enProcesoDePruebas, resolucion: nil)
    }

    /// La misma raíz con la resolución de producción inyectable. Internal: solo las pruebas la
    /// inyectan (con `@testable`); la producción usa la sobrecarga pública, sin `resolucion`.
    static func base(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        enProcesoDePruebas: Bool = esProcesoDePruebas(),
        resolucion: ResolucionProduccion?
    ) -> URL {
        if let texto = valor(en: argumentos, entorno: entorno),
           let url = rutaValida(texto, entorno: entorno) {
            return url
        }
        // Orden de prioridad: --almacen válido > render > pruebas > producción.
        // Render sin pantalla: nunca escribe en el almacén real. Usa un directorio
        // temporal propio del proceso, que el propio modo borra al salir.
        if argumentos.contains(where: { $0.hasPrefix("--render-sin-pantalla=") }) {
            return rutaTemporalDeRender(proceso: ProcessInfo.processInfo.processIdentifier,
                                        entorno: entorno)
        }
        // Bundles de prueba (`IdentidadBrida.pruebas` y ….N) sin --almacen
        // no tocan el almacén real: cada bundle usa su propio temporal.
        if esBundleDePruebas(identificadorBundle), let identificador = identificadorBundle {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("Brida-pruebas-\(identificador)", isDirectory: true)
        }
        // Arreglo: un proceso de pruebas sin --almacen tampoco toca Application Support. Cada
        // proceso usa su propio temporal; así ninguna prueba escribe en el almacén real.
        if enProcesoDePruebas {
            let temporal = FileManager.default.temporaryDirectory
                .appendingPathComponent("Brida-pruebas-proceso-\(ProcessInfo.processInfo.processIdentifier)",
                                        isDirectory: true)
            registrarBorradoAlSalir(temporal)
            return temporal
        }
        // La resolución inyectada (las pruebas de política de producción): misma política que la
        // rama real, contra la casa, el detector y la memoria que la prueba fija. Sin ella, producción.
        if let resolucion {
            return BaseSegunTroncal.resolver(
                porOmision: resolucion.soporte.appendingPathComponent(nombrePorOmision, isDirectory: true),
                carpetaPersonal: resolucion.carpetaPersonal,
                detector: resolucion.detector,
                dispositivoSistema: resolucion.dispositivoSistema,
                memoria: resolucion.memoria)
        }
        let gestor = FileManager.default
        let soporte = gestor.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? gestor.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        // Con un disco troncal elegido en Ajustes → Almacenamiento, los datos de Brida viven en ese disco.
        return BaseSegunTroncal.resolver(porOmision: soporte.appendingPathComponent(nombrePorOmision, isDirectory: true))
    }

    /// `true` si esta instancia corre en un contexto aislado: --almacen explícito, render
    /// sin pantalla, bundle o proceso de pruebas. Misma precedencia que `base(...)`: en
    /// esos casos `base` devuelve una ruta aislada y ningún componente debe leer el
    /// contenedor real del App Group (el buzón de la hoja de compartir, por ejemplo).
    public static func esAislada(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        enProcesoDePruebas: Bool = esProcesoDePruebas()
    ) -> Bool {
        if let texto = valor(en: argumentos, entorno: entorno),
           rutaValida(texto, entorno: entorno) != nil {
            return true
        }
        if argumentos.contains(where: { $0.hasPrefix("--render-sin-pantalla=") }) { return true }
        if esBundleDePruebas(identificadorBundle) { return true }
        // La señal de proceso de pruebas también se deduce de los argumentos y del
        // entorno dados, no solo del parámetro (esProcesoDePruebas).
        return enProcesoDePruebas
            || esProcesoDePruebas(argumentos: argumentos, entorno: entorno, incluirBundles: false)
    }

    /// Hogar privado para las configuraciones de harnesses en una app de ranura.
    /// El bundle de pruebas escribe bajo su almacén, nunca en `~/.config`; en
    /// producción devuelve `nil` para conservar el hogar real del usuario.
    public static func hogarConfiguracionHarness(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier
    ) -> URL? {
        // Un proceso de pruebas (XCTest o swift-testing, con bundle nulo) también usa su hogar temporal.
        let explicitos = argumentos != CommandLine.arguments
            || entorno != ProcessInfo.processInfo.environment
        guard esBundleDePruebas(identificadorBundle)
            || esProcesoDePruebas(argumentos: argumentos, entorno: entorno, incluirBundles: !explicitos)
        else { return nil }
        return base(argumentos: argumentos, entorno: entorno, identificadorBundle: identificadorBundle)
            .appendingPathComponent("harness-home", isDirectory: true)
            .standardizedFileURL
    }

    /// Temporal de un proceso de pruebas que se borra al salir. Un solo `atexit` por proceso.
    /// Con cerrojo: las pruebas piden la raíz desde varios hilos a la vez.
    private static let temporalParaBorrarAlSalir = Mutex<String?>(nil)
    private static let borradoAlSalirRegistrado: Bool = {
        atexit {
            if let ruta = AlmacenBrida.temporalParaBorrarAlSalir.withLock({ $0 }) {
                try? FileManager.default.removeItem(atPath: ruta)
            }
        }
        return true
    }()

    /// Registra el temporal de este proceso de pruebas para borrarlo al terminar.
    static func registrarBorradoAlSalir(_ temporal: URL) {
        temporalParaBorrarAlSalir.withLock { $0 = temporal.path }
        _ = borradoAlSalirRegistrado
    }

    /// `true` si el identificador es el de un bundle de pruebas (…pruebas o …pruebas.N).
    public static func esBundleDePruebas(_ identificador: String?) -> Bool {
        guard let identificador else { return false }
        let base = IdentidadBrida.pruebas
        return identificador == base || identificador.hasPrefix(base + ".")
    }

    /// Directorio temporal propio de un render sin pantalla. Cada proceso tiene el suyo.
    public static func rutaTemporalDeRender(
        proceso: Int32,
        entorno: [String: String] = [:]
    ) -> URL {
        // `FileManager.default.temporaryDirectory` ignora TMPDIR en macOS y cae
        // siempre en /var/folders. El render obedece TMPDIR cuando es absoluto y
        // seguro; así una captura puede dejar sus temporales dentro de la biblioteca.
        let configurada = entorno["TMPDIR"].flatMap { texto -> URL? in
            let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
            guard limpio.hasPrefix("/"), !limpio.split(separator: "/").contains("..") else { return nil }
            return URL(fileURLWithPath: limpio, isDirectory: true)
        }
        return (configurada ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Brida-render-\(proceso)", isDirectory: true)
    }

    /// Aparta un archivo que no se entiende como `<nombre>.danado-<fecha>.<extensión>`, junto a él y sin pisar otra
    /// copia. Quien lo abrió puede empezar de nuevo sin perder lo que había. Un enlace se mueve sin tocar su destino.
    public static func apartarDanado(_ archivo: URL, fecha: Date = .now) -> URL? {
        let gestor = FileManager.default
        func esEnlace(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
        }
        guard gestor.fileExists(atPath: archivo.path) || esEnlace(archivo) else { return nil }
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = .gmt
        formato.dateFormat = "yyyyMMdd-HHmmss"
        let marca = formato.string(from: fecha)
        let base = archivo.deletingPathExtension().lastPathComponent + ".danado-" + marca
        for intento in 0..<1000 {
            let destino = archivo.deletingLastPathComponent()
                .appendingPathComponent(intento == 0 ? base : "\(base)-\(intento)", isDirectory: false)
                .appendingPathExtension(archivo.pathExtension)
            guard !gestor.fileExists(atPath: destino.path), !esEnlace(destino) else { continue }
            do {
                try gestor.moveItem(at: archivo, to: destino)
            } catch { return nil }
            if !esEnlace(destino) { PermisosBrida.restringir(destino, a: 0o600, motivo: "copia de un archivo dañado") }
            return destino
        }
        return nil
    }

    /// Si es una copia que dejó `apartarDanado`: quien recorre una carpeta no la vuelve a leer.
    public static func esCopiaApartada(_ archivo: URL) -> Bool { archivo.lastPathComponent.contains(".danado-") }

    /// Las copias que `apartarDanado` ha dejado de ese archivo.
    public static func copiasApartadas(de archivo: URL) throws -> [URL] {
        let carpeta = archivo.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: carpeta.path) else { return [] }
        let inicio = archivo.deletingPathExtension().lastPathComponent + ".danado-"
        return try FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(inicio) }
    }
}
