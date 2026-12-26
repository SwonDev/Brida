//
//  PresupuestoCacheTests.swift — tope de miniaturas y purga LRU con ficheros reales.
//

import Darwin
import Foundation
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

/// Ruta real (sin enlaces) de un directorio temporal: en macOS `/var` es un enlace a `/private/var`.
func rutaReal(_ ruta: String) -> String {
    guard let puntero = realpath(ruta, nil) else { return ruta }
    defer { free(puntero) }
    return String(cString: puntero)
}

@Suite("Presupuesto y purga de la caché de miniaturas", .serialized, .estadoDePruebaPropio)
struct PresupuestoCacheTests {
    /// Carpeta de miniaturas dentro de un cache/ propio: nada fuera de ella se toca.
    private func entornoTemporal() throws -> (raiz: URL, miniaturas: URL) {
        let raiz = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("presupuesto-\(UUID().uuidString)", isDirectory: true)
        let miniaturas = raiz.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        return (raiz, miniaturas)
    }

    private func url(_ n: Int) -> URL { URL(string: "https://ejemplo.test/imagen-\(n).png")! }

    @Test("sin archivo, el tope es el de omisión")
    func topeSinArchivo() throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == PresupuestoCacheMiniaturas.porOmision)
    }

    @Test("el tope guardado se lee tal cual y su archivo vive junto a la carpeta de miniaturas")
    func topeIdaYVuelta() throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let elegido = PresupuestoCacheMiniaturas.opciones[1]
        try PresupuestoCacheMiniaturas.guardar(elegido, paraMiniaturas: miniaturas)
        #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == elegido)
        #expect(FileManager.default.fileExists(
            atPath: miniaturas.deletingLastPathComponent().appendingPathComponent("brida-presupuesto.json").path))
        #expect(!FileManager.default.fileExists(atPath: miniaturas.appendingPathComponent("brida-presupuesto.json").path))
    }

    @Test("un tope fuera de rango se rechaza sin escribir nada")
    func topeFueraDeRango() throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        #expect(throws: PresupuestoCacheMiniaturas.ErrorPresupuesto.fueraDeRango) {
            try PresupuestoCacheMiniaturas.guardar(1, paraMiniaturas: miniaturas)
        }
        #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == PresupuestoCacheMiniaturas.porOmision)
    }

    @Test("un archivo corrupto o con un valor fuera de rango vuelve al tope de omisión")
    func topeCorrupto() throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let archivo = PresupuestoCacheMiniaturas.archivo(paraMiniaturas: miniaturas)
        try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("no es json".utf8).write(to: archivo)
        #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == PresupuestoCacheMiniaturas.porOmision)
        try Data(#"{"tope_bytes": 1}"#.utf8).write(to: archivo)
        #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == PresupuestoCacheMiniaturas.porOmision)
    }

    @Test("la purga LRU borra primero lo menos usado y deja lo leído recientemente")
    func purgaLRU() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: 1000) { true }
        let datos = Data(repeating: 7, count: 100)
        await disco.guardar(datos, para: url(1))
        await disco.guardar(datos, para: url(2))
        await disco.guardar(datos, para: url(3))
        // `guardar` deja las escrituras pendientes hasta cargar el índice: se asienta antes de leer.
        _ = await disco.bytesTotales
        #expect(await disco.leer(url(1)) == datos)

        let liberados = await disco.purgar(hasta: 150)

        #expect(liberados == 200)
        #expect(await disco.leer(url(2)) == nil)
        #expect(await disco.leer(url(3)) == nil)
        #expect(await disco.leer(url(1)) == datos)
        #expect(await disco.bytesTotales == 100)
    }

    @Test("Los límites se leen redondos, y uno guardado antes en binario pasa al redondo de al lado")
    func topesRedondos() throws {
        #expect(PresupuestoCacheMiniaturas.opciones.map { FormatoNumeros.bytes($0) } == ["125 MB", "250 MB", "500 MB", "1 GB", "2 GB", "4 GB", "8 GB"])
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        for (binario, redondo) in zip([128, 256, 512, 1024, 2048, 4096, 8192], PresupuestoCacheMiniaturas.opciones) {
            try PresupuestoCacheMiniaturas.guardar(binario * 1_048_576, paraMiniaturas: miniaturas)
            #expect(PresupuestoCacheMiniaturas.leer(paraMiniaturas: miniaturas) == redondo)
        }
    }

    @Test("la purga no toca ficheros ajenos a la caché, aunque estén en su carpeta padre")
    func purgaSoloSusFicheros() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: 1000) { true }
        try FileManager.default.createDirectory(at: miniaturas, withIntermediateDirectories: true)
        await disco.guardar(Data(repeating: 1, count: 100), para: url(1))
        let ajeno = miniaturas.deletingLastPathComponent().appendingPathComponent("notas.txt")
        try Data(repeating: 2, count: 500).write(to: ajeno)

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 100)
        #expect(FileManager.default.fileExists(atPath: ajeno.path))
        #expect(await disco.leer(url(1)) == nil)
    }

    @Test("bajar el límite recorta por LRU hasta el nuevo tope")
    func fijarLimiteRecorta() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: 1000) { true }
        for n in 1...4 { await disco.guardar(Data(repeating: UInt8(n), count: 100), para: url(n)) }

        let liberados = await disco.fijarLimite(250)

        #expect(liberados == 200)
        #expect(await disco.limite == 250)
        #expect(await disco.bytesTotales == 200)
    }

    @Test("el modelo rechaza un tope inválido, conserva el anterior y lo dice")
    @MainActor
    func modeloTopeInvalido() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: PresupuestoCacheMiniaturas.porOmision) { true }
        let almacen = AlmacenCacheAjustes(disco: disco, directorioInstantanea: nil)
        await almacen.cargar()

        await almacen.fijarTope(1)

        #expect(almacen.informe?.tope == PresupuestoCacheMiniaturas.porOmision)
        #expect(almacen.mensaje == "No se pudo guardar el límite. Todo sigue como estaba.")
    }

    @Test("sin DiscoTrabajo el modelo no mide ni purga y lo dice")
    @MainActor
    func modeloSinDisco() async {
        let almacen = AlmacenCacheAjustes(disco: nil, directorioInstantanea: nil)
        await almacen.cargar()

        await almacen.purgarMenosUsadas()

        #expect(almacen.informe?.miniaturasBytes == nil)
        #expect(almacen.mensaje == "El almacenamiento de datos no está conectado: no hay miniaturas que medir ni borrar.")
    }

    @Test("bajar el tope pide confirmación solo si borraría miniaturas")
    @MainActor
    func confirmacionDeBajada() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: PresupuestoCacheMiniaturas.porOmision) { true }
        await disco.guardar(Data(count: 130_000_000), para: url(1))
        let almacen = AlmacenCacheAjustes(disco: disco, directorioInstantanea: nil)
        await almacen.cargar()

        #expect(almacen.bajaRequiereConfirmacion(tope: PresupuestoCacheMiniaturas.minimo))
        #expect(!almacen.bajaRequiereConfirmacion(tope: PresupuestoCacheMiniaturas.opciones[1]))
    }

    @Test("vaciar miniaturas desde Privacidad usa la misma purga: deja la caché en 0 y devuelve lo liberado")
    @MainActor
    func vaciarMiniaturasEsLaMismaPurga() async throws {
        let (raiz, miniaturas) = try entornoTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let disco = CacheDiscoImagenes(directorio: miniaturas, limite: PresupuestoCacheMiniaturas.porOmision) { true }
        try FileManager.default.createDirectory(at: miniaturas, withIntermediateDirectories: true)
        await disco.guardar(Data(repeating: 4, count: 300), para: url(1))
        await disco.guardar(Data(repeating: 5, count: 200), para: url(2))
        let almacen = AlmacenCacheAjustes(disco: disco, directorioInstantanea: nil)
        await almacen.cargar()
        #expect(almacen.informe?.miniaturasBytes == 500)

        let liberados = await almacen.vaciarMiniaturas()

        #expect(liberados == 500)
        #expect(almacen.informe?.miniaturasBytes == 0)
        #expect(await disco.leer(url(1)) == nil)
    }

    @Test("sin DiscoTrabajo vaciar miniaturas no libera nada")
    @MainActor
    func vaciarSinDisco() async {
        let almacen = AlmacenCacheAjustes(disco: nil, directorioInstantanea: nil)
        #expect(await almacen.vaciarMiniaturas() == 0)
    }

    @Test("el argumento --ajustes=cache solo se lee en capturas")
    func argumentoPanelCache() {
        #expect(ArgumentosCaptura.panelAjustesPedido(en: ["--seccion=ajustes", "--ajustes=cache"]) == "cache")
        #expect(ArgumentosCaptura.panelAjustesPedido(en: ["--ajustes=cache"]) == nil)
        #expect(ArgumentosCaptura.panelAjustesPedido(en: ["--seccion=ajustes"]) == nil)
    }

}

