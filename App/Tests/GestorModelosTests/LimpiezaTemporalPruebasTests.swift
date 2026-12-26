//
//  LimpiezaTemporalPruebasTests.swift — el teardown de los temporales de las pruebas no deja residuos
//
//  Comprueba el mecanismo que usan las pruebas que crean copias inmutables (firma-real-*, s24-segura-*):
//  borrado con uchg, negativa a tocar rutas ajenas, enlaces que no se siguen (también si aparecen
//  durante la limpieza) y limpieza también cuando el cuerpo de la prueba falla.
//

import Darwin
import Foundation
import Testing
@testable import GestorModelos

@Suite("Limpieza de temporales de pruebas", .estadoDePruebaPropio)
struct LimpiezaTemporalPruebasTests {
    private let prefijo = "fuga-prueba-"

    private struct Prueba: Error {}

    private final class Marca {
        var hecha = false
        var sustituida = false
    }

    private func crearRaiz(_ nombre: String) throws -> URL {
        let raiz = LimpiezaTemporalPruebas.base
            .appendingPathComponent("\(nombre)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: raiz.appendingPathComponent("home/.local/lib", isDirectory: true),
            withIntermediateDirectories: true)
        return raiz
    }

    /// Crea un directorio centinela fuera de la raíz, con un archivo inmutable y permisos conocidos.
    private func crearCentinela() throws -> (dir: URL, archivo: URL) {
        let dir = LimpiezaTemporalPruebas.base
            .appendingPathComponent("fuga-centinela-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let archivo = dir.appendingPathComponent("centinela.txt")
        try Data("intacto\n".utf8).write(to: archivo)
        chmod(archivo.path, 0o600)
        chflags(archivo.path, UInt32(UF_IMMUTABLE))
        return (dir, archivo)
    }

    /// Marca como inmutable (uchg) un archivo o carpeta, como hereda la copia del paquete.
    private func inmutable(_ url: URL) {
        chflags(url.path, UInt32(UF_IMMUTABLE))
    }

    private func flags(_ url: URL) -> UInt32 {
        var st = stat()
        lstat(url.path, &st)
        return st.st_flags
    }

    private func modo(_ url: URL) -> mode_t {
        var st = stat()
        lstat(url.path, &st)
        return st.st_mode & 0o777
    }

    private func existe(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    @Test("la raíz temporal de la suite respeta la selección del arnés")
    func respetaTemporalDelArnes() throws {
        let arnes = try #require(ProcessInfo.processInfo.environment["BRIDA_TMP"],
                                 "la prueba necesita BRIDA_TMP aislado")
        let raiz = URL(fileURLWithPath: arnes, isDirectory: true)
            .appendingPathComponent("raiz-esperada-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: false)
        defer {
            do {
                try FileManager.default.removeItem(at: raiz)
            } catch {
                Issue.record("No se pudo retirar la raíz temporal esperada: \(error)")
            }
        }

        let seleccion = LimpiezaTemporalPruebas.resolverBase(entorno: [
            "BRIDA_TMP_PRUEBAS": raiz.path,
            "BRIDA_TMP": arnes,
            "TMPDIR": arnes + "/temporal-alternativo",
        ])
        #expect(seleccion.standardizedFileURL == raiz.standardizedFileURL)
    }

    private func liberarCentinela(_ centinela: (dir: URL, archivo: URL)) {
        chflags(centinela.archivo.path, 0)
        try? FileManager.default.removeItem(at: centinela.dir)
    }

    @Test("vaciar borra un árbol con archivos y carpetas inmutables")
    func borraArbolInmutable() throws {
        let raiz = try crearRaiz(prefijo)
        defer { try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) }
        let archivo = raiz.appendingPathComponent("home/.local/lib/modulo.py")
        try Data("x = 1\n".utf8).write(to: archivo)
        inmutable(archivo)
        inmutable(raiz.appendingPathComponent("home/.local/lib", isDirectory: true))

        try LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo)

        #expect(!existe(raiz))
    }

