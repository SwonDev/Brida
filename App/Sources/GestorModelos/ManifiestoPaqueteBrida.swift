//
//  ManifiestoPaqueteBrida.swift — app, backend y MCP son de la misma versión
//
//  El empaquetado escribe `manifiesto-brida.json` con una versión y las huellas SHA-256 de las tres
//  partes (`scripts/manifiesto_paquete.py`, que define el cálculo). Aquí se comprueba en la copia que
//  se va a instalar y en la instalada. La huella de la app se calculó antes de firmar, así que de su
//  integridad responde la firma; las de backend y MCP se recalculan.
//

import CryptoKit
import Darwin
import Foundation

nonisolated struct ManifiestoPaqueteBrida: Decodable {
    static let formatoAdmitido = 1
    static let nombre = "manifiesto-brida.json"

    let formato: Int
    let version: String
    let sha256: [String: String]

    /// Motivos por los que las tres partes no forman una versión completa; vacío si todo cuadra.
    static func fallos(recursos: URL, versionApp: String) -> [String] {
        let manifiesto: ManifiestoPaqueteBrida
        let versionBackend: String
        do {
            let datos = try Data(contentsOf: recursos.appendingPathComponent(nombre))
            manifiesto = try JSONDecoder().decode(Self.self, from: datos)
            let declarada = recursos.appendingPathComponent("backend/gestor_modelos/RELEASE_VERSION")
            versionBackend = try String(contentsOf: declarada, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return [TextosZona02a.t("actualizacion.manifiesto.ilegible")]
        }
        guard manifiesto.formato == formatoAdmitido else {
            return [TextosZona02a.t("actualizacion.manifiesto.ilegible")]
        }
        var fallos: [String] = []
        for (parte, version) in [("app", versionApp), ("backend", versionBackend)]
        where version != manifiesto.version {
            fallos.append(TextosZona02a.t("actualizacion.manifiesto.version", parte, version, manifiesto.version))
        }
        for (parte, carpeta) in [("backend", "backend"), ("mcp", "brida_mcp")]
        where huellaArbol(recursos.appendingPathComponent(carpeta)) != manifiesto.sha256[parte] {
            fallos.append(TextosZona02a.t("actualizacion.manifiesto.contenido", parte))
        }
        return fallos
    }

    /// SHA-256 de un árbol: ruta, tipo, permiso de ejecución y contenido de cada archivo, en el orden
    /// de los bytes de la ruta. Los enlaces cuentan por su destino. `nil` si algo no se puede leer.
    static func huellaArbol(_ raiz: URL) -> String? {
        guard let ruta = strdup(raiz.path) else { return nil }
        defer { free(ruta) }
        var argumentos: [UnsafeMutablePointer<CChar>?] = [ruta, nil]
        guard let recorrido = fts_open(&argumentos, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(recorrido) }
        let prefijo = strlen(ruta) + 1
        var entradas: [[UInt8]] = []
        while let entrada = fts_read(recorrido) {
            let tipo: String
            let contenido: String?
            switch Int32(entrada.pointee.fts_info) {
            case FTS_D, FTS_DP:
                continue
            case FTS_F:
                tipo = entrada.pointee.fts_statp.pointee.st_mode & S_IXUSR == 0 ? "f" : "x"
                contenido = huellaArchivo(entrada.pointee.fts_path)
            case FTS_SL, FTS_SLNONE:
                tipo = "l"
                contenido = huellaEnlace(entrada.pointee.fts_path)
            default:
                return nil
            }
            guard let contenido else { return nil }
            let relativa = UnsafeBufferPointer(start: entrada.pointee.fts_path + prefijo,
                                               count: strlen(entrada.pointee.fts_path) - prefijo)
            entradas.append(relativa.map { UInt8(bitPattern: $0) } + Array("\0\(tipo)\0\(contenido)\n".utf8))
        }
        guard errno == 0, !entradas.isEmpty else { return nil }
        var total = SHA256()
        for entrada in entradas.sorted(by: { $0.lexicographicallyPrecedes($1) }) { total.update(data: entrada) }
        return hexadecimal(total.finalize())
    }

    private static func huellaArchivo(_ ruta: UnsafePointer<CChar>) -> String? {
        let descriptor = open(ruta, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var bloque = [UInt8](repeating: 0, count: 1 << 18)
        var huella = SHA256()
        while true {
            let leidos = read(descriptor, &bloque, bloque.count)
            if leidos == 0 { return hexadecimal(huella.finalize()) }
            guard leidos > 0 else { return nil }
            huella.update(data: bloque[..<leidos])
        }
    }

    private static func huellaEnlace(_ ruta: UnsafePointer<CChar>) -> String? {
        var destino = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let longitud = destino.withUnsafeMutableBytes { readlink(ruta, $0.baseAddress, $0.count) }
        guard longitud >= 0 else { return nil }
        return hexadecimal(SHA256.hash(data: destino[..<longitud]))
    }

    private static func hexadecimal(_ huella: SHA256.Digest) -> String {
        huella.map { String(format: "%02x", $0) }.joined()
    }
}
