//
//  ProcedenciaTextos.swift — los textos guardados que salieron de una conversación con texto de otros
//
//  Un recuerdo, un prompt o las instrucciones de un proyecto se guardan en un sitio y se leen en otra conversación. Un registro
//  común, con la huella de cada texto y de cada una de sus líneas, nunca el texto, dice cuáles la marcan al volver. Lo escriben
//  la app («Recordar», «Copiar», lo que llega en un archivo) y el servidor de herramientas, al guardar algo desde una
//  conversación marcada. Si la persona reescribe el texto deja de coincidir, y vuelve a ser suyo.
//
//  La misma regla está en `brida_mcp/procedencia.py`, donde se explica, y en `procedencia.rs`, con las muestras de
//  `procedencia-textos.json`: si cambia una, cambian las tres.
//

import CryptoKit
import Foundation
import GestorModelosCore

nonisolated struct ProcedenciaTextos: Sendable {
    /// El de esta app; `nil` donde no hay servidor de herramientas: pruebas, capturas y copias de desarrollo.
    @MainActor static var vigente: ProcedenciaTextos? { deLaPrueba ?? instalado }
    @TaskLocal static var deLaPrueba: ProcedenciaTextos?
    @MainActor private static let instalado = ArchivoVistaAbierta.deEstaApp()
        .map { ProcedenciaTextos(carpeta: $0.url.deletingLastPathComponent()) }

    private static let minimo = 8
    /// Al copiar una respuesta entera, una línea corta puede ser solo el nombre de un modelo.
    static let minimoAlCopiar = 40

    let archivo: URL

    init(carpeta: URL) { archivo = carpeta.appending(path: "textos-de-fuera.txt") }

    // MARK: - Guardar y leer

    /// Quien guarda no sigue si no se puede anotar. Con `minimo`, solo las líneas de esa longitud.
    func anotar(_ textos: [String], minimo: Int = Self.minimo) throws {
        let conocidas = try leer()
        let nuevas = Set(textos.flatMap { Self.huellas(Self.lineas($0), minimo: minimo) }).subtracting(conocidas)
        guard !nuevas.isEmpty else { return }
        try escribir(nuevas.sorted())
    }

    /// Lo que llega en un archivo, que pudo escribir cualquiera, menos lo que ya estaba igual aquí.
    func anotar(llegado: some Encodable, sobre actual: some Encodable) throws {
        try anotar(Array(Set(try Self.textos(en: llegado)).subtracting(try Self.textos(en: actual))))
    }

    /// Si alguno salió de una conversación marcada. Un registro que no se puede leer no lo descarta.
    func reconoce(_ textos: [String]) -> Bool {
        let conocidas: Set<String>
        do { conocidas = try leer() } catch { return true }
        return !conocidas.isEmpty && textos.contains { !conocidas.isDisjoint(with: Self.huellas(Self.trozosLeidos($0))) }
    }

    /// Solo la primera vez: `dudosos` son los textos de antes que pudieron salir de una conversación así.
    func estrenar(_ dudosos: () -> [String]) throws {
        // Aparte del registro, que puede haberlo creado ya el servidor o una importación.
        let estrenado = archivo.appendingPathExtension("estrenado")
        guard !FileManager.default.fileExists(atPath: estrenado.path) else { return }
        try anotar(dudosos())
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data().write(to: estrenado)
    }

    private func leer() throws -> Set<String> {
        do {
            return Set(String(decoding: try Data(contentsOf: archivo), as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// Se añade al final, sin reescribir: el servidor puede estar haciéndolo a la vez.
    private func escribir(_ huellas: [String]) throws {
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(archivo.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let salida = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try salida.write(contentsOf: Data(huellas.map { $0 + "\n" }.joined().utf8))
        try salida.close()
    }

    // MARK: - La regla

    static func huellasDe(_ texto: String) -> Set<String> { huellas(lineas(texto)) }

    private static func huellas(_ trozos: [String], minimo: Int = Self.minimo) -> Set<String> {
        Set(trozos.map(limpio).filter { cuenta($0, minimo: minimo) }.map { texto in
            SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined()
        })
    }

    private static func limpio(_ texto: String) -> String {
        texto.unicodeScalars.split { $0.properties.isWhitespace || $0.properties.generalCategory == .control }
            .map(String.init).joined(separator: " ")
    }

    /// Un nombre suelto o un identificador no dicen qué hacer, y coincidirían con cualquier cosa.
    private static func cuenta(_ texto: String, minimo: Int) -> Bool {
        texto.unicodeScalars.count >= minimo && texto.unicodeScalars.contains { $0 == " " || $0.value >= 0x2E80 }
    }

    /// El texto que se guarda, entero y línea a línea.
    private static func lineas(_ texto: String) -> [String] {
        let texto = MarcasDeTurno.quitar(texto)
        return [texto] + texto.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// El que se lee puede venir tras su etiqueta o dentro de una lista.
    private static func trozosLeidos(_ texto: String) -> [String] {
        lineas(texto).flatMap { linea in
            let suelta = ["- ", "· ", "• "].first(where: linea.hasPrefix).map { String(linea.dropFirst($0.count)) } ?? linea
            let trasEtiqueta = suelta.range(of: ": ").map { String(suelta[$0.upperBound...]) }
            return [linea, suelta] + (trasEtiqueta.map { [$0] } ?? [])
                + suelta.components(separatedBy: ", ") + suelta.components(separatedBy: " · ")
        }
    }

    /// Los textos de unos datos, sin los que nombran un modelo o un motor.
    static func textos(en datos: some Encodable) throws -> [String] {
        func hojas(_ valor: Any) -> [String] {
            switch valor {
            case let texto as String: [texto]
            case let lista as [Any]: lista.flatMap(hojas)
            case let objeto as [String: Any]:
                objeto.filter { !$0.key.hasPrefix("modelo") && !$0.key.hasPrefix("motor") }.values.flatMap(hojas)
            default: []
            }
        }
        return hojas(try JSONSerialization.jsonObject(with: JSONEncoder().encode(datos), options: .fragmentsAllowed))
    }
}
