//  firma-publicacion.swift — clave del proyecto y firma de cada paquete publicado
//
//  Brida solo instala una actualización firmada con la clave cuya parte pública lleva
//  dentro. La firma es Ed25519 sobre la huella SHA-256 del paquete en hexadecimal, que
//  es lo que comprueba VerificadorReleaseBrida.
//
//    swift firma-publicacion.swift crear <clave-privada>      imprime la clave pública
//    swift firma-publicacion.swift publica <clave-privada>
//    swift firma-publicacion.swift firmar <clave-privada> <paquete>
//    swift firma-publicacion.swift comprobar <clave-pública> <paquete> <firma>
//
//  La clave privada nunca se imprime y su archivo tiene que ser solo del usuario.

import CryptoKit
import Foundation

func salir(_ texto: String) -> Never {
    FileHandle.standardError.write(Data("error: \(texto)\n".utf8))
    exit(2)
}

func leerPrivada(_ ruta: String) -> Curve25519.Signing.PrivateKey {
    let atributos = try? FileManager.default.attributesOfItem(atPath: ruta)
    guard let atributos, atributos[.type] as? FileAttributeType == .typeRegular else {
        salir("no existe la clave privada en \(ruta)")
    }
    guard let permisos = atributos[.posixPermissions] as? Int, permisos & 0o077 == 0 else {
        salir("la clave privada la puede leer otra cuenta; pon sus permisos en 600")
    }
    guard let texto = try? String(contentsOfFile: ruta, encoding: .utf8),
          let datos = Data(base64Encoded: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
          let clave = try? Curve25519.Signing.PrivateKey(rawRepresentation: datos) else {
        salir("la clave privada no tiene el formato esperado")
    }
    return clave
}

func huella(_ ruta: String) -> Data {
    guard let archivo = FileHandle(forReadingAtPath: ruta) else { salir("no se puede leer \(ruta)") }
    var resumen = SHA256()
    do {
        while let trozo = try archivo.read(upToCount: 1 << 20), !trozo.isEmpty { resumen.update(data: trozo) }
    } catch { salir("la lectura de \(ruta) se cortó: \(error.localizedDescription)") }
    return Data(resumen.finalize().map { String(format: "%02x", $0) }.joined().utf8)
}

let orden = Array(CommandLine.arguments.dropFirst())
switch (orden.first, orden.count) {
case ("crear", 2):
    let clave = Curve25519.Signing.PrivateKey()
    let descriptor = open(orden[1], O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { salir("ya existe \(orden[1]) o no se puede crear; no se sobrescribe") }
    let archivo = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do { try archivo.write(contentsOf: Data((clave.rawRepresentation.base64EncodedString() + "\n").utf8)) }
    catch { salir("no se pudo guardar la clave: \(error.localizedDescription)") }
    print(clave.publicKey.rawRepresentation.base64EncodedString())
case ("publica", 2):
    print(leerPrivada(orden[1]).publicKey.rawRepresentation.base64EncodedString())
case ("firmar", 3):
    guard let firma = try? leerPrivada(orden[1]).signature(for: huella(orden[2])) else { salir("no se pudo firmar") }
    print(firma.base64EncodedString())
case ("comprobar", 4):
    guard let datos = Data(base64Encoded: orden[1]),
          let publica = try? Curve25519.Signing.PublicKey(rawRepresentation: datos) else {
        salir("la clave pública no tiene el formato esperado")
    }
    guard let texto = try? String(contentsOfFile: orden[3], encoding: .utf8),
          let firma = Data(base64Encoded: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
          publica.isValidSignature(firma, for: huella(orden[2])) else {
        salir("la firma de \(orden[2]) no corresponde a la clave pública")
    }
default:
    salir("uso: crear <privada> | publica <privada> | firmar <privada> <paquete> | comprobar <pública> <paquete> <firma>")
}
