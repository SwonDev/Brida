//
//  CargadorImagenesCache.swift — cachés con límite del cargador
//
//  Memoria: LRU por coste (bytes decodificados), 64 MiB. Disco: los bytes
//  comprimidos tal como llegan, con LRU por fecha de uso y tope configurable
//  (512 MiB por omisión), SOLO en la biblioteca. Si el volumen no está montado no
//  hay caché de disco: nunca se escribe en el disco interno ni bajo ~.
//  Todas las operaciones sobre disco van ancladas al descriptor del directorio
//  de la caché (ver CacheSegura.swift): ninguna usa rutas completas.
//

import CryptoKit
import Darwin
import Foundation

/// LRU por coste, determinista (las pruebas comprueban el límite exacto).
public struct CacheLRU<Clave: Hashable & Sendable, Valor: Sendable>: Sendable {
    private struct Entrada: Sendable { var valor: Valor; var coste: Int; var uso: UInt64 }
    private var entradas: [Clave: Entrada] = [:]
    private var reloj: UInt64 = 0
    public private(set) var costeTotal = 0
    public let limite: Int

    public init(limite: Int) { self.limite = max(0, limite) }

    public var cantidad: Int { entradas.count }

    public mutating func valor(_ clave: Clave) -> Valor? {
        guard var entrada = entradas[clave] else { return nil }
        reloj += 1
        entrada.uso = reloj
        entradas[clave] = entrada
        return entrada.valor
    }

    public mutating func guardar(_ valor: Valor, coste: Int, para clave: Clave) {
        guard coste <= limite else { return }
        if let previa = entradas.removeValue(forKey: clave) { costeTotal -= previa.coste }
        reloj += 1
        entradas[clave] = Entrada(valor: valor, coste: coste, uso: reloj)
        costeTotal += coste
        recortar()
    }

    public mutating func vaciar() {
        entradas.removeAll()
        costeTotal = 0
    }

    private mutating func recortar() {
        guard costeTotal > limite else { return }
        // Se expulsa por antigüedad de uso hasta quedar en el límite.
        for (clave, entrada) in entradas.sorted(by: { $0.value.uso < $1.value.uso }) {
            guard costeTotal > limite else { break }
            entradas.removeValue(forKey: clave)
            costeTotal -= entrada.coste
        }
    }
}

private struct EntradaIndiceImagen: Sendable {
    var bytes: Int
    var uso: Date
}

private struct IndiceDiscoImagenes: Sendable {
    var entradas: [String: EntradaIndiceImagen]
    var total: Int
}

private struct EscrituraPendienteImagen: Sendable {
    var datos: Data
    var uso: Date
}

