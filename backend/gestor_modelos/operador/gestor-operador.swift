// gestor-operador — la clave de OPERADOR del gestor de modelos.
//
// Firma las confirmaciones de las tareas automáticas del backend por CLI, con una LISTA CERRADA de acciones (el backend
// la vuelve a comprobar: es la frontera real; aquí es una defensa adicional). Nada de borrar, limpiar, importar ni
// revertir: eso es solo de Brida.
//
// La clave es ECDSA P-256 del Secure Enclave (CryptoKit), no exportable y solo de este Mac, accesible tras el primer
// desbloqueo (las tareas de la noche pueden firmar con la pantalla bloqueada). Su representación opaca vive en el
// llavero de inicio de sesión como elemento propio; el control de acceso del llavero confía solo en ESTE binario
// (ruta y cdhash). El servicio incluye la versión declarada y el hash de esta fuente: una fuente nueva crea una
// clave separada para que Brida pueda avalar la rotación sin pedir acceso a la clave anterior.
// Sin Secure Enclave, una clave P-256 de software en el mismo elemento (se informa en `clave`).
//
// Órdenes (JSON por la salida; nunca el blob):
//   clave                                   crea la clave si no existe y da la pública (SPKI DER en base64)
//   firmar             stdin {accion, huella}        firma de una acción de la lista
//   firmar-revocacion  stdin {huella_clave}          firma la revocación de la propia clave
//   firmar-brida       stdin {accion, etiqueta, huella}  firma acotada para claves Brida Pruebas
//                                                     (revocación/alcance; no ejecuta la orden)
//   firmar-registro    stdin {huella_registro, generacion}  sello del registro de claves completo:
//                                                     prefijo propio, que ni `firmar` ni `firmar-brida` pueden producir
//   firmar-reparacion  stdin {accion, huella, huella_principal?}  recuperar un registro de claves dañado
//                                                     (firma.registro.recuperar, con la principal nueva) o reparar el
//                                                     ledger de nonces (firma.nonces.reparar); `huella` es el sha256
//                                                     de los bytes dañados
import CryptoKit
import Foundation
import Security

let servicio = "ai.gestor-modelos.operador.\(versionDeclaradaGestorOperador).\(huellaFuenteGestorOperador)"
let acciones: Set<String> = ["plan.ejecutar", "generar.componentes", "benchmark.ejecutar",
                             "benchmark_multimedia.ejecutar", "memoria.calibrar", "motor.instalar",
                             "generar.guardar", "generar.descartar"]

func salir(_ mensaje: String, _ codigo: Int32 = 1) -> Never {
    let d = try! JSONSerialization.data(withJSONObject: ["error": mensaje])
    FileHandle.standardOutput.write(d)
    exit(codigo)
}

func emitir(_ objeto: [String: Any]) {
    let d = try! JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys])
    FileHandle.standardOutput.write(d)
}

func base(_ cuenta: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: servicio,
     kSecAttrAccount as String: cuenta]
}

func llaveroInicioSesionDesbloqueado() -> SecKeychain? {
    let ruta = NSHomeDirectory() + "/Library/Keychains/login.keychain-db"
    var referencia: SecKeychain?
    let apertura = ruta.withCString { SecKeychainOpen($0, &referencia) }
    guard apertura == errSecSuccess, let referencia else { return nil }
    var estado = SecKeychainStatus()
    guard SecKeychainGetStatus(referencia, &estado) == errSecSuccess,
          estado & kSecUnlockStateStatus != 0 else { return nil }
    return referencia
}

func leerBlob() -> Data? {
    guard let llavero = llaveroInicioSesionDesbloqueado() else { return nil }
    var q = base("clave")
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecMatchSearchList as String] = [llavero] as CFArray
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var r: CFTypeRef?
    let e = SecItemCopyMatching(q as CFDictionary, &r)
    if e == errSecItemNotFound { return nil }
    guard e == errSecSuccess, let d = r as? Data else { salir("no se pudo leer la clave de operador del llavero (\(e))") }
    return d
}

enum Clave {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)
    var publicaDER: Data {
        switch self {
        case .enclave(let k): return k.publicKey.derRepresentation
        case .software(let k): return k.publicKey.derRepresentation
        }
    }
    func firmar(_ m: Data) throws -> Data {
        switch self {
        case .enclave(let k): return try k.signature(for: m).derRepresentation
        case .software(let k): return try k.signature(for: m).derRepresentation
        }
    }
}

// Blob guardado: 1 byte de tipo (0x01 Secure Enclave, 0x02 software) + la representación de CryptoKit.
func cargar(_ blob: Data) -> Clave {
    guard let tipo = blob.first else { salir("clave de operador dañada en el llavero") }
    let resto = blob.dropFirst()
    do {
        if tipo == 0x01 { return .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: Data(resto))) }
        if tipo == 0x02 { return .software(try P256.Signing.PrivateKey(rawRepresentation: Data(resto))) }
    } catch { salir("no se pudo usar la clave de operador (\(error))") }
    salir("clave de operador de un tipo desconocido")
}

func crear() -> (Clave, Data) {
    if SecureEnclave.isAvailable {
        var err: Unmanaged<CFError>?
        guard let acceso = SecAccessControlCreateWithFlags(kCFAllocatorDefault,
                                                           kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                           .privateKeyUsage, &err) else {
            salir("no se pudo crear el control de acceso de la clave")
        }
        do {
            let k = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: true, accessControl: acceso)
            return (.enclave(k), Data([0x01]) + k.dataRepresentation)
        } catch { salir("el Secure Enclave no creó la clave (\(error))") }
    }
    let k = P256.Signing.PrivateKey(compactRepresentable: true)
    return (.software(k), Data([0x02]) + k.rawRepresentation)
}