    @Test("vaciar se niega a borrar una carpeta sin el prefijo de la prueba")
    func rechazaCarpetaAjena() throws {
        let ajena = try crearRaiz("no-es-de-la-prueba-")
        defer { try? LimpiezaTemporalPruebas.vaciar(ajena, prefijo: "no-es-de-la-prueba-") }

        #expect(throws: LimpiezaTemporalPruebas.Fallo.self) {
            try LimpiezaTemporalPruebas.vaciar(ajena, prefijo: prefijo)
        }
        #expect(existe(ajena))
    }

    @Test("vaciar se niega a borrar una ruta fuera del TMPDIR aunque tenga el prefijo")
    func rechazaRutaFueraDeTemporal() throws {
        // El señuelo está bajo un padre propio dentro de la raíz, nunca junto a ella.
        let padre = LimpiezaTemporalPruebas.base
            .appendingPathComponent("\(prefijo)padre-\(UUID().uuidString)", isDirectory: true)
        let fuera = padre.appendingPathComponent("\(prefijo)nunca-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: padre)
            } catch {
                Issue.record("No se pudo retirar el padre temporal propio de prueba: \(error)")
            }
        }

        #expect(throws: LimpiezaTemporalPruebas.Fallo.self) {
            try LimpiezaTemporalPruebas.vaciar(fuera, prefijo: prefijo)
        }
        #expect(existe(fuera))
    }

    @Test("vaciar rechaza rutas con «..» aunque al normalizarlas caigan dentro del TMPDIR")
    func rechazaComponentesPuntoPunto() throws {
        let raiz = try crearRaiz(prefijo)
        defer { try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) }
        let tmp = LimpiezaTemporalPruebas.base
        let rodeo = tmp.appendingPathComponent("../\(tmp.lastPathComponent)/\(raiz.lastPathComponent)", isDirectory: true)

        #expect(throws: LimpiezaTemporalPruebas.Fallo.self) {
            try LimpiezaTemporalPruebas.vaciar(rodeo, prefijo: prefijo)
        }
        #expect(existe(raiz))
    }

    @Test("una raíz que es un enlace se rechaza y su destino queda intacto")
    func rechazaRaizEnlazada() throws {
        let centinela = try crearCentinela()
        defer { liberarCentinela(centinela) }
        let enlace = LimpiezaTemporalPruebas.base
            .appendingPathComponent("\(prefijo)enlace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: centinela.dir)
        defer { unlink(enlace.path) }

        #expect(throws: LimpiezaTemporalPruebas.Fallo.self) {
            try LimpiezaTemporalPruebas.vaciar(enlace, prefijo: prefijo)
        }
        #expect(existe(centinela.archivo))
        #expect(flags(centinela.archivo) & UInt32(UF_IMMUTABLE) != 0)
    }

    @Test("un enlace dentro del árbol se elimina como enlace y su destino no se toca")
    func enlaceDentroDelArbolNoSigueDestino() throws {
        let centinela = try crearCentinela()
        defer { liberarCentinela(centinela) }
        let raiz = try crearRaiz(prefijo)
        defer { try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) }
        try FileManager.default.createSymbolicLink(
            at: raiz.appendingPathComponent("home/enlace", isDirectory: true),
            withDestinationURL: centinela.dir)

        try LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo)

        #expect(!existe(raiz))
        #expect(existe(centinela.archivo))
        #expect(flags(centinela.archivo) & UInt32(UF_IMMUTABLE) != 0)
        #expect(modo(centinela.archivo) == 0o600)
    }

    /// Carrera: entre la comprobación de `home/sub` (directorio real) y su uso, un proceso concurrente
    /// la sustituye por un enlace al centinela. Con la versión basada en rutas, `chflags` y `chmod`
    /// seguían el enlace y tocaban el centinela. Con descriptores, la limpieza aborta sin tocarlo.
    @Test("una sustitución por enlace durante la limpieza no toca el destino fuera de la raíz")
    func carreraSustitucionPorEnlace() throws {
        let centinela = try crearCentinela()
        defer { liberarCentinela(centinela) }
        let raiz = try crearRaiz(prefijo)
        defer { try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) }
        let sub = raiz.appendingPathComponent("home/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let modulo = sub.appendingPathComponent("a.py")
        try Data("x = 1\n".utf8).write(to: modulo)
        inmutable(modulo)

        let marca = Marca()
        // Se llama entre el lstat de la entrada y su apertura: aquí se sustituye el directorio por el enlace.
        try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) { ruta in
            guard ruta.hasSuffix("/home/sub"), !marca.hecha else { return }
            marca.hecha = true
            // Quita el flag de la carpeta para poder renombrarla: la sustitución tiene que ocurrir sí o sí.
            chflags(ruta, 0)
            let renombrada = rename(ruta, ruta + "-real") == 0
            let enlazada = symlink(centinela.dir.path, ruta) == 0
            marca.sustituida = renombrada && enlazada
        }

        #expect(marca.hecha)
        #expect(marca.sustituida)
        #expect(existe(centinela.archivo))
        #expect(flags(centinela.archivo) & UInt32(UF_IMMUTABLE) != 0)
        #expect(modo(centinela.archivo) == 0o600)
        #expect(String(decoding: (try? Data(contentsOf: centinela.archivo)) ?? Data(), as: UTF8.self) == "intacto\n")
    }

    @Test("el teardown limpia aunque el cuerpo de la prueba falle, antes de propagar el error")
    func teardownLimpiaAnteFallo() throws {
        let raiz = try crearRaiz(prefijo)
        let archivo = raiz.appendingPathComponent("home/.local/lib/modulo.py")
        try Data("x = 1\n".utf8).write(to: archivo)
        inmutable(archivo)

        // Mismo patrón que las pruebas firma-real y s24-segura: el `defer` limpia y después se propaga el error.
        func cuerpoQueFalla() throws {
            defer { try? LimpiezaTemporalPruebas.vaciar(raiz, prefijo: prefijo) }
            throw Prueba()
        }

        #expect(throws: Prueba.self) { try cuerpoQueFalla() }
        #expect(!existe(raiz))
    }
}
