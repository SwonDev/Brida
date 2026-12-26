//
//  GaleriaGeneraciones.swift — salidas guardadas en <biblioteca>/generaciones
//
//  Lectura local y de solo lectura: `imagen/<fecha>/<job>/receta.json` con
//  sus salidas. Una carpeta sin salidas (trabajo cancelado o fallido) no
//  entra en la galería. Ninguna ruta fuera de la raíz se abre ni se muestra.
//  Las miniaturas se reducen con ImageIO fuera del hilo principal y solo
//  cuando la tarjeta llega a pantalla.
//

import AppKit
import Foundation
import GestorModelosCore
import ImageIO
import Synchronization

nonisolated struct EntradaGaleria: Identifiable, Equatable, Sendable {
    /// `job_id` (nombre de la carpeta).
    let id: String
    let carpeta: URL
    let receta: RecetaGenerar
    let imagen: URL

    var fechaTexto: String {
        guard let terminada = receta.terminada else { return TextosZona02b.texto("zona02b.galeriageneracionesswift.001") }
        return FormatoNumeros.fecha(texto: terminada)
    }

    var resolucion: String? {
        guard let lados else { return nil }
        return "\(lados.ancho)×\(lados.alto)"
    }

    var proporcion: CGFloat {
        guard let lados, lados.ancho > 0, lados.alto > 0 else { return 1 }
        return CGFloat(lados.ancho) / CGFloat(lados.alto)
    }

    /// Los pedidos o, si el tamaño lo puso la imagen de entrada, los medidos en la salida.
    private var lados: (ancho: Int, alto: Int)? {
        if let ancho = receta.parametros.ancho, let alto = receta.parametros.alto { return (ancho, alto) }
        let medidos = (receta.metricas?.resolucion ?? "").split(separator: "x").compactMap { Int($0) }
        return medidos.count == 2 ? (medidos[0], medidos[1]) : nil
    }
}

nonisolated enum GaleriaGeneraciones {
    /// Una carpeta imposible evita que los escritores hagan fallback al disco
    /// del sistema cuando el volumen asignado falta o se desconecta.
    private nonisolated static let sinAlmacenamiento = URL(fileURLWithPath: "/dev/null", isDirectory: true)

    /// El bundle de pruebas puede leer su raíz aislada; en producción la raíz
    /// viene del volumen asignado a imágenes y generaciones.
    nonisolated static var raiz: URL {
        raizTemporalDeUITests()
            ?? AlmacenamientoConfig.rutaModelos(de: .imagen, componentes: ["generaciones"])
            ?? sinAlmacenamiento
    }

    /// `true` si se puede escribir en la galería. En un almacén recién estrenado crea su carpeta; nunca la de encima,
    /// que solo falta cuando el almacén no está disponible.
    nonisolated static func preparar(_ raiz: URL) -> Bool {
        var esCarpeta: ObjCBool = false
        if FileManager.default.fileExists(atPath: raiz.path, isDirectory: &esCarpeta) { return esCarpeta.boolValue }
        return (try? FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: false)) != nil
    }

    /// Falso si el almacenamiento falta o se ha desconectado.
    nonisolated static func accesible(_ raiz: URL) -> Bool {
        var esCarpeta: ObjCBool = false
        return FileManager.default.fileExists(atPath: raiz.path, isDirectory: &esCarpeta) && esCarpeta.boolValue
    }

    private nonisolated static func raizTemporalDeUITests() -> URL? {
#if BRIDA_PRUEBAS
        let entorno = ProcessInfo.processInfo.environment
        guard let bundleID = Bundle.main.bundleIdentifier, RanuraPruebasBrida.esBundle(bundleID),
              let raizDatosTexto = entorno["BRIDA_DATA_ROOT"],
              let gestorTexto = entorno["GESTOR_PRUEBA"],
              let generacionesTexto = entorno["BRIDA_UITEST_GENERATIONS_ROOT"] else { return nil }

        let raizDatos = URL(fileURLWithPath: raizDatosTexto, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let raizGestoresPrueba = raizDatos.appendingPathComponent("tmp/pruebas-gestor", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let gestor = URL(fileURLWithPath: gestorTexto, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        guard gestor.deletingLastPathComponent().path == raizGestoresPrueba.path,
              gestor.lastPathComponent.hasPrefix("e2e-ui-") else { return nil }

        let esperada = gestor.appendingPathComponent("generaciones", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let solicitada = URL(fileURLWithPath: generacionesTexto, isDirectory: true)
            .resolvingSymlinksInPath()
        return solicitada.path == esperada.path ? esperada : nil
#else
        return nil
#endif
    }

    /// URL de `ruta` solo si queda dentro de `raiz` tras resolver enlaces. Una ruta leída antes de cambiar de disco
    /// se busca donde está ahora.
    nonisolated static func dentro(_ ruta: String, raiz: URL = raiz) -> URL? {
        guard ruta.hasPrefix("/") else { return nil }
        let base = raiz.standardizedFileURL.resolvingSymlinksInPath().path
        let prefijo = base.hasSuffix("/") ? base : base + "/"
        let leida = URL(fileURLWithPath: ruta)
        for candidata in [leida, RutaDeBrida.ahora(leida)] {
            let url = candidata.standardizedFileURL.resolvingSymlinksInPath()
            if url.path.hasPrefix(prefijo) { return url }
        }
        return nil
    }

    /// Una receta terminada no cambia: se decodifica una vez y, después, solo se mira si es la misma. Con miles de
    /// generaciones, releerlas todas al entrar en el Estudio o al acabar una paraba la ventana.
    nonisolated static func receta(en archivo: URL) -> RecetaGenerar? {
        guard let atributos = try? FileManager.default.attributesOfItem(atPath: archivo.path),
              let fecha = atributos[.modificationDate] as? Date, let bytes = atributos[.size] as? Int,
              bytes < 1_000_000 else { return nil }
        if let guardada = recetas.withLock({ $0[archivo.path] }), guardada.fecha == fecha, guardada.bytes == bytes {
            return guardada.receta
        }
        guard let datos = try? Data(contentsOf: archivo),
              let receta = try? JSONDecoder().decode(RecetaGenerar.self, from: datos) else { return nil }
        recetas.withLock { $0[archivo.path] = (fecha, bytes, receta) }
        return receta
    }

    private nonisolated static let recetas = Mutex<[String: (fecha: Date, bytes: Int, receta: RecetaGenerar)]>([:])

    /// Entradas completadas, de la más reciente a la más antigua.
    nonisolated static func leer(raiz: URL = raiz, modalidad: String = "imagen") -> [EntradaGaleria] {
        let fm = FileManager.default
        let base = raiz.appendingPathComponent(modalidad, isDirectory: true)
        guard let dias = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var entradas: [EntradaGaleria] = []
        for dia in dias {
            guard let trabajos = try? fm.contentsOfDirectory(at: dia, includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles]) else { continue }
            for carpeta in trabajos {
                let archivo = carpeta.appendingPathComponent("receta.json")
                guard let receta = receta(en: archivo) else { continue }
                let imagen = receta.salidas.lazy
                    .compactMap { $0.ruta }
                    .compactMap { dentro($0, raiz: raiz) }
                    .first { fm.fileExists(atPath: $0.path) }
                guard let imagen else { continue }
                entradas.append(EntradaGaleria(id: carpeta.lastPathComponent, carpeta: carpeta,
                                               receta: receta, imagen: imagen))
            }
        }
        return entradas.sorted { ($0.receta.terminada ?? "") > ($1.receta.terminada ?? "") }
    }

    /// Miniatura reducida con ImageIO; `nil` si el archivo no es una imagen.
    nonisolated static func miniatura(_ url: URL, lado: Int) -> CGImage? {
        guard let fuente = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opciones: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: lado,
        ]
        return CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones as CFDictionary)
    }
}