/// Adversarial: la purga no sigue enlaces, no sale de la caché real y no toca nombres que no son de caché.
@Suite("La purga no sigue enlaces ni sale de la caché", .serialized, .estadoDePruebaPropio)
struct PurgaSinEnlacesTests {
    private let hexA = String(repeating: "a", count: 64)
    private let hexB = String(repeating: "b", count: 64)
    private let fm = FileManager.default

    /// base/raiz/cache/brida-miniaturas y base/externo, con base en una ruta real.
    private struct Escenario {
        let base: URL
        let raiz: URL
        let miniaturas: URL
        let externo: URL
    }

    private func escenario() throws -> Escenario {
        let base = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("purga-enlaces-\(UUID().uuidString)", isDirectory: true)
        let raiz = base.appendingPathComponent("raiz", isDirectory: true)
        let miniaturas = raiz.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
        let externo = base.appendingPathComponent("externo", isDirectory: true)
        try fm.createDirectory(at: miniaturas, withIntermediateDirectories: true)
        try fm.createDirectory(at: externo, withIntermediateDirectories: true)
        return Escenario(base: base, raiz: raiz, miniaturas: miniaturas, externo: externo)
    }

    private func escribir(_ bytes: Int, en url: URL) throws {
        try Data(repeating: 9, count: bytes).write(to: url)
    }