func guardar(_ blob: Data) {
    guard let llavero = llaveroInicioSesionDesbloqueado() else {
        salir("el llavero de inicio de sesión está bloqueado o no disponible")
    }
    var a = base("clave")
    a[kSecValueData as String] = blob
    a[kSecUseKeychain as String] = llavero
    a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    a[kSecAttrSynchronizable as String] = false
    a[kSecAttrLabel as String] = "Clave de operador del gestor de modelos"
    let e = SecItemAdd(a as CFDictionary, nil)
    guard e == errSecSuccess else { salir("no se pudo guardar la clave de operador en el llavero (\(e))") }
}

func fechaUTC() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    return f.string(from: Date())
}

func nonce() -> String {
    var b = [UInt8](repeating: 0, count: 24)
    guard SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess else { salir("sin aleatoriedad del sistema") }
    return Data(b).base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

func entrada() -> [String: Any] {
    let d = FileHandle.standardInput.readDataToEndOfFile()
    guard d.count <= 4096, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
        salir("entrada: un objeto JSON pequeño por stdin")
    }
    return o
}

func valido(_ s: String) -> Bool {
    s.count >= 8 && s.count <= 200 && s.unicodeScalars.allSatisfy {
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:_.+/=-").contains($0)
    }
}

func firmaJSON(_ clave: Clave, prefijo: String, partes: [String]) -> [String: Any] {
    let fecha = fechaUTC(), n = nonce()
    let m = Data(([prefijo] + partes + [fecha, n]).joined(separator: "\n").utf8)
    guard let valor = try? clave.firmar(m) else { salir("no se pudo firmar") }
    return ["algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": n, "valor": valor.base64EncodedString(),
            "firmante": "operador"]
}

switch CommandLine.arguments.dropFirst().first ?? "" {
case "clave":
    if let blob = leerBlob() {
        let k = cargar(blob)
        emitir(["clave_publica": k.publicaDER.base64EncodedString(), "creada": false,
                "secure_enclave": blob.first == 0x01])
    } else {
        let (k, blob) = crear()
        guardar(blob)
        emitir(["clave_publica": k.publicaDER.base64EncodedString(), "creada": true,
                "secure_enclave": blob.first == 0x01])
    }
case "firmar":
    let e = entrada()
    guard let accion = e["accion"] as? String, acciones.contains(accion) else {
        salir("la clave de operador no firma esa acción (lista cerrada)")
    }
    guard let huella = e["huella"] as? String, valido(huella) else { salir("huella no válida") }
    guard let blob = leerBlob() else { salir("no hay clave de operador: `gestor-operador clave` la crea") }
    emitir(firmaJSON(cargar(blob), prefijo: "gestor-operador:v1", partes: [accion, huella]))
case "firmar-revocacion":
    let e = entrada()
    guard let huella = e["huella_clave"] as? String, valido(huella) else { salir("huella_clave no válida") }
    guard let blob = leerBlob() else { salir("no hay clave de operador") }
    emitir(firmaJSON(cargar(blob), prefijo: "gestor-operador-revocar:v1", partes: [huella]))
case "firmar-brida":
    let e = entrada()
    guard let accion = e["accion"] as? String,
          ["firma.brida.revocar", "firma.brida.alcance"].contains(accion) else {
        salir("firmar-brida solo autoriza revocar o asignar alcance a Brida Pruebas")
    }
    guard let etiqueta = e["etiqueta"] as? String, etiqueta == "Brida Pruebas" else {
        salir("la etiqueta debe ser Brida Pruebas")
    }
    guard let huella = e["huella"] as? String, valido(huella) else { salir("huella no válida") }
    guard let blob = leerBlob() else { salir("no hay clave de operador") }
    emitir(firmaJSON(cargar(blob), prefijo: "gestor-operador:v1", partes: [accion, etiqueta, huella]))
case "firmar-registro":
    let e = entrada()
    guard let huella = e["huella_registro"] as? String, huella.hasPrefix("sha256:"), huella.count == 71,
          valido(huella) else { salir("huella_registro no válida (sha256:<64 hex>)") }
    guard let numero = e["generacion"] as? NSNumber, CFGetTypeID(numero) == CFNumberGetTypeID(),
          !CFNumberIsFloatType(numero), numero.int64Value >= 0 else {
        salir("generacion debe ser un entero no negativo")
    }
    guard let blob = leerBlob() else { salir("no hay clave de operador") }
    emitir(firmaJSON(cargar(blob), prefijo: "gestor-operador-registro:v1",
                     partes: [huella, String(numero.int64Value)]))
case "firmar-reparacion":
    let e = entrada()
    guard let accion = e["accion"] as? String,
          ["firma.registro.recuperar", "firma.nonces.reparar"].contains(accion) else {
        salir("firmar-reparacion solo firma firma.registro.recuperar o firma.nonces.reparar")
    }
    guard let huella = e["huella"] as? String, huella.hasPrefix("sha256:"), valido(huella) else {
        salir("huella no válida (sha256 de los bytes dañados)")
    }
    var partes = [accion, huella]
    if accion == "firma.registro.recuperar" {
        guard let principal = e["huella_principal"] as? String, valido(principal) else {
            salir("huella_principal no válida")
        }
        partes.append(principal)
    } else if e["huella_principal"] != nil {
        salir("firma.nonces.reparar no lleva huella_principal")
    }
    guard let blob = leerBlob() else { salir("no hay clave de operador") }
    emitir(firmaJSON(cargar(blob), prefijo: "gestor-operador:v1", partes: partes))
default:
    salir("uso: gestor-operador clave | firmar | firmar-revocacion | firmar-brida | firmar-registro | "
          + "firmar-reparacion (JSON por stdin)", 2)
}
