//
//  EntornoProceso.swift — entorno mínimo explícito del hijo
//
//  El contrato pide el entorno compatible del backend (HOME y /usr/sbin para
//  `lsof`), no heredarlo entero. Se construye una allowlist de claves con
//  valores validados: nunca se copia ProcessInfo.environment completo, para no
//  filtrar secretos de la sesión al proceso.
//

import Foundation

public enum EntornoProceso {
    public static let claveIdiomaOrden = "BRIDA_IDIOMA_ORDEN"

    /// Únicas variables que llegan al hijo; el resto se descarta.
    public static let clavesPermitidas = [
        "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "PATH", "PYTHONDONTWRITEBYTECODE",
        claveIdiomaOrden,
    ]

    private static let idiomasPermitidos: Set<String> = ["es", "en", "zh-Hans"]

    /// PATH exacto fijado: incluye /usr/sbin (lsof), sin rutas extra.
    public static let rutaFija = "/usr/bin:/bin:/usr/sbin:/sbin"

    public static func construir(
        desde base: [String: String] = ProcessInfo.processInfo.environment,
        cuenta: CuentaSistema = .actual,
        reenviaPrueba: Bool = false,
        puertaBrida: URL? = nil,
        binario: URL? = nil,
        bloqueaRedLocal: Bool = EntornoProceso.bloqueaRedLocal(
            identificadorBundle: Bundle.main.bundleIdentifier, argumentos: CommandLine.arguments),
        idiomaOrden: String? = nil
    ) -> [String: String] {
        var resultado: [String: String] = [:]
        for clave in clavesPermitidas {
            // El idioma se toma de la selección activa de la App, nunca de una variable heredada.
            if clave == claveIdiomaOrden { continue }
            guard let valor = base[clave], valor.utf8.count <= 4_096, esValorSeguro(valor) else { continue }
            resultado[clave] = valor
        }
        if let idiomaOrden, idiomasPermitidos.contains(idiomaOrden) {
            resultado[claveIdiomaOrden] = idiomaOrden
        }
        if reenviaPrueba {
            resultado.merge(aislamientoPrueba(desde: base)) { actual, _ in actual }
        }
        // Una copia de prueba sin `--prueba-red-local` avisa al backend de que no sondee hosts de red local.
        // El backend lo respeta. Nunca viaja en la app de producción, y una variable de entorno heredada no lo
        // activa: lo decide la identidad del bundle y sus argumentos.
        if reenviaPrueba, bloqueaRedLocal {
            resultado["BRIDA_PRUEBAS_SIN_RED_LOCAL"] = "1"
        }
        // Esta clave nunca se hereda de `base`: solo la fija el resolvedor del bundle.
        if let puertaBrida, puertaBrida.isFileURL, esRutaEjecutable(puertaBrida.standardizedFileURL.path) {
            resultado["BRIDA_PUERTA"] = puertaBrida.standardizedFileURL.path
        }
        // Cada orden del backend importa el paquete que viaja con ella, no el de otra instalación en
        // `~/.local/lib`. Tampoco se hereda: sale de la ruta del binario, salvo la de una prueba ya validada.
        if resultado["GESTOR_LIB"] == nil, let binario, let biblioteca = bibliotecaPropia(de: binario) {
            resultado["GESTOR_LIB"] = biblioteca
        }
        resultado["PATH"] = Self.rutaFija
        resultado["LANG"] = "en_US.UTF-8"
        resultado["LC_ALL"] = "en_US.UTF-8"
        // Impide escribir __pycache__/*.pyc dentro del bundle firmado
        // Contents/Resources/backend, preservando intacta la firma de código tras la ejecución.
        resultado["PYTHONDONTWRITEBYTECODE"] = "1"
        // Sin HOME/USER heredados se usan los de la cuenta real, nunca un valor fijo.
        if resultado["HOME"] == nil { resultado["HOME"] = cuenta.carpetaPersonal }
        if resultado["USER"] == nil { resultado["USER"] = cuenta.usuario }
        if resultado["TMPDIR"] == nil { resultado["TMPDIR"] = Self.temporalPorDefecto() }
        return resultado
    }

    /// `true` si este proceso es una copia de prueba que bloquea las sondas de red local: bundle de la familia
    /// `…pruebas` y sin el argumento explícito `--prueba-red-local`. Es la misma regla que usa `AccesoMontajes`.
    public static func bloqueaRedLocal(identificadorBundle: String?, argumentos: [String]) -> Bool {
        guard AlmacenBrida.esBundleDePruebas(identificadorBundle) else { return false }
        return !argumentos.contains("--prueba-red-local")
    }