    /// `true` si el fichero o el enlace siguen en disco (un enlace roto también cuenta).
    private func sigue(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test("enlace a archivo externo: el destino y el enlace quedan intactos")
    func enlaceAArchivo() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let secreto = e.externo.appendingPathComponent("secreto.bin")
        try escribir(300, en: secreto)
        let enlace = e.miniaturas.appendingPathComponent(hexA)
        try fm.createSymbolicLink(at: enlace, withDestinationURL: secreto)
        let valido = e.miniaturas.appendingPathComponent(hexB)
        try escribir(100, en: valido)
        let disco = CacheDiscoImagenes(directorio: e.miniaturas, limite: 1000) { true }

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 100)
        #expect(try Data(contentsOf: secreto).count == 300)
        #expect(sigue(enlace))
        #expect(!fm.fileExists(atPath: valido.path))
    }

    @Test("enlace a directorio externo: la carpeta de caché no se sigue y el contenido externo sobrevive")
    func enlaceADirectorio() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let fuera = e.externo.appendingPathComponent("fuera", isDirectory: true)
        try fm.createDirectory(at: fuera, withIntermediateDirectories: true)
        let archivo = fuera.appendingPathComponent(hexA)
        try escribir(200, en: archivo)
        try fm.removeItem(at: e.miniaturas)
        try fm.createSymbolicLink(at: e.miniaturas, withDestinationURL: fuera)
        let disco = CacheDiscoImagenes(directorio: e.miniaturas, limite: 1000) { true }

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 0)
        #expect(fm.fileExists(atPath: archivo.path))
    }

    @Test("raíz de caché que es un enlace: nada se borra fuera de la caché real")
    func raizCacheEsEnlace() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let cacheReal = e.externo.appendingPathComponent("cache-real", isDirectory: true)
        try fm.createDirectory(at: cacheReal.appendingPathComponent("brida-miniaturas"), withIntermediateDirectories: true)
        let archivo = cacheReal.appendingPathComponent("brida-miniaturas/\(hexA)")
        try escribir(150, en: archivo)
        let cache = e.raiz.appendingPathComponent("cache")
        try fm.removeItem(at: cache)
        try fm.createSymbolicLink(at: cache, withDestinationURL: cacheReal)
        let disco = CacheDiscoImagenes(
            directorio: e.raiz.appendingPathComponent("cache/brida-miniaturas", isDirectory: true),
            limite: 1000
        ) { true }

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 0)
        #expect(fm.fileExists(atPath: archivo.path))
    }

    @Test("una ruta con ../ no sale de la caché aunque apunte a ficheros con nombre SHA-256")
    func rutaConPuntos() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let archivo = e.externo.appendingPathComponent(hexA)
        try escribir(120, en: archivo)
        let conPuntos = URL(fileURLWithPath: e.miniaturas.path + "/../../../externo", isDirectory: true)
        let disco = CacheDiscoImagenes(directorio: conPuntos, limite: 1000) { true }

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 0)
        #expect(fm.fileExists(atPath: archivo.path))
    }

    @Test("nombres raros o que no son SHA-256 se conservan; solo cae el fichero de caché")
    func nombresRaros() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let raro = e.miniaturas.appendingPathComponent("notas ñ (1) & ' \" x.bin")
        try escribir(80, en: raro)
        let mayusculas = e.miniaturas.appendingPathComponent(hexA.uppercased())
        try escribir(70, en: mayusculas)
        let valido = e.miniaturas.appendingPathComponent(hexB)
        try escribir(100, en: valido)
        let disco = CacheDiscoImagenes(directorio: e.miniaturas, limite: 1000) { true }

        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 100)
        #expect(fm.fileExists(atPath: raro.path))
        #expect(fm.fileExists(atPath: mayusculas.path))
        #expect(!fm.fileExists(atPath: valido.path))
    }
}

