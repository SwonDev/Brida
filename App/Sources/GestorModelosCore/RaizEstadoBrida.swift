//
//  RaizEstadoBrida.swift — carpeta del estado del backend, vista desde la app
//
//  El backend (`gestor_modelos.rutas`) decide dónde vive el estado compartido (`vigilante.json`,
//  `disco.json`, `refresco-panel`…). Los lectores nativos deben mirar la MISMA carpeta; antes cada uno
//  llevaba `~/.local/state/modelos-motores` escrito a mano y, al moverse el estado, leían otra cosa.
//
//  Orden, igual que `rutas.raices_efectivas` / `rutas.estado_por_defecto`:
//    1. `GESTOR_PRUEBA`: `<prueba>/estado`.
//    2. «estado» en `raices.json` (`BRIDA_CONFIG_DIR` o `~/.config/brida`).
//    3. Registro de migración al volumen en estado «migrada»: el volumen.
//    4. Un estado en el HOME con contenido público: el HOME. Si el volumen también tiene contenido público y
//       nada está declarado, el estado está PARTIDO: error explícito (`errorEstadoPartido`) y raíz inexistente
//       (los lectores fallan cerrados). Un HOME ajeno aislado no compite con el volumen real.
//    5. HOME ajeno (no es el de la cuenta) con el volumen solo autodetectado: `modelos-motores-aislado`.
//    6. El volumen de datos (`<nvme>/estado/modelos-motores`).
//  Un `raices.json` ilegible o con claves desconocidas hace que el backend use el HOME antiguo: aquí igual.
//
//  Solo mira nombres y metadatos de archivos (nunca abre el contenido de uno para clasificarlo) y no sigue
//  enlaces simbólicos al decidir si el HOME «tiene contenido». «Tiene contenido» = un archivo regular con bytes
//  en la RAÍZ de esa carpeta, de nombre público y no oculto; las subcarpetas (también las ocultas) nunca bastan.
//
//  La raíz es ESTABLE por proceso: `delProceso` / `fijada(...)` resuelven una sola vez y devuelven siempre lo
//  mismo (como `rutas.ESTADO` en Python, que se fija al importar). `resolver(...)` es la función pura que los
//  tests de la regla llaman; ningún lector de la app la vuelve a llamar en cada lectura, o una app abierta leería
//  otro árbol que el backend en cuanto apareciera un archivo en el HOME. La única excepción es un cambio de disco
//  confirmado con la app abierta: el estado se muda con la biblioteca y `delProceso` lo sigue (`RutaDeBrida`).
//

import Foundation

public enum RaizEstadoBrida {
    /// Placeholder de un volumen no montado; nadie lo crea, así que leer de él falla cerrado.
    static let volumenNoMontado = "__nvme_no_montado__"

    private static let clavesRaices: Set<String> = ["nvme", "hf_hub", "runtimes", "generaciones", "estado"]

    /// Resultado de resolver la raíz: la carpeta y, si el estado está partido, el mensaje accionable.
    public struct Resolucion: Sendable, Equatable {
        public let url: URL
        /// No es nil si hay estado público en el HOME y en el volumen y nada lo declara. Entonces `url` es un
        /// placeholder que no existe (los lectores fallan cerrados) y este texto dice cómo resolverlo.
        public let errorEstadoPartido: String?
    }

    private static let proceso: (raiz: RutaDeBrida, error: String?) = {
        let resolucion = fijadaResolucion()
        return (RutaDeBrida(resolucion.url), resolucion.errorEstadoPartido)
    }()

    /// Raíz del estado de este proceso, con el HOME y el entorno reales. Solo cambia si se muda con la biblioteca.
    public static var delProceso: URL { proceso.raiz.wrappedValue }

    /// Error del estado partido de este proceso (nil si no hay conflicto). La app debe mostrarlo, no ocultarlo.
    public static var errorDelProceso: String? { proceso.error }

    /// Estado partido: carpeta declarada por el usuario como «estado» de raíz sin decidir (nunca existe).
    static let estadoNoDeclarado = "estado-partido"

    private final class Fijadas: @unchecked Sendable {
        private let cerrojo = NSLock()
        private var valores: [String: Resolucion] = [:]

        func obtener(_ clave: String, _ calcular: () -> Resolucion) -> Resolucion {
            cerrojo.lock()
            defer { cerrojo.unlock() }
            if let previo = valores[clave] { return previo }
            let nuevo = calcular()
            valores[clave] = nuevo
            return nuevo
        }
    }

    private static let fijadas = Fijadas()