/// Caché de disco con LRU por fecha de modificación (se toca al leer).
public actor CacheDiscoImagenes {
    public nonisolated let directorio: URL
    public private(set) var limite: Int
    private var indice: [String: EntradaIndiceImagen]?
    private var total = 0
    private var tareaIndice: Task<Void, Never>?
    private var escriturasPendientes: [String: EscrituraPendienteImagen] = [:]
    /// Una lectura en disco no puede repoblar la vista después de vaciar la caché.
    private var generacion = 0
    /// Identidad (dev, ino) de la carpeta de caché la primera vez que se abrió. Cada apertura
    /// posterior debe coincidir; si no, la caché no opera.
    private var identidadRaiz: (dev: dev_t, ino: ino_t)?

    /// Se consulta antes de crear la carpeta: si el volumen se desmonta, no se crea nada.
    private let disponible: @Sendable () -> Bool
    private let sincronizar: @Sendable (URL) -> Void

    public init(
        directorio: URL,
        limite: Int,
        disponible: @escaping @Sendable () -> Bool,
        sincronizar: @escaping @Sendable (URL) -> Void = { _ in }
    ) {
        self.directorio = directorio
        self.limite = limite
        self.disponible = disponible
        self.sincronizar = sincronizar
    }

    /// Caché en la biblioteca, o `nil` si el volumen no está montado. Sin `limite`, usa el tope guardado.
    public static func almacenamiento(limite: Int? = nil) -> CacheDiscoImagenes? {
        guard let directorio = directorioConfigurado() else { return nil }
        let tope = limite ?? PresupuestoCacheMiniaturas.leer(paraMiniaturas: directorio)
        return CacheDiscoImagenes(directorio: directorio, limite: tope) { directorioConfigurado() != nil }
    }

    /// La caché de una ranura válida queda dentro de su almacén aislado. Así,
    /// capturas y mediciones no comparten ni alteran la caché global de imágenes.
    public static func paraAlmacen(
        _ almacen: URL, limite: Int? = nil
    ) -> CacheDiscoImagenes? {
        let resuelto = almacen.resolvingSymlinksInPath().standardizedFileURL
        guard AlmacenBrida.esRutaDeRanuras(resuelto.path),
              let volumen = dispositivoDeRuta(resuelto.path),
              let sistema = dispositivo("/"), volumen != sistema else { return nil }
        let directorio = directorioDeAlmacen(resuelto)
        let tope = limite ?? PresupuestoCacheMiniaturas.leer(paraMiniaturas: directorio)
        return CacheDiscoImagenes(directorio: directorio, limite: tope) {
            AlmacenBrida.esRutaDeRanuras(resuelto.path)
                && dispositivoDeRuta(resuelto.path) == volumen && dispositivo("/") == sistema
        }
    }

    public static func directorioDeAlmacen(_ almacen: URL) -> URL {
        almacen.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
    }

    /// Una ruta explícita inválida y los procesos de prueba fallan cerrados:
    /// nunca caen en la caché global de la biblioteca.
    public static func porOmision() -> CacheDiscoImagenes? {
        if let valor = AlmacenBrida.valor() {
            guard let almacen = AlmacenBrida.rutaValida(valor) else { return nil }
            return paraAlmacen(almacen)
        }
        guard !AlmacenBrida.esProcesoDePruebas() else { return nil }
        return almacenamiento()
    }

    /// Directorio del volumen indicado solo si es distinto del dispositivo del sistema.
    public static func directorioAlmacenamiento(
        volumen: String? = AlmacenamientoConfig.raiz(.imagen)?.path, raizSistema: String = "/"
    ) -> URL? {
        guard let volumen,
              let dispositivoVolumen = dispositivoDeRuta(volumen),
              let dispositivoSistema = dispositivoDeRuta(raizSistema),
              dispositivoVolumen != dispositivoSistema else { return nil }
        let ai = URL(fileURLWithPath: volumen, isDirectory: true).appendingPathComponent("AI", isDirectory: true)
        guard dispositivoDeRuta(ai.path) == dispositivoVolumen else { return nil }
        return ai.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
    }

    private static func directorioConfigurado() -> URL? {
        // La raíz de modelos sale de la regla única: con el troncal en el volumen de sistema es `<casa>/Brida/AI`.
        AlmacenamientoConfig.raizModelos(de: .imagen)?
            .appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
    }

    private static func dispositivo(_ ruta: String) -> dev_t? {
        var informacion = stat()
        guard ruta.withCString({ stat($0, &informacion) }) == 0,
              (informacion.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return informacion.st_dev
    }

    private static func dispositivoDeRuta(_ ruta: String) -> dev_t? {
        var url = URL(fileURLWithPath: ruta, isDirectory: true)
        while !FileManager.default.fileExists(atPath: url.path) {
            let padre = url.deletingLastPathComponent()
            guard padre.path != url.path else { return nil }
            url = padre
        }
        return dispositivo(url.path)
    }

    public static func nombre(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func leer(_ url: URL) async -> Data? {
        guard disponible() else { return nil }
        let nombre = Self.nombre(url)
        if indice == nil {
            prepararIndiceEnSegundoPlano()
        } else if indice?[nombre] == nil {
            return nil
        }
        let generacionLectura = generacion
        let directorio = self.directorio
        let identidad = identidadRaiz
        // El actor solo protege el índice/LRU. La lectura va en tarea independiente
        // y sobre el descriptor del directorio abierto en ese momento.
        let resultado = await Task.detached(priority: .utility) { () -> Data? in
            CarpetaAnclada.abrir(directorio, identidad: identidad)?.leer(nombre)
        }.value
        guard generacionLectura == generacion, disponible() else { return nil }
        guard let datos = resultado else {
            olvidar(nombre)
            return nil
        }
        if var entrada = indice?[nombre] {
            entrada.uso = Date()
            indice?[nombre] = entrada
        }
        return datos
    }

    public func guardar(_ datos: Data, para url: URL) {
        guard datos.count <= limite else { return }
        let nombre = Self.nombre(url)
        guard indice != nil else {
            escriturasPendientes[nombre] = EscrituraPendienteImagen(datos: datos, uso: Date())
            prepararIndiceEnSegundoPlano()
            return
        }
        guardar(datos, nombre: nombre, uso: Date())
    }

    private func guardar(_ datos: Data, nombre: String, uso: Date) {
        guard disponible(), let carpeta = abrirCarpeta(),
              carpeta.escribir(datos, como: nombre) else { return }
        olvidar(nombre)
        indice?[nombre] = EntradaIndiceImagen(bytes: datos.count, uso: uso)
        total += datos.count
        recortar()
    }

    public var bytesTotales: Int {
        get async {
            if indice == nil, let tareaIndice { await tareaIndice.value }
            if indice == nil { cargarIndice() }
            return total
        }
    }

    public func vaciar() async {
        if indice == nil, let tareaIndice { await tareaIndice.value }
        cargarIndice()
        generacion &+= 1
        if let carpeta = abrirCarpeta() {
            for nombre in (indice ?? [:]).keys { carpeta.borrar(nombre) }
        }
        indice = [:]
        total = 0
    }

    /// Quita una sola imagen: lo que la enseñaba ya no está.
    public func quitar(_ url: URL) async {
        _ = await bytesTotales
        let nombre = Self.nombre(url)
        generacion &+= 1
        olvidar(nombre)
        _ = abrirCarpeta()?.borrar(nombre)
    }

    private func olvidar(_ nombre: String) {
        if let previa = indice?.removeValue(forKey: nombre) { total -= previa.bytes }
    }

    /// Baja el tope y recorta por LRU lo que lo supere. Devuelve los bytes liberados.
    public func fijarLimite(_ nuevo: Int) async -> Int {
        _ = await bytesTotales
        limite = max(0, nuevo)
        return recortarHasta(limite)
    }

    /// Borra las entradas menos usadas hasta quedar en `objetivo` bytes o menos.
    /// Solo toca entradas con nombre de caché dentro del directorio anclado; nunca
    /// otro archivo. Devuelve los bytes realmente borrados.
    public func purgar(hasta objetivo: Int) async -> Int {
        _ = await bytesTotales
        return recortarHasta(objetivo)
    }

    private func recortar() {
        guard total > limite else { return }
        // Se baja al 90 % para no recortar en cada escritura.
        _ = recortarHasta(limite / 10 * 9)
    }

    /// Olvida las entradas más antiguas hasta el objetivo y borra cada una con `unlinkat` sobre el
    /// directorio abierto una sola vez para todo el lote. Devuelve los bytes realmente borrados.
    private func recortarHasta(_ objetivo: Int) -> Int {
        guard total > objetivo, let actual = indice else { return 0 }
        guard let carpeta = abrirCarpeta() else {
            // Sin raíz válida no se borra nada, pero el índice no puede seguir afirmando lo que hay.
            indice = [:]
            total = 0
            return 0
        }
        var liberados = 0
        for (nombre, entrada) in actual.sorted(by: { $0.value.uso < $1.value.uso }) {
            guard total > objetivo else { break }
            indice?.removeValue(forKey: nombre)
            total -= entrada.bytes
            if carpeta.borrar(nombre) { liberados += entrada.bytes }
        }
        return liberados
    }

    private func prepararIndiceEnSegundoPlano() {
        guard indice == nil, tareaIndice == nil else { return }
        let directorio = self.directorio
        let limite = self.limite
        let disponible = self.disponible
        let sincronizar = self.sincronizar
        let identidad = identidadRaiz
        tareaIndice = Task.detached(priority: .utility) { [weak self] in
            let resultado = Self.leerIndice(
                directorio: directorio,
                limite: limite,
                identidad: identidad,
                disponible: disponible,
                sincronizar: sincronizar
            )
            await self?.instalarIndice(resultado)
        }
    }

    private func instalarIndice(_ nuevo: IndiceDiscoImagenes?) {
        defer { tareaIndice = nil }
        guard indice == nil, let nuevo else {
            escriturasPendientes.removeAll()
            return
        }
        indice = nuevo.entradas
        total = nuevo.total
        let pendientes = escriturasPendientes.sorted { $0.value.uso < $1.value.uso }
        escriturasPendientes.removeAll()
        for (nombre, escritura) in pendientes {
            guardar(escritura.datos, nombre: nombre, uso: escritura.uso)
        }
    }

    /// Consultas administrativas pueden cargar de forma síncrona; las lecturas
    /// y escrituras del cargador principal usan siempre la preparación en segundo plano.
    private func cargarIndice() {
        guard indice == nil, tareaIndice == nil,
              let nuevo = Self.leerIndice(
                directorio: directorio,
                limite: limite,
                identidad: identidadRaiz,
                disponible: disponible,
                sincronizar: sincronizar
              ) else { return }
        indice = nuevo.entradas
        total = nuevo.total
    }

    /// Índice de arranque. Abre el directorio anclado (creándolo por componente si falta), enumera
    /// sus entradas y mide cada una con `fstatat`. Ninguna operación usa la ruta completa.
    nonisolated private static func leerIndice(
        directorio: URL,
        limite: Int,
        identidad: (dev: dev_t, ino: ino_t)?,
        disponible: @Sendable () -> Bool,
        sincronizar: @Sendable (URL) -> Void
    ) -> IndiceDiscoImagenes? {
        sincronizar(directorio)
        guard disponible(),
              let anclada = CarpetaAnclada.abrir(directorio, identidad: identidad, crear: true)
        else { return nil }
        var leido: [String: EntradaIndiceImagen] = [:]
        var suma = 0
        for nombre in anclada.nombres() where CacheSegura.esNombreDeCache(nombre) {
            guard let info = anclada.tamano(nombre) else { continue }
            leido[nombre] = EntradaIndiceImagen(bytes: info.bytes, uso: info.fecha)
            suma += info.bytes
        }
        if suma > limite {
            let objetivo = limite / 10 * 9
            for (nombre, entrada) in leido.sorted(by: { $0.value.uso < $1.value.uso }) {
                guard suma > objetivo else { break }
                anclada.borrar(nombre)
                leido.removeValue(forKey: nombre)
                suma -= entrada.bytes
            }
        }
        return IndiceDiscoImagenes(entradas: leido, total: suma)
    }

    /// Abre la carpeta de caché comprobando la identidad guardada. La primera apertura correcta la fija.
    private func abrirCarpeta(crear: Bool = false) -> CarpetaAnclada? {
        guard let carpeta = CarpetaAnclada.abrir(directorio, identidad: identidadRaiz, crear: crear) else {
            return nil
        }
        identidadRaiz = carpeta.identidad
        return carpeta
    }
}
