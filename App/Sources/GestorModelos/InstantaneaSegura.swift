//
//  InstantaneaSegura.swift — escritor serializado de la instantánea de secciones
//
//  Todas las escrituras y los borrados pasan por este actor con una generación
//  creciente que asigna quien pide la escritura. Un `Task` suelto no garantiza
//  orden: con la generación, una escritura atrasada no pisa a una más reciente y
//  un borrado (datos o privacidad) impide que una escritura anterior recree el archivo.
//
//  Permisos: carpeta 0700 (también si ya existía con otros permisos) y archivo 0600.
//  La carpeta vive dentro de la raíz de datos de la instancia; nunca en `~/`.
//

import Foundation
import GestorModelosCore

extension Notification.Name {
    /// Se publica al borrar datos o vaciar la privacidad: ningún almacén de
    /// instantánea debe volver a escribirla con datos antiguos.
    static let bridaInstantaneaBorrada = Notification.Name("bridaInstantaneaBorrada")
}

actor EscritorInstantanea {
    /// Carpeta que contiene los archivos de la instantánea.
    private nonisolated let ruta: RutaDeBrida
    nonisolated var directorio: URL { ruta.wrappedValue }
    /// Generación mínima aceptada: la fija el último borrado.
    private var suelo = 0
    /// Generación de la última escritura aplicada a cada archivo.
    private var ultimaPorArchivo: [String: Int] = [:]

    init(directorio: URL) {
        ruta = RutaDeBrida(directorio)
    }

    /// Escribe el BLOB en SQLite si la generación y la fecha superan los límites de borrado.
    /// Devuelve `false` cuando una escritura anterior a la última se descarta.
    @discardableResult
    func escribir(_ datos: Data, en nombre: String, generacion: Int, fecha: Date) throws -> Bool {
        guard generacion >= suelo, generacion >= (ultimaPorArchivo[nombre] ?? 0) else {
            return false
        }
        try asegurarCarpeta()
        guard try AlmacenInstantaneasSQLite.escribir(
            datos, clave: nombre, en: directorio, fecha: fecha
        ) else { return false }
        ultimaPorArchivo[nombre] = generacion
        return true
    }

    /// Borra todos los archivos de la instantánea y fija el suelo: las escrituras con
    /// generación anterior se descartan a partir de ahora.
    func borrarTodo(generacion: Int) throws {
        suelo = max(suelo, generacion)
        ultimaPorArchivo.removeAll()
        try AlmacenInstantaneasSQLite.borrarTodo(en: directorio, ahora: Date())
    }

    /// Crea la carpeta y fuerza 0700 aunque ya existiera con permisos más abiertos.
    private func asegurarCarpeta() throws {
        let gestor = FileManager.default
        try gestor.createDirectory(
            at: directorio, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try gestor.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directorio.path)
    }
}
