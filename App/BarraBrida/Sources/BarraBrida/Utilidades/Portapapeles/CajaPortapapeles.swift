//
//  CajaPortapapeles.swift — lo copiado, cifrado en disco
//
//  Un índice y un archivo por pieza, todos con AES-GCM. Cada archivo lleva su nombre atado al cifrado: cambiar uno por otro
//  no cuela. Un actor, para que las escrituras vayan en orden y fuera del hilo principal.
//

import CryptoKit
import Foundation
import Synchronization

actor CajaPortapapeles {
    private let carpeta: URL
    private let clave: SymmetricKey
    /// Al olvidar se cierra: una escritura que llegara tarde volvería a crear la carpeta recién borrada.
    private let cerrada = Mutex(false)
    private static let indice = "indice"

    init(carpeta: URL, clave: SymmetricKey) {
        self.carpeta = carpeta
        self.clave = clave
    }

    /// La carpeta de la utilidad: solo de esta cuenta y fuera de Time Machine, donde lo borrado seguiría entero y con su clave.
    static func prepararCarpeta(_ carpeta: URL) throws {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var suya = carpeta
        var valores = URLResourceValues()
        valores.isExcludedFromBackup = true
        try suya.setResourceValues(valores)
    }

    /// `true` si hay algo guardado en esa carpeta, se pueda leer o no.
    static func hayAlgo(en carpeta: URL) -> Bool {
        FileManager.default.fileExists(atPath: carpeta.appendingPathComponent(indice).path)
    }

    /// Sin índice, vacío. Uno que no se abre con esta clave es un error: nunca se da por vacío.
    func leerIndice() throws -> [EntradaPortapapeles] {
        guard Self.hayAlgo(en: carpeta) else { return [] }
        return try JSONDecoder().decode([EntradaPortapapeles].self, from: abrir(Self.indice))
    }

    func guardarIndice(_ entradas: [EntradaPortapapeles]) throws {
        try cerrar(JSONEncoder().encode(entradas), en: Self.indice)
    }

    func guardarPieza(_ datos: Data) throws -> String {
        let nombre = UUID().uuidString
        try cerrar(datos, en: nombre)
        return nombre
    }

    func leerPieza(_ nombre: String) throws -> Data { try abrir(nombre) }

    func borrarPiezas(_ nombres: [String]) {
        for nombre in nombres { try? FileManager.default.removeItem(at: url(nombre)) }
    }

    /// Piezas que ninguna entrada usa: quedan si la barra se cerró entre guardar la pieza y el índice.
    func borrarSueltas(salvo usadas: Set<String>) {
        let archivos = (try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? []
        borrarPiezas(archivos.filter { UUID(uuidString: $0) != nil && !usadas.contains($0) })
    }

    /// Espera a la escritura que haya a medias y no deja empezar otra.
    nonisolated func clausurar() { cerrada.withLock { $0 = true } }

    private nonisolated func url(_ nombre: String) -> URL { carpeta.appendingPathComponent(nombre) }

    private func abrir(_ nombre: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: url(nombre))), using: clave, authenticating: Data(nombre.utf8))
    }

    private func cerrar(_ datos: Data, en nombre: String) throws {
        guard let sellado = try AES.GCM.seal(datos, using: clave, authenticating: Data(nombre.utf8)).combined else { throw CocoaError(.fileWriteUnknown) }
        try cerrada.withLock { cerrada in
            guard !cerrada else { throw CancellationError() }
            try Self.prepararCarpeta(carpeta)
            try sellado.write(to: url(nombre), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(nombre).path)
        }
    }
}