/// Caché en memoria de miniaturas por ruta y tamaño (solo hilo principal).
///
/// El presupuesto es de **bytes decodificados**, no de cantidad de imágenes. 96
/// miniaturas de 512 px podían superar los 64 MiB; ahora la LRU expulsa por uso
/// hasta que el coste total cabe en el límite, y una imagen que por sí sola no
/// cabe no se guarda.
@MainActor
enum CacheMiniaturasGeneracion {
    static let limiteBytesPorDefecto = 64 * 1024 * 1024

    private static var limiteBytes = limiteBytesPorDefecto
    private static var imagenes: [String: NSImage] = [:]
    private static var costes: [String: Int] = [:]
    private static var uso: [String: UInt64] = [:]
    private static var reloj: UInt64 = 0
    private(set) static var costeTotal = 0

    static var cantidad: Int { imagenes.count }

    static func imagen(_ clave: String) -> NSImage? {
        guard let imagen = imagenes[clave] else { return nil }
        reloj += 1
        uso[clave] = reloj
        return imagen
    }

    /// Guarda con el coste real de la imagen decodificada
    /// (`bytesPerRow * height`). Si no cabe ni con la caché vacía, se descarta.
    static func guardar(_ imagen: NSImage, coste: Int, _ clave: String) {
        let coste = max(0, coste)
        guard coste <= limiteBytes else { return }
        if let previo = costes.removeValue(forKey: clave) {
            costeTotal -= previo
            imagenes.removeValue(forKey: clave)
        }
        reloj += 1
        imagenes[clave] = imagen
        costes[clave] = coste
        uso[clave] = reloj
        costeTotal += coste
        while costeTotal > limiteBytes,
              let vieja = uso.min(by: { $0.value < $1.value })?.key {
            evictar(vieja)
        }
    }

    private static func evictar(_ clave: String) {
        imagenes.removeValue(forKey: clave)
        uso.removeValue(forKey: clave)
        if let coste = costes.removeValue(forKey: clave) { costeTotal -= coste }
    }

    /// Solo pruebas y diagnóstico: vacía la caché y fija el límite.
    static func reiniciar(limite: Int = limiteBytesPorDefecto) {
        imagenes.removeAll()
        costes.removeAll()
        uso.removeAll()
        reloj = 0
        costeTotal = 0
        limiteBytes = max(0, limite)
    }
}