/// TOCTOU: entre la validación (apertura del directorio) y el borrado, otro hilo sustituye la raíz
/// o un archivo por un enlace al exterior. Las operaciones van ancladas al descriptor, así que el
/// exterior no se toca. La sincronización es determinista: el hilo termina antes del borrado.
@Suite("Borrado anclado al descriptor (TOCTOU sincronizado)", .serialized, .estadoDePruebaPropio)
struct BorradoAnclado {
    private let hexA = String(repeating: "a", count: 64)
    private let hexB = String(repeating: "b", count: 64)
    private let fm = FileManager.default

    /// Ejecuta `cambio` en otro hilo y espera a que termine antes de seguir.
    private func sincronizado(_ cambio: @escaping @Sendable () -> Void) {
        let fin = DispatchSemaphore(value: 0)
        Thread {
            cambio()
            fin.signal()
        }.start()
        fin.wait()
    }

    private struct Escenario {
        let base: URL
        let miniaturas: URL
        let externo: URL
    }

    private func escenario() throws -> Escenario {
        let base = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("toctou-\(UUID().uuidString)", isDirectory: true)
        let miniaturas = base.appendingPathComponent("raiz/cache/brida-miniaturas", isDirectory: true)
        let externo = base.appendingPathComponent("externo", isDirectory: true)
        try fm.createDirectory(at: miniaturas, withIntermediateDirectories: true)
        try fm.createDirectory(at: externo, withIntermediateDirectories: true)
        return Escenario(base: base, miniaturas: miniaturas, externo: externo)
    }

    @Test("raíz sustituida por enlace tras abrirla: el borrado anclado elimina solo lo de la caché real")
    func raizSustituida() throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let real = e.miniaturas.appendingPathComponent(hexA)
        try Data(repeating: 1, count: 100).write(to: real)
        let fuera = e.externo.appendingPathComponent(hexA)
        try Data(repeating: 2, count: 300).write(to: fuera)
        let carpeta = try #require(CarpetaAnclada.abrir(e.miniaturas))
        let movida = e.miniaturas.deletingLastPathComponent().appendingPathComponent("movida", isDirectory: true)

        sincronizado {
            try? FileManager.default.moveItem(at: e.miniaturas, to: movida)
            try? FileManager.default.createSymbolicLink(at: e.miniaturas, withDestinationURL: e.externo)
        }

