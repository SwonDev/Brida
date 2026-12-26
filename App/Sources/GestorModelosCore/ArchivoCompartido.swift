//
//  ArchivoCompartido.swift — un archivo de la persona que cambian la app y el Asistente
//
//  La app tiene en memoria los favoritos, los proyectos o la memoria y escribe el archivo entero. El Asistente cambia
//  esos mismos archivos desde otro proceso (`brida-app personal`). Para que ninguno pise lo del otro, cada cambio
//  coge turno, relee el archivo si ya no es el que se leyó, aplica el cambio sobre lo de ahora y escribe.
//

import Darwin
import Foundation

public final class ArchivoCompartido {
    private struct Firma: Equatable, Sendable {
        let inodo: ino_t
        let segundos: Int
        let nanosegundos: Int
        let bytes: off_t

        init?(_ url: URL?) {
            var info = stat()
            guard let url, lstat(url.path, &info) == 0 else { return nil }
            inodo = info.st_ino
            segundos = info.st_mtimespec.tv_sec
            nanosegundos = info.st_mtimespec.tv_nsec
            bytes = info.st_size
        }
    }

    private let archivo: () -> URL?
    private var leida: Firma?
    /// La última lectura falló: lo que hay en memoria no es lo del disco y hay que volver a intentarlo.
    private var pendiente = false
    /// Las lecturas y los cambios van numerados por cuándo empiezan: una lectura lenta no pisa a lo que empezó después.
    private var ultima = 0
    private var aplicada = 0

    /// `archivo` se pregunta cada vez: su carpeta puede haberse mudado de disco. Sin archivo, solo pone orden.
    public init(_ archivo: @escaping () -> URL?) {
        self.archivo = archivo
    }

    /// Lee el archivo y recuerda cuál era. La firma se toma antes: si alguien lo cambia a la vez, se volverá a leer.
    public func leer<T>(_ lectura: () throws -> T) rethrows -> T {
        anotar(Firma(archivo()), empezar())
        pendiente = true
        let leido = try lectura()
        pendiente = false
        return leido
    }

    /// Lo mismo fuera del hilo principal, para un disco lento. Devuelve `nil` si lo que hay en memoria viene de una lectura o un
    /// cambio que empezó después.
    public func leer<T: Sendable>(aparte lectura: @escaping @Sendable () throws -> T) async throws -> T? {
        let url = archivo(), numero = empezar()
        let (firma, resultado) = await Task.detached { (Firma(url), Result { try lectura() }) }.value
        guard numero > aplicada else { return nil }
        anotar(firma, numero)
        pendiente = true
        let leido = try resultado.get()
        pendiente = false
        return leido
    }

    /// Aplica `cambio` sobre lo que hay ahora en el disco. `releer` pone en memoria lo que otro haya escrito.
    public func editar<T>(releer: () -> Void, _ cambio: () throws -> T) rethrows -> T {
        try Self.conTurno {
            if haCambiado { releer() }
            let antes = Firma(archivo())
            // Si el cambio no ha llegado a escribir, una lectura que falló sigue pendiente.
            defer { if Firma(archivo()) != antes { anotar(Firma(archivo()), empezar()); pendiente = false } }
            return try cambio()
        }
    }

    private func empezar() -> Int {
        ultima += 1
        return ultima
    }

    private func anotar(_ firma: Firma?, _ numero: Int) {
        leida = firma
        aplicada = numero
    }

    /// Con el disco desconectado no hay nada que releer: lo que está en memoria sigue siendo lo último que se supo.
    private var haCambiado: Bool {
        guard let url = archivo() else { return false }
        let actual = Firma(url)
        var hayCarpeta: ObjCBool = false
        FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &hayCarpeta)
        return (pendiente || actual != leida) && (actual != nil || hayCarpeta.boolValue)
    }

    // MARK: - Turno

    private static let marca = "brida.archivo-compartido.turno"

    /// Un solo proceso a la vez cambia los datos de la persona. El cerrojo está en los temporales de la cuenta y no
    /// junto al archivo, que puede estar en un disco de red donde `flock` no existe. Cada turno dura milisegundos: si
    /// en dos segundos no llega, quien lo tiene está parado y se sigue sin él.
    public static func conTurno<T>(_ trabajo: () throws -> T) rethrows -> T {
        let hilo = Thread.current.threadDictionary
        guard hilo[marca] == nil else { return try trabajo() }
        let descriptor = open(cerrojo, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return try trabajo() }
        for _ in 0..<1000 where flock(descriptor, LOCK_EX | LOCK_NB) != 0 { usleep(2_000) }
        hilo[marca] = true
        defer {
            hilo.removeObject(forKey: marca)
            close(descriptor)
        }
        return try trabajo()
    }

    /// `temporaryDirectory` no mira `TMPDIR`: es la misma carpeta para todos los procesos de la cuenta.
    private static let cerrojo = FileManager.default.temporaryDirectory
        .appendingPathComponent("brida-datos-de-la-persona.lock").path
}