    /// El aislamiento de pruebas solo se reenvía al backend en un bundle de pruebas o en
    /// `--render-sin-pantalla`. Una variable de entorno nunca redirige la app normal del usuario.
    public static func reenviaPrueba(identificadorBundle: String?, argumentos: [String]) -> Bool {
        let renderSinPantalla = argumentos.contains { $0.hasPrefix("--render-sin-pantalla=") }
        let backendBorrador = argumentos.contains("--backend-borrador")
        return renderSinPantalla || backendBorrador || AlmacenBrida.esBundleDePruebas(identificadorBundle)
    }

    /// `GESTOR_PRUEBA` y `BRIDA_TMP` validados: la carpeta resuelta debe quedar dentro de
    /// `BRIDA_TMP/pruebas-gestor/` (sin `..` ni enlaces que escapen). Si no, no se reenvía nada.
    /// Con el aislamiento aceptado viaja también la configuración del motor simulado, que de otro
    /// modo no llegaría al CLI y el E2E no podría reproducirse sin un envoltorio.
    public static func aislamientoPrueba(desde base: [String: String]) -> [String: String] {
        var resultado: [String: String] = [:]
        if let tmp = base["BRIDA_TMP"], let prueba = base["GESTOR_PRUEBA"], !tmp.isEmpty, !prueba.isEmpty,
           dentroDelArbol(prueba, arbol: arbolPruebas(tmp)) {
            resultado["GESTOR_PRUEBA"] = prueba
            resultado["BRIDA_TMP"] = tmp
            // La presión de memoria de una prueba aislada se fija en 1 (o 2/4 si la prueba lo pide):
            // sin reenviarla, el backend hijo mediría la del Mac y los casos dependerían de su carga.
            if let presion = base["BRIDA_PRESION_PRUEBA"], ["1", "2", "4"].contains(presion) {
                resultado["BRIDA_PRESION_PRUEBA"] = presion
            }
            resultado.merge(configuracionSimulador(desde: base)) { actual, _ in actual }
        }
        // La primera ejecución simulada escribe su configuración en el aislamiento de la prueba. Fuera
        // de ese arbol no se reenvía la ruta: llega una imposible y el backend falla antes de escribir,
        // en lugar de caer en la configuración real de la persona.
        if let config = base["BRIDA_CONFIG_DIR"], !config.isEmpty {
            let dentro = resultado["BRIDA_TMP"].map { dentroDelArbol(config, arbol: arbolPruebas($0)) } ?? false
            resultado["BRIDA_CONFIG_DIR"] = dentro ? config : configFueraDePrueba
        }
        return resultado
    }

    /// Ruta que nunca puede ser una carpeta de configuración (`/dev/null` es un dispositivo):
    /// el backend no escribe nada en ella y el error llega como fallo, no como escritura silenciosa.
    static let configFueraDePrueba = "/dev/null/brida-config-fuera-de-prueba"

    private static func arbolPruebas(_ tmp: String) -> String {
        URL(fileURLWithPath: tmp).appendingPathComponent("pruebas-gestor")
            .resolvingSymlinksInPath().standardizedFileURL.path + "/"
    }

    private static func dentroDelArbol(_ ruta: String, arbol: String) -> Bool {
        let carpeta = URL(fileURLWithPath: ruta).resolvingSymlinksInPath().standardizedFileURL.path
        return carpeta.hasPrefix(arbol) && carpeta.count > arbol.count
    }

    /// Motor simulado: puerto de prueba, peticiones en vuelo, binario y paquete bajo prueba. Cada
    /// valor se valida antes de viajar; fuera del rango de pruebas no se reenvía nada.
    static func configuracionSimulador(desde base: [String: String]) -> [String: String] {
        var resultado: [String: String] = [:]
        // El E2E usa su propio bloque de diez puertos para no chocar con las suites que
        // reservan 8890-8899. Sin base, se conserva el bloque histórico.
        var bloque = 8890
        if let crudo = base["GESTOR_PUERTOS_PRUEBA_BASE"], let valor = Int(crudo), (1024...65_526).contains(valor) {
            bloque = valor
            resultado["GESTOR_PUERTOS_PRUEBA_BASE"] = String(valor)
        }
        if let puerto = base["GESTOR_SIMULADO_PUERTO"], let valor = Int(puerto),
           (bloque...(bloque + 9)).contains(valor) {
            resultado["GESTOR_SIMULADO_PUERTO"] = String(valor)
        }
        if let enVuelo = base["GESTOR_SIMULADO_EN_VUELO"], let valor = Int(enVuelo), (0...10_000).contains(valor) {
            resultado["GESTOR_SIMULADO_EN_VUELO"] = String(valor)
        }
        // Dos versiones instaladas del motor de prueba, para ejercitar la conmutación real.
        if let versiones = base["GESTOR_SIMULADO_VERSIONES"] {
            let lista = versiones.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let validas = lista.filter {
                !$0.isEmpty && $0.count <= 64 && $0.allSatisfy { $0.isLetter || $0.isNumber || "._+-".contains($0) }
            }
            if !validas.isEmpty, validas.count <= 8 {
                resultado["GESTOR_SIMULADO_VERSIONES"] = validas.joined(separator: ",")
            }
        }
        if let bin = base["GESTOR_SERVIDOR_SIMULADO_BIN"], esRutaEjecutable(bin) {
            resultado["GESTOR_SERVIDOR_SIMULADO_BIN"] = bin
        }
        if let lib = base["GESTOR_LIB"], esPaqueteDelGestor(lib) {
            resultado["GESTOR_LIB"] = lib
        }
        return resultado
    }