        #expect(carpeta.borrar(hexA))
        #expect(try Data(contentsOf: fuera).count == 300)
        #expect(!fm.fileExists(atPath: movida.appendingPathComponent(hexA).path))
    }

    @Test("archivo sustituido por enlace tras validar: el enlace se ignora y el destino externo queda intacto")
    func archivoSustituido() throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let entrada = e.miniaturas.appendingPathComponent(hexA)
        try Data(repeating: 1, count: 100).write(to: entrada)
        let secreto = e.externo.appendingPathComponent("secreto.bin")
        try Data(repeating: 2, count: 300).write(to: secreto)
        let carpeta = try #require(CarpetaAnclada.abrir(e.miniaturas))

        sincronizado {
            try? FileManager.default.removeItem(at: entrada)
            try? FileManager.default.createSymbolicLink(at: entrada, withDestinationURL: secreto)
        }
        let borrado = carpeta.borrar(hexA)

        #expect(!borrado)
        #expect(try Data(contentsOf: secreto).count == 300)
    }

    @Test("purga completa con la raíz sustituida: no se borra nada fuera y el índice no miente")
    func purgaConRaizSustituida() async throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        let disco = CacheDiscoImagenes(directorio: e.miniaturas, limite: 1000) { true }
        await disco.guardar(Data(repeating: 1, count: 100), para: URL(string: "https://ejemplo.test/a.png")!)
        _ = await disco.bytesTotales
        let fuera = e.externo.appendingPathComponent(hexB)
        try Data(repeating: 2, count: 300).write(to: fuera)
        let movida = e.miniaturas.deletingLastPathComponent().appendingPathComponent("movida", isDirectory: true)

        sincronizado {
            try? FileManager.default.moveItem(at: e.miniaturas, to: movida)
            try? FileManager.default.createSymbolicLink(at: e.miniaturas, withDestinationURL: e.externo)
        }
        let liberados = await disco.purgar(hasta: 0)

        #expect(liberados == 0)
        #expect(try Data(contentsOf: fuera).count == 300)
    }

    @Test("ancestro sustituido por enlace: la apertura con la identidad guardada no devuelve el exterior")
    func ancestroSustituidoNoAbreExterior() throws {
        let e = try escenario()
        defer { try? fm.removeItem(at: e.base) }
        // El exterior tiene la misma forma que la caché real (cache/brida-miniaturas/<sha256>): así,
        // si la ruta se resolviera allí, la purga encontraría y borraría ese fichero.
        let carpetaExterna = e.externo.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
        try fm.createDirectory(at: carpetaExterna, withIntermediateDirectories: true)
        let fuera = carpetaExterna.appendingPathComponent(hexA)
        try Data(repeating: 2, count: 300).write(to: fuera)
        let identidadCache = try #require(CarpetaAnclada.abrir(e.miniaturas)?.identidad)
        let raiz = e.miniaturas.deletingLastPathComponent().deletingLastPathComponent()
        let movida = e.base.appendingPathComponent("raiz-movida", isDirectory: true)

        try fm.moveItem(at: raiz, to: movida)
        try fm.createSymbolicLink(at: raiz, withDestinationURL: e.externo)

        // La caché guarda la identidad de la carpeta real. Tras la sustitución, abrir la misma ruta
        // devuelve el exterior y la identidad no coincide: la caché no opera allí.
        #expect(CarpetaAnclada.abrir(e.miniaturas, identidad: identidadCache) == nil)
        #expect(try Data(contentsOf: fuera).count == 300)
    }
}

@Suite("Nombres y tipos que no son de caché", .serialized, .estadoDePruebaPropio)
struct TiposNoCache {
    @Test("un directorio con nombre de caché no se borra aunque sea una entrada del directorio")
    func directorioConNombreDeCache() throws {
        let base = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("tipos-\(UUID().uuidString)", isDirectory: true)
        let miniaturas = base.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let nombre = String(repeating: "c", count: 64)
        try FileManager.default.createDirectory(at: miniaturas.appendingPathComponent(nombre), withIntermediateDirectories: true)
        let carpeta = try #require(CarpetaAnclada.abrir(miniaturas))

        #expect(!carpeta.borrar(nombre))
        #expect(FileManager.default.fileExists(atPath: miniaturas.appendingPathComponent(nombre).path))
    }
}