    /// Como `resolver`, pero solo la PRIMERA resolución de cada combinación de entradas cuenta: las siguientes
    /// devuelven esa misma URL aunque el HOME haya ganado o perdido archivos entre medias.
    public static func fijada(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        gestor: FileManager = .default,
        carpetaCuenta: String = CuentaSistema.actual.carpetaPersonal,
        raizVolumenes: String = "/Volumes",
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> URL {
        fijadaResolucion(home: home, entorno: entorno, gestor: gestor, carpetaCuenta: carpetaCuenta,
                         raizVolumenes: raizVolumenes, detector: detector).url
    }

    /// Como `fijada`, con también el error de estado partido de esa misma resolución fijada.
    public static func fijadaResolucion(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        gestor: FileManager = .default,
        carpetaCuenta: String = CuentaSistema.actual.carpetaPersonal,
        raizVolumenes: String = "/Volumes",
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> Resolucion {
        let clave = [home.standardizedFileURL.path, entorno["GESTOR_PRUEBA"] ?? "",
                     entorno["BRIDA_CONFIG_DIR"] ?? "", carpetaCuenta, raizVolumenes].joined(separator: "\u{1F}")
        return fijadas.obtener(clave) {
            resolucion(home: home, entorno: entorno, gestor: gestor, carpetaCuenta: carpetaCuenta,
                       raizVolumenes: raizVolumenes, detector: detector)
        }
    }

    /// La raíz que da la regla (función pura: no cachea). Los lectores de la app usan `delProceso`.
    public static func resolver(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        gestor: FileManager = .default,
        carpetaCuenta: String = CuentaSistema.actual.carpetaPersonal,
        raizVolumenes: String = "/Volumes",
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> URL {
        resolucion(home: home, entorno: entorno, gestor: gestor, carpetaCuenta: carpetaCuenta,
                   raizVolumenes: raizVolumenes, detector: detector).url
    }

    /// La regla completa: raíz y, si el estado está partido, el error.
    public static func resolucion(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        gestor: FileManager = .default,
        carpetaCuenta: String = CuentaSistema.actual.carpetaPersonal,
        raizVolumenes: String = "/Volumes",
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> Resolucion {
        if let prueba = entorno["GESTOR_PRUEBA"], prueba.hasPrefix("/") {
            return sinError(URL(fileURLWithPath: prueba, isDirectory: true)
                .appendingPathComponent("estado", isDirectory: true))
        }
        let antiguo = home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        let dirConfig: URL
        if let ruta = entorno["BRIDA_CONFIG_DIR"], !ruta.isEmpty {
            dirConfig = URL(fileURLWithPath: ruta, isDirectory: true)
        } else {
            dirConfig = home.appendingPathComponent(".config/brida", isDirectory: true)
        }
        var configuracion: [String: Any] = [:]
        let archivo = dirConfig.appendingPathComponent("raices.json")
        if gestor.fileExists(atPath: archivo.path) {
            guard let datos = try? Data(contentsOf: archivo),
                  let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
                  Set(objeto.keys).isSubset(of: clavesRaices) else { return sinError(antiguo) }
            configuracion = objeto
        }
        if let declarado = configuracion["estado"] {
            guard let texto = declarado as? String, let raiz = rutaAbsoluta(texto, home: home) else {
                return sinError(antiguo)
            }
            return sinError(raiz)
        }
        let nvmeConfigurado = configuracion["nvme"] != nil
        let nvme: String
        if let valor = configuracion["nvme"] {
            guard let texto = valor as? String, let raiz = rutaAbsoluta(texto, home: home) else {
                return sinError(antiguo)
            }
            nvme = raiz.path
        } else {
            nvme = detectarNVMe(raizVolumenes: raizVolumenes, detector: detector)
        }
        let volumen = URL(fileURLWithPath: nvme, isDirectory: true)
            .appendingPathComponent("estado/modelos-motores", isDirectory: true)
        if migracionHecha(home: home) { return sinError(volumen) }
        let homeAjeno = home.resolvingSymlinksInPath().standardizedFileURL.path
            != URL(fileURLWithPath: carpetaCuenta).resolvingSymlinksInPath().standardizedFileURL.path
        // Un HOME ajeno y desechable con el volumen solo autodetectado no compite con el volumen real.
        let aislado = homeAjeno && !nvmeConfigurado
        if tieneContenido(antiguo, gestor: gestor) {
            // Con contenido público también en el volumen no hay raíz completa: se falla, no se elige el HOME a ciegas.
            if !aislado && tieneContenido(volumen, gestor: gestor) {
                let placeholder = URL(fileURLWithPath: (raizVolumenes as NSString)
                    .appendingPathComponent("\(volumenNoMontado)/\(estadoNoDeclarado)"), isDirectory: true)
                return Resolucion(url: placeholder,
                                  errorEstadoPartido: mensajeEstadoPartido(home: antiguo, volumen: volumen, config: archivo))
            }
            return sinError(antiguo)
        }
        if aislado {
            return sinError(home.appendingPathComponent(".local/state/modelos-motores-aislado", isDirectory: true))
        }
        return sinError(volumen)
    }

    private static func sinError(_ url: URL) -> Resolucion {
        Resolucion(url: url, errorEstadoPartido: nil)
    }

    /// Mismo texto que `rutas._mensaje_estado_partido` (Python): qué hay en cada lado y cómo elegir o unir.
    static func mensajeEstadoPartido(home: URL, volumen: URL, config: URL) -> String {
        TextosZona02e.t("core.raiz-estado-brida.estado-brida-esta-partido-hay-estado", home.path, volumen.path, config.path)
    }

    // MARK: - Clasificación por nombre (espejo de `rutas.nombre_opaco` / `rutas.es_sensible`)

    private static let sufijosSecretos = [".key", ".pem", ".p12", ".token"]
    private static let patronesSecretos: Set<String> = [
        "token", "credencial", "credenciales", "credential", "credentials", "secret", "secrets", "secreto",
        "secretos", "password", "passwd", "contrasena", "apikey", "clave",
    ]
    private static let registrosFirmaCompartidos: Set<String> = [
        "firma-brida.json", "firma-brida-auditoria.jsonl", "firma-nonces.json", "firma-operador.json",
    ]

    static func esSensible(_ nombre: String) -> Bool {
        var base = nombre.lowercased()
        if base.hasSuffix(".lock") { base = String(base.dropLast(5)) }
        if registrosFirmaCompartidos.contains(base) { return false }
        let partes = Set(base.replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "_", with: "-").split(separator: "-", omittingEmptySubsequences: false)
            .map(String.init))
        return base.hasPrefix("firma-")
            || base == "cursor.key"
            || sufijosSecretos.contains { base.hasSuffix($0) }
            || !partes.isDisjoint(with: patronesSecretos)
            || ["api", "key"].allSatisfy { partes.contains($0) }
    }

    /// Nombre que nunca cuenta como estado público: secretos, todo lo que empieza por «firma», cuentas,
    /// cerrojos y ocultos del sistema.
    static func nombreOpaco(_ nombre: String) -> Bool {
        let base = nombre.lowercased()
        return esSensible(base) || base.hasPrefix("firma") || base.hasSuffix(".lock")
            || base == "cuentas.json" || base == ".ds_store"
    }

    /// Hay estado público en la RAÍZ de la carpeta: un archivo regular (no un enlace) con bytes, de nombre no
    /// oculto y no opaco. Ni las subcarpetas ni las ocultas cuentan. Sin abrir archivos ni seguir enlaces.
    static func tieneContenido(_ carpeta: URL, gestor: FileManager) -> Bool {
        var informacion = stat()
        guard lstat(carpeta.path, &informacion) == 0, (informacion.st_mode & S_IFMT) == S_IFDIR,
              let nombres = try? gestor.contentsOfDirectory(atPath: carpeta.path) else { return false }
        for nombre in nombres where !nombre.hasPrefix(".") && !nombreOpaco(nombre) {
            var hijo = stat()
            guard lstat(carpeta.appendingPathComponent(nombre).path, &hijo) == 0 else { continue }
            if (hijo.st_mode & S_IFMT) == S_IFREG && hijo.st_size > 0 { return true }
        }
        return false
    }

    /// `~/.local/state/brida-migracion.json` con `estado == "migrada"`.
    static func migracionHecha(home: URL) -> Bool {
        let registro = home.appendingPathComponent(".local/state/brida-migracion.json")
        guard let datos = try? Data(contentsOf: registro),
              let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else { return false }
        return (objeto["estado"] as? String) == "migrada"
    }

    // MARK: - Raíces

    /// Ruta absoluta (con `~` expandido) y sin «..»; `nil` si no es válida.
    private static func rutaAbsoluta(_ texto: String, home: URL) -> URL? {
        let recortada = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandida: String
        if recortada == "~" {
            expandida = home.path
        } else if recortada.hasPrefix("~/") {
            expandida = home.appendingPathComponent(String(recortada.dropFirst(2))).path
        } else {
            expandida = recortada
        }
        guard expandida.hasPrefix("/"), !expandida.split(separator: "/").contains("..") else { return nil }
        return URL(fileURLWithPath: expandida, isDirectory: true).standardizedFileURL
    }

    /// La regla única de la biblioteca `AI`, como `rutas._detectar_nvme`.
    /// Sin resolución clara devuelve el placeholder no montado; nunca se elige por nombre.
    static func detectarNVMe(raizVolumenes: String,
                            detector: any DetectorVolumenes = DetectorVolumenesSistema()) -> String {
        if let biblioteca = BibliotecaNvme.detectar(
            configURL: RaizEstadoBrida.configuracionRaices, raizVolumenes: raizVolumenes,
            detector: detector) {
            return biblioteca.path
        }
        return (raizVolumenes as NSString).appendingPathComponent("\(volumenNoMontado)/AI")
    }

    /// Configuración de almacenamiento que consulta la regla única.
    static var configuracionRaices: URL {
        AlmacenamientoConfig.destinos.almacenamiento
    }
}