    private static func esRutaAbsolutaSegura(_ ruta: String) -> Bool {
        ruta.hasPrefix("/") && !ruta.split(separator: "/").contains("..")
            && !ruta.unicodeScalars.contains { $0.value < 0x20 && $0.value != 0x09 }
    }

    private static func esRutaEjecutable(_ ruta: String) -> Bool {
        guard esRutaAbsolutaSegura(ruta) else { return false }
        var esCarpeta: ObjCBool = false
        return FileManager.default.fileExists(atPath: ruta, isDirectory: &esCarpeta)
            && !esCarpeta.boolValue && FileManager.default.isExecutableFile(atPath: ruta)
    }

    /// Carpeta `backend` de un binario `…/backend/bin/<orden>` que trae su paquete `gestor_modelos`.
    /// `nil` para una orden suelta, sin su paquete al lado.
    public static func bibliotecaPropia(de binario: URL) -> String? {
        let carpetaBin = binario.standardizedFileURL.deletingLastPathComponent()
        let backend = carpetaBin.deletingLastPathComponent()
        guard carpetaBin.lastPathComponent == "bin", backend.lastPathComponent == "backend",
              esPaqueteDelGestor(backend.path) else { return nil }
        return backend.path
    }

    /// `GESTOR_LIB` es la carpeta que contiene el paquete `gestor_modelos` (instalación o superposición).
    private static func esPaqueteDelGestor(_ ruta: String) -> Bool {
        guard esRutaAbsolutaSegura(ruta) else { return false }
        var esCarpeta: ObjCBool = false
        let modulo = URL(fileURLWithPath: ruta).appendingPathComponent("gestor_modelos").path
        return FileManager.default.fileExists(atPath: ruta, isDirectory: &esCarpeta) && esCarpeta.boolValue
            && FileManager.default.fileExists(atPath: modulo, isDirectory: &esCarpeta) && esCarpeta.boolValue
    }

    /// La temporal del hijo vive en la biblioteca cuando el volumen está
    /// montado; `/private/tmp` queda solo como fallback documentado para cuando
    /// no está disponible (arranque sin el disco o ejecución en CI).
    public static func temporalPorDefecto(
        volumen: String? = AlmacenamientoConfig.raizTroncal?.path,
        existe: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String {
        guard let volumen else { return "/dev/null" }
        let candidata = volumen + "/AI/.tmp"
        if existe(volumen), existe(candidata) { return candidata }
        return "/dev/null"
    }

    private static func esValorSeguro(_ valor: String) -> Bool {
        !valor.isEmpty && !valor.unicodeScalars.contains { $0.value < 0x20 && $0.value != 0x09 }
    }
}

/// Cuenta del proceso según la base de usuarios del sistema (`getpwuid`).
public struct CuentaSistema: Sendable, Equatable {
    public let carpetaPersonal: String
    public let usuario: String
    /// Su shell de inicio.
    public let shell: String

    public init(carpetaPersonal: String, usuario: String, shell: String = "/bin/zsh") {
        self.carpetaPersonal = carpetaPersonal
        self.usuario = usuario
        self.shell = shell
    }

    /// Se resuelve una sola vez: `getpwuid` usa un búfer estático no reentrante
    /// y varios runners preparan procesos a la vez.
    public static let actual: CuentaSistema = {
        if let registro = getpwuid(getuid()), let dir = registro.pointee.pw_dir,
           let nombre = registro.pointee.pw_name {
            let shell = registro.pointee.pw_shell.map { String(cString: $0) } ?? ""
            return CuentaSistema(carpetaPersonal: String(cString: dir), usuario: String(cString: nombre),
                                 shell: shell.hasPrefix("/") ? shell : "/bin/zsh")
        }
        return CuentaSistema(carpetaPersonal: NSHomeDirectory(), usuario: NSUserName())
    }()
}
