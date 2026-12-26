//
//  ActualizacionVerificador.swift — verificador del manifiesto
//
//  Verificación fail-closed de versión, build, caducidad, macOS mínimo, firma Ed25519
//  sobre JCS y artefactos.
//

import CryptoKit
import Darwin
import Foundation

// MARK: - Verificación

/// Manifiesto que solo el verificador puede construir (`init` privado del archivo):
/// es el único tipo que aceptan `descargarArtefacto` y `verificarArtefacto`, así que
/// una huella sin verificar no puede entrar en la descarga ni en la comprobación.
nonisolated struct ManifiestoVerificado: Sendable {
    let manifiesto: ManifiestoRelease

    fileprivate init(_ manifiesto: ManifiestoRelease) { self.manifiesto = manifiesto }
}

/// Verifica un manifiesto firmado y sus artefactos antes de escribir nada.
nonisolated struct VerificadorManifiestoRelease: Sendable {
    let claves: [ClaveConfianzaRelease]
    let canal: String
    let appID: String
    let arquitectura: String
    let macOS: VersionBridaComparable
    let ahora: @Sendable () -> Date

    init(claves: [ClaveConfianzaRelease], canal: String, appID: String,
         arquitectura: String = "arm64", macOS: VersionBridaComparable = VerificadorManifiestoRelease.macOSActual(),
         ahora: @escaping @Sendable () -> Date = { Date() }) {
        self.claves = claves
        self.canal = canal
        self.appID = appID
        self.arquitectura = arquitectura
        self.macOS = macOS
        self.ahora = ahora
    }

    static func macOSActual() -> VersionBridaComparable {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return VersionBridaComparable("\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
            ?? VersionBridaComparable("0")!
    }

    /// Fecha ISO 8601 con forma exacta: año de cuatro dígitos, `T`, hasta tres
    /// decimales y `Z` o desfase `±HH:MM`. El formateador no laxo rechaza además los
    /// días, horas y segundos imposibles.
    static func fechaISO(_ texto: String) -> Date? {
        let forma = #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?(Z|[+\-][0-9]{2}:[0-9]{2})/#
        guard texto.wholeMatch(of: forma) != nil else { return nil }
        for formato in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"] {
            let formateador = DateFormatter()
            formateador.locale = Locale(identifier: "en_US_POSIX")
            formateador.timeZone = TimeZone(secondsFromGMT: 0)
            formateador.dateFormat = formato
            formateador.isLenient = false
            if let fecha = formateador.date(from: texto) { return fecha }
        }
        return nil
    }

    static func versionInstalada(_ texto: String) throws -> VersionBridaComparable {
        guard let version = VersionBridaComparable(texto) else {
            throw ErrorManifiestoRelease.manifiestoIlegible
        }
        return version
    }

    /// Sin claves no hay ancla de confianza: la lista vacía no es válida. Máximo
    /// dos, `kid` único y no vacío, sin dos `kid` para la misma clave pública y
    /// toda clave Ed25519 de 32 bytes.
    static func clavesValidas(_ claves: [ClaveConfianzaRelease]) -> Bool {
        guard !claves.isEmpty, claves.count <= 2 else { return false }
        let kids = claves.map(\.kid)
        guard Set(kids).count == kids.count, kids.allSatisfy({ !$0.isEmpty }),
              Set(claves.map(\.publica)).count == claves.count else { return false }
        return claves.allSatisfy { claveValida($0.publica) }
    }

    static func esSHA256(_ texto: String) -> Bool {
        let bytes = texto.utf8
        return bytes.count == 64 && bytes.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102)
        }
    }

    /// Tamaño de un archivo regular sin seguir enlaces; `nil` para cualquier otra cosa.
    static func tamanoRegular(_ url: URL) -> Int? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int(info.st_size)
    }

    static func claveValida(_ texto: String) -> Bool {
        guard let datos = Data(base64Encoded: texto) else { return false }
        return datos.count == 32
    }

    /// Falla cerrado: versión y build instalados son obligatorios.
    func verificar(_ datos: Data, versionInstalada: VersionBridaComparable,
                   buildInstalado: Int) throws -> ManifiestoVerificado {
        guard Self.clavesValidas(claves) else { throw ErrorManifiestoRelease.sinClaveFijada }
        guard datos.count <= ManifiestoRelease.tope else {
            throw ErrorManifiestoRelease.manifiestoIlegible
        }
        let objeto: [String: Any]
        let manifiesto: ManifiestoRelease
        do {
            // El escáner estricto valida estos mismos bytes antes de que los lea nadie.
            objeto = try CanonicalizacionJCS.objeto(datos)
            // La firma cubre los bytes exactos: solo se admite la forma canónica, así
            // que cada manifiesto firmado tiene una única representación válida.
            guard try CanonicalizacionJCS.canonico(objeto) == datos else {
                throw ErrorJSONCanonico.invalido
            }
            manifiesto = try JSONDecoder().decode(ManifiestoRelease.self, from: datos)
        } catch {
            throw ErrorManifiestoRelease.manifiestoIlegible
        }
        guard Set(objeto.keys).isSubset(of: ManifiestoRelease.clavesPermitidas),
              let artefactos = objeto["artefactos"] as? [[String: Any]],
              artefactos.allSatisfy({ Set($0.keys).isSubset(of: ManifiestoRelease.clavesArtefacto) })
        else { throw ErrorManifiestoRelease.manifiestoIlegible }
        guard manifiesto.esquema == ManifiestoRelease.esquemaActual,
              manifiesto.canal == canal, manifiesto.appID == appID,
              manifiesto.arquitectura == arquitectura else {
            throw ErrorManifiestoRelease.manifiestoIncompatible(TextosZona02a.t("zona02a.actualizacionverificadorswift.003"))
        }
        guard let minimo = VersionBridaComparable(manifiesto.macOSMinimo), macOS >= minimo else {
            throw ErrorManifiestoRelease.manifiestoIncompatible(TextosZona02a.t("zona02a.actualizacionverificadorswift.001"))
        }
        guard let publicado = Self.fechaISO(manifiesto.publicado), publicado <= ahora() else {
            throw ErrorManifiestoRelease.manifiestoIncompatible("publicado")
        }
        guard let caduca = Self.fechaISO(manifiesto.caduca), caduca > ahora() else {
            throw ErrorManifiestoRelease.caducado
        }
        guard let version = VersionBridaComparable(manifiesto.version) else {
            throw ErrorManifiestoRelease.manifiestoIlegible
        }
        if canal == "estable", version.sufijo != nil {
            throw ErrorManifiestoRelease.manifiestoIncompatible(TextosZona02a.t("zona02a.actualizacionverificadorswift.002"))
        }
        if version <= versionInstalada || manifiesto.build <= buildInstalado {
            throw ErrorManifiestoRelease.versionNoNueva
        }
        var nombres = Set<String>()
        for artefacto in manifiesto.artefactos {
            guard Self.nombrePermitido(artefacto.nombre), nombres.insert(artefacto.nombre).inserted,
                  artefacto.tamano >= 0, Self.esSHA256(artefacto.sha256) else {
                throw ErrorManifiestoRelease.artefactoNoPermitido
            }
        }
        guard !manifiesto.artefactos.isEmpty else {
            throw ErrorManifiestoRelease.artefactoNoPermitido
        }
        guard let firma = Data(base64Encoded: manifiesto.firma), firma.count == 64 else {
            throw ErrorManifiestoRelease.firmaAusente
        }
        guard let clave = claves.first(where: { $0.kid == manifiesto.kid }) else {
            throw ErrorManifiestoRelease.kidDesconocido
        }
        if let retirada = clave.retirada, retirada <= ahora() {
            throw ErrorManifiestoRelease.claveRetirada
        }
        let llave: Curve25519.Signing.PublicKey
        let canonicos: Data
        do {
            llave = try Curve25519.Signing.PublicKey(
                rawRepresentation: Data(base64Encoded: clave.publica) ?? Data())
            canonicos = try ManifiestoRelease.cuerpoCanonico(objeto)
        } catch {
            throw ErrorManifiestoRelease.firmaInvalida
        }
        guard llave.isValidSignature(firma, for: canonicos) else {
            throw ErrorManifiestoRelease.firmaInvalida
        }
        return ManifiestoVerificado(manifiesto)
    }

    /// Tamaño y SHA-256 por bloques del artefacto declarado en el manifiesto verificado.
    func verificarArtefacto(_ nombre: String, archivo: URL, en verificado: ManifiestoVerificado) throws {
        guard let artefacto = verificado.manifiesto.artefactos.first(where: { $0.nombre == nombre }),
              let tamano = Self.tamanoRegular(archivo) else {
            throw ErrorManifiestoRelease.artefactoNoPermitido
        }
        guard tamano == artefacto.tamano else { throw ErrorManifiestoRelease.tamanoNoCoincide }
        let huella: String
        do {
            huella = try VerificadorReleaseBrida.huella(archivo: archivo)
        } catch {
            throw ErrorManifiestoRelease.huellaNoCoincide
        }
        guard huella == artefacto.sha256.lowercased() else {
            throw ErrorManifiestoRelease.huellaNoCoincide
        }
    }

    static func nombrePermitido(_ nombre: String) -> Bool {
        !nombre.isEmpty && nombre.utf8.count <= 255 && !nombre.hasPrefix(".")
            && !nombre.contains("/") && !nombre.contains("\\")
            && nombre.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }
}
