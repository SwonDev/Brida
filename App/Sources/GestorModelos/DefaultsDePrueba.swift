//
//  DefaultsDePrueba.swift — preferencias aisladas para pruebas
//
//  Una prueba no escribe nada en el disco del Mac. Las suites usan
//  `DefaultsDePrueba.nuevo()`, una implementación en memoria de `UserDefaults`:
//  no crea dominios persistentes ni plists en ~/Library/Preferences y no deja
//  nada que limpiar al terminar.
//
//  Las apps de ranura conservan su dominio fijo (`DefaultsDePrueba.fijo`): el
//  nombre depende del almacén de la ranura, nunca de la ejecución, así que no
//  acumulan dominios nuevos.
//
//  Contrato (comprobado contra un `UserDefaults` real en
//  `PreferenciasEnMemoriaTests`): lectura y escritura con la misma conversión de
//  tipos, dominio de registro (`register(defaults:)`) propio de cada instancia,
//  notificación KVO por clave y `UserDefaults.didChangeNotification`. Diferencias
//  conocidas y deliberadas: no hay dominio global, argumentos de línea de órdenes
//  ni dominios volátiles, y nada llega nunca a CFPreferences.
//

import Foundation
import GestorModelosCore

/// Preferencias que solo viven en memoria. Cada instancia es independiente y
/// puede compartirse entre varios almacenes, como un dominio real.
///
/// `UserDefaults(suiteName: nil)` apunta al dominio estándar del proceso: todo
/// método de escritura que esta subclase no sobrescriba iría a disco. Por eso se
/// sobrescriben los accesores tipados, los dominios y el registro; la prueba
/// `ningunaEscrituraLlegaAlDominioEstandar` lo comprueba método a método.
nonisolated final class PreferenciasEnMemoria: UserDefaults, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valores: [String: Any]
    private var registrados: [String: Any] = [:]

    init(valores: [String: Any] = [:]) {
        self.valores = valores
        super.init(suiteName: nil)!
    }

    // MARK: Núcleo

    private func conCerrojo<T>(_ cuerpo: () -> T) -> T {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return cuerpo()
    }

    /// Valor efectivo: el guardado manda sobre el registrado.
    private func leer(_ clave: String) -> Any? {
        conCerrojo { valores[clave] ?? registrados[clave] }
    }

    /// Escribe (o borra con `nil`) y avisa como un dominio real: KVO de la clave
    /// y `didChangeNotification`. Los avisos van fuera del cerrojo: un
    /// observador puede leer de vuelta sin bloquearse.
    private func escribir(_ valor: Any?, _ clave: String) {
        willChangeValue(forKey: clave)
        conCerrojo {
            if let valor { valores[clave] = valor } else { valores.removeValue(forKey: clave) }
        }
        didChangeValue(forKey: clave)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    // MARK: Lectura

    override func object(forKey defaultName: String) -> Any? {
        leer(defaultName)
    }

    override func value(forKey key: String) -> Any? {
        leer(key)
    }

    override func string(forKey defaultName: String) -> String? {
        switch leer(defaultName) {
        case let texto as String: texto
        case let numero as NSNumber: numero.stringValue
        default: nil
        }
    }

    override func bool(forKey defaultName: String) -> Bool {
        switch leer(defaultName) {
        case let numero as NSNumber: numero.boolValue
        case let texto as String: ["1", "yes", "true"].contains(texto.lowercased())
        default: false
        }
    }

    override func integer(forKey defaultName: String) -> Int {
        switch leer(defaultName) {
        case let numero as NSNumber: numero.intValue
        case let texto as String: Self.enteroDeTexto(texto)
        default: 0
        }
    }

    override func float(forKey defaultName: String) -> Float {
        Float(double(forKey: defaultName))
    }

    override func double(forKey defaultName: String) -> Double {
        switch leer(defaultName) {
        case let numero as NSNumber: numero.doubleValue
        case let texto as String: Self.decimalDeTexto(texto)
        default: 0
        }
    }

    /// El real solo acepta como entero la cadena completa (tras espacios
    /// iniciales y un signo) y recorta a 32 bits; `"3.9"` o `"7 "` dan 0.
    private static func enteroDeTexto(_ texto: String) -> Int {
        let recortado = texto.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
        let digitos = recortado.hasPrefix("+") || recortado.hasPrefix("-") ? recortado.dropFirst() : recortado[...]
        guard !digitos.isEmpty, digitos.allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        guard let valor = Int64(recortado.hasPrefix("+") ? String(recortado.dropFirst()) : String(recortado)) else {
            return Int(recortado.hasPrefix("-") ? Int32.min : Int32.max)
        }
        return Int(min(max(valor, Int64(Int32.min)), Int64(Int32.max)))
    }

    /// Prefijo decimal de la cadena (`"7abc"` da 7, `"1e2"` da 100); sin
    /// hexadecimales, `inf` ni `NaN`: el real da 0 en esos casos.
    private static func decimalDeTexto(_ texto: String) -> Double {
        guard let rango = texto.range(
            of: #"^[ \t\n]*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?"#, options: .regularExpression)
        else { return 0 }
        return Double(texto[rango].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    override func data(forKey defaultName: String) -> Data? {
        leer(defaultName) as? Data
    }

    override func stringArray(forKey defaultName: String) -> [String]? {
        guard let lista = leer(defaultName) as? [Any] else { return nil }
        let textos = lista.compactMap { $0 as? String }
        return textos.count == lista.count ? textos : nil
    }

    override func array(forKey defaultName: String) -> [Any]? {
        leer(defaultName) as? [Any]
    }

    override func dictionary(forKey defaultName: String) -> [String: Any]? {
        leer(defaultName) as? [String: Any]
    }

    override func url(forKey defaultName: String) -> URL? {
        switch leer(defaultName) {
        case let url as URL:
            return url
        case let ruta as String:
            return ruta.isEmpty ? nil : URL(fileURLWithPath: (ruta as NSString).expandingTildeInPath)
        case let datos as Data:
            return (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSURL.self, from: datos)) as URL?
        default:
            return nil
        }
    }

    override func objectIsForced(forKey key: String) -> Bool { false }
    override func objectIsForced(forKey key: String, inDomain domain: String) -> Bool { false }

    // MARK: Escritura

    override func set(_ value: Any?, forKey defaultName: String) {
        escribir(value, defaultName)
    }

    override func setValue(_ value: Any?, forKey key: String) {
        escribir(value, key)
    }

    override func set(_ value: Int, forKey defaultName: String) {
        escribir(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Float, forKey defaultName: String) {
        escribir(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Double, forKey defaultName: String) {
        escribir(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Bool, forKey defaultName: String) {
        escribir(NSNumber(value: value), defaultName)
    }

    /// Como el real: una URL de archivo se guarda como ruta (con `~`) y las
    /// demás como datos archivados.
    override func set(_ url: URL?, forKey defaultName: String) {
        guard let url else { return escribir(nil, defaultName) }
        if url.isFileURL {
            escribir((url.path as NSString).abbreviatingWithTildeInPath, defaultName)
        } else {
            let datos = try? NSKeyedArchiver.archivedData(
                withRootObject: url as NSURL, requiringSecureCoding: false)
            escribir(datos, defaultName)
        }
    }

    override func removeObject(forKey defaultName: String) {
        escribir(nil, defaultName)
    }

    // MARK: Registro de valores por defecto

    /// De menor prioridad que lo guardado y sin aviso (como el real: registrar no
    /// es cambiar una preferencia). Cada instancia en memoria es su propio
    /// dominio, así que el registro no se comparte entre instancias.
    override func register(defaults registrationDictionary: [String: Any]) {
        _ = conCerrojo { registrados.merge(registrationDictionary) { _, nuevo in nuevo } }
    }

    // MARK: Dominios

    override func dictionaryRepresentation() -> [String: Any] {
        conCerrojo { registrados.merging(valores) { _, guardado in guardado } }
    }

    override func persistentDomain(forName domainName: String) -> [String: Any]? {
        conCerrojo { valores }
    }

    override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        let claves = conCerrojo { Set(valores.keys).union(domain.keys) }
        claves.forEach { willChangeValue(forKey: $0) }
        conCerrojo { valores = domain }
        claves.forEach { didChangeValue(forKey: $0) }
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    override func removePersistentDomain(forName domainName: String) {
        setPersistentDomain([:], forName: domainName)
    }

    override func synchronize() -> Bool {
        true
    }
}

/// Único punto de entrada de las preferencias de prueba.
nonisolated enum DefaultsDePrueba {
    /// Un `UserDefaults` aislado y en memoria. No escribe en disco ni necesita
    /// limpieza: al desaparecer la instancia desaparece su contenido.
    static func nuevo() -> UserDefaults {
        PreferenciasEnMemoria()
    }

    /// Preferencias de los objetos compartidos de la app (`static let compartidas`):
    /// el dominio estándar en la app y unas en memoria en un proceso de pruebas, para
    /// que ninguna suite que toque un singleton escriba en ~/Library/Preferences.
    static func paraProceso() -> UserDefaults {
        AlmacenBrida.esProcesoDePruebas() ? PreferenciasEnMemoria() : .standard
    }

    /// Dominio persistente fijo de una app de ranura. Solo para las rutas de
    /// prueba de Sources: el nombre ya identifica la ranura y no cambia entre
    /// ejecuciones. Las suites nunca lo usan.
    static func fijo(_ nombre: String) -> UserDefaults {
        UserDefaults(suiteName: nombre) ?? .standard
    }
}
